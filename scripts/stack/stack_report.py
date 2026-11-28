#!/usr/bin/env python3
"""The report of a stack run (spec section 12) and the host steps of stack-run.sh: the HEAD check, the runner
container arguments (spec section 11, rulings R100 and R69), the report and the substitutes on each scenario path
(ruling R102), and the pass stamp (spec section 13, ruling R103). Standard library only. The inputs hold names,
refs, and the scenario headers, never a rendered value, so no line this module prints or writes holds one."""
from __future__ import annotations

import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from stack_compose import GCS_PORT, LOCAL_PROJECT, PUBSUB_PORT, RUNNER_KEY, compose_names, recorder_ports  # noqa: E402
from stack_coverage import coverage_gaps, repo_scopes, write_stamp  # noqa: E402
from stack_records import _approval_entries, _head  # noqa: E402
from stack_state import load_json, state_dir, write_json_atomic  # noqa: E402
from stack_table import (STACK_DIR, STACK_ID, BadCall, _deny_list, _load_object, _read_slice,  # noqa: E402
                         _vault_paths, app_variable, build_rows, render_md)

USAGE = """usage: stack_report.py heads <stack id>
       stack_report.py runner <stack id> <bundle dir> <run id> <container name> <feature file or ""> <scenario or "">
       stack_report.py report <stack id> <bundle dir> <results.json>
       stack_report.py stamp <stack id> <results.json>"""
# Spec section 12, word for word.
FIXED_LIMITS = (
    "Local evidence comes before a development deploy and does not replace it.",
    "The run does not prove the deploy configuration: helm values, scaling, ingress, IAM.",
    "Each substitute differs from the real resource as its table row states.",
    "Egress was allowed. The key gate and the DNS deny list do not stop a hard-coded IP address.",
    "Injected faults show only how the caller handles that fault.",
)
IGNORED_FILES_LIMIT = "An ignored file can change a build without a change to the tree id."  # spec section 13
LIMITS = FIXED_LIMITS + (IGNORED_FILES_LIMIT,)
HEADINGS = ("Result summary", "Coverage gaps", "Scenarios", "Limits", "Drift report", "Commits", "Raw files")
RAW_FILES = ("results.json", "commits.json", "versions.json", "http.har", "pubsub.jsonl", "storage.json",
             "resolver.log")
NOT_RUNNABLE = "not runnable"
RUNNER_DIR = os.path.join(STACK_DIR, "runner")
RECORDER_FILES = {"WSTACK_FAULT_FILE": "/render/recorder/fault.json",
                  "WSTACK_CALLS_FILE": "/render/recorder/calls.jsonl", "WSTACK_TAP_FILE": "/render/taps/messages.jsonl"}


def _cell(value) -> str:
    return " ".join(str("" if value is None else value).splitlines()).replace("|", "\\|")


def _table(header: tuple, rows: list) -> str:
    lines = ["| " + " | ".join(header) + " |", "|" + "---|" * len(header)]
    return "\n".join(lines + ["| " + " | ".join(_cell(value) for value in row) + " |" for row in rows])


def _edge_text(edges) -> str:
    return ", ".join(f"{source} -> {target}" for source, target in edges or [])


def stamp_ready(results: list, gaps: list) -> bool:
    """The run part of the stamp conditions (ruling R103): every runnable scenario passed and coverage has no gaps.
    A not runnable row does not block, because coverage counts the real edges."""
    return not gaps and all(row["result"] == "pass" for row in results if row["result"] != NOT_RUNNABLE)


def _summary(results: list, gaps: list) -> list:
    counts = {kind: sum(1 for row in results if row["result"] == kind)
              for kind in ("pass", "fail", "error", NOT_RUNNABLE)}
    injected = sum(1 for row in results if row.get("injected"))
    return [f"- Result: {'pass' if stamp_ready(results, gaps) else 'fail'}",
            f"- Scenarios: {counts['pass']} pass, {counts['fail']} fail, {counts['error']} error, "
            f"{counts[NOT_RUNNABLE]} not runnable. {injected} injected.",
            f"- Coverage gaps: {len(gaps)}."]


