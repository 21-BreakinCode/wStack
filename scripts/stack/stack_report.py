#!/usr/bin/env python3
"""The report of a stack run (spec section 12) and the host steps of stack-run.sh: the build check, the runner
container arguments (spec section 11, rulings R100 and R69), the report and the substitutes on each scenario path
(ruling R102), and the pass stamp (spec section 13, ruling R103). Standard library only. The inputs hold names,
refs, and the scenario headers, never a rendered value, so no line this module prints or writes holds one."""
from __future__ import annotations

import json
import os
import re
import shlex
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from stack_compose import GCS_PORT, LOCAL_PROJECT, PUBSUB_PORT, RUNNER_KEY, compose_names, recorder_ports  # noqa: E402
from stack_coverage import (COMPOSE_KEY, compose_hashes, coverage_gaps, current_tree_ids,  # noqa: E402
                            repo_scopes, write_stamp)
from stack_render import MIN_SECRET_LENGTH  # noqa: E402
from stack_state import STACK_ID, load_json, state_dir, write_json_atomic  # noqa: E402
from stack_table import (STACK_DIR, BadCall, _deny_list, _load_object, _read_slice,  # noqa: E402
                         _stub_hashes, _vault_paths, app_variable, build_rows, render_md)

USAGE = """usage: stack_report.py stale <stack id>
       stack_report.py fresh-bundle <stack id> <bundle dir>
       stack_report.py runner <stack id> <bundle dir> <run id> <container name> <feature file or ""> <scenario or "">
                              <jobs dir>
       stack_report.py report <stack id> <bundle dir> <results.json> <out dir>
       stack_report.py public-texts <stack id>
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
JOBS_LIMIT = "Jobs were started by stack.run in place of their schedule, for example a CronJob schedule."
HEADINGS = ("Result summary", "Coverage gaps", "Scenarios", "Limits", "Drift report", "Commits", "Raw files")
RAW_FILES = ("results.json", "commits.json", "versions.json", "http.har", "pubsub.jsonl", "storage.json",
             "resolver.log")
NOT_RUNNABLE = "not runnable"
EVIDENCE_ROOT = "/tmp/wstack-evidence"  # the task bundles of spec section 12
RUNNER_DIR = os.path.join(STACK_DIR, "runner")
TEMPLATE_ACTION = re.compile(r"\{\{.*?\}\}")
VAULT_PATH_ARG = re.compile(r'\bsecret\s*\(?\s*(?:print\s+)?"([^"]+)"')  # secret "<p>" and secret (print "<p>")
RECORDER_FILES = {"WSTACK_FAULT_FILE": "/render/recorder/fault.json",
                  "WSTACK_CALLS_FILE": "/render/recorder/calls.jsonl", "WSTACK_TAP_FILE": "/render/taps/messages.jsonl"}


def _cell(value) -> str:
    return " ".join(str("" if value is None else value).splitlines()).replace("|", "\\|")


def _table(header: tuple, rows: list) -> str:
    lines = ["| " + " | ".join(header) + " |", "|" + "---|" * len(header)]
    return "\n".join(lines + ["| " + " | ".join(_cell(value) for value in row) + " |" for row in rows])


def _edge_text(edges) -> str:
    return ", ".join(f"{source} -> {target}" for source, target in edges or [])


RESULT_CELLS = {"pass": "ok pass", "fail": "no fail", "error": "warn error",
                NOT_RUNNABLE: "warn not runnable in this stack"}  # am status words show as colored pills


def _ran(results: list) -> list:
    return [row for row in results if row["result"] != NOT_RUNNABLE]


def stamp_ready(results: list, gaps: list) -> bool:
    """The run part of the stamp conditions (ruling R103): a scenario ran (R144), every runnable scenario passed, and
    coverage has no gaps. A not runnable row does not block, because coverage counts the real edges."""
    ran = _ran(results)
    return bool(ran) and not gaps and all(row["result"] == "pass" for row in ran)


def _summary(results: list, gaps: list) -> list:
    counts = {kind: sum(1 for row in results if row["result"] == kind)
              for kind in ("pass", "fail", "error", NOT_RUNNABLE)}
    injected = sum(1 for row in results if row.get("injected"))
    ready = stamp_ready(results, gaps)
    callout = [f"```callout {'ok' if ready else 'err'} {counts['pass']} of {len(results)} scenarios pass",
               "Every runnable scenario passed and coverage has no gap." if ready
               else "The run is not ready for a pass stamp.", "```", ""]
    bad_lines = [f"- {row['file']}::{row['scenario']}: {row['result']}"
                 + "".join(f", [{job['log']}]({job['log']})" for job in row.get("jobs") or [] if job.get("log"))
                 for row in results if row["result"] in ("fail", "error")]
    return callout + bad_lines + [""] * bool(bad_lines) + [f"- Result: {'pass' if ready else 'fail'}",
            f"- Scenarios: {counts['pass']} pass, {counts['fail']} fail, {counts['error']} error, "
            f"{counts[NOT_RUNNABLE]} not runnable. {injected} injected.",
            f"- Coverage gaps: {len(gaps)}."]


def _coverage(gaps: list, stub_edges, real_edges=None) -> list:
    covered = ("None. The stack has no real edge, so the run proved no cross-service call." if real_edges == 0
               else "None. Each real edge has a passing happy scenario and a passing failure scenario.")
    lines = [_table(("edge", "missing scenario kind"),
                    [(_edge_text([(gap["from"], gap["to"])]), ", ".join(gap["missing"])) for gap in gaps])
             if gaps else covered]
    return lines + [""] + [f"- {_edge_text([edge])}: stubbed, not proved" for edge in stub_edges or []]


def _scenarios(results: list) -> list:
    header = ("scenario", "kind", "given", "when", "then", "result", "edges", "substitutes", "injected")
    rows = [(f"{row['file']}::{row['scenario']}", row["kind"], row["given"], row["when"], row["then"],
             RESULT_CELLS[row["result"]],
             _edge_text(row["edges"]), "; ".join(row.get("substitutes") or []) or "none",
             "injected" if row.get("injected") else "-") for row in results]
    job_lines = [_job_line(row, job) for row in results for job in row.get("jobs") or []]
    return [_table(header, rows)] + ([""] + job_lines if job_lines else [])


def _job_line(row: dict, job: dict) -> str:
    """One stack.run call of a scenario: its command, its exit code, and its log link."""
    command = job.get("command")
    is_list = isinstance(command, list) and all(isinstance(part, str) for part in command)
    exit_text = "no exit code" if job.get("exit_code") is None else f"exit {job['exit_code']}"
    log = f", [{job['log']}]({job['log']})" if job.get("log") else ""
    env = f", env {', '.join(job['env'])}" if job.get("env") else ""
    return (f"- {row['file']}::{row['scenario']}: stack.run {job.get('app')}: "
            f"{shlex.join(command) if is_list else json.dumps(command)}{env}, {exit_text}{log}")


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


def report_md(results: list, gaps: list, table_md: str, drift: dict, commits: dict, limits, stub_edges=(),
              outside_edges=(), no_hooks=(), real_edges=None) -> str:
    """The report page in the order of spec section 12. Every injected scenario row shows injected. The limits list
    each edge from a caller outside the stack (ruling R145), and each '<repo>: <reason>' with no pre-push hook (R155)."""
    sections = [
        _summary(results, gaps),
        _coverage(gaps, stub_edges, real_edges),
        _scenarios(results),
        [table_md.rstrip("\n"), ""] + [f"- {limit}" for limit in limits]  # a blank line ends a Markdown table
        + [f"- {_edge_text([edge])}: a caller outside the stack, not proved" for edge in outside_edges or []]
        + [f"- no pre-push hook, so no push from it is checked: {line}" for line in no_hooks]
        + ([f"- {JOBS_LIMIT}"] if any(row.get("jobs") for row in results) else []),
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


def stale_lines(stack_id: str, plan: dict) -> list:
    """A line for each app whose tree id or slice compose.yml differs from built.json, or one line without
    built.json (rulings R138 and R143). A tree id, not HEAD: a commit of exactly the built content changes nothing
    that the images ran. A built.json from before the compose hashes counts as a compose change."""
    built = load_json(state_dir(stack_id) / "built.json", None)
    again = "run stack-build.sh again"  # ruling R150: it downs the stack and builds it again
    if not isinstance(built, dict):
        return [f"stack-run: no built.json for stack {stack_id}: {again}"]
    built_composes = built.get(COMPOSE_KEY) if isinstance(built.get(COMPOSE_KEY), dict) else {}
    return [f"stack-run: {app} changed since the build: {again}"
            for app, tree in current_tree_ids(plan).items() if tree is None or built.get(app) != tree] + \
        [f"stack-run: the compose.yml of {app} changed since the build: {again}"
         for app, digest in compose_hashes(plan).items()
         if app not in built_composes or built_composes[app] != digest]


def fresh_bundle(stack_id: str, bundle_dir: str) -> int:
    """--fresh-bundle (ruling R150): delete the bundle folder, but only one whose resolved path is inside
    /tmp/wstack-evidence/ or inside the stack's runs folder. Any other path is a BadCall and stays."""
    if not STACK_ID.fullmatch(stack_id):
        raise BadCall(f"bad stack id: {stack_id}")
    real = os.path.realpath(bundle_dir)
    roots = [os.path.realpath(root) for root in (EVIDENCE_ROOT, str(state_dir(stack_id) / "runs"))]
    if not any(real.startswith(root + os.sep) for root in roots):
        raise BadCall(f"--fresh-bundle: {bundle_dir} is not inside {EVIDENCE_ROOT}/ or the runs folder of {stack_id}")
    if os.path.isdir(real):
        shutil.rmtree(real)
    return 0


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


