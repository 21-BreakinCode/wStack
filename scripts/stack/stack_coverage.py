#!/usr/bin/env python3
"""Edge coverage, repository scope, tree id, and the pass stamp of a stack run."""
from __future__ import annotations

import os
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from stack_state import state_dir, write_json_atomic  # noqa: E402

KINDS = ("happy", "failure")
# No repository program may run (ruling R14).
SAFE_GIT = ["git", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null"]


def edge_classes(plan: dict, all_edges: list) -> list:
    """An edge is real when both apps run in the stack, else stub."""
    services = set(plan["services"])
    return [{"from": caller, "to": callee,
             "class": "real" if caller in services and callee in services else "stub"}
            for caller, callee in all_edges]


def _passed_kinds(edge_pair: tuple, results: list) -> set:
    return {row["kind"] for row in results
            if row.get("result") == "pass" and list(edge_pair) in [list(e) for e in row.get("edges", [])]}


def coverage_gaps(edges: list, results: list) -> list:
    """Each real edge that lacks a passing happy row or a passing failure row."""
    gaps = []
    for edge in edges:
        if edge["class"] != "real":
            continue
        missing = [kind for kind in KINDS if kind not in _passed_kinds((edge["from"], edge["to"]), results)]
        if missing:
            gaps.append({"from": edge["from"], "to": edge["to"], "missing": missing})
    return gaps


def repo_scopes(plan: dict, contracts_edges: list, edges: list, results: list) -> dict:
    """full when every contract edge of the service (both directions) is real and covered."""
    class_of = {(edge["from"], edge["to"]): edge["class"] for edge in edges}
    gapped = {(gap["from"], gap["to"]) for gap in coverage_gaps(edges, results)}
    scopes = {}
    for app in plan["services"]:
        own = [tuple(edge) for edge in contracts_edges if app in edge]
        stub_edges = [list(edge) for edge in own if class_of.get(edge) != "real"]
        covered = not any(edge in gapped for edge in own)
        scopes[app] = {"scope": "full" if covered and not stub_edges else "partial", "stub_edges": stub_edges}
    return scopes


def tree_id(tree_path: str) -> str:
    """git write-tree of the working tree through a temp index; the real index stays as it is."""
    with tempfile.TemporaryDirectory() as temp_dir:
        env = dict(os.environ, GIT_INDEX_FILE=os.path.join(temp_dir, "index"))
        for args in (["add", "-A"], ["write-tree"]):
            done = subprocess.run(SAFE_GIT + ["-C", tree_path] + args, env=env,
                                  capture_output=True, text=True)
            if done.returncode != 0:
                raise RuntimeError("tree_id: git %s failed in %s: %s" % (args[0], tree_path, done.stderr.strip()))
        return done.stdout.strip()


def write_stamp(stack_id: str, plan: dict, scopes: dict) -> None:
    """Apps that share a common dir merge into one entry: any partial app makes it partial."""
    repos = {}
    for app, service in sorted(plan["services"].items()):
        tree = next((t for t in service["trees"] if t["path"] == service["chosen_tree"]), None)
        if tree is None:
            raise ValueError("write_stamp: %s: chosen_tree %s is not in its trees" % (app, service["chosen_tree"]))
        this_tree_id = tree_id(service["chosen_tree"])
        entry = repos.setdefault(service["common_dir"], {
            "apps": [], "tree_id": this_tree_id, "branch": tree["branch"], "scope": "full", "stub_edges": []})
        if (entry["tree_id"], entry["branch"]) != (this_tree_id, tree["branch"]):
            raise ValueError("write_stamp: %s: trees of one repository differ" % app)
        entry["apps"].append(app)
        if scopes[app]["scope"] != "full":
            entry["scope"] = "partial"
        entry["stub_edges"] = sorted(entry["stub_edges"] + [e for e in scopes[app]["stub_edges"]
                                                            if e not in entry["stub_edges"]])
    for entry in repos.values():
        entry["app"] = ",".join(sorted(entry.pop("apps")))
    run = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    write_json_atomic(state_dir(stack_id) / "stamp.json", {"run": run, "repos": repos})
