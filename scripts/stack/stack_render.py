#!/usr/bin/env python3
"""Stack render. `prepare` runs on the host: it checks each slice's env_source and writes the inputs of the
render containers. `write` runs in the tools container: it writes the rendered files, the env file, the secret
list, and keys.json. Standard library only. Neither command prints or logs a value."""
from __future__ import annotations

import base64
import json
import os
import re
import shlex
import shutil
import sys
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from stack_gate import markers_for  # noqa: E402
from stack_plan import _yaml_json  # noqa: E402
from stack_state import load_json, write_json_atomic  # noqa: E402
from stack_tpl import (BLOCK_KEYWORDS, LIST_SUFFIX, RANGE_FIELD, VAULT_MARKER_PREFIX, WITH_SECRET,  # noqa: E402
                       apply_render_map, flatten_manifests, pod_spec, static_values)

USAGE = """usage: stack_render.py prepare <plan.json> <work dir>
       stack_render.py write <work dir> <render dir> <keys file> [<static keys file>]"""
MIN_SECRET_LENGTH = 8  # a shorter value cannot be redacted safely by value
# The fields of a GCP service-account key that Google publishes the same for every key. They are not secret, and the
# report shows some of them (the deny list holds googleapis.com), so secrets.list leaves them out. client_x509_cert_url
# names the key's client email, so it stays a secret form.
GCP_PUBLIC_FIELDS = ("type", "universe_domain", "auth_uri", "token_uri", "auth_provider_x509_cert_url")
STRING_LITERAL = re.compile(r'"(?:[^"\\\n]|\\.)*"|`[^`]*`|\'(?:[^\'\\\n]|\\.)*\'')
LEFT_TRIM = re.compile(r"-[ \t\r\n]")
RIGHT_TRIM = re.compile(r"[ \t\r\n]-\Z")
# $.X.Y, or .X.Y on the dot itself: not on a variable ($x.Y) or a call result ((f).Y)
DATA_CHAIN = re.compile(r"(?<![\w$)\]])(\$?)((?:\.[A-Za-z_]\w*)+)")
# .secret is a field and $secret a variable in the Go template lexer, never a call
SECRET_CALL = re.compile(r"(?<![\w.$])secret\b")
# the bare dot, .X.Y, or $.X.Y; not a field of a variable ($x.Y) or a number (1.5)
DOT_REF = re.compile(r"(?<![\w$])(\$?)\.(\w+(?:\.\w+)*)?")
KV2_FIELD = re.compile(r"Data\.data(?:\.\w+)*")  # the only reads of a secret that the value list holds
LEADING_WORD = re.compile(r"\s*(\w+)")
REFUSED_MOUNTS = {"auth", "sys", "identity", "cubbyhole"}  # tokens, policies, and identities, never configuration
# Go encoding/json (toJSON, toJSONPretty) writes these as \u escapes
GO_JSON_ESCAPES = str.maketrans({"<": "\\u003c", ">": "\\u003e", "&": "\\u0026", "\u2028": "\\u2028", "\u2029": "\\u2029"})
# consul-template functions that read files or env, write files, or run commands, and the token file is mounted.
# Matched as whole words in the raw action text, string literals too, so no string parser can be fooled.
FORBIDDEN_WORD = re.compile(r"\b(file|plugin|writeToFile|executeTemplate|env)\b")
SAFE_NAME = re.compile(r"[-._A-Za-z0-9]+")
ENV_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
PLACEHOLDER_FIELD = "placeholder"
LIST_INDEX = re.compile(r"\[\d+\]")
SECRET_RANGE = "secret-range"  # an open range .Data.data.<field> right inside a with secret block
RENDER_PARTS = ("functions", "values", "data")
# A Vault value such as service_account (lowercase letters, _ and -, under 20 characters) stays in key and group
# names, so a name such as gcs_service_account_json_path still matches stack.yaml. Values and logs redact it as before.
# shortcut: a short all-lowercase secret word can show in a key name; add a field allow list if one does.
PLAIN_IDENTIFIER = re.compile(r"[a-z_-]{1,19}")


