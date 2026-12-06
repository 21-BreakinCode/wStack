#!/usr/bin/env python3
"""Quiet mode check for guard.sh. Reads one Bash command on stdin. Prints the category of the first step that other
people can see, or nothing. Prints "unreadable" when it cannot read the command. Arguments: the deploy list of guard.sh.
With --exemption-segments it prints the copy that the read-only check of guard.sh reads, one segment per line.
With --single-command it prints "one" when the command is one command with no redirection.
With --record-check it prints "held" when the command can record a judgment (ruling RF3j).
With --command-words it prints the text that the name rules of guard.sh read (retro P6)."""
from __future__ import annotations

import re
import shlex
import sys

SEPARATOR_CHARS = set("();<>|&\n")
SEPARATOR_RE = re.compile(r"[&|;()<>]")
QUOTED_TOKEN = re.compile(r"""([^\\"']*)(\\.|"(?:[^"\\]|\\.)*"|'[^']*')""", re.DOTALL)
ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*=")
WORD_START = " \t\n;&|(<>"
DROP_OWNERS = {"cat", "tee", "git", "gh"}  # their heredoc body is data, as in git commit -F - <<'EOF'
INTERPRETERS = {"node", "python", "python3", "ruby", "perl"}  # with a script file, their heredoc body is the script's stdin
SCRIPT_FILE = re.compile(r"[^\s-][^\s]*\.(js|mjs|cjs|py|rb|pl)")
RUNNERS = {"eval", "source", ".", "bash", "sh", "zsh", "dash", "ksh", "ssh"}  # they run text as commands
REDIRECTS = {">&", "<&", "&>", "&>>", ">|", "<>"}
HEREDOC = re.compile(r"<<(-?)[ \t]*(?:'([^'\n]*)'|\"([^\"\n]*)\"|\\?([^\s;&|()<>'\"]+))")
NESTED = re.compile(r"[\s;&|()<>`]|\$\(")
LOCAL_URL = re.compile(r"([a-z]+://)?(localhost|127\.0\.0\.1|\[::1\])(:[0-9]+)?(/|$)")
BARE_HOST = re.compile(r"([A-Za-z0-9-]+\.)+[A-Za-z]{2,}(:[0-9]+)?(/|$)")
HTTP_VALUE_FLAGS = {"-o", "--output", "-O", "--output-document", "-H", "--header", "-d", "--data", "--data-raw",
                    "--data-binary", "--data-urlencode", "-F", "--form", "-T", "--upload-file", "--json", "-u", "--user",
                    "-X", "--request", "--method", "--post-data", "--post-file", "--body-data", "--body-file"}
CURL_DATA = re.compile(r"-[a-zA-Z]*[dFT]|--data|--form|--upload-file|--json")
API_FIELDS = re.compile(r"-[fF]|--field|--raw-field|--input")
WRITE_METHODS = {"POST", "PUT", "PATCH", "DELETE"}
PUSH_VALUE_OPTIONS = {"-o", "--push-option", "--receive-pack", "--exec", "--repo"}
JIRA_WRITES = {"create", "update", "comment", "comment-edit", "link", "unlink"}
GH_WRITES = (  # (command group, write verbs, category)
    ("pr", "create|comment|review|edit|merge|close|ready|reopen", "a pull request write"),
    ("issue", "create|comment|edit|close|reopen|delete|transfer|pin|unpin|lock|unlock", "an issue write"),
    ("release", "create|delete|delete-asset|edit|upload", "a release write"),
    ("repo", "create|delete|edit|rename|archive|fork", "a repository write"),
    ("workflow", "run", "a workflow run"),
    ("workflow", "enable|disable", "a workflow change"),
    ("run", "rerun|cancel|delete", "a workflow run change"),
    ("secret", "set|delete", "a secret write"),
    ("variable", "set|delete", "a variable write"),
    ("label", "create|edit|delete", "a label write"),
    ("gist", "create|edit|delete", "a gist write"),
)
MAX_DEPTH = 8
READ_ONLY_ACTIONS = {"risk-record.sh": {"lookup"}, "risk_contract.py": {"lookup", "report", "queue-count"}}
FREE_SOURCES = {"consent", "queue"}  # a record with these sources opens no step
FAN_OUT = {"xargs", "parallel"}  # they add words that the guard cannot see
EXPANSION = re.compile(r"[$`*?\[{]")  # a word that the shell can expand into more words, as $x into --source judge
PRINTERS = {"echo", "printf"}
# Commands that run no file: next to them a dropped heredoc body cannot become a script that runs (retro P6, F1).
RUNS_NO_FILE = {"cat", "tee", "echo", "printf", "grep", "wc", "head", "tail", "ls", "mkdir", "cd", "pwd", "true", "$"}
GIT_DATA_SUBCOMMANDS = {"commit", "add", "status", "diff", "log", "show", "tag"}
SED_FILE_OR_RUN = re.compile(r"(^|[^A-Za-z_.-])[ewWrR](\s|$|;|})")  # sed e runs a command; w, W, r, R name a file
SED_SUBSTITUTE = re.compile(r"s(.)(?:\\.|(?!\1).)*\1(?:\\.|(?!\1).)*\1([A-Za-z0-9]*)", re.DOTALL)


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
    for delimiter, strip_tabs, quoted, _ in pending:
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


