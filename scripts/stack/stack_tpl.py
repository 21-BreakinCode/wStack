"""Pure parts of the stack render: the static scan of a values template, the function rename,
and the key list of rendered manifests. Standard library only. Never holds a secret value."""
from __future__ import annotations

import base64
import binascii
import re

ACTION = re.compile(r"\{\{(?P<left>- )?(?P<body>.*?)(?P<right> -)?\}\}", re.S)
# no backslash in the path: Go reads an escape such as \x2f as another character than the text shows
WITH_SECRET = re.compile(r'with secret \(print "(?P<path>[^"\\]+)"\)')
# a field at any depth of nested maps, by its dotted name, such as mongo.uri
DATA_FIELD = re.compile(r"\.Data\.data\.(?P<field>[A-Za-z0-9_]+(?:\.[A-Za-z0-9_]+)*)")
RANGE_FIELD = re.compile(r"range \.Data\.data\.(?P<field>[A-Za-z0-9_]+(?:\.[A-Za-z0-9_]+)*)")
LIST_SUFFIX = "[]"  # a field read by RANGE_FIELD: the seed gives it a list
VAULT_MARKER_PREFIX = "vault:"
BLOCK_KEYWORDS = {"if", "range", "with", "define", "block"}


def static_values(tpl_text: str) -> tuple[str, list[tuple[str, list[str]]], list[str]]:
    """Return (values text with vault markers, [(vault path, fields)], unsupported actions).

    Supported actions: with secret (print "P"), .Data.data.F (also piped, as .Data.data.F | f), range .Data.data.F with . inside it (the field is
    listed as F[] and the range renders one item), and end. Other actions stay in the text and are listed by
    their first word."""
    out_parts: list[str] = []
    fields_by_path: dict[str, list[str]] = {}
    unsupported: list[str] = []
    open_path = None
    range_field = None  # the field of an open range .Data.data.F inside the open with secret block
    unsupported_block_depth = 0  # open if, range, or other blocks, so their end is not flagged twice
    cursor = 0
    trim_next = False

    def note_unsupported(action_name: str) -> None:
        if action_name not in unsupported:
            unsupported.append(action_name)

    for action in ACTION.finditer(tpl_text):
        text_before = tpl_text[cursor:action.start()]
        if trim_next:
            text_before = text_before.lstrip()
        if action.group("left"):
            text_before = text_before.rstrip()
        out_parts.append(text_before)
        cursor = action.end()
        trim_next = bool(action.group("right"))

        body = action.group("body").strip()
        with_secret = WITH_SECRET.fullmatch(body)
        # a read piped into functions, such as .Data.data.F | b64enc, is a read of F; the marker drops the pipe
        data_field = DATA_FIELD.fullmatch(body.split("|", 1)[0].strip())
        range_read = RANGE_FIELD.fullmatch(body)
        if range_read and open_path is not None and range_field is None:
            range_field = range_read.group("field")
            if range_field + LIST_SUFFIX not in fields_by_path[open_path]:
                fields_by_path[open_path].append(range_field + LIST_SUFFIX)
        elif body == "." and range_field is not None:
            out_parts.append(f"{VAULT_MARKER_PREFIX}{open_path}#{range_field}")
        elif body == "end" and range_field is not None:
            range_field = None
        elif with_secret and open_path is None:
            open_path = with_secret.group("path")
            fields_by_path.setdefault(open_path, [])
        elif data_field and open_path is not None and range_field is None:
            field = data_field.group("field")
            if field not in fields_by_path[open_path]:
                fields_by_path[open_path].append(field)
            out_parts.append(f"{VAULT_MARKER_PREFIX}{open_path}#{field}")
        elif body == "end" and open_path is not None:
            open_path = None
        elif body == "end" and unsupported_block_depth > 0:
            unsupported_block_depth -= 1
            out_parts.append(action.group(0))
        else:
            first_word = body.split()[0] if body else ""
            if first_word in BLOCK_KEYWORDS:
                unsupported_block_depth += 1
            note_unsupported(first_word)
            out_parts.append(action.group(0))
    tail = tpl_text[cursor:]
    out_parts.append(tail.lstrip() if trim_next else tail)
    if open_path is not None:
        note_unsupported("with (unclosed)")
    return "".join(out_parts), list(fields_by_path.items()), unsupported