class BadCall(Exception):
    """A plan or slice problem. The caller exits 2."""


def _line_of(tpl_text: str, offset: int) -> int:
    return tpl_text.count("\n", 0, offset) + 1


def _lex_actions(tpl_text: str) -> list:
    """Split a Go template into actions as the Go lexer does. Return [(body start, body end, closed)].
    Inside an action, "..." and '...' (with backslash escapes) and `...` hide }}. A comment {{/* ... */}} ends
    at its first */. An action whose literal, comment, or }} is missing runs to the end of the text, with
    closed False, so the caller can refuse it."""
    actions = []
    start = tpl_text.find("{{")
    while start != -1:
        trimmed = bool(LEFT_TRIM.match(tpl_text, start + 2))
        body_start = start + 3 if trimmed else start + 2
        index = body_start
        comment_at = start + 4 if trimmed else start + 2
        if tpl_text.startswith("/*", comment_at):
            comment_end = tpl_text.find("*/", comment_at + 2)
            index = len(tpl_text) if comment_end == -1 else comment_end + 2
        while index < len(tpl_text) and not tpl_text.startswith("}}", index):
            quote = tpl_text[index]
            if quote == "`":
                close = tpl_text.find("`", index + 1)
                index = len(tpl_text) if close == -1 else close + 1
            elif quote in "\"'":
                index += 1
                while index < len(tpl_text) and tpl_text[index] != quote:
                    index += 2 if tpl_text[index] == "\\" else 1
                index += 1  # past the closing quote, or past the end when there is none
            else:
                index += 1
        if index >= len(tpl_text):
            return actions + [(body_start, len(tpl_text), False)]
        body_end = index - 1 if RIGHT_TRIM.search(tpl_text, body_start, index) else index
        actions.append((body_start, body_end, True))
        start = tpl_text.find("{{", index + 2)
    return actions


def _data_chains(tpl_text: str, actions: list):
    """Yield (offset, chain match) for each deploy-tool data chain in the lexed actions: $.X.Y anywhere, and
    .X.Y where the dot is the root data (not inside with, range, define, or block). Comments and string
    literals are skipped."""
    open_blocks: list = []
    for body_start, body_end, _closed in actions:
        # string literals blanked to spaces, so offsets stay; a missed chain still hits the <no value> backstop
        code = STRING_LITERAL.sub(lambda literal: " " * len(literal.group(0)), tpl_text[body_start:body_end])
        first_word = (code.split() or [""])[0]
        if first_word.startswith("/*"):
            continue
        if first_word == "end":
            open_blocks = open_blocks[:-1]
            continue
        dot_is_root = all(block == "if" for block in open_blocks)
        for chain in DATA_CHAIN.finditer(code):
            if chain.group(1) or dot_is_root:
                yield body_start + chain.start(), chain
        if first_word in BLOCK_KEYWORDS:
            open_blocks = open_blocks + [first_word]


def _secret_data_refs(tpl_text: str, actions: list):
    """Yield the offset of each refused dot reference in the lexed actions: a .Data or $.Data reference other
    than .Data.data or .Data.data.<field> anywhere, and inside a with secret block any dot reference other than
    those, except the bare dot inside a range .Data.data.<field> right in that block (a list item). The value list reads only .Data.data, so any other read of a secret would miss secrets.list. Comments and
    string literals are skipped."""
    open_blocks: list = []
    for body_start, body_end, _closed in actions:
        body = tpl_text[body_start:body_end]
        if body.strip().startswith("/*"):
            continue
        code = STRING_LITERAL.sub(lambda literal: " " * len(literal.group(0)), body)
        in_secret_block = "secret" in open_blocks
        dot_is_list_item = open_blocks[-1:] == [SECRET_RANGE]
        for ref in DOT_REF.finditer(code):
            dollar, chain = ref.group(1), ref.group(2) or ""
            if not dollar and (KV2_FIELD.fullmatch(chain) or (dot_is_list_item and not chain)):
                continue
            if chain.split(".")[0] == "Data" or (in_secret_block and not dollar):
                yield body_start + ref.start()
        leading_word = LEADING_WORD.match(code)
        keyword = leading_word.group(1) if leading_word else ""
        if keyword == "end":
            open_blocks = open_blocks[:-1]
        elif keyword == "else" and dot_is_list_item:
            open_blocks = open_blocks[:-1] + ["range"]  # the else branch of a range sees the secret, not an item
        elif keyword == "range" and open_blocks[-1:] == ["secret"] and RANGE_FIELD.fullmatch(body.strip()):
            open_blocks = open_blocks + [SECRET_RANGE]
        elif keyword in BLOCK_KEYWORDS:
            open_blocks = open_blocks + ["secret" if WITH_SECRET.fullmatch(body.strip()) else keyword]


