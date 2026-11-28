#!/usr/bin/env python3
"""Redaction by value (spec section 12, layers 1 and 3). Runs in a container that mounts the render volume.
`redact` copies stdin to stdout and replaces each form in the secrets list with its [vault:<path>#<field>] label.
`scan <dir>` exits 1 when a file under the folder still holds a form. Standard library only. Neither command
prints a form: messages name files and counts only. Names in headers and parameters are scripts/redact-log.sh."""
from __future__ import annotations

import io
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from stack_render import MIN_SECRET_LENGTH  # noqa: E402

USAGE = """usage: stack_redact.py redact [<secrets list>]
       stack_redact.py scan <dir> [<secrets list>]"""
DEFAULT_SECRETS = "/render/secrets.list"


def load_secrets(path: str) -> list:
    """Return a (form, label) pair per <ref><TAB><form> line, longest form first. The label is [<ref>]."""
    with open(path, encoding="utf-8", newline="") as handle:
        lines = [line for line in handle.read().split("\n") if line]
    pairs = [(form, f"[{ref}]") for ref, form in (line.split("\t", 1) for line in lines)]
    return sorted(pairs, key=lambda pair: (-len(pair[0]), pair[0]))


def redact_line(line: str, secrets) -> str:
    """Replace each form of 8 or more characters with its label. The longest form goes first, so a shorter form
    inside it (a field inside a whole-map text) cannot split it."""
    for form, label in secrets:
        if len(form) >= MIN_SECRET_LENGTH:
            line = line.replace(form, label)
    return line


def short_values(secrets) -> list:
    """The labels of the values under 8 characters. Redaction by value skips them."""
    return sorted({label for form, label in secrets if len(form) < MIN_SECRET_LENGTH})


def _raise(error: OSError) -> None:
    raise error


def scan_bundle(bundle_dir: str, secrets) -> list:
    """Return the sorted paths of the files under bundle_dir that hold a form of 8 or more characters. A folder
    that cannot be read raises, so the scan never passes a folder it did not see."""
    forms = [form.encode("utf-8") for form, _label in secrets if len(form) >= MIN_SECRET_LENGTH]
    hits = []
    for folder, _subfolders, names in os.walk(bundle_dir, onerror=_raise):
        for name in names:
            path = os.path.join(folder, name)
            # shortcut: reads each file whole, stream with an overlap of the longest form if a bundle file outgrows memory
            with open(path, "rb") as handle:
                content = handle.read()
            if any(form in content for form in forms):
                hits.append(path)
    return sorted(hits)


def main(argv: list) -> int:
    is_redact = argv[:1] == ["redact"]
    if not ((is_redact and len(argv) <= 2) or (argv[:1] == ["scan"] and len(argv) in (2, 3))):
        print(USAGE, file=sys.stderr)
        return 2
    secrets_arg = argv[1:] if is_redact else argv[2:]
    try:
        secrets = load_secrets(secrets_arg[0] if secrets_arg else DEFAULT_SECRETS)
        if is_redact:
            # bytes that are not UTF-8 and \r\n line ends pass through unchanged
            source = io.TextIOWrapper(sys.stdin.buffer, encoding="utf-8", errors="surrogateescape", newline="")
            sink = io.TextIOWrapper(sys.stdout.buffer, encoding="utf-8", errors="surrogateescape", newline="",
                                    line_buffering=True)
            for line in source:
                sink.write(redact_line(line, secrets))
            sink.flush()
            return 0
        hits = scan_bundle(argv[1], secrets)
    except Exception:  # an error message can quote a form, so only a fixed line leaves
        print(f"stack-redact: {argv[0]} failed", file=sys.stderr)
        return 2
    for path in hits:
        print(f"stack-redact: a secret form is in {path}", file=sys.stderr)
    if hits:
        print(f"stack-redact: {len(hits)} files hold a secret form", file=sys.stderr)
    return 1 if hits else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