def _basename(word: str) -> str:
    return word.rsplit("/", 1)[-1]


def _words(fragment: str) -> list:
    """The words of a command fragment without VAR=value words. A fragment that shlex cannot read gives no words."""
    try:
        return [word for word in shlex.split(fragment) if not ASSIGNMENT.match(word)]
    except ValueError:  # expected: a fragment that shlex cannot read gives no words (see docstring)
        return []


def _tokens(text: str) -> shlex.shlex:
    """The shell words of a command and its separators, as ; && | ( ) and new lines. Raises ValueError on a bad quote."""
    lex = shlex.shlex(text, posix=True, punctuation_chars="();<>|&\n")
    lex.whitespace_split, lex.whitespace, lex.commenters = True, " \t\r", ""
    return lex


class _Scan:
    """One walk over a command for clean(). It tracks the current command, the current line, and open parentheses."""

    def __init__(self, text: str, runs_code: bool):
        self.text, self.runs_code = text, runs_code
        self.out, self.pending, self.parens = [], [], []  # parens: True for a substitution whose output a shell runs
        self.command_start = self.line_start = 0
        self.in_backticks = self.saw_backticks = self.dropped_heredoc = False

    def open_substitution(self, words: list | None) -> None:
        """words: the words before the substitution in its command, or None for a subshell, whose output no shell runs."""
        runs = words is not None and (not words or any(_basename(word) in RUNNERS for word in words))
        self.parens.append(self.runs_code and runs)

    def plain(self, c: str) -> None:
        if c == "(":
            before = "".join(self.out[self.command_start:])
            self.open_substitution(_words(before[:-1]) if before.endswith(("$", "<", ">")) else None)
        elif c == ")" and self.parens:
            self.parens.pop()
        self.out.append(c)
        if c in "\n;&|()":
            self.command_start = len(self.out)
        if c == "\n":
            self.line_start = len(self.out)

    def heredoc(self, match: re.Match) -> None:
        owner = _words("".join(self.out[self.command_start:]))
        runs_script_file = (len(owner) > 1 and _basename(owner[0]) in INTERPRETERS
                            and SCRIPT_FILE.fullmatch(owner[1]) is not None)  # node am.mjs render - <<'EOF'
        data = bool(owner) and (_basename(owner[0]) in DROP_OWNERS or runs_script_file) and not any(self.parens)
        delimiter = next(group for group in match.group(2, 3, 4) if group is not None)
        quoted = match.group(4) is None or "\\" in match.group(0)
        self.pending.append((delimiter, match.group(1) == "-", quoted, data))
        self.out.append(match.group(0))

    def end_of_heredoc_line(self, i: int) -> int:
        """Drops the bodies when each one is data and the line is plain (ruling RF2h): it has no pipe, no process
        substitution, and a file word after each redirection. Else the bodies are read as commands."""
        try:
            tokens = list(_tokens("".join(self.out[self.line_start:])))
        except ValueError:  # expected: a line that shlex cannot read is not plain
            tokens = ["|"]
        operators = [(token, after) for token, after in zip(tokens, tokens[1:] + [""]) if set(token) <= SEPARATOR_CHARS]
        plain = not any("|" in token or "<(" in token or ">(" in token
                        or (set(token) & set("<>") and set(after) <= SEPARATOR_CHARS) for token, after in operators)
        data = plain and all(pending[3] for pending in self.pending)
        self.plain("\n")
        i = _skip_heredoc_bodies(self.text, i + 1, self.pending) if data else i + 1
        self.dropped_heredoc = self.dropped_heredoc or data
        self.pending = []
        return i

    def starts_word(self, i: int) -> bool:
        before = self.out[-1][-1:] if self.out else ""
        return (i == 0 or self.text[i - 1] in WORD_START) and (not before or before in WORD_START)

    def run(self) -> str:
        text, i = self.text, 0
        while i < len(text):
            c, heredoc = text[i], None
            if text.startswith("<<", i) and not text.startswith("<<<", i):
                heredoc = HEREDOC.match(text, i)
            if c == "\\":
                if text[i + 1:i + 2] != "\n":
                    self.out.append(text[i:i + 2])
                i += 2
            elif c == "'":
                end = text.find("'", i + 1)
                if end < 0:
                    raise ValueError("a single quote with no end")
                self.out.append(text[i:end + 1])
                i = end + 1
            elif c == '"' or text.startswith("$'", i):
                word, i = _double_quoted(text, i) if c == '"' else _ansi_c(text, i)
                self.out.append(word)
            elif text.startswith('$"', i):
                i += 1  # $"..." reads as "..."
            elif text.startswith("<<<", i):
                self.out.append("<<<")
                i += 3
            elif c == "`":  # a backtick substitution opens and closes as $( and ) do
                if not self.in_backticks:
                    self.open_substitution(_words("".join(self.out[self.command_start:])))
                elif self.parens:
                    self.parens.pop()
                self.in_backticks = not self.in_backticks
                self.saw_backticks = True
                self.plain(";")
                i += 1
            elif c == "#" and self.starts_word(i):
                end = text.find("\n", i)
                i = len(text) if end < 0 else end
            elif heredoc:
                self.heredoc(heredoc)
                i = heredoc.end()
            elif c == "\n" and self.pending:
                i = self.end_of_heredoc_line(i)
            else:
                self.plain(c)
                i += 1
        return "".join(self.out)