def apply_render_data(tpl_text: str, data: dict) -> str:
    """Replace each data chain (see _data_chains), such as $.Tool.Namespace, whose last field names a
    render.data key, in any case, by that value as a string literal."""
    values_by_name = {str(name).lower(): str(value) for name, value in (data or {}).items()}
    text = tpl_text
    for offset, chain in reversed(list(_data_chains(tpl_text, _lex_actions(tpl_text)))):
        last_field = chain.group(2).rsplit(".", 1)[-1].lower()
        if last_field in values_by_name:
            text = text[:offset] + json.dumps(values_by_name[last_field]) + text[offset + len(chain.group(0)):]
    return text


def _template_problem(tpl_text: str):
    """Return (line, problem) for the first refused action of a values template, after the function and data
    maps, else None. All checks share one list of lexed actions. Refused: an action that is not closed; a
    forbidden word (FORBIDDEN_WORD) anywhere in an action; a secret read that is not a plain with secret read;
    a with secret read of a REFUSED_MOUNTS path, or of a path that static_values does not list, so its values
    would miss secrets.list; a read of a secret other than .Data.data.<field> (_secret_data_refs); and a data
    chain that render.data does not fill. The two word checks read the raw action text, string literals and
    comments included. The problem text comes from the template, never from Vault."""
    actions = _lex_actions(tpl_text)
    static_paths = {path for path, _fields in static_values(tpl_text)[1]}
    for body_start, body_end, closed in actions:
        body = tpl_text[body_start:body_end]
        if not closed:
            return _line_of(tpl_text, body_start), "unclosed literal in a template action"
        forbidden = FORBIDDEN_WORD.search(body)
        if forbidden:
            return _line_of(tpl_text, body_start + forbidden.start()), \
                f"word {forbidden.group(1)} is not allowed in a template action"
        secret = SECRET_CALL.search(body)
        secret_read = WITH_SECRET.fullmatch(body.strip())
        if secret and not secret_read:
            return _line_of(tpl_text, body_start + secret.start()), \
                'unsupported secret read: the static scan reads only {{ with secret (print "<path>") }}'
        mount = secret_read.group("path").strip("/").split("/")[0] if secret_read else ""
        if mount in REFUSED_MOUNTS:
            return _line_of(tpl_text, body_start + secret.start()), f"secret path {mount}/... is not allowed"
        if secret_read and secret_read.group("path") not in static_paths:
            return _line_of(tpl_text, body_start + secret.start()), "secret path not covered by the static scan"
    for offset in _secret_data_refs(tpl_text, actions):
        return _line_of(tpl_text, offset), "only .Data.data.<field> reads are allowed"
    for offset, chain in _data_chains(tpl_text, actions):
        return _line_of(tpl_text, offset), f"no render.data for {chain.group(0)}"
    return None


def nested_values(dotted_values: dict) -> dict:
    """{"image.tag": "x"} -> {"image": {"tag": "x"}}, a helm values file."""
    nested: dict = {}
    for dotted_key, value in dotted_values.items():
        *parents, leaf = str(dotted_key).split(".")
        node = nested
        for parent in parents:
            node = node.setdefault(parent, {})
        node[leaf] = value
    return nested


