#!/usr/bin/env python3
"""Usage: risk_rate.py <contract_file> [<path>...]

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

LEVEL_RANK = {"low": 1, "medium": 2, "high": 3}


def risk_items(contract_file: str) -> list:
    if not Path(contract_file).is_file():
        raise ValueError(f"no contract file: {contract_file}")
    run = subprocess.run(["yq", "-o", "json", ".sections.risk.items // []", contract_file],
                         capture_output=True, text=True, check=False)
    if run.returncode != 0:
        raise ValueError(f"cannot read {contract_file}: {run.stderr.strip()}")
    items = json.loads(run.stdout or "[]")
    return items if isinstance(items, list) else []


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
    if not argv:
        print("usage: risk_rate.py <contract_file> [<path>...]", file=sys.stderr)
        return 2
    try:
        items = risk_items(argv[0])
    except ValueError as error:
        print(f"risk_rate.py: {error}", file=sys.stderr)
        return 2
    print("\n".join(rate(items, argv[1:])))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
