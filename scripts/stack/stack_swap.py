#!/usr/bin/env python3
"""The swap step (spec section 7, ruling R53): each rendered key whose chosen stack.yaml entry is swap gets its
local value. `plan` runs on the host on plan.json, keys.json, and the slices, which hold no rendered value. `apply`
runs in the tools container on the render volume. Standard library only. A rendered value can be a secret, so no
line that leaves this module holds one: an error line names the app, the group, the key path, and the reason."""
from __future__ import annotations

import json
import os
import shlex
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from stack_compose import cdn_bucket, recorder_ports, service_env  # noqa: E402
from stack_gate import ENV_GROUP, _verb_of, ranked_entries  # noqa: E402
from stack_render import SAFE_NAME, _text  # noqa: E402
from stack_state import STACK_ID, load_json, state_dir, write_json_atomic  # noqa: E402
from stack_table import WSTACK_VARIABLE, BadCall, _load_object, _read_slice  # noqa: E402

USAGE = """usage: stack_swap.py plan <stack id>
       stack_swap.py apply <render dir> <swaps.json>"""
VAULT_NAME = "[vault:"
SET_LEAF = "setpath(env(P); env(V))"  # the path and the value come through env, never in the expression text


def swap_plan(plan: dict, keys: dict, slices: dict, ports: dict) -> dict:
    """{"swaps": {app: [{"group", "path", "value"}]}, "errors": [line]} for each app of the plan: one swap per key
    whose chosen stack.yaml entry is swap. group is the file group or env. ${WSTACK_*} in a string value expands
    from that app's service_env. A value of another JSON type stays as it is."""
    swaps, errors, cdn = {}, [], bool(cdn_bucket(slices))
    for app in sorted(plan.get("services") or {}):
        app_keys, variables = keys.get(app) or {}, service_env(plan, app, ports, cdn)
        stack_keys = ((slices.get(app) or {}).get("stack") or {}).get("keys") or {}
        groups = list((app_keys.get("files") or {}).items()) + [(ENV_GROUP, app_keys.get(ENV_GROUP) or {})]
        app_swaps = []
        for group, path in [(group, path) for group, paths in groups for path in paths or {}]:
            ranked = ranked_entries(stack_keys, group, path)
            if not ranked or _verb_of(ranked[0][2]) != "swap":
                continue
            value, label = ranked[0][2]["swap"], f"{app}: {group}: {path}"
            names = WSTACK_VARIABLE.findall(value) if isinstance(value, str) else []
            unknown = sorted({name for name in names if name not in variables})
            if VAULT_NAME in group or VAULT_NAME in path:  # the redacted name cannot locate the real key
                errors = errors + [f"{label}: a swapped key name holds a Vault value"]
            elif unknown:
                errors = errors + [f"{label}: unknown variable {name}" for name in unknown]
            else:
                expanded = WSTACK_VARIABLE.sub(lambda match: variables[match.group(1)], value) if names else value
                app_swaps = app_swaps + [{"group": group, "path": path, "value": expanded}]
        swaps = {**swaps, app: app_swaps} if app_swaps else swaps
    return {"swaps": swaps, "errors": errors}


def _leaf_segments(node, segments: tuple = ()) -> list:
    """The segment tuple of each leaf, in the order of stack_tpl._leaf_paths: map keys, and list indexes as ints."""
    if isinstance(node, dict) and node:
        return [leaf for key, child in node.items() for leaf in _leaf_segments(child, segments + (key,))]
    if isinstance(node, list) and node:
        return [leaf for index, child in enumerate(node) for leaf in _leaf_segments(child, segments + (index,))]
    return [segments]


def _joined(segments) -> str:
    """The keys.json key path of one segment tuple: map keys join with ., a list index is [<i>]."""
    text = ""
    for segment in segments:
        text = f"{text}[{segment}]" if isinstance(segment, int) else (f"{text}.{segment}" if text else str(segment))
    return text


def _with_leaf(node, segments: tuple, value):
    """A copy of node with the leaf at segments set to value."""
    if not segments:
        return value
    head, rest = segments[0], segments[1:]
    if isinstance(node, list):
        return node[:head] + [_with_leaf(node[head], rest, value)] + node[head + 1:]
    return {**node, head: _with_leaf(node[head], rest, value)}


def _write(path: str, data: bytes) -> None:
    """Write in place, so the file keeps its mode and owner."""
    with open(path, "wb") as handle:
        handle.write(data)


