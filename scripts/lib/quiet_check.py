#!/usr/bin/env python3
"""Quiet mode check for guard.sh. Reads one Bash command on stdin. Prints the category of the first step that other
people can see, or nothing. Prints "unreadable" when it cannot read the command. Arguments: the deploy list of guard.sh."""
from __future__ import annotations

import re
import shlex
import sys

SEPARATOR_CHARS = set("();<>|&\n")
REDIRECTS = {">&", "<&", "&>", "&>>", ">|", "<>"}
HEREDOC = re.compile(r"<<(-?)[ \t]*(?:'([^'\n]*)'|\"([^\"\n]*)\"|\\?([^\s;&|()<>'\"]+))")
NESTED = re.compile(r"[\s;&|()<>`]|\$\(")
LOCAL_URL = re.compile(r"([a-z]+://)?(localhost|127\.0\.0\.1|\[::1\])(:[0-9]+)?(/|$)")
CURL_DATA = re.compile(r"-[a-zA-Z]*[dFT]|--data|--form|--upload-file|--json")
API_FIELDS = re.compile(r"-[fF]|--field|--raw-field|--input")
WRITE_METHODS = {"POST", "PUT", "PATCH", "DELETE"}
PUSH_VALUE_OPTIONS = {"-o", "--push-option", "--receive-pack", "--exec", "--repo"}
JIRA_WRITES = {"create", "update", "comment", "comment-edit", "link", "unlink"}
GH_WRITES = {  # command group: (write verbs, category)
    "pr": ("create|comment|review|edit|merge|close|ready|reopen", "a pull request write"),
    "issue": ("create|comment|edit|close|reopen|delete|transfer|pin|unpin|lock|unlock", "an issue write"),
    "release": ("create|delete|delete-asset|edit|upload", "a release write"),
    "repo": ("create|delete|edit|rename|archive|fork", "a repository write"),
    "workflow": ("run", "a workflow run"),
    "run": ("rerun|cancel", "a workflow run change"),
    "secret": ("set|delete", "a secret write"),
    "variable": ("set|delete", "a variable write"),
    "label": ("create|edit|delete", "a label write"),
    "gist": ("create|edit|delete", "a gist write"),
}
MAX_DEPTH = 8


def _double_quoted(text: str, i: int) -> tuple[str, int]:
    part, j = ['"'], i + 1
    while j < len(text) and text[j] != '"':
        if text[j] == "\\" and j + 1 < len(text):
            if text[j + 1] != "\n":  # a backslash and a new line join two lines
                part.append(text[j:j + 2])
            j += 2
        else:
            part.append(text[j])
            j += 1
    if j >= len(text):
        raise ValueError("a double quote with no end")
    return "".join(part) + '"', j + 1


def _ansi_c(text: str, i: int) -> tuple[str, int]:
    j = i + 2
    while j < len(text) and text[j] != "'":
        j += 2 if text[j] == "\\" else 1
    if j >= len(text):
        raise ValueError("a $' quote with no end")
    decoded = text[i + 2:j].encode("latin-1", "backslashreplace").decode("unicode_escape")
    return shlex.quote(decoded), j + 1


def _skip_heredoc_bodies(text: str, pos: int, pending: list) -> int:
    for delimiter, strip_tabs, quoted in pending:
        while True:
            if pos >= len(text):
                raise ValueError("a heredoc with no end line")
            end = text.find("\n", pos)
            end = len(text) if end < 0 else end
            line, pos = text[pos:end], end + 1
            if (line.lstrip("\t") if strip_tabs else line) == delimiter:
                break
            if not quoted and ("$(" in line or "`" in line):  # the shell runs these commands inside the body
                raise ValueError("a heredoc body that runs commands")
    return min(pos, len(text))


def clean(text: str) -> str:
    """Drops comments and heredoc bodies, joins backslash-newline, and spells $'...' as a plain quoted word."""
    out, pending, i = [], [], 0
    while i < len(text):
        c, heredoc = text[i], None
        if text.startswith("<<", i) and not text.startswith("<<<", i):
            heredoc = HEREDOC.match(text, i)
        if c == "\\":
            if text[i + 1:i + 2] != "\n":
                out.append(text[i:i + 2])
            i += 2
        elif c == "'":
            end = text.find("'", i + 1)
            if end < 0:
                raise ValueError("a single quote with no end")
            out.append(text[i:end + 1])
            i = end + 1
        elif c == '"' or text.startswith("$'", i):
            word, i = _double_quoted(text, i) if c == '"' else _ansi_c(text, i)
            out.append(word)
        elif text.startswith('$"', i):
            i += 1  # $"..." reads as "..."
        elif text.startswith("<<<", i):
            out.append("<<<")
            i += 3
        elif c == "`":
            out.append(" ; ")  # the text between two backticks runs as a command
            i += 1
        elif c == "#" and (i == 0 or text[i - 1] in " \t\n;&|()<>"):
            end = text.find("\n", i)
            i = len(text) if end < 0 else end
        elif heredoc:
            out.append(heredoc.group(0))
            delimiter = next(group for group in heredoc.group(2, 3, 4) if group is not None)
            pending.append((delimiter, heredoc.group(1) == "-", heredoc.group(4) is None or "\\" in heredoc.group(0)))
            i = heredoc.end()
        elif c == "\n" and pending:
            out.append(c)
            i, pending = _skip_heredoc_bodies(text, i + 1, pending), []
        else:
            out.append(c)
            i += 1
    return "".join(out)


