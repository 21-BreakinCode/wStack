#!/usr/bin/env python3
"""List the trees (main checkout and worktrees) of one repository."""
from __future__ import annotations

import json
import subprocess
import sys

USAGE = "usage: stack_trees.py <repo_path>"


def _git(path: str, *args: str) -> str:
    """Run git in path. Raise CalledProcessError on a non-zero exit."""
    result = subprocess.run(
        ["git", "-C", path, *args],
        check=True, capture_output=True, text=True,
    )
    return result.stdout


def _default_branch(path: str):
    try:
        ref = _git(path, "symbolic-ref", "--short", "refs/remotes/origin/HEAD").strip()
    except subprocess.CalledProcessError:  # expected: no origin/HEAD is normal
        return None
    return ref[len("origin/"):] if ref.startswith("origin/") else ref


def _ahead_behind(path: str, default_branch, branch):
    if default_branch is None or branch is None:
        return None, None
    try:
        counts = _git(path, "rev-list", "--left-right", "--count",
                      f"origin/{default_branch}...HEAD").split()
    except subprocess.CalledProcessError:  # expected: no origin branch means no ahead or behind counts
        return None, None
    behind, ahead = int(counts[0]), int(counts[1])
    return ahead, behind


def _parse_worktrees(porcelain: str) -> list:
    """Return one dict per live, non-bare worktree block."""
    entries = []
    for block in porcelain.strip().split("\n\n"):
        fields = {}
        for line in block.splitlines():
            key, _, value = line.partition(" ")
            fields[key] = value
        if "worktree" not in fields or "bare" in fields or "prunable" in fields:
            continue
        branch_ref = fields.get("branch")
        branch = branch_ref[len("refs/heads/"):] if branch_ref else None
        entries.append({"path": fields["worktree"], "sha": fields.get("HEAD"), "branch": branch})
    return entries


def list_trees(repo_path: str) -> list:
    entries = _parse_worktrees(_git(repo_path, "worktree", "list", "--porcelain"))
    trees = []
    for entry in entries:
        default_branch = _default_branch(entry["path"])
        ahead, behind = _ahead_behind(entry["path"], default_branch, entry["branch"])
        dirty = bool(_git(entry["path"], "status", "--porcelain").strip())
        trees.append({**entry, "default_branch": default_branch,
                      "ahead": ahead, "behind": behind, "dirty": dirty})
    return trees


def main(argv: list) -> int:
    if len(argv) != 1:
        print(USAGE, file=sys.stderr)
        return 2
    try:
        trees = list_trees(argv[0])
    except (subprocess.CalledProcessError, OSError) as error:  # handled: prints the reason and returns 2
        detail = getattr(error, "stderr", None) or str(error)
        print(f"stack_trees: not a git repository or git failed: {argv[0]}: {detail.strip()}",
              file=sys.stderr)
        return 2
    print(json.dumps(trees))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
