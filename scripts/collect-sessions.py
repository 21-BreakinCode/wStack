#!/usr/bin/env python3
"""Print the Claude Code sessions of one repository that ran outside wStack tasks, one card per session.

  collect-sessions.py --repo-dir <abs> --since YYYY-MM-DD [--tasks-root <abs>] [--limit 150]

A session belongs to the repository when its cwd is the repository folder, one of its live worktrees,
or a folder under the shared worktree root (a parent folder of a live worktree with the repository name).
A session that a spec.md under --tasks-root lists is a task session and drops out.
A session counts when its last line is on or after --since.

Output: one JSON object with the roots, the counts, and `sessions`, newest first.
Each card holds the user prompts (cut short), the last assistant reply, tool calls by name, and tool errors.
Exit 0: all read. Exit 1: bad arguments or no git repository. Exit 3: the output is complete except for
the files that `unreadable` lists, and stderr names each one.
The idea of one short card per session comes from history-find by danyuchn (MIT). No code is copied.
"""
import argparse
import datetime as dt
import json
import re
import subprocess
import sys
from pathlib import Path
from typing import NoReturn

PROMPT_CHARS = 200
CARD_PROMPT_CHARS = 900
REPLY_CHARS = 250
# Harness text that arrives as a user line. A real prompt never starts with it.
INJECTED_PREFIXES = ("<system-reminder>", "<command-", "<local-command-", "<task-notification>",
                     "<user-prompt-submit-hook>", "<bash-", "[SYSTEM", "Caveat:", "Base directory for this skill:",
                     "Another Claude session sent a message")
UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")


def fail(message) -> NoReturn:
    print(f"collect-sessions: {message}", file=sys.stderr)
    sys.exit(1)


def encode_dir(path):
    return re.sub(r"[/.]", "-", path)


def repo_roots(repo_dir):
    listing = subprocess.run(["git", "-C", repo_dir, "worktree", "list", "--porcelain"],
                             capture_output=True, text=True)
    if listing.returncode != 0:
        fail(f"not a git repository: {repo_dir}: {listing.stderr.strip()}")
    worktrees = [line[len("worktree "):] for line in listing.stdout.splitlines() if line.startswith("worktree ")]
    repo_name = Path(repo_dir).name.lower()
    roots = {repo_dir, *worktrees}
    # shortcut: a removed worktree counts only under a shared root that a live worktree still shows.
    roots |= {str(Path(path).parent) for path in worktrees if Path(path).parent.name.lower() == repo_name}
    return sorted(roots)


def task_session_ids(tasks_root):
    ids = set()
    if not tasks_root:
        return ids
    for spec in Path(tasks_root).rglob("spec.md"):
        parts = spec.read_text(encoding="utf-8", errors="replace").split("---", 2)
        if len(parts) == 3:
            ids |= set(UUID.findall(parts[1]))
    return ids


def under_root(cwd, roots):
    return any(cwd == root or cwd.startswith(root + "/") for root in roots)