def value_list_template(paths: list) -> str:
    """A consul-template template that writes {path: whole data map} for each path, for the secret list."""
    entries = [f"{json.dumps(path)}: {{{{ with secret {json.dumps(path)} }}}}{{{{ .Data.data | toJSON }}}}"
               "{{ else }}null{{ end }}" for path in paths]
    return "{" + ", ".join(entries) + "}\n"


def seed_script(fields_by_path: dict) -> str:
    """vault kv put lines that seed each field with its own marker, so the static render holds markers. A field
    F[] (a range read) gets a list of one marker. A dotted field a.b gets a nested map. When one name is read
    two ways, a map wins over a list, and a list over a string. The data map goes as JSON on stdin, so a list
    and a map stay what they are."""
    lines = ["set -e"]
    for path, fields in fields_by_path.items():
        data: dict = {}
        for field in fields or [PLACEHOLDER_FIELD]:
            name = field[:-len(LIST_SUFFIX)] if field.endswith(LIST_SUFFIX) else field
            marker = f"{VAULT_MARKER_PREFIX}{path}#{name}"
            *parents, leaf = name.split(".")
            node = data
            for parent in parents:
                node[parent] = node[parent] if isinstance(node.get(parent), dict) else {}
                node = node[parent]
            if not isinstance(node.get(leaf), dict):
                node[leaf] = [marker] if field.endswith(LIST_SUFFIX) or isinstance(node.get(leaf), list) else marker
        lines.append(f"printf '%s' {shlex.quote(json.dumps(data))} | vault kv put {shlex.quote(path)} - >/dev/null")
    return "\n".join(lines) + "\n"


def _inside(tree: str, relative: str):
    """The real path of relative inside tree, or None when it leaves the tree."""
    real_tree = os.path.realpath(tree)
    target = os.path.realpath(os.path.join(real_tree, relative))
    return target if target.startswith(real_tree + os.sep) else None


def _checked_source(app: str, stack_yaml: dict, env_tree: str):
    """Return (chart, values template path, values template text, render parts) of one slice, or raise BadCall."""
    env_source, render = stack_yaml.get("env_source"), stack_yaml.get("render") or {}
    if not isinstance(env_source, dict) or not isinstance(render, dict):
        raise BadCall(f"{app}: stack.yaml env_source and render must be maps")
    parts = {name: render.get(name) or {} for name in RENDER_PARTS}
    if not all(isinstance(part, dict) for part in parts.values()):
        raise BadCall(f"{app}: stack.yaml render: functions, values, and data must be maps")
    for target in parts["functions"].values():
        refused = FORBIDDEN_WORD.search(str(target)) or SECRET_CALL.search(str(target))
        if refused:
            raise BadCall(f"{app}: render.functions may not map to {refused.group(0)}")
    chart, values = str(env_source.get("chart") or ""), str(env_source.get("values") or "")
    chart_dir, values_path = _inside(env_tree, chart), _inside(env_tree, values)
    if chart and chart_dir is None:
        raise BadCall(f"{app}: chart is outside the env repo tree: {chart}")
    if values and values_path is None:
        raise BadCall(f"{app}: values template is outside the env repo tree: {values}")
    if not chart or not os.path.isfile(os.path.join(chart_dir, "Chart.yaml")):
        raise BadCall(f"{app}: chart missing: {chart} in {env_tree}")
    if not values or not os.path.isfile(values_path):
        raise BadCall(f"{app}: values template missing: {values} in {env_tree}")
    with open(values_path, encoding="utf-8") as handle:
        tpl_text = handle.read()
    return chart, values, tpl_text, parts


def _write_text(path: str, text: str) -> None:
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)