def _swap_file(file_path: str, data_key: str, path: str, value):
    """Set one key of a rendered file. Return None, or the reason it failed. A key path equal to the data key with
    no leaf of that path is the whole file: a Secret, or a ConfigMap file that is not a non-empty map or list."""
    with open(file_path, "rb") as handle:
        content = handle.read()
    try:
        parsed = (json.loads(content), True)
    except ValueError:  # expected: not JSON, so yq reads it as YAML
        read = subprocess.run(["yq", "-o=json", file_path], capture_output=True)
        parsed = (json.loads(read.stdout or b"null"), False) if read.returncode == 0 else None
    matches = [segments for segments in _leaf_segments(parsed[0]) if _joined(segments) == path] if parsed else []
    if path == data_key and not matches:
        _write(file_path, _text(value).encode("utf-8"))
        return None
    if parsed is None:
        return "the rendered file is not JSON or YAML"
    if len(matches) != 1:
        return "ambiguous key path" if matches else "key not in the rendered file"
    data, is_json = parsed
    if is_json:
        _write(file_path, json.dumps(_with_leaf(data, matches[0], value), indent=2, ensure_ascii=False).encode())
        return None
    leaf_env = dict(os.environ, P=json.dumps(list(matches[0])), V=json.dumps(value))
    # never yq -i: it writes the whole file to its temp folder first, outside the volume
    written = subprocess.run(["yq", SET_LEAF, file_path], env=leaf_env, capture_output=True)
    if written.returncode != 0:
        return "yq cannot write the rendered file"
    _write(file_path, written.stdout)
    return None


def _swap_env(env_path: str, name: str, value):
    """Replace the line export <name>=... of the render's env file. Return None, or the reason it failed."""
    with open(env_path, encoding="utf-8") as handle:
        words = shlex.split(handle.read())
    pairs = [word.partition("=") for word in words[1::2]]
    if words[0::2] != ["export"] * len(pairs) or not all(equals for _name, equals, _value in pairs):
        return "the env file is not in the render format"
    env = {env_name: env_value for env_name, _equals, env_value in pairs}
    if name not in env:
        return "key not in the rendered file"
    swapped = {**env, name: _text(value)}  # the line format of stack_render._write_app
    _write(env_path, "".join(f"export {key}={shlex.quote(text)}\n" for key, text in swapped.items()).encode("utf-8"))
    return None


def _plain_name(part: str) -> bool:
    return bool(SAFE_NAME.fullmatch(part)) and part not in (".", "..")


def _swap_reason(render_dir: str, app: str, swap: dict):
    """Apply one swap. Return None, or the reason it failed. A reason never holds a value."""
    group, path, value = swap["group"], swap["path"], swap["value"]
    parts = [] if group == ENV_GROUP else group.split("/")
    if not _plain_name(app) or (parts and (len(parts) != 2 or not all(map(_plain_name, parts)))):
        return "not a plain file name"
    if not parts:
        return _swap_env(os.path.join(render_dir, app, "env"), path, value)
    file_path = os.path.join(render_dir, app, "files", *parts)
    if not os.path.isfile(file_path):
        return "no rendered file"
    return _swap_file(file_path, parts[1], path, value)


def apply_swaps(render_dir: str, swaps: dict) -> list:
    """Write each swap into /render/<app>/files/<name>/<key> or /render/<app>/env. Return the error lines.
    A second run gives the same files."""
    errors = []
    for app, app_swaps in sorted(swaps.items()):
        for swap in app_swaps:
            try:
                reason = _swap_reason(render_dir, app, swap)
            except (OSError, ValueError):  # handled: the message can quote a rendered value, so only a fixed reason leaves
                reason = "cannot read or write the rendered file"
            errors = errors + ([f"{app}: {swap['group']}: {swap['path']}: {reason}"] if reason else [])
    return errors


def _plan(stack_id: str) -> int:
    if not STACK_ID.fullmatch(stack_id):
        raise BadCall(f"bad stack id: {stack_id}")
    folder = str(state_dir(stack_id))
    plan = _load_object(os.path.join(folder, "plan.json"), "stack-plan.sh")
    keys = _load_object(os.path.join(folder, "keys.json"), f"stack-render.sh {stack_id}")
    slices = {app: _read_slice(service) for app, service in sorted((plan.get("services") or {}).items())}
    result = swap_plan(plan, keys, slices, recorder_ports(plan.get("edges") or [], slices))
    swaps_path = os.path.join(folder, "swaps.json")
    if result["errors"]:
        if os.path.exists(swaps_path):
            os.unlink(swaps_path)  # an old plan must not reach apply
        print("\n".join(result["errors"]))
        return 3
    write_json_atomic(swaps_path, result["swaps"])
    count = sum(len(app_swaps) for app_swaps in result["swaps"].values())
    print(f"stack-swap: planned {count} swaps for {len(result['swaps'])} services into {swaps_path}")
    return 0


def _apply(render_dir: str, swaps_path: str) -> int:
    try:
        swaps = load_json(swaps_path, None)
        errors = apply_swaps(render_dir, swaps)
    except Exception:  # expected: a traceback can quote a rendered value, so only a fixed line leaves
        print("stack-swap: apply failed")
        return 1
    if errors:
        print("\n".join(errors))
        return 1
    print(f"stack-swap: applied {sum(len(app_swaps) for app_swaps in swaps.values())} swaps")
    return 0


def main(argv: list) -> int:
    try:
        if len(argv) == 2 and argv[0] == "plan":
            return _plan(argv[1])
        if len(argv) == 3 and argv[0] == "apply":
            return _apply(argv[1], argv[2])
    except (BadCall, ValueError) as error:  # handled: prints the error and returns 2
        print(f"stack-swap: {error}", file=sys.stderr)
        return 2
    print(USAGE, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
