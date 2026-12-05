"""Plan a handover archive: where it goes and what its tags become.

The filename never changes. Status lives in tags, and the 04Archive/<ORG>/
folder says the rest, so renaming would only break wikilinks.
"""
import argparse
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from handover.discover import OrgUnresolved, derive_org  # noqa: E402
from handover.obsidian_cli import ObsidianCliError, cli_move  # noqa: E402

ARCHIVED_PREFIX = "archived/"
STATE_TAG = "status/archived"
ARCHIVE_ROOT = "04Archive"


def archive_tags(tags):
    """Wrap every tag, add the one state tag that is never wrapped."""
    wrapped = []
    for tag in tags:
        if tag == STATE_TAG or tag.startswith(ARCHIVED_PREFIX):
            wrapped.append(tag)
        else:
            wrapped.append(ARCHIVED_PREFIX + tag)
    if STATE_TAG not in wrapped:
        wrapped.append(STATE_TAG)
    return wrapped


def plan_archive(vault_relative_path, vault_root):
    """Everything the command needs before it touches a file."""
    org = derive_org(vault_relative_path)
    source = Path(vault_relative_path)
    destination = Path(vault_root) / ARCHIVE_ROOT / org
    return {
        "source": source,
        "org": org,
        "destination": destination,
        "filename": source.name,
        # `obsidian move to=` reads a value with a dot as a file path, and an
        # absolute vault path can hold one (/Users/first.last/...).
        "move_to": (destination / source.name).relative_to(vault_root),
    }


def rewrite_frontmatter(text):
    """Wrap the tags, drop `status:`. shortcut: block or inline tag lists only."""
    match = re.match(r"---\r?\n(.*?\r?\n)---\r?\n", text, re.S)
    if not match:
        raise ValueError("no frontmatter")
    eol = "\r\n" if "\r\n" in match.group(0) else "\n"
    tags, kept, in_tags = [], [], False
    for line in match.group(1).splitlines():
        inline = re.match(r"tags:\s*\[(.*)\]\s*$", line)
        if inline:
            tags += [t.strip() for t in inline.group(1).split(",") if t.strip()]
        elif line.rstrip() == "tags:":
            in_tags = True
        elif line.startswith("tags:"):
            raise ValueError("tags is not a list")
        elif in_tags and re.match(r"\s*-\s", line):
            tags.append(line.split("-", 1)[1].strip())
        elif not line.startswith("status:"):
            in_tags = False
            kept.append(line)
    block = ["tags:"] + ["  - " + t for t in archive_tags(tags)]
    return "---" + eol + eol.join(kept + block) + eol + "---" + eol + text[match.end():]


def archive_one(vault, source):
    """Rewrite in memory first, so a note we cannot read is refused before any move."""
    relative = Path(source)
    if relative.is_absolute():
        relative = relative.relative_to(vault) if vault in relative.parents else relative
    resolved = (vault / relative).resolve()
    if relative.is_absolute() or vault not in resolved.parents:
        raise ValueError(f"{source}: outside the vault")
    plan = plan_archive(str(relative), vault)
    with open(vault / relative, newline="") as note:
        original = note.read()
    rewritten = rewrite_frontmatter(original)
    plan["destination"].mkdir(parents=True, exist_ok=True)
    cli_move(str(relative), str(plan["move_to"]))
    # Ruling RK7b: write only after a confirmed move, so a wrong move never copies or overwrites a note.
    destination = vault / plan["move_to"]
    landed = destination.is_file() and destination.read_bytes().decode(errors="replace") == original
    if (vault / relative).exists() or not landed:
        raise ObsidianCliError(f"the move did not land at {plan['move_to']}, so nothing is written")
    with open(destination, "w", newline="") as moved:
        moved.write(rewritten)


def main(argv=None):
    parser = argparse.ArgumentParser(description="Archive handovers: move, wrap tags.")
    parser.add_argument("--vault", required=True)
    parser.add_argument("sources", nargs="+")
    arguments = parser.parse_args(argv)
    vault = Path(arguments.vault).resolve()
    failures = 0
    for source in arguments.sources:
        try:
            archive_one(vault, source)
        except (ValueError, OSError, OrgUnresolved, ObsidianCliError) as failure:  # handled: prints the failure and the exit code is 1
            print(f"{source}: failed: {failure}")
            failures += 1
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