def _env_sources(plan: dict) -> dict:
    """{app: stack.yaml} for each plan service whose slice has an env_source."""
    sources = {}
    for app, service in sorted((plan.get("services") or {}).items()):
        if not SAFE_NAME.fullmatch(app):
            raise BadCall(f"bad app name in plan.json: {app}")
        slice_dir = str((service or {}).get("slice_dir") or "")
        try:
            stack_yaml = _yaml_json(os.path.join(slice_dir, "stack.yaml")) if slice_dir else {}
        except ValueError as error:  # expected: raised as BadCall with the reason
            raise BadCall(f"{app}: {error}") from None
        if isinstance(stack_yaml, dict) and stack_yaml.get("env_source"):
            sources[app] = stack_yaml
    if not sources:
        raise BadCall("nothing to render: no service in the plan has an env_source")
    return sources


def prepare(plan_path: str, work_dir: str) -> str:
    """Write <work>/apps.tsv (<app> <chart> <values template>), <work>/seed.sh, and per app values.tpl,
    overrides.json, and value-list.tpl. Return the env repo tree."""
    plan = load_json(plan_path, None)
    if not isinstance(plan, dict):
        raise BadCall(f"cannot read plan {plan_path}")
    sources = _env_sources(plan)
    env_tree = str((plan.get("env_repo") or {}).get("chosen_tree") or "")
    if not os.path.isdir(env_tree):
        raise BadCall(f"env repo tree missing: {env_tree or 'plan.json has no chosen env repo tree'}")
    fields_by_path: dict = {}
    app_rows = []
    for app, stack_yaml in sources.items():
        chart, values, tpl_text, render = _checked_source(app, stack_yaml, env_tree)
        # the maps keep every newline, so a line number names the line of the env repo template
        resolved = apply_render_data(apply_render_map(tpl_text, render["functions"]), render["data"])
        problem = _template_problem(resolved)
        if problem:
            raise BadCall(f"{app}: {values}:{problem[0]}: {problem[1]}")
        vault_paths = static_values(resolved)[1]  # the same text that the check and the render read
        for path, fields in vault_paths:
            merged = fields_by_path.setdefault(path, [])
            merged.extend(field for field in fields if field not in merged)
        app_dir = os.path.join(work_dir, app)
        os.makedirs(app_dir, exist_ok=True)
        _write_text(os.path.join(app_dir, "values.tpl"), resolved)
        _write_text(os.path.join(app_dir, "overrides.json"), json.dumps(nested_values(render["values"])))
        _write_text(os.path.join(app_dir, "value-list.tpl"), value_list_template([path for path, _ in vault_paths]))
        app_rows.append(f"{app}\t{chart}\t{values}\n")
    _write_text(os.path.join(work_dir, "apps.tsv"), "".join(app_rows))
    _write_text(os.path.join(work_dir, "seed.sh"), seed_script(fields_by_path))
    return env_tree


def _text(value) -> str:
    return value if isinstance(value, str) else json.dumps(value)


def _json_texts(value) -> list:
    """For a JSON object or list, or a string that holds one: its compact and indented JSON text as Go writes
    them, and the text of each leaf at any depth. Only texts of 8 or more characters, so a short leaf never
    lists its field in short_secret_fields."""
    parsed = value
    if isinstance(value, str):
        try:
            parsed = json.loads(value)
        except ValueError:  # expected: a string that is not JSON is a plain value
            return []
    if not isinstance(parsed, (dict, list)):
        return []
    texts = [json.dumps(parsed, sort_keys=True, ensure_ascii=False, **layout).translate(GO_JSON_ESCAPES)
             for layout in ({"separators": (",", ":")}, {"indent": 2})]
    children = parsed.values() if isinstance(parsed, dict) else parsed
    texts += [text for child in children for text in [_text(child)] + _json_texts(child)]
    return [text for text in texts if len(text) >= MIN_SECRET_LENGTH]