def clean(text: str, runs_code: bool = True) -> str:
    """Drops comments and the heredoc bodies that are data, joins backslash-newline, and spells $'...' as a quoted word.
    runs_code is False for quoted text that a shell does not run, as the message of git commit -m."""
    return _Scan(text, runs_code).run()


def exemption_segments(text: str) -> str:
    """The copy that the read-only check of guard.sh reads, one segment per line, in linear time. On one line, a
    separator inside quotes splits nothing. The scan stops at a quote with no end, as the bash scan of round 0 did."""
    pieces, pos, one_line = [], 0, "\n" not in text
    while one_line:
        match = QUOTED_TOKEN.match(text, pos)
        if not match:
            break
        token = match.group(2)
        pieces.append(match.group(1) + (token if token.startswith("\\") else SEPARATOR_RE.sub(" ", token)))
        pos = match.end()
    pieces.append(text[pos:])
    return SEPARATOR_RE.sub("\n", "".join(pieces))


def single_plain_command(text: str) -> bool:
    """True when the command is one command with no redirection. Quoted text, also text with new lines, splits nothing."""
    try:
        found = commands(clean(text))
    except ValueError:  # expected: a command that shlex cannot read is not a plain command
        return False
    is_redirection = lambda word: (word and set(word) <= set("<>")) or word in REDIRECTS  # an empty value '' is a word
    return len(found) == 1 and not any(is_redirection(word) for word in found[0])


def source_values(args: list) -> list:
    """The value of each --source option, as argparse reads it: also abbreviated (--sou) or joined (--source=x)."""
    values = []
    for index, arg in enumerate(args):
        name, joined, value = arg.partition("=")
        if len(name) > 2 and "--source".startswith(name):
            values.append(value if joined else (args[index + 1] if index + 1 < len(args) else ""))
    return values


def record_call_held(words: list, index: int) -> bool:
    """A risk script call passes only as a read-only action, or as a risk-record.sh call in literal words where each
    --source value is consent or queue. A script name with no words after it is no call, as in git add risk-record.sh."""
    script, args = _basename(words[index]), words[index + 1:]
    if any(_basename(word) in FAN_OUT for word in words[:index]):
        return True
    if not args or args[0] in READ_ONLY_ACTIONS[script]:
        return False
    sources = source_values(args)
    literal = not any(EXPANSION.search(word) for word in words)
    return not (script == "risk-record.sh" and literal and sources and set(sources) <= FREE_SOURCES)


def records_judgment(text: str, depth: int = 0) -> bool:
    """True when a risk script call can record a judgment, also inside quoted text as in bash -c, or when the command
    names a risk script and shlex cannot read it."""
    try:
        found = commands(clean(text))
    except ValueError:  # expected: unreadable text that names a risk script counts as a record call
        return any(name in re.sub(r"[\"'\\$]", "", text) for name in READ_ONLY_ACTIONS)
    for words in found:
        for index, word in enumerate(words):
            if _basename(word) in READ_ONLY_ACTIONS and record_call_held(words, index):
                return True
            nested = NESTED.search(word) and not set(word) <= SEPARATOR_CHARS
            if nested and depth < MAX_DEPTH and records_judgment(word, depth + 1):
                return True
    return False


