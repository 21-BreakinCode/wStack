#!/usr/bin/env python3
"""Plan a stack: walk the contracts, lint the slices, list and choose trees, write plan.json."""
from __future__ import annotations

import json
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from stack_graph import _called_apps, walk  # noqa: E402
from stack_slice import lint  # noqa: E402
from stack_state import load_json, stack_id, state_dir, write_json_atomic  # noqa: E402
from stack_trees import _git, list_trees  # noqa: E402

USAGE = "usage: stack_plan.py <org> <root_app> <root_tree> <depth> <work_dir> [<app>=<tree path>]..."


class BadCall(Exception):
    """A wrong argument. The caller exits 2."""


def _unreadable_contracts(work_dir: str) -> list:
    """Contract paths that stack-plan.sh could not convert, one per line."""
    try:
        with open(os.path.join(work_dir, "unreadable_contracts.txt"), encoding="utf-8") as lines:
            return sorted(line.rstrip("\n") for line in lines if line.strip())
    except FileNotFoundError:  # expected: no file means no unreadable contract
        return []


def _read_inputs(work_dir: str):
    """mapping.tsv rows (app, repo path, slice dir) and contracts/<app>.json, written by stack-plan.sh."""
    mapping = {}
    with open(os.path.join(work_dir, "mapping.tsv"), encoding="utf-8") as rows:
        for row in rows:
            app, repo_path, slice_dir = row.rstrip("\n").split("\t")
            mapping[app] = {"repo_path": repo_path, "slice_dir": slice_dir}
    contracts_dir = os.path.join(work_dir, "contracts")
    contracts = {}
    for name in sorted(os.listdir(contracts_dir)):
        with open(os.path.join(contracts_dir, name), encoding="utf-8") as handle:
            contracts[name[:-len(".json")]] = json.load(handle) or {}
    return mapping, contracts


def _yaml_json(path: str):
    """yq converts YAML to JSON. A missing file reads as {}."""
    if not os.path.exists(path):
        return {}
    result = subprocess.run(["yq", "-o=json", path], capture_output=True, text=True)
    try:
        if result.returncode == 0:
            return json.loads(result.stdout or "null") or {}
    except ValueError:  # expected: bad JSON falls to the raise below
        pass
    raise ValueError("%s: yaml error: yq cannot parse it" % os.path.basename(path))


def _outside_apps(root: str, mapping: dict):
    """(apps, error lines) from the root slice's stack.yaml `outside:`. Only the root slice counts. A slice that
    cannot be read or an `outside:` that is not a list gives no apps here: the slice lint reports it."""
    try:
        stack_yaml = _yaml_json(os.path.join(mapping[root]["slice_dir"], "stack.yaml"))
    except ValueError:  # expected: the slice lint reports it
        return set(), []
    outside = stack_yaml.get("outside") if isinstance(stack_yaml, dict) else None
    if not isinstance(outside, list) or not all(isinstance(app, str) for app in outside):
        return set(), []
    errors = ["%s: stack.yaml: outside: %s is the root" % (root, app) for app in outside if app == root]
    errors += ["%s: stack.yaml: outside: %s is not in the Service Mapping" % (root, app)
               for app in outside if app not in mapping]
    return set(outside), errors


def _lint_slices(services: list, mapping: dict):
    """Lint the slice of each service. Return the error lines and each slice's env_source."""
    errors, env_sources = [], {}
    for app in services:
        slice_dir = mapping[app]["slice_dir"]
        if not os.path.isdir(slice_dir):
            errors.append("%s: stack: no slice: %s does not exist" % (app, slice_dir))
            continue
        if not any(os.path.exists(os.path.join(slice_dir, name)) for name in ("stack.yaml", "compose.yml")):
            errors.append("%s: stack: no slice: %s has no stack.yaml or compose.yml" % (app, slice_dir))
            continue
        try:
            compose = _yaml_json(os.path.join(slice_dir, "compose.yml"))
            stack_yaml = _yaml_json(os.path.join(slice_dir, "stack.yaml"))
        except ValueError as error:  # expected: the error goes into the lint lines
            errors.append("%s: %s" % (app, error))
            continue
        errors += ["%s: %s" % (app, line) for line in lint(slice_dir, compose, stack_yaml, set(mapping))]
        env_source = stack_yaml.get("env_source") if isinstance(stack_yaml, dict) else None
        if isinstance(env_source, dict) and env_source.get("app") in mapping:
            env_sources[app] = env_source
    if len({source["app"] for source in env_sources.values()}) > 1:
        uses = ", ".join("%s uses %s" % (app, source["app"]) for app, source in sorted(env_sources.items()))
        errors.append("stack.yaml: env_source apps differ: one env repo per stack: %s" % uses)
    return errors, env_sources