def runner_args(stack_id: str, bundle_dir: str, run_id: str, name: str, feature: str, scenario: str,
                jobs_dir: str) -> list:
    """The docker run arguments of the runner (ruling R100): the pinned python image on the stack network, the render
    volume read-write, the runner folder and each slice's features/ read-only, the bundle folder read-write for
    results.json, the jobs folder read-write for the stack.run request files, and the R69 environment. No Docker
    socket: stack_jobs.py on the host starts each job. WSTACK_RECORDER_PORTS holds the whole map, stub edges included."""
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
    mounts = [f"{names['volume']}:/render", f"{RUNNER_DIR}:/runner:ro", f"{bundle_dir}:/bundle", f"{jobs_dir}:/jobs"]
    mounts = mounts + [f"{folder}:/features/{app}:ro" for app, folder in sorted(features.items())]
    image = load_json(os.path.join(STACK_DIR, "images.json"), {})["python"]
    command = ["python", "-I", "-u", "/runner/stack_runner.py", "run", "--services",
               ",".join(sorted(plan.get("services") or {})), "--out", "/bundle/results.json"]
    return (["--rm", "--name", name, "--label", f"wstack.stack={stack_id}", "--network", names["network"]]
            + [arg for mount in mounts for arg in ("-v", mount)]
            + [arg for item in sorted(environment.items()) for arg in ("-e", "=".join(item))]
            + [image] + command + (["--scenario", scenario] if scenario else []) + targets)


