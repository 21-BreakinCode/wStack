#!/usr/bin/env python3
"""Print the `Not checked:` line of a retro file from the collected data.

  retro-coverage.py --data <collect-week json> --scope <owner/repo | all> [--summary <collect-week --summary json>] [--sessions <collect-sessions json>]

The line names each part that the retro did not read, with a count, so an empty retro never reads as
"nothing to find" (the "no false zero" rule of history-find by danyuchn).
Leave out --sessions when collect-sessions.py did not run or failed: the line then says so.
Exit 0: the line is on stdout. Exit 2: bad arguments or input files.
"""
import argparse
import json
import sys
from typing import NoReturn


def stop(message) -> NoReturn:
    print(f"retro-coverage: {message}", file=sys.stderr)
    sys.exit(2)


def load_json(path, label):
    try:
        with open(path, encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError) as error:  # handled: turned into exit 2 with the cause
        stop(f"cannot read the {label} file {path}: {error}")


def counted(count, text):
    return [f"{count} {text}"] if count else []


def main():
    parser = argparse.ArgumentParser(description="Print the Not checked line of a retro file.")
    parser.add_argument("--data", required=True)
    parser.add_argument("--scope", required=True)
    parser.add_argument("--summary", default="")
    parser.add_argument("--sessions", default="")
    args = parser.parse_args()
    data = load_json(args.data, "data")

    gaps = []
    if args.scope != "all":
        if args.summary:
            other_rows = [row for row in load_json(args.summary, "summary") if row.get("repo") != args.scope]
            gaps += counted(sum(row.get("finished", 0) + row.get("open", 0) for row in other_rows),
                            "unread tasks of other repositories")
        else:
            gaps.append("the unread tasks of other repositories (no summary)")
    gaps += counted(sum(1 for row in data if row.get("state") == "finished" and row.get("transcript_stats") is None),
                    "finished tasks with no transcript stats")
    gaps += counted(sum(1 for row in data if not row.get("has_retro_note")), "tasks with no retro-note.md")
    if args.scope == "all":
        gaps.append("the Claude sessions outside wStack tasks (the all scope reads none)")
    elif not args.sessions:
        gaps.append("the Claude sessions outside wStack tasks (the session scan did not run)")
    else:
        sessions = load_json(args.sessions, "sessions")
        gaps += counted(sessions.get("over_limit", 0), f"sessions since {sessions.get('since', '?')} over the limit")
        gaps += counted(len(sessions.get("unreadable", [])), "unreadable session files")
    print(f"Not checked: {', '.join(gaps) if gaps else 'None'}.")


if __name__ == "__main__":
    main()