def _list_repos(apps: list, mapping: dict):
    """List the trees of each app's repository. Return the entries and the error lines."""
    entries, errors = {}, []
    for app in apps:
        repo_path = mapping[app]["repo_path"]
        if not os.path.isabs(repo_path):  # git -C "" or a relative path would read the current folder
            errors.append("%s: repo: repo_path is not an absolute path: %r" % (app, repo_path))
            continue
        try:
            trees = list_trees(repo_path)
            common_dir = _git(repo_path, "rev-parse", "--path-format=absolute", "--git-common-dir").strip()
        except (subprocess.CalledProcessError, OSError):  # handled: appends a named error line
            errors.append("%s: repo: cannot list the trees of %s" % (app, repo_path))
            continue
        if not trees:
            errors.append("%s: repo: no trees in %s" % (app, repo_path))
            continue
        entries[app] = {"repo_path": repo_path, "common_dir": common_dir, "trees": trees}
    return entries, errors


def _parse_choices(choices: list, choosable: set) -> dict:
    wanted = {}
    for choice in choices:
        app, _, path = choice.partition("=")
        if not path:
            raise BadCall("--choose needs <app>=<tree path>, got %s" % choice)
        if app not in choosable:
            raise BadCall("no tree choice for %s in this stack" % app)
        wanted[app] = path
    return wanted


def _pick(app: str, trees: list, wanted):
    """The chosen tree path, or None when the person must choose."""
    if wanted is None:
        return trees[0]["path"] if len(trees) == 1 else None
    for tree in trees:
        if os.path.realpath(tree["path"]) == os.path.realpath(wanted):
            return tree["path"]
    raise BadCall("%s is not a tree of %s" % (wanted, app))


def _needs_approval(trees: list, chosen) -> bool:
    """Spec section 5: a tree off its default branch, or a service with more than one tree."""
    tree = next((tree for tree in trees if tree["path"] == chosen), None)
    return len(trees) > 1 or tree is None or tree["branch"] is None or tree["branch"] != tree["default_branch"]


def _choose_lines(app: str, trees: list) -> list:
    lines = ["choose %s" % app]
    for tree in trees:
        counts = ["?" if tree[key] is None else tree[key] for key in ("ahead", "behind")]
        lines.append("  %s\t%s\tahead %s\tbehind %s\t%s" % (
            tree["path"], tree["branch"] or "(detached)", counts[0], counts[1],
            "dirty" if tree["dirty"] else "clean"))
    return lines


def _default_tree(trees: list):
    """The path of the one tree on the origin/HEAD branch that is clean and at origin/<branch>, or None. The
    substitution table hash holds the env tree, its branch, and the values key set with its Vault paths, so a
    config change still asks the user (spec sections 5 and 8)."""
    fits = [tree["path"] for tree in trees if tree["branch"] is not None and tree["branch"] == tree["default_branch"]
            and not tree["dirty"] and tree["ahead"] == 0 and tree["behind"] == 0]
    return fits[0] if len(fits) == 1 else None


def _choose_trees(entries: dict, root: str, root_tree: str, choices: list, env_app: str):
    """Add chosen_tree and needs_approval to each entry. Return the new entries, the choose lines, and the note
    lines. The env repo's default tree needs no choice and no approval. Running services keep both."""
    wanted = _parse_choices(choices, set(entries) - {root})
    wanted[root] = root_tree
    chosen_entries, lines, notes = {}, [], []
    for app, entry in entries.items():
        trees = entry["trees"]
        default = _default_tree(trees) if app == env_app and app not in wanted else None
        chosen = default or _pick(app, trees, wanted.get(app))
        if chosen is None:
            lines += _choose_lines(app, trees)
        if default and len(trees) > 1:
            branch = next(tree["branch"] for tree in trees if tree["path"] == default)
            notes.append("stack-plan: %s: default tree %s: on %s, clean, at origin/%s" % (app, default, branch, branch))
        chosen_entries[app] = dict(entry, chosen_tree=chosen,
                                   needs_approval=not default and _needs_approval(trees, chosen))
    return chosen_entries, lines, notes


def _diff_line(env_tree: str, ref, values: str) -> str:
    """The summary line of `git diff --stat <ref> -- <values>`, or why there is none. Never fetches."""
    if not ref:
        return "no compare_ref"
    if str(ref).startswith("-"):  # a slice value must not reach git as an option
        return "ref missing"
    try:
        commit = _git(env_tree, "rev-parse", "--verify", "--quiet", "%s^{commit}" % ref).strip()
    except subprocess.CalledProcessError:  # handled: returns the named reason ref missing
        return "ref missing"
    try:
        stat = _git(env_tree, "diff", "--no-color", "--stat", commit, "--", values).strip()
    except subprocess.CalledProcessError:  # handled: returns the named reason diff failed
        return "diff failed"
    return stat.splitlines()[-1].strip() if stat else ""


