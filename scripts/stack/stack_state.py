#!/usr/bin/env python3
"""Stack state: ids, state folders, and the branch index under ~/.wstack/stacks."""
from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import sys
import tempfile
from pathlib import Path

USAGE = """usage: stack_state.py <command> [args]
  stack-id <root_app> <tree_path>
  state-dir <stack_id>
  index-add <common_dir> <stack_id> <branch>
  index-remove <stack_id>
  index-stacks-for <common_dir> <branch>
  forget <stack_id>
  tree-record-name <tree_path>"""


# The one stack id rule. guard.sh and the shell scripts repeat this pattern as a literal.
STACK_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]*")


def stacks_root() -> Path:
    return Path(os.environ["HOME"]) / ".wstack" / "stacks"


def _sha1_hex(text: str) -> str:
    return hashlib.sha1(text.encode("utf-8")).hexdigest()


def stack_id(root_app: str, tree_path: str) -> str:
    return f"{root_app}-{_sha1_hex(tree_path)[:8]}"


def state_dir(stack_id: str) -> Path:
    if not STACK_ID.fullmatch(stack_id):
        raise ValueError(f"bad stack id: {stack_id}")
    return stacks_root() / stack_id


def tree_record_name(tree_path: str) -> str:
    return f"tree-{_sha1_hex(tree_path)}"


def load_json(path, default):
    try:
        with open(path, encoding="utf-8") as handle:
            return json.load(handle)
    except FileNotFoundError:  # expected: a missing file gives the documented default
        return default


def write_json_atomic(path, data) -> None:
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temp_name = tempfile.mkstemp(dir=str(path.parent), prefix=path.name + ".")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(data, handle, indent=2, sort_keys=True)
        os.replace(temp_name, path)
    except BaseException:  # expected: cleanup, then it re-raises
        if os.path.exists(temp_name):
            os.unlink(temp_name)
        raise


def _index_path() -> Path:
    return stacks_root() / "index.json"


def index_add(common_dir: str, stack_id: str, branch: str) -> None:
    index = load_json(_index_path(), {})
    index.setdefault(common_dir, {})[stack_id] = branch
    write_json_atomic(_index_path(), index)


def index_remove(stack_id: str) -> None:
    index = load_json(_index_path(), {})
    kept = {
        common_dir: {sid: branch for sid, branch in stacks.items() if sid != stack_id}
        for common_dir, stacks in index.items()
    }
    write_json_atomic(_index_path(), {cd: s for cd, s in kept.items() if s})


def index_stacks_for(common_dir: str, branch: str) -> list[str]:
    stacks = load_json(_index_path(), {}).get(common_dir, {})
    return sorted(sid for sid, stack_branch in stacks.items() if stack_branch == branch)


def forget(stack_id: str) -> None:
    """Delete the state folder of a stack (ruling R136): the id must pass the STACK_ID rule, and the folder must sit
    directly under stacks_root()."""
    folder = state_dir(stack_id).resolve()
    if folder.parent != stacks_root().resolve():
        raise ValueError(f"not directly under the stacks folder: {folder}")
    if folder.exists():
        shutil.rmtree(folder)


def main(argv: list[str]) -> int:
    commands = {
        "stack-id": (2, lambda a: print(stack_id(*a))),
        "state-dir": (1, lambda a: print(state_dir(*a))),
        "index-add": (3, lambda a: index_add(*a)),
        "index-remove": (1, lambda a: index_remove(*a)),
        "index-stacks-for": (2, lambda a: [print(sid) for sid in index_stacks_for(*a)]),
        "forget": (1, lambda a: forget(*a)),
        "tree-record-name": (1, lambda a: print(tree_record_name(*a))),
    }
    command, args = (argv[0], argv[1:]) if argv else ("", [])
    if command not in commands or len(args) != commands[command][0]:
        print(USAGE, file=sys.stderr)
        return 2
    try:
        commands[command][1](args)
    except ValueError as error:  # expected: printed to stderr, exit 2
        print(f"stack_state: {error}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
