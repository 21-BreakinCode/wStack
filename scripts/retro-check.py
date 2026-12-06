#!/usr/bin/env python3
"""Check the proposal blocks of a retro-analyst reply before the retro saves them.

  retro-check.py --proposals <file> --data <collect-week json> --scope <owner/repo | all> [--sessions <collect-sessions json>]

Every `### P<n>` block needs Target, Evidence, Delete first, Change, and Expected gain lines.
`Delete first` starts with yes or no, then the reason (the "delete first" rule of first-principles-skill by danyuchn).
Evidence names a task id of the data or a session id of the sessions file, and a number.
A reply with no block says `No proposals.`
Exit 0: the blocks pass. Exit 1: stderr names each broken block and the fix. Exit 2: bad arguments or input files.
"""
import argparse
import json
import re
import sys
from typing import NoReturn

TARGETS = ("project", "facts", "wstack", "examples")
REQUIRED_FIELDS = ("Target", "Evidence", "Delete first", "Change", "Expected gain")
BLOCK_HEAD = re.compile(r"^### P(\d+)\b.*$", re.MULTILINE)
DELETE_FIRST = re.compile(r"^(yes|no)\b[\s,.:;-]+\S", re.IGNORECASE)


def stop(message) -> NoReturn:
    print(f"retro-check: {message}", file=sys.stderr)
    sys.exit(2)


def load_json(path, label):
    try:
        with open(path, encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError) as error:  # handled: turned into exit 2 with the cause
        stop(f"cannot read the {label} file {path}: {error}")


def proposal_blocks(text):
    """(number, body) for each `### P<n>` block. A `## ` heading ends the proposals."""
    proposals_part = re.split(r"^## ", text, maxsplit=1, flags=re.MULTILINE)[0]
    heads = list(BLOCK_HEAD.finditer(proposals_part))
    return [(int(head.group(1)), proposals_part[head.end():heads[index + 1].start() if index + 1 < len(heads) else None])
            for index, head in enumerate(heads)]


def field_values(body):
    values = {}
    for line in body.splitlines():
        match = re.match(r"^- ([A-Za-z ]+):\s*(.*)$", line.strip())
        if match and match.group(1) not in values:
            values[match.group(1)] = match.group(2).strip()
    return values


def block_errors(number, body, known_ids, facts_files, scope):
    label = f"P{number}"
    values = field_values(body)
    errors = [f"{label}: no '- {name}:' line, add it" for name in REQUIRED_FIELDS if not values.get(name)]
    target = values.get("Target", "")
    if target and target not in TARGETS:
        errors.append(f"{label}: Target is '{target}', use one of {', '.join(TARGETS)}")
    if target == "project" and scope == "all":
        errors.append(f"{label}: Target project needs a project scope, use wstack or facts, or run the retro in the repository")
    if target == "facts" and values.get("Facts file") not in facts_files:
        errors.append(f"{label}: Target facts needs a '- Facts file:' line with a facts_file of the data")
    if target == "examples" and not values.get("Example"):
        errors.append(f"{label}: Target examples needs a '- Example: <kind>: <what the reviewer missed>' line")
    delete_first = values.get("Delete first", "")
    if delete_first and not DELETE_FIRST.match(delete_first):
        errors.append(f"{label}: Delete first must start with yes or no, then the reason, e.g. 'no, the check guards a release step'")
    evidence = values.get("Evidence", "")
    if evidence:
        named_ids = [known for known in known_ids if known in evidence]
        if not named_ids:
            errors.append(f"{label}: Evidence names no task id of the data and no session id of the sessions file")
        without_ids = evidence
        for known in named_ids:
            without_ids = without_ids.replace(known, "")
        if not re.search(r"\d", without_ids):
            errors.append(f"{label}: Evidence has no number from the data, e.g. a count of steps, retries, or tokens")
    return errors


def main():
    parser = argparse.ArgumentParser(description="Check the proposal blocks of a retro-analyst reply.")
    parser.add_argument("--proposals", required=True)
    parser.add_argument("--data", required=True)
    parser.add_argument("--scope", required=True)
    parser.add_argument("--sessions", default="")
    args = parser.parse_args()
    try:
        with open(args.proposals, encoding="utf-8") as handle:
            text = handle.read()
    except OSError as error:  # handled: turned into exit 2 with the cause
        stop(f"cannot read the proposals file {args.proposals}: {error}")
    data = load_json(args.data, "data")
    sessions = load_json(args.sessions, "sessions").get("sessions", []) if args.sessions else []
    known_ids = [row["task_id"] for row in data] + [card["session_id"] for card in sessions]
    facts_files = {row.get("facts_file") for row in data if row.get("facts_file")}

    blocks = proposal_blocks(text)
    if not blocks:
        if re.search(r"^No proposals\.\s*$", text, re.MULTILINE):
            print("retro-check: no proposals")
            return
        print("retro-check: the reply has no '### P<n>' block and no 'No proposals.' line", file=sys.stderr)
        sys.exit(1)
    errors = [f"P{number}: numbered out of order, expected P{index}"
              for index, (number, _) in enumerate(blocks, start=1) if number != index]
    for number, body in blocks:
        errors += block_errors(number, body, known_ids, facts_files, args.scope)
    if errors:
        print("\n".join(f"retro-check: {error}" for error in errors), file=sys.stderr)
        sys.exit(1)
    print(f"retro-check: {len(blocks)} proposals pass")


if __name__ == "__main__":
    main()