def commands(text: str) -> list:
    """Splits a cleaned command into commands, each a list of words, at ; && || | & ( ) and new lines."""
    found, words = [], []
    for token in _tokens(text):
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
        for name, verbs, category in GH_WRITES:
            if name == group and follows(after, [verbs]):
                return category
    return None


def http_write(head: str, rest: list) -> str | None:
    if head == "curl":
        writes = any(CURL_DATA.match(arg) for arg in rest) or has_write_method(rest, "X", "--request")
    else:
        writes = any(arg.startswith(("--post-", "--body-")) for arg in rest) or has_write_method(rest, None, "--method")
    if not writes:
        return None
    # A write to this machine only is not visible: each host it names is local, and it names at least one.
    hosts = [arg for index, arg in enumerate(rest) if (index == 0 or rest[index - 1] not in HTTP_VALUE_FLAGS)
             and ("://" in arg or LOCAL_URL.match(arg) or BARE_HOST.match(arg))]
    return None if hosts and all(LOCAL_URL.match(host) for host in hosts) else "an HTTP write"


def image_push(head: str, rest: list) -> bool:
    if head == "docker-compose":
        return follows(rest, ["push"])
    builds = follows(rest, ["build"]) or follows(rest, ["buildx", "build|bake"])
    pushes = any(arg == "--push" or arg.startswith("--push=") for arg in rest)
    return follows(rest, ["image|compose|manifest", "push"]) or (builds and pushes)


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


def classify(text: str, deploys: list, depth: int = 0, runs_code: bool = True) -> str | None:
    """A word can start a visible step anywhere in a command, as after sudo, env, nohup, or xargs."""
    for words in commands(clean(text, runs_code)):
        command_word = next((index for index, word in enumerate(words) if not ASSIGNMENT.match(word)), 0)
        runner_seen = False
        for index, word in enumerate(words):
            hit = head_category(_basename(word), words[index + 1:], deploys)
            nested = NESTED.search(word) and not set(word) <= SEPARATOR_CHARS  # not a redirect such as >&
            if not hit and nested and depth < MAX_DEPTH:  # a quoted command, as in bash -c "git push"
                runs = runs_code and (index == command_word or runner_seen)
                hit = nested_category(word, deploys, depth + 1, runs)
            if hit:
                return hit
            runner_seen = runner_seen or _basename(word) in RUNNERS
    return None


def nested_category(text: str, deploys: list, depth: int, runs_code: bool) -> str | None:
    try:
        return classify(text, deploys, depth, runs_code)
    except ValueError:  # expected: quoted text that the shell does not read as a command as it is: read its plain words
        plain = re.sub(r"[\"'\\]", "", text)
        for part in re.split(r"[;&|()<>\n`]", plain):
            words = part.split()
            for index, word in enumerate(words):
                hit = head_category(word.rsplit("/", 1)[-1], words[index + 1:], deploys)
                if hit:
                    return hit
        return None


def _is_redirect(word: str) -> bool:
    return word in REDIRECTS or (bool(word) and set(word) <= set("<>&|") and bool(set(word) & set("<>")))


def _sed_runs_or_writes(script: str) -> bool:
    """True when a sed script can run a command (e) or name a file (w, W, r, R), also as an s flag."""
    flags = "".join(match.group(2) for match in SED_SUBSTITUTE.finditer(script))
    return SED_FILE_OR_RUN.search(script) is not None or "e" in flags or "w" in flags


def _sed_script_indexes(words: list, head: int, protected: set) -> list:
    """The indexes of the script words of a sed command: each -e value, else the first word that is no option."""
    scripts, positional, expect, script_option = [], [], None, False
    for index in range(head + 1, len(words)):
        word = words[index]
        if index in protected:
            continue
        if expect:
            if expect == "script":
                scripts.append(index)
            expect = None
        elif word == "-i" and words[index + 1:index + 2] == [""]:  # BSD sed -i '' names no backup file
            expect = "value"
        elif word in ("--line-length", "-l"):
            expect = "value"
        elif word in ("--expression", "--file") or re.fullmatch(r"-[a-zA-Z]*[ef]", word):
            expect = "value" if word == "--file" or word.endswith("f") else "script"
            script_option = True
        elif word.startswith(("--expression=", "--file=")):
            script_option = True
        elif not word.startswith("-") or word == "-":
            positional.append(index)
    return scripts if script_option else positional[:1]


