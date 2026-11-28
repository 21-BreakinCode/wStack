#!/usr/bin/env python3
"""Stack runner: reads scenario headers from feature files without importing them."""
from __future__ import annotations

import ast
import re

HEADER_FIELDS = ("given", "when", "then", "edges", "kind")
HEADER_LINE = re.compile(r"^\s*(Given|When|Then|Edges|Kind)\s*:\s*(.*)$")


def _parse_edges(text: str) -> list:
    pairs = [pair.split("->") for pair in text.split(",") if "->" in pair]
    return [[side.strip() for side in pair] for pair in pairs]


def parse_headers(path: str) -> list:
    """One dict per top-level function whose docstring has a header field."""
    with open(path, encoding="utf-8") as feature_file:
        tree = ast.parse(feature_file.read(), filename=path)
    scenarios = []
    for node in tree.body:
        if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            continue
        fields = {}
        for line in (ast.get_docstring(node) or "").splitlines():
            match = HEADER_LINE.match(line)
            if match:
                fields[match.group(1).lower()] = match.group(2).strip()
        if not fields:
            continue
        scenario = {"name": node.name, "line": node.lineno}
        for field in HEADER_FIELDS:
            scenario[field] = fields.get(field)
        if scenario["edges"] is not None:
            scenario["edges"] = _parse_edges(scenario["edges"])
        scenario["complete"] = all(scenario[field] for field in HEADER_FIELDS)
        scenarios.append(scenario)
    return scenarios
