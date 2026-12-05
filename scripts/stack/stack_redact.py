#!/usr/bin/env python3
"""Redaction by value (spec section 12, layers 1 and 3). Runs in a container that mounts the render volume.
`redact` copies stdin to stdout and replaces each form in the secrets list with its [vault:<path>#<field>] label.
`scan <dir>` exits 1 when a file under the folder still holds a form, and prints the file, line, and Vault ref of
each hit. A public texts file (text that a person wrote: the deny list, stack.yaml, the values template literals)
removes each form of each of its texts from the list, for both commands. Standard library only. Neither command
prints a form. Names in headers and parameters are scripts/redact-log.sh."""
from __future__ import annotations

import functools
import io
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from stack_render import MIN_SECRET_LENGTH, secret_forms  # noqa: E402

USAGE = """usage: stack_redact.py redact [<secrets list> [<public texts>]]
       stack_redact.py scan <dir> [<secrets list> [<public texts>]]"""
DEFAULT_SECRETS = "/render/secrets.list"
DEFAULT_PUBLIC = "/public-texts.txt"  # lib/stack-evidence.sh mounts the stack's public-texts.txt here when it exists


def load_secrets(path: str, public_path: str = "") -> list:
    """Return a (form, label) pair per <ref><TAB><form> line, longest form first. The label is [<ref>]. A form of a
    line of public_path is not a secret form: a person wrote that text, so it is public. A Vault value that reaches a
    file only through a Vault read is in no public text, so it stays."""
    with open(path, encoding="utf-8", newline="") as handle:
        lines = [line for line in handle.read().split("\n") if line]
    public_forms = set()
    if public_path and os.path.isfile(public_path):
        with open(public_path, encoding="utf-8") as handle:
            public_forms = set().union(*(secret_forms(text) for text in handle.read().split("\n") if text))
    pairs = [(form, f"[{ref}]") for ref, form in (line.split("\t", 1) for line in lines) if form not in public_forms]
    return sorted(pairs, key=lambda pair: (-len(pair[0]), pair[0]))


@functools.lru_cache(maxsize=1)
def _matcher(secrets: tuple):
    """The label of each form of 8 or more characters, and one literal pattern of those forms, longest first (None
    when there is no such form). Cached, so a stream builds the pattern once and not once per line."""
    label_by_form = {form: label for form, label in secrets if len(form) >= MIN_SECRET_LENGTH}
    longest_first = sorted(label_by_form, key=lambda form: (-len(form), form))
    return label_by_form, (re.compile("|".join(map(re.escape, longest_first))) if longest_first else None)


def redact_line(line: str, secrets) -> str:
    """Replace each form of 8 or more characters with its label, in one pass. At each position the longest form
    wins, so a field inside a whole-map text cannot split it. A label is never searched again, so a value that is
    part of a label (a field named password with the value password) cannot rewrite it."""
    label_by_form, pattern = _matcher(tuple(secrets))
    return pattern.sub(lambda match: label_by_form[match.group(0)], line) if pattern else line


def short_values(secrets) -> list:
    """The labels of the values under 8 characters. Redaction by value skips them."""
    return sorted({label for form, label in secrets if len(form) < MIN_SECRET_LENGTH})


def _raise(error: OSError) -> None:
    raise error


def scan_bundle(bundle_dir: str, secrets) -> list:
    """The sorted paths of the files with a hit of scan_hits."""
    return sorted({path for path, _line, _ref in scan_hits(bundle_dir, secrets)})


def scan_hits(bundle_dir: str, secrets) -> list:
    """Return a sorted (path, line number, ref) per form of 8 or more characters outside the labels of the list in a
    file under bundle_dir. A label is masked first: a value that is part of a label is ref text, not a leak. A folder
    that cannot be read raises, so the scan never passes a folder it did not see."""
    ref_by_form = {}
    for form, label in sorted(secrets, key=lambda pair: pair[1]):
        if len(form) >= MIN_SECRET_LENGTH:
            ref_by_form.setdefault(form.encode("utf-8"), label[1:-1])
    labels_longest_first = sorted({label.encode("utf-8") for _form, label in secrets}, key=len, reverse=True)
    hits = set()
    for folder, _subfolders, names in os.walk(bundle_dir, onerror=_raise):
        for name in names:
            path = os.path.join(folder, name)
            # shortcut: reads each file whole, stream with an overlap of the longest form if a bundle file outgrows memory
            with open(path, "rb") as handle:
                content = handle.read()
            for label in labels_longest_first:
                content = content.replace(label, b"\0")  # keeps the newlines, so line numbers stay right
            for form, ref in ref_by_form.items():
                start = content.find(form)
                while start != -1:
                    hits.add((path, content.count(b"\n", 0, start) + 1, ref))
                    start = content.find(form, start + 1)
    return sorted(hits)


def main(argv: list) -> int:
    is_redact = argv[:1] == ["redact"]
    if not ((is_redact and len(argv) <= 3) or (argv[:1] == ["scan"] and len(argv) in (2, 3, 4))):
        print(USAGE, file=sys.stderr)
        return 2
    list_args = argv[1:] if is_redact else argv[2:]
    try:
        secrets = load_secrets(list_args[0] if list_args else DEFAULT_SECRETS,
                               list_args[1] if len(list_args) > 1 else DEFAULT_PUBLIC)
        if is_redact:
            # bytes that are not UTF-8 and \r\n line ends pass through unchanged
            source = io.TextIOWrapper(sys.stdin.buffer, encoding="utf-8", errors="surrogateescape", newline="")
            sink = io.TextIOWrapper(sys.stdout.buffer, encoding="utf-8", errors="surrogateescape", newline="",
                                    line_buffering=True)
            for line in source:
                sink.write(redact_line(line, secrets))
            sink.flush()
            return 0
        hits = scan_hits(argv[1], secrets)
    except Exception:  # expected: an error message can quote a form, so only a fixed line leaves
        print(f"stack-redact: {argv[0]} failed", file=sys.stderr)
        return 2
    for path, line_number, ref in hits:
        print(f"stack-redact: {path}:{line_number}: {ref}", file=sys.stderr)
    if hits:
        print(f"stack-redact: {len({hit[0] for hit in hits})} files hold a secret form", file=sys.stderr)
    return 1 if hits else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