def _coverage(gaps: list, stub_edges) -> list:
    lines = [_table(("edge", "missing scenario kind"),
                    [(_edge_text([(gap["from"], gap["to"])]), ", ".join(gap["missing"])) for gap in gaps])
             if gaps else "None. Each real edge has a passing happy scenario and a passing failure scenario."]
    return lines + [""] + [f"- {_edge_text([edge])}: stubbed, not proved" for edge in stub_edges or []]


def _scenarios(results: list) -> list:
    header = ("scenario", "kind", "given", "when", "then", "result", "edges", "substitutes", "injected")
    rows = [(f"{row['file']}::{row['scenario']}", row["kind"], row["given"], row["when"], row["then"],
             "not runnable in this stack" if row["result"] == NOT_RUNNABLE else row["result"],
             _edge_text(row["edges"]), "; ".join(row.get("substitutes") or []) or "none",
             "injected" if row.get("injected") else "-") for row in results]
    return [_table(header, rows)]


def _against(head, commit) -> str:
    """HEAD against a stored commit: same, differs, or none."""
    if not commit:
        return "none"
    return "same" if head and str(head).startswith(str(commit)) else f"differs ({str(commit)[:12]})"


def _drift(drift: dict) -> list:
    header = ("app", "branch", "HEAD", "ahead", "behind", "dirty", "HEAD vs mapped_commit", "HEAD vs verified_commit")
    rows = [(tree["app"], tree["branch"] or "detached", str(tree["head"] or "")[:12], tree["ahead"], tree["behind"],
             tree["dirty"], _against(tree["head"], tree["mapped_commit"]),
             _against(tree["head"], tree["verified_commit"])) for tree in drift["trees"]]
    values = [f"- values template {template} against its compare_ref: {line or 'no change'}"
              for template, line in sorted(drift["values_diff"].items())]
    return [_table(header, rows), ""] + values


def report_md(results: list, gaps: list, table_md: str, drift: dict, commits: dict, limits, stub_edges=()) -> str:
    """The report page in the order of spec section 12. Every injected scenario row shows injected."""
    sections = [
        _summary(results, gaps),
        _coverage(gaps, stub_edges),
        _scenarios(results),
        [table_md.rstrip("\n"), ""] + [f"- {limit}" for limit in limits],  # a blank line ends a Markdown table
        _drift(drift),
        [_table(("app", "path", "branch", "sha", "dirty"),
                [(app, tree.get("path"), tree.get("branch") or "detached", tree.get("sha"), tree.get("dirty"))
                 for app, tree in sorted(commits.items())])],
        [f"- [{name}]({name})" for name in RAW_FILES]
        + ["- logs/: one log per app, and one folder per scenario window"],
    ]
    body = "".join(f"\n## {heading}\n\n" + "\n".join(lines) + "\n" for heading, lines in zip(HEADINGS, sections))
    return "# Stack run report\n" + body


def with_substitutes(results: list, table_rows: list) -> list:
    """Each results row with the replaced table rows of the apps on its edges (the substitutes on its path)."""
    def on_path(row: dict) -> list:
        apps = {app for edge in row.get("edges") or [] for app in edge}
        return [f"{item['service']}: {item['resource']} -> {item['substitute']}" for item in table_rows
                if item["service"] in apps and item["status"] == "replaced"]
    return [{**row, "substitutes": on_path(row)} for row in results]


