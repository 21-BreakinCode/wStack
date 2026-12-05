#!/usr/bin/env python3
"""Usage: risk_rate.py [--patch <gate patch>] <contract_file> [<path>... | -]

With "-", the paths come NUL-separated on stdin. With --patch, a risk section in the gate patch replaces the contract's.

Rates the undo cost of a change from the risk section of a service contract.
Prints "rating: high|medium|low|unknown", then one "match: <path> <level> <glob>: <reason> Undo: <undo>" line per matched path.
The rating is the highest matched level. A path with no match counts as low. A contract with no risk items gives unknown.
Exit 0 done, 2 bad call or unreadable contract.
"""
from __future__ import annotations

import fnmatch
import json
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import contract_shape  # noqa: E402  the sibling script holds the shared shape rules

LEVEL_RANK = {"low": 1, "medium": 2, "high": 3}


def risk_section(yaml_file: str):
    """The sections.risk map of a contract or a gate patch, or None when the file has none.

    A badly shaped file raises ValueError with each broken part named, so nothing is rated in silence.
    """
    if not Path(yaml_file).is_file():
        raise ValueError(f"no such file: {yaml_file}")
    run = subprocess.run(["yq", "-o", "json", ".", yaml_file], capture_output=True, text=True, check=False)
    if run.returncode != 0:
        raise ValueError(f"cannot read {yaml_file}: {run.stderr.strip()}")
    data = json.loads(run.stdout or "null") or {}
    errors = contract_shape.shape_errors(data)
    if errors:
        raise ValueError(f"{yaml_file} has shape errors: " + "; ".join(errors) + ". " + contract_shape.FIX_HINT)
    return (data.get("sections") or {}).get("risk")


def risk_items(contract_file: str, patch_file: str = "") -> list:
    """The risk items to rate with: the gate patch replaces the whole section when it holds one."""
    section = risk_section(contract_file)
    if patch_file:
        patch_section = risk_section(patch_file)
        section = patch_section if patch_section is not None else section
    return (section or {}).get("items") or []


def first_match(path: str, item: dict):  # shortcut: fnmatch lets * cross "/", so app/* also matches app/a/b.py
    return next((glob for glob in item.get("paths") or [] if fnmatch.fnmatchcase(path, glob)), None)


def rate(items: list, paths: list) -> list:
    if not items:
        return ["rating: unknown"]
    best, matches = "low", []
    for raw_path in paths:
        path = raw_path[2:] if raw_path.startswith("./") else raw_path
        hits = [(item, glob) for item in items for glob in [first_match(path, item)] if glob]
        if not hits:
            continue
        item, glob = max(hits, key=lambda hit: LEVEL_RANK.get(hit[0].get("level"), 0))
        level = item.get("level", "low")
        if LEVEL_RANK.get(level, 0) > LEVEL_RANK[best]:
            best = level
        matches.append(f"match: {path} {level} {glob}: {item.get('text', '')} Undo: {item.get('undo', '')}")
    return [f"rating: {best}"] + matches


def main(argv: list) -> int:
    patch_file = ""
    if argv[:1] == ["--patch"] and len(argv) >= 2:
        patch_file, argv = argv[1], argv[2:]
    if not argv:
        print("usage: risk_rate.py [--patch <gate patch>] <contract_file> [<path>... | -]", file=sys.stderr)
        return 2
    paths = argv[1:]
    if paths == ["-"]:  # NUL-separated paths on stdin, as `git diff --name-only -z` prints them
        paths = [path for path in sys.stdin.buffer.read().decode("utf-8", "replace").split("\0") if path]
    try:
        items = risk_items(argv[0], patch_file)
    except ValueError as error:  # expected: bad input is printed, exit 2
        print(f"risk_rate.py: {error}", file=sys.stderr)
        return 2
    print("\n".join(rate(items, paths)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