def _vault_values(value_list: dict) -> list:
    """(ref, text) for each field of each Vault path in the value list: the value text, then its JSON texts.
    Then, under <path>#*, each JSON text of the whole data map that no field gave, for a .Data.data read."""
    field_values = [(f"{VAULT_MARKER_PREFIX}{path}#{field}", text)
                    for path, data in sorted(value_list.items()) for field, value in sorted((data or {}).items())
                    for text in [_text(value)] + _json_texts(value)]
    field_texts = {text for _ref, text in field_values}
    return field_values + [(f"{VAULT_MARKER_PREFIX}{path}#*", text) for path, data in sorted(value_list.items())
                           for text in _json_texts(data or {}) if text not in field_texts]


def _gcp_public_texts(value) -> set:
    """The texts of GCP_PUBLIC_FIELDS in each service-account key inside value: a map, a list, or a JSON string."""
    if isinstance(value, str):
        try:
            value = json.loads(value)
        except ValueError:  # expected: a string that is not JSON is a plain value
            return set()
    children = value.values() if isinstance(value, dict) else value if isinstance(value, list) else []
    own = {value[field] for field in GCP_PUBLIC_FIELDS if isinstance(value.get(field), str)} \
        if isinstance(value, dict) and value.get("type") == "service_account" else set()
    return own.union(*(_gcp_public_texts(child) for child in children))


def secret_list_lines(value_list: dict) -> set:
    """The secrets.list lines "<ref><TAB><form>" of one app's value list: each form of each Vault value of 8 or more
    characters, except the public fields of a service-account key."""
    public = _gcp_public_texts(value_list)
    return {f"{ref}\t{form}\n" for ref, value in _vault_values(value_list)
            if len(value) >= MIN_SECRET_LENGTH and value not in public for form in secret_forms(value)}


def _vault_ref(text: str, vault_values: list):
    """The ref of the Vault value that text is, else of the longest redactable Vault value that text holds."""
    exact = [ref for ref, value in vault_values if text and value == text]
    if exact:
        return exact[0]
    held = [(len(value), ref) for ref, value in vault_values if len(value) >= MIN_SECRET_LENGTH and value in text]
    return max(held)[1] if held else None


def _key_entry_for(vault_values: list):
    def key_entry(value, key_path: str) -> dict:
        text = "" if value is None else _text(value)
        ref = _vault_ref(text, vault_values)
        return {"source": "vault" if ref else "literal", "ref": ref,
                "markers": markers_for(text, ref is not None, key_path)}
    return key_entry


def _redact(text: str, redactable: list) -> str:
    for ref, value in redactable:
        text = text.replace(value, f"[{ref}]")
    return text


def _redacted_keys(keys: dict, redactable: list) -> dict:
    """keys with each Vault value in a key name or group name replaced by [<ref>], except a plain identifier."""
    redactable = [(ref, value) for ref, value in redactable if not PLAIN_IDENTIFIER.fullmatch(value)]
    return {"files": {_redact(group, redactable): {_redact(path, redactable): entry for path, entry in paths.items()}
                      for group, paths in keys["files"].items()},
            "env": {_redact(name, redactable): entry for name, entry in keys["env"].items()}}


def secret_forms(value: str) -> set:
    """The value and each line of it with 8 or more characters, each raw (if one line), base64, JSON-escaped,
    JSON-escaped as Go encoding/json writes it (& < > as escapes, other text as UTF-8), and URL-encoded."""
    texts = {text for text in [value] + [line.strip() for line in value.splitlines()] if len(text) >= MIN_SECRET_LENGTH}
    forms = set()
    for text in texts:
        forms |= {base64.b64encode(text.encode()).decode(), json.dumps(text)[1:-1], urllib.parse.quote(text, safe=""),
                  json.dumps(text, ensure_ascii=False)[1:-1].translate(GO_JSON_ESCAPES)}
        if text.splitlines() == [text]:
            forms.add(text)
    return forms


