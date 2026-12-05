#!/usr/bin/env python3
"""Stack runner: finds scenarios in feature files, runs them, writes results.json."""
from __future__ import annotations

import argparse
import ast
import datetime
import importlib.util
import json
import os
import re
import sys
import time

HEADER_FIELDS = ("given", "when", "then", "edges", "kind")
NO_EDGES = "none"  # the Edges value of a scenario in a stack of one app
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
        edges_text = scenario["edges"]
        if edges_text is not None:
            scenario["edges"] = _parse_edges(edges_text)
        has_edges = bool(scenario["edges"]) or (edges_text or "").strip().lower() == NO_EDGES
        scenario["complete"] = has_edges and all(scenario[field] for field in HEADER_FIELDS if field != "edges")
        scenarios.append(scenario)
    return scenarios


def _feature_files(feature_dirs: list) -> list:
    files = []
    for entry in feature_dirs:
        if os.path.isdir(entry):
            names = sorted(name for name in os.listdir(entry) if name.endswith(".py"))
            files.extend(os.path.join(entry, name) for name in names)
        else:
            files.append(entry)
    return files


def _started_now() -> str:
    now = datetime.datetime.now(datetime.timezone.utc)
    return now.strftime("%Y-%m-%dT%H:%M:%S.") + str(now.microsecond // 100000) + "Z"


def _failure_line(error: BaseException) -> str:
    lines = str(error).splitlines()
    return "%s: %s" % (type(error).__name__, lines[0] if lines else "")


def run(feature_dirs: list, stack_services: set, out_path: str, only_scenario=None) -> int:
    default_helper = os.path.join(os.path.dirname(os.path.abspath(__file__)), "wstack_stack.py")
    helper_file = os.environ.get("WSTACK_HELPER_FILE", default_helper)
    if not os.path.isfile(helper_file):
        print("stack_runner: helper file not found: %s" % helper_file, file=sys.stderr)
        sys.exit(2)
    helper_spec = importlib.util.spec_from_file_location("wstack_stack", helper_file)
    helper = importlib.util.module_from_spec(helper_spec)
    helper_spec.loader.exec_module(helper)
    sys.modules["wstack_stack"] = helper  # features import this module and nothing else
    stack = helper.stack
    rows = []
    for file_index, path in enumerate(_feature_files(feature_dirs)):
        scenarios = sorted((s for s in parse_headers(path) if s["complete"] and only_scenario in (None, s["name"])),
                           key=lambda s: s["line"])
        file_name = os.path.basename(path)
        module = None
        import_error = None
        import_started = _started_now()
        try:
            spec = importlib.util.spec_from_file_location("wstack_feature_%d" % file_index, path)
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
        except (Exception, SystemExit) as error:  # handled: a feature file may fail to import for any reason; import_error becomes an error result
            import_error = error
        for scenario in scenarios:
            row = {
                "file": file_name, "scenario": scenario["name"], "given": scenario["given"],
                "when": scenario["when"], "then": scenario["then"], "edges": scenario["edges"],
                "kind": scenario["kind"], "result": "pass", "injected": False,
                "duration_s": 0.0, "started": None, "substitutes": [],
            }
            failure = None
            apps = {app for edge in scenario["edges"] for app in edge}
            if not apps <= set(stack_services):
                row["result"] = "not runnable"
            elif import_error is not None:
                row["result"], failure = "error", import_error
                row["started"] = import_started
            else:
                stack._start_scenario()  # ruling R157: no fault or log line of an earlier scenario
                row["started"] = _started_now()
                begin = time.monotonic()
                try:
                    getattr(module, scenario["name"])()
                except AssertionError as error:  # expected: a failed assertion is the fail result
                    row["result"], failure = "fail", error
                except (Exception, SystemExit) as error:  # handled: any other exception is an error result
                    row["result"], failure = "error", error
                row["duration_s"] = round(time.monotonic() - begin, 1)
                row["injected"] = bool(stack.injected)
                if stack.jobs:
                    row["jobs"] = stack.jobs
            print("%s %s::%s (%s s)" % (row["result"], file_name, scenario["name"], row["duration_s"]))
            if failure is not None:
                print(_failure_line(failure))  # no traceback: it can quote a value
            rows.append(row)
    with open(out_path, "w", encoding="utf-8") as out_file:
        json.dump(rows, out_file, indent=2)
    return sum(1 for row in rows if row["result"] in ("fail", "error"))


def main(argv: list) -> int:
    parser = argparse.ArgumentParser(prog="stack_runner.py")
    parser.add_argument("command", choices=["run"])
    parser.add_argument("--services", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--scenario")  # stack-run.sh --scenario: run only this scenario
    parser.add_argument("feature_dirs", nargs="+")
    args = parser.parse_args(argv)
    services = {name for name in args.services.split(",") if name}
    return min(run(args.feature_dirs, services, args.out, args.scenario), 1)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