def drift_of(plan: dict) -> dict:
    """The drift report data of spec section 2 from plan.json: the chosen tree of each service and of the env repo,
    and the env repo's values template diff lines."""
    env_repo = plan.get("env_repo") or {}
    owners = sorted((plan.get("services") or {}).items())
    owners = owners + ([(env_repo["app"], env_repo)] if env_repo.get("app") else [])
    trees = []
    for app, owner in owners:
        tree = next((item for item in owner.get("trees") or [] if item.get("path") == owner.get("chosen_tree")), {})
        drift = owner.get("drift") or {}
        trees.append({"app": app, "branch": tree.get("branch"), "head": tree.get("sha"), "ahead": tree.get("ahead"),
                      "behind": tree.get("behind"), "dirty": tree.get("dirty"),
                      "mapped_commit": drift.get("mapped_commit"), "verified_commit": drift.get("verified_commit")})
    return {"trees": trees, "values_diff": env_repo.get("compare_diff") or {}}


def head_changes(plan: dict) -> list:
    """A line for each chosen tree whose HEAD is not the sha that plan.json holds (the brief's check 1)."""
    lines = []
    for owner in _approval_entries(plan):
        chosen = owner.get("chosen_tree")
        planned = next((tree.get("sha") for tree in owner.get("trees") or [] if tree.get("path") == chosen), None)
        if planned and _head(chosen)[1] != planned:
            lines.append(f"{chosen}: HEAD changed since the build")
    return lines


def _plan(stack_id: str) -> dict:
    if not STACK_ID.fullmatch(stack_id):
        raise BadCall(f"bad stack id: {stack_id}")
    return _load_object(os.path.join(str(state_dir(stack_id)), "plan.json"), "stack-plan.sh")


def _feature_target(feature: str, features: dict) -> str:
    """The runner path of a feature file inside a slice's features/ folder."""
    real = os.path.realpath(feature)
    for app, folder in sorted(features.items()):
        relative = os.path.relpath(real, os.path.realpath(folder))
        if os.path.isfile(real) and relative.split(os.sep)[0] != os.pardir:
            return f"/features/{app}/{relative}"
    raise BadCall(f"--feature {feature}: not a file in a slice features/ folder")


def runner_args(stack_id: str, bundle_dir: str, run_id: str, name: str, feature: str, scenario: str) -> list:
    """The docker run arguments of the runner (ruling R100): the pinned python image on the stack network, the render
    volume read-write, the runner folder and each slice's features/ read-only, the bundle folder read-write for
    results.json, and the R69 environment. WSTACK_RECORDER_PORTS holds the whole map, stub edges included."""
    plan = _plan(stack_id)
    slices = {app: _read_slice(service) for app, service in sorted((plan.get("services") or {}).items())}
    ports, names = recorder_ports(plan.get("edges") or [], slices), compose_names(stack_id)
    features = {app: os.path.join(slice_["dir"], "features") for app, slice_ in slices.items()
                if slice_["dir"] and os.path.isdir(os.path.join(slice_["dir"], "features"))}
    if not features:
        raise BadCall("no slice has a features/ folder")
    targets = [_feature_target(feature, features)] if feature else [f"/features/{app}" for app in sorted(features)]
    urls = {f"WSTACK_URL_{app_variable(key.split('->', 1)[1])}": f"http://recorder:{port}"
            for key, port in ports.items() if key.startswith(RUNNER_KEY + "->")}
    environment = {**urls, "WSTACK_RECORDER_PORTS": json.dumps(ports, sort_keys=True),
                   "WSTACK_PUBSUB_HOST": f"pubsub:{PUBSUB_PORT}", "WSTACK_GCS_HOST": f"gcs:{GCS_PORT}",
                   "WSTACK_PROJECT": LOCAL_PROJECT, **RECORDER_FILES, "WSTACK_RUN_ID": run_id}
    mounts = [f"{names['volume']}:/render", f"{RUNNER_DIR}:/runner:ro", f"{bundle_dir}:/bundle"]
    mounts = mounts + [f"{folder}:/features/{app}:ro" for app, folder in sorted(features.items())]
    image = load_json(os.path.join(STACK_DIR, "images.json"), {})["python"]
    command = ["python", "-I", "-u", "/runner/stack_runner.py", "run", "--services",
               ",".join(sorted(plan.get("services") or {})), "--out", "/bundle/results.json"]
    return (["--rm", "--name", name, "--label", f"wstack.stack={stack_id}", "--network", names["network"]]
            + [arg for mount in mounts for arg in ("-v", mount)]
            + [arg for item in sorted(environment.items()) for arg in ("-e", "=".join(item))]
            + [image] + command + (["--scenario", scenario] if scenario else []) + targets)