def _rendered_files(raw_manifests: list):
    """Return ({(object name, key): bytes}, {env name: value}) from the raw rendered manifests. An env var with
    valueFrom.secretKeyRef or configMapKeyRef gets the text of that key of the Secret or ConfigMap of the same
    name in these manifests. An env var whose ref names no such key, or with another valueFrom, gets no value."""
    files, env, key_texts = {}, {}, {}
    for manifest in raw_manifests:
        if not isinstance(manifest, dict):
            continue
        kind, name = manifest.get("kind"), str((manifest.get("metadata") or {}).get("name"))
        if kind == "ConfigMap":
            contents = {key: _text(content).encode() for key, content in (manifest.get("data") or {}).items()}
        elif kind == "Secret":
            contents = {key: base64.b64decode(str(encoded)) for key, encoded in (manifest.get("data") or {}).items()}
            contents.update({key: _text(text).encode() for key, text in (manifest.get("stringData") or {}).items()})
        else:
            continue
        files.update({(name, key): content for key, content in contents.items()})
        key_texts.update({(kind, name, key): content for key, content in contents.items()})
    env_vars = [env_var for manifest in raw_manifests if isinstance(manifest, dict)
                for container in pod_spec(manifest).get("containers") or [] for env_var in container.get("env") or []]
    for env_var in env_vars:
        value_from = env_var.get("valueFrom") or {}
        ref_kind = "Secret" if "secretKeyRef" in value_from else "ConfigMap"
        ref = value_from.get("secretKeyRef") or value_from.get("configMapKeyRef") or {}
        resolved = key_texts.get((ref_kind, str(ref.get("name")), str(ref.get("key"))))
        if "value" in env_var:
            env[env_var["name"]] = _text(env_var["value"])
        elif resolved is not None:
            env[env_var["name"]] = resolved.decode("utf-8")
    return files, env


def _write_app(app_dir: str, raw_manifests: list) -> dict:
    """Write <app>/files/<object>/<key> and the env file <app>/env. Return the env file values by name."""
    files, env = _rendered_files(raw_manifests)
    for (name, key), content in files.items():
        if not all(SAFE_NAME.fullmatch(part) and part not in (".", "..") for part in (name, key)):
            raise ValueError("a ConfigMap or Secret name or key is not a plain file name")
        os.makedirs(os.path.join(app_dir, "files", name), exist_ok=True)
        with open(os.path.join(app_dir, "files", name, key), "wb") as handle:
            handle.write(content)
    if not all(ENV_NAME.fullmatch(name) for name in env):
        raise ValueError("an env var name is not a shell name")
    os.makedirs(app_dir, exist_ok=True)  # a chart with no ConfigMap and no Secret made no folder above
    _write_text(os.path.join(app_dir, "env"), "".join(f"export {name}={shlex.quote(value)}\n" for name, value in env.items()))
    return env


def _static_vault_sources(keys: dict, static_keys: dict) -> dict:
    """keys with the source that the static render gave the key at the same place: the same path, else the path
    with each [n] read as [0]. A literal key that the static render marked vault becomes vault, with the static ref
    and the vault marker: a short list item or nested leaf is in no value text. A vault key that the static render
    marked literal becomes literal: the static render seeds a marker at every Vault read, so that value is template
    text that only equals or holds a Vault value. A key with no static entry keeps its source."""
    def promoted(static_group: dict, path: str, entry: dict) -> dict:
        static_entry = static_group.get(path) or static_group.get(LIST_INDEX.sub("[0]", path)) or {}
        static_source = static_entry.get("source")
        if entry["source"] == "vault" and static_source == "literal":
            return {"source": "literal", "ref": None, "markers": [marker for marker in entry["markers"] if marker != "vault"]}
        if entry["source"] == "vault" and static_source == "vault" and static_entry.get("ref"):
            return dict(entry, ref=static_entry["ref"])  # the field the template reads, when two fields hold one value
        if entry["source"] != "literal" or static_source != "vault":
            return entry
        return {"source": "vault", "ref": static_entry.get("ref"), "markers": list(dict.fromkeys(["vault"] + entry["markers"]))}
    static_files = static_keys.get("files") or {}
    return {"files": {group: {path: promoted(static_files.get(group) or {}, path, entry) for path, entry in paths.items()}
                      for group, paths in keys["files"].items()},
            "env": {name: promoted(static_keys.get("env") or {}, name, entry) for name, entry in keys["env"].items()}}


