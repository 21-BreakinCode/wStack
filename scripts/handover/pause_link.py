"""Link a handover note and a pause job through a generated block in the note.

Usage:
  pause_link.py find <handover folder> <branch>   live notes whose branch: matches
  pause_link.py live <note>                       exit 0 when the note exists and is not archived
  pause_link.py pause <note> <job folder> <status> <next step>
  pause_link.py continue <note> <job folder> <agent>
  pause_link.py state <note>                      paused <job> | continued <job> | missing

The block sits between the two markers, under "## Where it stands". Text
outside the markers never changes.
"""
import re
import sys
from datetime import datetime, timezone
from pathlib import Path

START = "<!-- wstack:pause -->"
END = "<!-- /wstack:pause -->"
HEADING = "## Where it stands"
ARCHIVE_ROOT = "04Archive"
ARCHIVED_TAG = "status/archived"


def read(note):
    with open(note, newline="") as handle:
        return handle.read()


def split_frontmatter(text):
    match = re.match(r"---\r?\n(.*?\r?\n)---\r?\n", text, re.S)
    return (match.group(1), text[match.end():]) if match else ("", text)


def is_live(note):
    """The archive rules of archive.py: no status/archived tag, not under 04Archive/."""
    path = Path(note)
    if not path.is_file() or ARCHIVE_ROOT in path.resolve().parts:
        return False
    frontmatter, body = split_frontmatter(read(path))
    tag = re.escape(ARCHIVED_TAG)
    return not (re.search(rf"(?<![\w/]){tag}(?![\w/])", frontmatter) or re.search(rf"#{tag}(?![\w/])", body))


def branch_of(note):
    frontmatter, _ = split_frontmatter(read(note))
    match = re.search(r"(?m)^branch:[ \t]*(.*?)[ \t]*\r?$", frontmatter)
    return match.group(1).strip("'\"") if match else None


def write_block(note, lines):
    text = read(note)
    eol = "\r\n" if "\r\n" in text else "\n"
    block = eol.join([START] + lines + [END])
    if text.count(START) != text.count(END) or text.count(START) > 1:
        raise ValueError(f"{note}: more than one pause block, or a broken one")
    if START in text:
        head, rest = text.split(START, 1)
        new_text = head + block + rest.split(END, 1)[1]
    else:
        separator = "" if text.endswith(eol) or not text else eol
        new_text = text + separator + eol + HEADING + eol + eol + block + eol
    with open(note, "w", newline="") as handle:
        handle.write(new_text)


def state(note):
    text = read(note)
    if text.count(START) != 1:
        return "missing"
    block = text.split(START, 1)[1].split(END, 1)[0]
    job = re.search(r"(?m)^- job: (.+?)\r?$", block)
    kind = re.search(r"(?m)^- (paused|continued) at ", block)
    if not job or not kind or not Path(job.group(1)).is_dir():
        return "missing"
    return f"{kind.group(1)} {job.group(1)}"


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def main(argv):
    usage = "usage: pause_link.py find|live|pause|continue|state ... (see the file header)"
    arity = {"find": 2, "live": 1, "pause": 4, "continue": 3, "state": 1}
    if not argv or arity.get(argv[0]) != len(argv) - 1:
        print(usage, file=sys.stderr)
        return 2
    command, values = argv[0], argv[1:]
    if any("\n" in value or "\r" in value or "<!--" in value for value in values):
        print("pause_link.py: each value must be one line with no <!--", file=sys.stderr)
        return 2
    if command == "find":
        folder, branch = Path(values[0]), values[1]
        for note in sorted(folder.glob("*.md")):
            if is_live(note) and branch_of(note) == branch:
                print(note)
        return 0
    if command == "live":
        return 0 if is_live(values[0]) else 1
    if command == "state":
        print(state(values[0]))
        return 0
    note, job = values[0], values[1]
    if command == "pause":
        lines = [f"- paused at {now()}", f"- status: {values[2]}", f"- next: {values[3]}", f"- job: {job}"]
    else:
        lines = [f"- continued at {now()} by {values[2]}", f"- job: {job}"]
    try:
        write_block(note, lines)
    except (ValueError, OSError) as failure:  # handled: prints the failure to stderr and returns 1
        print(f"pause_link.py: {failure}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