def _leaves(value) -> list:
    """Every key and string leaf of a parsed YAML value, at any depth."""
    if isinstance(value, dict):
        return [str(key) for key in value] + [text for child in value.values() for text in _leaves(child)]
    if isinstance(value, list):
        return [text for child in value for text in _leaves(child)]
    return [value] if isinstance(value, str) else []


def _template_literals(path: str) -> list:
    """Per line of a values template with its {{ }} actions removed: the line, and the value after the first colon
    without quotes. A Vault read is an action, so no Vault value comes out of it. The path of each `secret "<path>"`
    action and each of its segments is text a person wrote, so it is public too."""
    try:
        with open(path, encoding="utf-8") as handle:
            raw_lines = handle.read().split("\n")
    except (FileNotFoundError, UnicodeDecodeError):  # expected: a missing or non-text template has no literals
        return []
    lines = [TEMPLATE_ACTION.sub("", line).strip() for line in raw_lines]
    vault_paths = [found for line in raw_lines for found in VAULT_PATH_ARG.findall(line)]
    return (lines + [line.split(":", 1)[1].strip().strip("'\"") for line in lines if ":" in line]
            + vault_paths + [segment for vault_path in vault_paths for segment in vault_path.split("/")])


def public_texts(stack_id: str) -> list:
    """The texts that a person wrote for the stack: the org deny list, each key and string of each slice's
    stack.yaml (swap values, reasons, gaps), the literals of each values template, each app name of the plan and its
    edges, each compose service name of the slices, and each stub file path under stubs/. They are public by
    definition, so the redaction and the final scan skip a Vault value that equals one (stack_redact.py): a username
    equal to an app name stays in a stub URL. One line each, 8 or more characters, because a shorter text is no
    secret form."""
    plan = _plan(stack_id)
    slices = {app: _read_slice(service) for app, service in sorted((plan.get("services") or {}).items())}
    env_tree = str((plan.get("env_repo") or {}).get("chosen_tree") or "")
    values_files = [os.path.join(env_tree, str((slice_["stack"].get("env_source") or {}).get("values") or ""))
                    for slice_ in slices.values() if env_tree and isinstance(slice_["stack"], dict)
                    and isinstance(slice_["stack"].get("env_source"), dict)]
    texts = _deny_list(plan, slices) + [text for slice_ in slices.values() for text in _leaves(slice_["stack"])]
    texts = texts + [text for path in values_files if os.path.isfile(path) for text in _template_literals(path)]
    names = list(slices) + [str(edge.get(end)) for edge in plan.get("edges") or [] for end in ("from", "to")]
    names = names + [str(name) for slice_ in slices.values() if isinstance(slice_["compose"], dict)
                     for name in slice_["compose"].get("services") or {}]
    texts = texts + names + [path for paths in _stub_hashes(slices).values() for path in paths]
    return sorted({text.strip() for text in texts if len(text.strip()) >= MIN_SECRET_LENGTH and "\n" not in text})


