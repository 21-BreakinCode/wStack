#!/usr/bin/env python3
"""Walk the contract graph from a root service to find the services of a stack."""
from __future__ import annotations

import json
import sys

USAGE = "usage: stack_graph.py <root> <depth> <contracts.json>"


def _called_apps(contract: dict) -> list:
    """Apps that a contract names in sections.depends_on.items."""
    items = contract.get("sections", {}).get("depends_on", {}).get("items") or []
    return [item["app"] for item in items if item.get("app")]


def walk(root: str, contracts: dict, depth: int, outside=frozenset()) -> dict:
    """Breadth-first walk over callees and callers, `depth` levels from root. An app in `outside` never joins."""
    unknown_apps = set()
    contracts = {app: contract for app, contract in contracts.items() if app not in outside}
    services = {root}
    edges = set()
    frontier = [root]
    for _ in range(depth):
        next_frontier = []
        for service in frontier:
            neighbours = []
            for callee in _called_apps(contracts.get(service, {})):
                if callee in outside:
                    continue
                if callee not in contracts:
                    unknown_apps.add(callee)
                    continue
                edges.add((service, callee))
                neighbours.append(callee)
            for caller, contract in contracts.items():
                if service in _called_apps(contract):
                    edges.add((caller, service))
                    neighbours.append(caller)
            for neighbour in neighbours:
                if neighbour not in services:
                    services.add(neighbour)
                    next_frontier.append(neighbour)
        frontier = next_frontier
    # Services in the last ring were never expanded: keep their edges between in-stack services.
    for service in services:
        for callee in _called_apps(contracts.get(service, {})):
            if callee in services:
                edges.add((service, callee))
    return {
        "services": [root] + sorted(services - {root}),
        "edges": [list(edge) for edge in sorted(edges)],
        "unknown_apps": sorted(unknown_apps),
    }


def main(argv: list) -> int:
    if len(argv) != 3 or not argv[1].isdigit():
        print(USAGE, file=sys.stderr)
        return 2
    try:
        with open(argv[2]) as contracts_file:
            contracts = json.load(contracts_file)
    except (OSError, ValueError) as error:  # handled: prints the error and returns 2
        print("stack_graph.py: cannot read %s: %s" % (argv[2], error), file=sys.stderr)
        return 2
    if not isinstance(contracts, dict):
        print("stack_graph.py: contracts file must map app name to contract", file=sys.stderr)
        return 2
    print(json.dumps(walk(argv[0], contracts, int(argv[1]))))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