def apply_render_map(tpl_text: str, functions: dict) -> str:
    """Rename deploy-tool functions to consul-template names, whole words inside actions only."""
    if not functions:
        return tpl_text
    function_word = re.compile(r"(?<![\w.$])(" + "|".join(map(re.escape, functions)) + r")(?!\w)")

    def rename_in_action(action: re.Match) -> str:
        return function_word.sub(lambda word: functions[word.group(1)], action.group(0))

    return ACTION.sub(rename_in_action, tpl_text)


def _leaf_paths(node, prefix: str):
    if isinstance(node, dict) and node:
        for key, child in node.items():
            yield from _leaf_paths(child, f"{prefix}.{key}" if prefix else str(key))
    elif isinstance(node, list) and node:
        for index, child in enumerate(node):
            yield from _leaf_paths(child, f"{prefix}[{index}]")
    else:
        yield prefix, node


def _key_entry(value) -> dict:
    is_vault = isinstance(value, str) and value.startswith(VAULT_MARKER_PREFIX)
    return {"source": "vault" if is_vault else "literal", "ref": value if is_vault else None, "markers": []}


def _file_keys(content, fallback_key: str, key_entry) -> dict:
    if isinstance(content, (dict, list)) and content:
        return {path: key_entry(value, path) for path, value in _leaf_paths(content, "")}
    return {fallback_key: key_entry(content, fallback_key)}


def _decode_secret_value(encoded) -> str:
    try:
        return base64.b64decode(str(encoded), validate=True).decode("utf-8")
    except (binascii.Error, UnicodeDecodeError):  # expected: a value that is not base64 is kept as it is
        return str(encoded)


def flatten_manifests(manifests: list[dict], key_entry=None, resolved_env=None) -> dict:
    """Return {"files": ..., "env": ...} for one service, in the keys.json shape.

    ConfigMap data entries must already be parsed (see manifests_to_json.sh). key_entry(value, key path)
    builds each entry. The default reads the vault marker that the static scan puts in the value.
    resolved_env gives the value of an env var with valueFrom, by name (stack_render._rendered_files)."""
    key_entry = key_entry or (lambda value, key_path: _key_entry(value))
    files: dict = {}
    env: dict = {}
    for manifest in manifests:
        if not isinstance(manifest, dict):
            continue
        kind = manifest.get("kind")
        name = (manifest.get("metadata") or {}).get("name")
        if kind == "ConfigMap":
            for data_key, content in (manifest.get("data") or {}).items():
                files[f"{name}/{data_key}"] = _file_keys(content, data_key, key_entry)
        elif kind == "Secret":
            for secret_key, encoded in (manifest.get("data") or {}).items():
                content = encoded if isinstance(encoded, (dict, list)) else _decode_secret_value(encoded)
                files[f"{name}/{secret_key}"] = _file_keys(content, secret_key, key_entry)
            for secret_key, content in (manifest.get("stringData") or {}).items():
                files[f"{name}/{secret_key}"] = _file_keys(content, secret_key, key_entry)
        for container in pod_spec(manifest).get("containers") or []:
            for env_var in container.get("env") or []:
                value = env_var["value"] if "value" in env_var else (resolved_env or {}).get(env_var["name"])
                env[env_var["name"]] = key_entry(value, env_var["name"])
    return {"files": files, "env": env}


def pod_spec(manifest: dict) -> dict:
    """The pod spec of a workload manifest: a Deployment, StatefulSet, DaemonSet, Job, or CronJob. {} otherwise."""
    spec = manifest.get("spec") or {}
    if manifest.get("kind") == "CronJob":
        spec = (spec.get("jobTemplate") or {}).get("spec") or {}
    elif manifest.get("kind") not in ("Deployment", "StatefulSet", "DaemonSet", "Job"):
        return {}
    return (spec.get("template") or {}).get("spec") or {}