STATIC_KEYS_FILE = "keys-static.json"


def _without_seed_placeholders(keys: dict) -> dict:
    """keys without the seed placeholder of a whole-secret read (.Data.data | toJson). The template names no field
    there, so the static render has only the seed field, and its real leaves exist only after the Vault read. The
    real gate checks those leaves before the full table (spec section 8, step 5)."""
    seed = "#" + PLACEHOLDER_FIELD

    def is_seed(path, entry) -> bool:
        return path == PLACEHOLDER_FIELD and str((entry or {}).get("ref") or "").endswith(seed)

    files = {group: {path: entry for path, entry in paths.items() if not is_seed(path, entry)}
             for group, paths in keys["files"].items()}
    return dict(keys, files={group: paths for group, paths in files.items() if paths})


def write(work_dir: str, render_dir: str, keys_path: str, static_keys_path: str = "") -> str:
    """Write the files of each app, /render/secrets.list, and the keys file. Return a counts line. A real render
    passes the approved static keys file, so a key keeps the vault source that the static render gave it."""
    with open(os.path.join(work_dir, "apps.tsv"), encoding="utf-8") as rows:
        apps = [row.split("\t", 1)[0] for row in rows if row.strip()]
    static_all = load_json(static_keys_path, None) if static_keys_path else {}
    if not isinstance(static_all, dict):
        raise ValueError("the static keys file is missing or not a JSON object")
    all_keys, secret_lines = {}, set()
    for app in apps:
        app_work = os.path.join(render_dir, ".work", app)
        value_list = load_json(os.path.join(app_work, "value-list.json"), None)
        vault_values = _vault_values(value_list)
        env = _write_app(os.path.join(render_dir, app), load_json(os.path.join(app_work, "manifests.raw.json"), []))
        redactable = sorted(((ref, value) for ref, value in vault_values if len(value) >= MIN_SECRET_LENGTH),
                            key=lambda pair: -len(pair[1]))
        keys = flatten_manifests(load_json(os.path.join(app_work, "manifests.json"), []), _key_entry_for(vault_values), env)
        keys = _static_vault_sources(keys, static_all.get(app) or {})
        if os.path.basename(keys_path) == STATIC_KEYS_FILE:
            keys = _without_seed_placeholders(keys)
        # value-list.tpl names each path of static_values in prepare, so its keys are every path the render reads
        all_keys[app] = dict(_redacted_keys(keys, redactable),
                             short_secret_fields=sorted(ref for ref, value in vault_values if len(value) < MIN_SECRET_LENGTH),
                             vault_paths=sorted(value_list))
        secret_lines |= secret_list_lines(value_list)
    descriptor = os.open(os.path.join(render_dir, "secrets.list"), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
        handle.write("".join(sorted(secret_lines)))
    write_json_atomic(keys_path, all_keys)
    shutil.rmtree(os.path.join(render_dir, ".work"))
    key_count = sum(len(paths) for keys in all_keys.values() for paths in keys["files"].values())
    key_count += sum(len(keys["env"]) for keys in all_keys.values())
    return f"rendered {len(apps)} services, {key_count} keys"


def main(argv: list) -> int:
    if len(argv) == 3 and argv[0] == "prepare":
        try:
            print(prepare(argv[1], argv[2]))
        except BadCall as error:  # expected: printed to stderr, exit 2
            print(f"stack-render: {error}", file=sys.stderr)
            return 2
        return 0
    if len(argv) in (4, 5) and argv[0] == "write":
        try:
            print(write(*argv[1:]))
        except Exception:  # expected: an error message can quote a rendered value, so only a fixed line leaves
            print("stack-render: write failed", file=sys.stderr)
            return 1
        return 0
    print(USAGE, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
