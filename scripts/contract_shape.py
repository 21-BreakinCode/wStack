#!/usr/bin/env python3
"""Usage: contract_shape.py < contract.json

The shape errors of a contract: the parts that every contract reader needs to be maps, lists, or strings.
contract_render.py, risk_rate.py, and contract-refs.sh stop on any of them, so a broken contract never passes in silence.
contract-validate.sh names the same parts, with the content rules on top.
Prints one error per line. Exit 0 no error, 1 errors, 2 bad input.
"""
from __future__ import annotations

import json
import sys

RISK_LEVELS = ("low", "medium", "high")
FIX_HINT = "Run contract-validate.sh on the contract, and fix each error it names."


def is_text(value) -> bool:
    return isinstance(value, str) and value != ""


def risk_item_errors(where: str, item: dict) -> list:
    errors = []
    paths = item.get("paths")
    if not (isinstance(paths, list) and paths and all(is_text(p) for p in paths)):
        errors.append(f"{where}.paths is not a list of globs")
    if item.get("level") not in RISK_LEVELS:
        errors.append(f"{where}.level is not low, medium, or high: {item.get('level')!r}")
    if not is_text(item.get("undo")):
        errors.append(f"{where}.undo is not a line of text")
    return errors


def shape_errors(contract) -> list:
    if not isinstance(contract, dict):
        return ["the contract is not a map"]
    sections = contract.get("sections")
    if sections is None:
        return []
    if not isinstance(sections, dict):
        return ["sections is not a map"]
    errors = []
    for key, section in sections.items():
        where = f"sections.{key}"
        if not isinstance(section, dict):
            errors.append(f"{where} is not a map")
            continue
        sources = section.get("sources")
        if sources is not None and not (isinstance(sources, list) and all(isinstance(s, str) for s in sources)):
            errors.append(f"{where}.sources is not a list of strings")
        items = section.get("items")
        if items is None:
            continue
        if not isinstance(items, list):
            errors.append(f"{where}.items is not a list")
            continue
        for index, item in enumerate(items):
            if not isinstance(item, dict):
                errors.append(f"{where}.items[{index}] is not a map")
            elif key == "risk":
                errors += risk_item_errors(f"{where}.items[{index}]", item)
    return errors


def main() -> int:
    try:
        contract = json.load(sys.stdin)
    except ValueError as error:
        print(f"contract_shape.py: the input is not JSON: {error}", file=sys.stderr)
        return 2
    errors = shape_errors(contract)
    for error in errors:
        print(error)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