def _compare_diff(env_tree: str, env_sources: dict) -> dict:
    """Map each slice's values template to its diff line against the slice's compare_ref."""
    return {source["values"]: _diff_line(env_tree, source.get("compare_ref"), source["values"])
            for source in env_sources.values() if isinstance(source.get("values"), str)}


def _drift(app: str, root: str, contracts: dict) -> dict:
    """Stored values only. The report compares them with HEAD."""
    items = contracts.get(root, {}).get("sections", {}).get("depends_on", {}).get("items") or []
    mapped = next((item.get("mapped_commit") for item in items if item.get("app") == app), None)
    return {"mapped_commit": mapped, "verified_commit": contracts.get(app, {}).get("verified_commit")}


def _edges(graph: dict, contracts: dict) -> list:
    """Edges between stack services are real. A call to an app outside the stack is a stub. A call from a mapped app
    outside the stack into it is outside: no scenario can run it, so it only makes the stamp scope partial (R145)."""
    services = set(graph["services"])
    stubs = sorted({(service, callee) for service in services
                    for callee in _called_apps(contracts.get(service, {})) if callee not in services})
    outside = sorted({(caller, callee) for caller, contract in contracts.items() if caller not in services
                      for callee in _called_apps(contract) if callee in services})
    return ([{"from": caller, "to": callee, "class": "real"} for caller, callee in graph["edges"]]
            + [{"from": caller, "to": callee, "class": "stub"} for caller, callee in stubs]
            + [{"from": caller, "to": callee, "class": "outside"} for caller, callee in outside])


def plan_stack(org: str, root: str, root_tree: str, depth: int, work_dir: str, choices: list):
    """Return (exit code, stdout lines). Exit 0 writes plan.json. Raises BadCall for exit 2, also instead of writing
    over the plan of a stack that is up."""
    mapping, contracts = _read_inputs(work_dir)
    outside, errors = _outside_apps(root, mapping)
    if errors:
        return 1, errors
    graph = walk(root, contracts, depth, outside)
    errors, env_sources = _lint_slices(graph["services"], mapping)
    if errors:
        return 1, errors
    env_app = next(iter(env_sources.values()))["app"]
    apps = graph["services"] + ([] if env_app in graph["services"] else [env_app])
    entries, errors = _list_repos(apps, mapping)
    if errors:
        return 1, errors
    entries, choose_lines, note_lines = _choose_trees(entries, root, root_tree, choices,
                                                     None if env_app in graph["services"] else env_app)
    if choose_lines:
        return 4, choose_lines
    services = {app: dict(entries[app], slice_dir=mapping[app]["slice_dir"], drift=_drift(app, root, contracts))
                for app in graph["services"]}
    env_repo = dict(entries[env_app], app=env_app,
                    compare_diff=_compare_diff(entries[env_app]["chosen_tree"], env_sources))
    sid = stack_id(root, entries[root]["chosen_tree"])
    try:
        old_plan = load_json(state_dir(sid) / "plan.json", {})
    except ValueError as error:  # expected: an unreadable plan is not up, so the new plan replaces it, and stderr says so
        print("stack_plan: replaced the unreadable plan.json of stack %s: %s" % (sid, error), file=sys.stderr)
        old_plan = {}
    if isinstance(old_plan, dict) and old_plan.get("status") == "up":  # ruling R149
        raise BadCall("stack %s is up: run stack-up.sh %s --down first" % (sid, sid))
    plan = {"stack_id": sid, "status": "planned", "org": org, "root": root, "depth": depth,
            "services": services, "env_repo": env_repo, "edges": _edges(graph, contracts),
            "unreadable_contracts": _unreadable_contracts(work_dir)}
    write_json_atomic(state_dir(sid) / "plan.json", plan)
    return 0, note_lines + [sid]


def main(argv: list) -> int:
    if len(argv) < 5 or not argv[3].isdigit():
        print(USAGE, file=sys.stderr)
        return 2
    org, root, root_tree, depth, work_dir = argv[:5]
    try:
        code, lines = plan_stack(org, root, root_tree, int(depth), work_dir, argv[5:])
    except BadCall as error:  # expected: printed to stderr, exit 2
        print("stack-plan: %s" % error, file=sys.stderr)
        return 2
    for line in lines:
        print(line)
    return code


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