def _commit_message_indexes(words: list, head: int) -> set:
    """The indexes of the message words of git commit: -m <text>, -m<text>, -am <text>, --message[=]<text>."""
    rest = words[head + 1:]
    start = next((head + 2 + index for index, word in subcommands(rest) if word == "commit"), None)
    if start is None:
        return set()
    found, expect = set(), False
    for index in range(start, len(words)):
        word = words[index]
        if expect:
            found.add(index)
            expect = False
        elif word == "--message" or re.fullmatch(r"-[a-zA-Z]*m", word):
            expect = True
        elif word.startswith("--message=") or re.fullmatch(r"-m.+", word, re.DOTALL):
            found.add(index)
    return found


def _data_indexes(words: list, head: int, printed_text_runs: bool) -> set:
    """The words of one command that no shell runs as a command: a commit message, and the arguments of echo, printf,
    and a sed script that runs nothing and names no file. A redirection and its file always stay."""
    name = _basename(words[head])
    protected = set()
    for index, word in enumerate(words):
        if _is_redirect(word):
            protected |= {index, index + 1}
    if name == "git":
        return _commit_message_indexes(words, head) - protected
    if printed_text_runs:  # the printed text can reach a shell, as in printf x | bash or bash <(printf x)
        return set()
    if name in PRINTERS:
        return set(range(head + 1, len(words))) - protected
    if name == "sed":
        return {index for index in _sed_script_indexes(words, head, protected) if not _sed_runs_or_writes(words[index])}
    return set()


def _runs_no_file(words: list) -> bool:
    """True when the command cannot run a file: a command of RUNS_NO_FILE, or git with a data subcommand and no -c."""
    head = next((word for word in words if not ASSIGNMENT.match(word)), None)
    if head is None:
        return True
    rest = words[words.index(head) + 1:]
    if _basename(head) == "git":
        first = next((word for _, word in subcommands(rest)), None)
        return first in GIT_DATA_SUBCOMMANDS and not any(word == "-c" or word.startswith("--config-env") for word in rest)
    return _basename(head) in RUNS_NO_FILE


def command_words(text: str, runs_code: bool = True, depth: int = 0) -> tuple:
    """The text that the name rules of guard.sh read (retro P6): one line of words per command, without comments, data
    heredoc bodies, commit messages, and the text of echo, printf, and sed. A $( ) inside a dropped word adds its own
    lines. Returns (lines, dropped). Raises ValueError on text it cannot read, on a backtick substitution, and on a
    dropped heredoc body next to a command that can run a file, so the whole text is judged."""
    scan = _Scan(text, runs_code)
    cleaned = scan.run()
    if scan.saw_backticks or depth > MAX_DEPTH:
        raise ValueError("a backtick substitution or a deep nest")
    if scan.dropped_heredoc and not all(_runs_no_file(words) for words in commands(cleaned)):
        raise ValueError("a heredoc body next to a command that can run a file, as in cat <<EOF > x.sh; bash x.sh")
    tokens = [token for token in _tokens(cleaned) if token]
    operators = [token for token in tokens if set(token) <= SEPARATOR_CHARS]
    printed_text_runs = (any("(" in token or ("|" in token and token != "||") for token in operators)
                         or any(_basename(token) in RUNNERS | FAN_OUT for token in tokens))
    lines, dropped = [], cleaned != text
    for words in commands(cleaned):
        head = next((index for index, word in enumerate(words) if not ASSIGNMENT.match(word)), None)
        data = set() if head is None else _data_indexes(words, head, printed_text_runs)
        lines.append(" ".join(word for index, word in enumerate(words) if index not in data))
        for index in sorted(data):
            dropped = True
            if "$(" in words[index] or "`" in words[index]:  # the shell runs these commands inside the text
                lines.extend(command_words(words[index], False, depth + 1)[0])
    return lines, dropped


def main(argv: list) -> int:
    text = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
    if argv[:1] == ["--command-words"]:
        try:
            lines, dropped = command_words(text)
        except ValueError:  # expected: text that it cannot read stays whole, so the name rules read all of it
            lines, dropped = [], False
        sys.stdout.buffer.write(("\n".join(lines) if dropped else text).encode("utf-8", "surrogateescape"))
        return 0
    if argv[:1] == ["--exemption-segments"]:
        sys.stdout.buffer.write(exemption_segments(text).encode("utf-8", "surrogateescape"))
        return 0
    if argv[:1] == ["--single-command"]:
        if single_plain_command(text):
            print("one")
        return 0
    if argv[:1] == ["--record-check"]:
        if records_judgment(text):
            print("held")
        return 0
    try:
        hit = classify(text, argv)
    except ValueError:  # expected: the guard asks on "unreadable"
        hit = "unreadable"
    if hit:
        print(hit)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
