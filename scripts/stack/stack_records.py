#!/usr/bin/env python3
"""Tree approval records (spec section 5): write one, and list the trees without a valid one."""
from __future__ import annotations

import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from stack_state import load_json, state_dir, tree_record_name  # noqa: E402
from stack_trees import _git  # noqa: E402

USAGE = "usage: stack_records.py confirm <stack_id> <tree_path> [<task_id> <task_dir>]"
STACK_ID_PATTERN = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_.-]*")
TASK_ENDED_STATUSES = ("delivered", "cancelled")


class BadCall(Exception):
    """A wrong argument or a tree that cannot be approved. The caller exits 2."""


def _approval_entries(plan: dict) -> list:
    """Each service entry, then the env repo entry. All have trees, chosen_tree, and needs_approval."""
    entries = list((plan.get("services") or {}).values())
    return entries + ([plan["env_repo"]] if plan.get("env_repo") else [])


def _head(tree_path: str):
    """(branch, sha) of the tree. The branch is None on a detached HEAD. Both are None if git fails."""
    try:
        sha = _git(tree_path, "rev-parse", "--verify", "HEAD").strip()
    except (subprocess.CalledProcessError, OSError):
        return None, None
    try:
        branch = _git(tree_path, "symbolic-ref", "--short", "-q", "HEAD").strip()
    except subprocess.CalledProcessError:
        branch = ""
    return branch or None, sha


def _read_record(path):
    """[tree path, branch, sha, scope] from a record file, or None when it is missing or malformed."""
    try:
        with open(path, encoding="utf-8") as handle:
            fields = handle.read().rstrip("\n").split("\t")
    except (OSError, ValueError):
        return None
    return fields if len(fields) == 4 else None


def _task_status(task_dir: str):
    """The status in <task dir>/spec.md frontmatter, read as fm_get reads it. None without spec.md."""
    try:
        with open(os.path.join(task_dir, "spec.md"), encoding="utf-8", errors="replace") as handle:
            lines = handle.read().splitlines()
    except OSError:
        return None
    if not lines or lines[0].rstrip("\r") != "---":
        return ""
    for line in lines[1:]:
        line = line.rstrip("\r")
        if line == "---":
            break
        if line.startswith("status:"):
            return line[len("status:"):].strip().strip("\"'")
    return ""


def _is_ancestor(tree_path: str, sha: str) -> bool:
    result = subprocess.run(["git", "-C", tree_path, "merge-base", "--is-ancestor", sha, "HEAD"],
                            capture_output=True)
    return result.returncode == 0


def _record_problem(record: list, task_id, task_dir):
    """The reason a record of the chosen tree is not valid, or None when it is valid."""
    tree, branch, sha, scope = record
    head_branch, head_sha = _head(tree)
    if scope == "commit":
        if head_branch != branch:
            return "branch changed"
        return None if head_sha == sha else "new commit"
    kind, _, rest = scope.partition(":")
    record_task_id, _, record_task_dir = rest.partition(":")
    if kind != "task" or task_id is None or task_dir is None or record_task_id != task_id \
            or os.path.realpath(record_task_dir) != os.path.realpath(task_dir):
        return "missing"  # a task approval never leaks outside its task
    status = _task_status(record_task_dir)
    if status is None or status in TASK_ENDED_STATUSES:
        return "task ended"
    if head_branch != branch:
        return "branch changed"
    return None if _is_ancestor(tree, sha) else "not a fast forward"


def missing_trees(plan: dict, task_id=None, task_dir=None) -> list:
    """(tree path, reason) for each chosen tree that needs a record and has no valid one."""
    confirmed = state_dir(plan["stack_id"]) / "confirmed"
    missing = []
    for entry in _approval_entries(plan):
        if not entry.get("needs_approval"):
            continue
        tree = entry["chosen_tree"]
        record = _read_record(confirmed / tree_record_name(tree))
        if record is None or record[0] != tree:
            # shortcut: only trees still listed in plan.json count as other trees of the app.
            others = {item["path"] for item in entry.get("trees") or []} - {tree}
            changed = any((confirmed / tree_record_name(other)).exists() for other in others)
            missing.append((tree, "tree changed" if changed else "missing"))
            continue
        reason = _record_problem(record, task_id, task_dir)
        if reason:
            missing.append((tree, reason))
    return missing


def _check_task(task_id: str, task_dir: str) -> None:
    if not task_id or any(char in task_id for char in ":\t\n"):
        raise BadCall("the task id must be set and have no colon, tab, or new line: %r" % task_id)
    if "\t" in task_dir or "\n" in task_dir or not os.path.isdir(task_dir):
        raise BadCall("the task dir is not a folder: %s" % task_dir)


def confirm_tree(stack_id: str, tree_path: str, task_id=None, task_dir=None) -> None:
    """Write confirmed/tree-<sha1 of tree path> with the tree's own branch and HEAD sha."""
    if not STACK_ID_PATTERN.fullmatch(stack_id):
        raise BadCall("not a stack id: %s" % stack_id)
    plan = load_json(state_dir(stack_id) / "plan.json", None)
    if not isinstance(plan, dict):
        raise BadCall("no plan.json for stack %s" % stack_id)
    if tree_path not in {entry.get("chosen_tree") for entry in _approval_entries(plan)}:
        raise BadCall("%s is not a chosen tree in the plan of stack %s" % (tree_path, stack_id))
    if task_id is not None:
        _check_task(task_id, task_dir)
    branch, sha = _head(tree_path)
    if sha is None:
        raise BadCall("cannot read HEAD of %s" % tree_path)
    if branch is None:
        raise BadCall("%s has a detached HEAD: switch to a branch, then approve again" % tree_path)
    scope = "commit" if task_id is None else "task:%s:%s" % (task_id, os.path.abspath(task_dir))
    record = state_dir(stack_id) / "confirmed" / tree_record_name(tree_path)
    record.parent.mkdir(parents=True, exist_ok=True)
    record.write_text("\t".join([tree_path, branch, sha, scope]) + "\n", encoding="utf-8")


def main(argv: list) -> int:
    if not argv or argv[0] != "confirm" or len(argv) not in (3, 5):
        print(USAGE, file=sys.stderr)
        return 2
    try:
        confirm_tree(*argv[1:])
    except BadCall as error:
        print("stack-confirm-tree: %s" % error, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