def write_report(stack_id: str, bundle_dir: str, results_path: str, out_dir: str) -> int:
    """Write results.json with the substitutes on each path and report.md into out_dir. stack-run.sh puts both
    through the redact step into the bundle folder. Exit 0 when the run meets the run part of the stamp conditions,
    else 1."""
    plan = _plan(stack_id)
    slices = {app: _read_slice(service) for app, service in sorted((plan.get("services") or {}).items())}
    keys = _load_object(os.path.join(str(state_dir(stack_id)), "keys.json"), f"stack-render.sh {stack_id}")
    catalog = load_json(os.path.join(STACK_DIR, "gap-catalog.json"), {})
    infra_images = load_json(os.path.join(STACK_DIR, "images.json"), {})
    rows = build_rows(plan, keys, slices, catalog, _deny_list(plan, slices), _vault_paths(keys), infra_images)
    results = with_substitutes(load_json(results_path, None), rows)
    edges = plan.get("edges") or []
    gaps = coverage_gaps(edges, results)
    stub_edges, outside_edges = ([(edge["from"], edge["to"]) for edge in edges if edge.get("class") == kind]
                                 for kind in ("stub", "outside"))
    commits = load_json(os.path.join(bundle_dir, "commits.json"), {})
    try:  # stack-build.sh writes it (ruling R155)
        with open(os.path.join(str(state_dir(stack_id)), "no-hook.txt"), encoding="utf-8") as handle:
            no_hooks = [line.rstrip("\n") for line in handle if line.strip()]
    except FileNotFoundError:  # expected: no no-hook.txt means no repository without a hook
        no_hooks = []
    real_edges = sum(1 for edge in edges if edge.get("class") == "real")
    text = report_md(results, gaps, render_md(rows), drift_of(plan), commits, LIMITS, stub_edges, outside_edges,
                     no_hooks, real_edges)
    os.makedirs(out_dir, exist_ok=True)
    write_json_atomic(os.path.join(out_dir, "results.json"), results)
    with open(os.path.join(out_dir, "report.md"), "w", encoding="utf-8") as handle:
        handle.write(text)
    print("\n".join(line.replace("- ", "stack-run: ", 1) for line in _summary(results, gaps)))
    print("".join(f"stack-run: coverage gap: {gap['from']} -> {gap['to']}: no passing {', '.join(gap['missing'])}\n"
                  for gap in gaps), end="")
    if not _ran(results):
        print("stack-run: no scenario ran: no stamp")
    if real_edges == 0:
        print("stack-run: no real edge: the run proved no cross-service call")
    return 0 if stamp_ready(results, gaps) else 1


def stamp(stack_id: str, results_path: str) -> int:
    """Write the pass stamp with the tree ids of built.json (ruling R143). The plan edges are the contract edges of
    each repository: an outside or stub edge makes its repository partial (R145). A ValueError (two trees of one
    repository, or no built tree id) writes no stamp and prints one line (ruling R103)."""
    plan = _plan(stack_id)
    edges = plan.get("edges") or []
    scopes = repo_scopes(plan, [[edge["from"], edge["to"]] for edge in edges], edges, load_json(results_path, None))
    built = load_json(state_dir(stack_id) / "built.json", {})
    try:
        write_stamp(stack_id, plan, scopes, built if isinstance(built, dict) else {})
    except (ValueError, RuntimeError) as error:  # handled: prints the reason and returns 1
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
    commands = {("stale", 2): lambda: _print_lines(stale_lines(argv[1], _plan(argv[1])), 1),
                ("fresh-bundle", 3): lambda: fresh_bundle(argv[1], argv[2]),
                ("runner", 8): lambda: _print_lines(runner_args(*argv[1:8]), 0),
                ("report", 5): lambda: write_report(*argv[1:5]),
                ("public-texts", 2): lambda: _print_lines(public_texts(argv[1]), 0),
                ("stamp", 3): lambda: stamp(*argv[1:3])}
    command = commands.get((argv[0] if argv else "", len(argv)))
    if command is None:
        print(USAGE, file=sys.stderr)
        return 2
    try:
        return command()
    except (BadCall, ValueError, OSError) as error:  # handled: prints the error and returns 2; a yq error in a slice is a ValueError
        print(f"stack-run: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