def text_of(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return " ".join(part.get("text", "") for part in content if isinstance(part, dict) and part.get("type") == "text")
    return ""


def is_prompt(line):
    if line.get("type") != "user" or line.get("isMeta") or line.get("isCompactSummary"):
        return False
    content = (line.get("message") or {}).get("content")
    if isinstance(content, list) and any(isinstance(part, dict) and part.get("type") == "tool_result" for part in content):
        return False
    text = text_of(content).strip()
    return bool(text) and not text.startswith(INJECTED_PREFIXES)


def read_card(path):
    card = {"session_id": path.stem, "cwd": "", "branch": "", "started_at": "", "ended_at": "",
            "user_turns": 0, "prompts": [], "last_reply": "", "tool_calls": {}, "tool_errors": 0}
    prompt_chars = 0
    with path.open(encoding="utf-8", errors="replace") as handle:
        for raw in handle:
            try:
                line = json.loads(raw)
            except ValueError:  # handled: a cut or broken line is skipped, as transcript-stats.sh does
                continue
            if not isinstance(line, dict):
                continue
            card["cwd"] = card["cwd"] or line.get("cwd") or ""
            card["branch"] = card["branch"] or line.get("gitBranch") or ""
            stamp = line.get("timestamp")
            if isinstance(stamp, str):
                card["started_at"] = card["started_at"] or stamp
                card["ended_at"] = max(card["ended_at"], stamp)
            content = (line.get("message") or {}).get("content")
            if is_prompt(line):
                card["user_turns"] += 1
                prompt = " ".join(text_of(content).split())[:PROMPT_CHARS]
                if prompt_chars + len(prompt) <= CARD_PROMPT_CHARS:
                    card["prompts"].append(prompt)
                    prompt_chars += len(prompt)
            elif line.get("type") == "assistant" and isinstance(content, list):
                for part in content:
                    if not isinstance(part, dict):
                        continue
                    if part.get("type") == "tool_use":
                        name = part.get("name", "?")
                        card["tool_calls"][name] = card["tool_calls"].get(name, 0) + 1
                    elif part.get("type") == "text" and part.get("text", "").strip():
                        card["last_reply"] = " ".join(part["text"].split())[:REPLY_CHARS]
            if line.get("type") == "user" and isinstance(content, list):
                card["tool_errors"] += sum(1 for part in content
                                           if isinstance(part, dict) and part.get("type") == "tool_result" and part.get("is_error") is True)
    return card


def main():
    parser = argparse.ArgumentParser(description="Print the Claude Code sessions of one repository that ran outside wStack tasks.")
    parser.add_argument("--repo-dir", required=True)
    parser.add_argument("--since", required=True)
    parser.add_argument("--tasks-root", default="")
    parser.add_argument("--limit", type=int, default=150)
    parser.add_argument("--projects-dir", default=str(Path.home() / ".claude" / "projects"))
    args = parser.parse_args()
    if not args.repo_dir.startswith("/") or not Path(args.repo_dir).is_dir():
        fail(f"repository folder not found, give an absolute path: {args.repo_dir}")
    try:
        since_epoch = dt.datetime.strptime(args.since, "%Y-%m-%d").timestamp()
    except ValueError:  # handled: turned into a named exit
        fail(f"bad since, expected YYYY-MM-DD: {args.since}")
    if args.tasks_root and not Path(args.tasks_root).is_dir():
        fail(f"tasks folder not found: {args.tasks_root}")
    if args.limit < 1:
        fail(f"bad limit: {args.limit}")

    roots = repo_roots(args.repo_dir.rstrip("/"))
    task_ids = task_session_ids(args.tasks_root)
    encoded_roots = [encode_dir(root) for root in roots]
    projects = Path(args.projects_dir)
    folders = [folder for folder in (projects.iterdir() if projects.is_dir() else [])
               if folder.is_dir() and any(folder.name == code or folder.name.startswith(code + "-") for code in encoded_roots)]

    cards, unreadable, task_sessions_skipped = [], [], 0
    for folder in folders:
        for path in folder.glob("*.jsonl"):
            try:
                if path.stat().st_mtime < since_epoch:
                    continue
                if path.stem in task_ids:
                    task_sessions_skipped += 1
                    continue
                card = read_card(path)
            except OSError as error:  # handled: listed in unreadable, printed, and exit 3
                unreadable.append(str(path))
                print(f"collect-sessions: cannot read {path}: {error}", file=sys.stderr)
                continue
            if card["user_turns"] and under_root(card["cwd"], roots) and card["ended_at"][:10] >= args.since:
                cards.append(card)

    cards.sort(key=lambda card: card["ended_at"], reverse=True)
    json.dump({"repo_dir": args.repo_dir, "since": args.since, "roots": roots,
               "task_sessions_skipped": task_sessions_skipped, "over_limit": max(0, len(cards) - args.limit),
               "unreadable": unreadable, "sessions": cards[:args.limit]}, sys.stdout, ensure_ascii=False, indent=1)
    print()
    sys.exit(3 if unreadable else 0)


if __name__ == "__main__":
    main()