def commands(text: str) -> list:
    """Splits a cleaned command into commands, each a list of words, at ; && || | & ( ) and new lines."""
    lex = shlex.shlex(text, posix=True, punctuation_chars="();<>|&\n")
    lex.whitespace_split, lex.whitespace, lex.commenters = True, " \t\r", ""
    found, words = [], []
    for token in lex:
        if token and set(token) <= SEPARATOR_CHARS and not set(token) <= set("<>") and token not in REDIRECTS:
            found.append(words)
            words = []
        else:
            words.append(token)
    return [command for command in found + [words] if command]


def subcommands(words: list):
    """Yields (index, word) for each word that can be the subcommand. A flag can take the next word as its value."""
    after_flag = False
    for index, word in enumerate(words):
        if word.startswith("-"):
            after_flag = "=" not in word
            continue
        yield index, word
        if not after_flag:
            return
        after_flag = False


def follows(words: list, path: list) -> bool:
    """True when the words name the subcommand path, as in r2 objects put, with flags between the path words."""
    if not path:
        return True
    if path[0].startswith("-"):
        return path[0] in words
    return any(re.fullmatch(path[0], word) and follows(words[index + 1:], path[1:]) for index, word in subcommands(words))


def has_write_method(args: list, short: str | None, long: str) -> bool:
    """True when a method flag names a write: -X POST, -XPOST, -sX POST, --request POST, or --request=POST."""
    for index, arg in enumerate(args):
        short_flag = re.match(rf"-[a-zA-Z]*?{short}(.*)", arg) if short and not arg.startswith("--") else None
        if arg == long or (short_flag and not short_flag.group(1)):
            value = args[index + 1] if index + 1 < len(args) else ""
        elif arg.startswith(long + "="):
            value = arg[len(long) + 1:]
        elif short_flag:
            value = short_flag.group(1)
        else:
            continue
        if value.upper() in WRITE_METHODS:
            return True
    return False


def git_push(rest: list) -> str | None:
    for index, word in subcommands(rest):
        if word != "push":
            continue
        dry_run, skip = False, False
        for arg in rest[index + 1:]:
            if skip:
                skip = False
            elif arg in PUSH_VALUE_OPTIONS:
                skip = True
            elif arg in ("--dry-run", "-n", "--no-dry-run"):
                dry_run = arg != "--no-dry-run"
        if not dry_run:
            return "a git push"
    return None


def gh_write(rest: list) -> str | None:
    for index, group in subcommands(rest):
        after = rest[index + 1:]
        if group == "api" and (any(API_FIELDS.match(arg) for arg in after) or has_write_method(after, "X", "--method")):
            return "a GitHub API write"
        verbs, category = GH_WRITES.get(group, ("", ""))
        if verbs and follows(after, [verbs]):
            return category
    return None


def http_write(head: str, rest: list) -> str | None:
    if head == "curl":
        writes = any(CURL_DATA.match(arg) for arg in rest) or has_write_method(rest, "X", "--request")
    else:
        writes = any(arg.startswith(("--post-", "--body-")) for arg in rest) or has_write_method(rest, None, "--method")
    if not writes:
        return None
    # A write to this machine only is not visible. shortcut: a bare host name without :// is not checked, add one if it matters.
    names_local = False
    for arg in rest:
        if LOCAL_URL.match(arg):
            names_local = True
        elif "://" in arg:
            return "an HTTP write"
    return None if names_local else "an HTTP write"


def image_push(head: str, rest: list) -> bool:
    if head == "docker-compose":
        return follows(rest, ["push"])
    builds = follows(rest, ["build"]) or follows(rest, ["buildx", "build"])
    pushes = any(arg == "--push" or arg.startswith("--push=") for arg in rest)
    return follows(rest, ["image|compose", "push"]) or (builds and pushes)


def head_category(head: str, rest: list, deploys: list) -> str | None:
    """The category of the command that starts at this word, or None."""
    hit = None
    if head == "git":
        hit = git_push(rest)
    elif head == "gh":
        hit = gh_write(rest)
    elif head in ("docker", "docker-compose") and image_push(head, rest):
        hit = "an image push"
    elif head == "cf" and follows(rest, ["r2", "objects", "put|[a-z-]*delete"]):
        hit = "an R2 object write"
    elif head == "jira.py" and rest and rest[0] in JIRA_WRITES:
        hit = "a Jira write"
    elif head in ("curl", "wget"):
        hit = http_write(head, rest)
    if hit:
        return hit
    for deploy in deploys:
        first, *path = deploy.split()
        if head == first and follows(rest, path):
            return f"a deploy or publish ({deploy})"
    return None


def classify(text: str, deploys: list, depth: int = 0) -> str | None:
    """A word can start a visible step anywhere in a command, as after sudo, env, nohup, or xargs."""
    for words in commands(clean(text)):
        for index, word in enumerate(words):
            hit = head_category(word.rsplit("/", 1)[-1], words[index + 1:], deploys)
            nested = NESTED.search(word) and not set(word) <= SEPARATOR_CHARS  # not a redirect such as >&
            if not hit and nested and depth < MAX_DEPTH:  # a quoted command, as in bash -c "git push"
                hit = nested_category(word, deploys, depth + 1)
            if hit:
                return hit
    return None


def nested_category(text: str, deploys: list, depth: int) -> str | None:
    try:
        return classify(text, deploys, depth)
    except ValueError:  # quoted text that the shell does not read as a command as it is: read its plain words
        plain = re.sub(r"[\"'\\]", "", text)
        for part in re.split(r"[;&|()<>\n`]", plain):
            words = part.split()
            for index, word in enumerate(words):
                hit = head_category(word.rsplit("/", 1)[-1], words[index + 1:], deploys)
                if hit:
                    return hit
        return None


def main(deploys: list) -> int:
    try:
        hit = classify(sys.stdin.buffer.read().decode("utf-8", "surrogateescape"), deploys)
    except ValueError:
        hit = "unreadable"
    if hit:
        print(hit)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
