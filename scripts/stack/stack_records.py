"""Approval records: the trees without a valid record (spec section 5), and the approved substitution tables
(spec section 8).

Only scripts/stack-confirm-tree.sh and scripts/stack-confirm-subs.sh write a record, because the guard asks
before they run. This module has no write path.

usage: stack_records.py subs-approved <stack id> <sha256>  (exit 0 approved, 1 not approved, 2 bad call)
       stack_records.py missing-trees <stack id> [--task <task id> --task-dir <dir>]
         (one '<tree path>: <reason>' line per missing record; exit 0 none, 1 some, 2 bad call)
"""
from __future__ import annotations

import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from stack_state import STACK_ID, load_json, state_dir, tree_record_name  # noqa: E402
from stack_trees import _git  # noqa: E402

TASK_ENDED_STATUSES = ("delivered", "cancelled")
SHA256 = re.compile(r"[0-9a-f]{64}")


def _approval_entries(plan: dict) -> list:
    """Each service entry, then the env repo entry. All have trees, chosen_tree, and needs_approval."""
    entries = list((plan.get("services") or {}).values())
    return entries + ([plan["env_repo"]] if plan.get("env_repo") else [])


def _head(tree_path: str):
    """(branch, sha) of the tree. The branch is None on a detached HEAD. Both are None if git fails."""
    try:
        sha = _git(tree_path, "rev-parse", "--verify", "HEAD").strip()
    except (subprocess.CalledProcessError, OSError):  # expected: a tree that git cannot read has no head
        return None, None
    try:
        branch = _git(tree_path, "symbolic-ref", "--short", "-q", "HEAD").strip()
    except subprocess.CalledProcessError:  # expected: a detached HEAD has no branch
        branch = ""
    return branch or None, sha


def _read_record(path):
    """[tree path, branch, sha, scope] from a record file, or None when it is missing or malformed."""
    try:
        with open(path, encoding="utf-8") as handle:
            fields = handle.read().rstrip("\n").split("\t")
    except (OSError, ValueError):  # expected: a missing or malformed record is none
        return None
    return fields if len(fields) == 4 else None


def _task_status(task_dir: str):
    """The status in <task dir>/spec.md frontmatter, read as fm_get reads it. None without spec.md."""
    try:
        with open(os.path.join(task_dir, "spec.md"), encoding="utf-8", errors="replace") as handle:
            lines = handle.read().splitlines()
    except FileNotFoundError:  # expected: no spec.md means no status, as documented above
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
    if kind != "task" or task_id is None or record_task_id != task_id:
        return "missing"  # a task approval never leaks outside its task
    if task_dir is None:
        return "task ended"  # no task folder means the task ended
    if os.path.realpath(record_task_dir) != os.path.realpath(task_dir):
        return "missing"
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


def subs_approved(stack_id: str, sha: str) -> bool:
    """True when the user approved the table with this sha256: confirmed/subs-<sha> is a regular file.
    The sha must be lower case, because macOS file names ignore case."""
    return bool(SHA256.fullmatch(sha)) and (state_dir(stack_id) / "confirmed" / f"subs-{sha}").is_file()


def main(argv: list) -> int:
    if len(argv) == 3 and argv[0] == "subs-approved":
        return 0 if subs_approved(argv[1], argv[2]) else 1
    flags = argv[2:]
    task_flags = len(flags) == 4 and flags[0] == "--task" and flags[2] == "--task-dir"
    if len(argv) < 2 or argv[0] != "missing-trees" or (flags and not task_flags):
        print(__doc__.split("usage: ", 1)[1].strip(), file=sys.stderr)
        return 2
    plan = load_json(state_dir(argv[1]) / "plan.json", None) if STACK_ID.fullmatch(argv[1]) else None
    if not isinstance(plan, dict):
        print(f"stack_records: no plan.json for stack {argv[1]}", file=sys.stderr)
        return 2
    missing = missing_trees(plan, *flags[1::2])  # stack-up.sh prints these lines and exits 3 (ruling R59)
    for tree, reason in missing:
        print(f"{tree}: {reason}")
    return 1 if missing else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