def write_report(stack_id: str, bundle_dir: str, results_path: str) -> int:
    """Write results.json with the substitutes on each path and report.md into the bundle folder. Exit 0 when the
    run meets the run part of the stamp conditions, else 1."""
    plan = _plan(stack_id)
    slices = {app: _read_slice(service) for app, service in sorted((plan.get("services") or {}).items())}
    keys = _load_object(os.path.join(str(state_dir(stack_id)), "keys.json"), f"stack-render.sh {stack_id}")
    catalog = load_json(os.path.join(STACK_DIR, "gap-catalog.json"), {})
    infra_images = load_json(os.path.join(STACK_DIR, "images.json"), {})
    rows = build_rows(plan, keys, slices, catalog, _deny_list(plan, slices), _vault_paths(keys), infra_images)
    results = with_substitutes(load_json(results_path, None), rows)
    edges = plan.get("edges") or []
    gaps = coverage_gaps(edges, results)
    stub_edges = [(edge["from"], edge["to"]) for edge in edges if edge.get("class") == "stub"]
    commits = load_json(os.path.join(bundle_dir, "commits.json"), {})
    text = report_md(results, gaps, render_md(rows), drift_of(plan), commits, LIMITS, stub_edges)
    write_json_atomic(os.path.join(bundle_dir, "results.json"), results)
    with open(os.path.join(bundle_dir, "report.md"), "w", encoding="utf-8") as handle:
        handle.write(text)
    print("\n".join(line.replace("- ", "stack-run: ", 1) for line in _summary(results, gaps)))
    print("".join(f"stack-run: coverage gap: {gap['from']} -> {gap['to']}: no passing {', '.join(gap['missing'])}\n"
                  for gap in gaps), end="")
    return 0 if stamp_ready(results, gaps) else 1


def stamp(stack_id: str, results_path: str) -> int:
    """Write the pass stamp. The plan edges are the contract edges of each repository. A ValueError (two trees of
    one repository) or a git failure writes no stamp and prints one line (ruling R103)."""
    plan = _plan(stack_id)
    edges = plan.get("edges") or []
    scopes = repo_scopes(plan, [[edge["from"], edge["to"]] for edge in edges], edges, load_json(results_path, None))
    try:
        write_stamp(stack_id, plan, scopes)
    except (ValueError, RuntimeError) as error:
        print(f"stack-run: no pass stamp: {error}")
        return 1
    repos = load_json(state_dir(stack_id) / "stamp.json", {}).get("repos") or {}
    print("".join(f"stack-run: pass stamp: {entry['app']}: {entry['scope']}\n"
                  for _dir, entry in sorted(repos.items())), end="")
    return 0


def _print_lines(lines: list, code_if_any: int) -> int:
    print("".join(f"{line}\n" for line in lines), end="")
    return code_if_any if lines else 0


def main(argv: list) -> int:
    commands = {("heads", 2): lambda: _print_lines(head_changes(_plan(argv[1])), 1),
                ("runner", 7): lambda: _print_lines(runner_args(*argv[1:7]), 0),
                ("report", 4): lambda: write_report(*argv[1:4]),
                ("stamp", 3): lambda: stamp(*argv[1:3])}
    command = commands.get((argv[0] if argv else "", len(argv)))
    if command is None:
        print(USAGE, file=sys.stderr)
        return 2
    try:
        return command()
    except (BadCall, ValueError, OSError) as error:  # a yq error in a slice is a ValueError
        print(f"stack-run: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
