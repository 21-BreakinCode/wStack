#!/usr/bin/env python3
"""The substitution table of a stack (spec section 8): one row per remote resource per service, its Markdown, and
the hash of every input that the user approves. Standard library only. The inputs hold key paths, refs, and
markers, never a value, so the table holds no value."""
from __future__ import annotations

import hashlib
import json
import os
import re
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from stack_gate import (ENV_GROUP, GLOB_REAL_ON_VAULT, NEEDS_REAL, UNCLASSIFIED, _verb_of,  # noqa: E402
                        glob_allow_real_on_vault, ranked_entries)
from stack_plan import _yaml_json  # noqa: E402
from stack_state import STACK_ID, load_json, state_dir  # noqa: E402

USAGE = "usage: stack_table.py write|sha <stack id> [--static]"
STACK_DIR = os.path.dirname(os.path.abspath(__file__))
ALL_SERVICES = "(all)"
STATUS_ORDER = ("real", "replaced", "blocked", "not reproduced")
COLUMNS = ("service", "resource", "status", "substitute", "gaps")
HEADER = "| service | remote resource | status | local substitute | known gaps |\n|---|---|---|---|---|\n"
EGRESS_GAP = "the deny list and the key gate do not stop a hard-coded IP address"
WSTACK_VARIABLE = re.compile(r"\$\{(WSTACK_[A-Z0-9_]+)\}")
TREE_VARIABLE = re.compile(r"\$\{WSTACK_TREE_([A-Z0-9_]+)\}")
ARG_REFERENCE = re.compile(r"\$\{(\w+)\}|\$(\w+)")
CDN_KIND = "cdn"
INFRA_KINDS = {"WSTACK_PUBSUB_HOST": "pubsub-emulator", "WSTACK_GCS_HOST": "fake-gcs-server", "WSTACK_CDN_HOST": CDN_KIND}
INFRA_IMAGE_KEYS = {CDN_KIND: "python"}  # the cdn runs in the tools image, which builds on the pinned python image
URL_VARIABLE_PREFIX = "WSTACK_URL_"
VAULT_PREFIX = "vault:"
NEWLINE = re.compile(r"\r\n|\r|\n")


class BadCall(Exception):
    """A missing or bad input. The CLI exits 2."""


def app_variable(app: str) -> str:
    """The wStack variable suffix of an app: upper case, with _ for -."""
    return app.upper().replace("-", "_")


def _row(service: str, resource: str, status: str, substitute: str, gaps: list) -> dict:
    return {"service": service, "resource": resource, "status": status, "substitute": substitute, "gaps": list(gaps)}


def registry_host(reference: str) -> str:
    """The registry host of one image reference (ruling R26). A reference that still holds $ is unresolved."""
    if "$" in reference:
        return f"unresolved: {reference}"
    head, slash, _rest = reference.partition("/")
    return head if slash and ("." in head or ":" in head or head == "localhost") else "docker.io"


def _dockerfile_path(build, slice_dir: str, trees: dict) -> str:
    """The Dockerfile that a compose build names, with each ${WSTACK_TREE_<APP>} replaced by that app's tree."""
    parts = (build.get("context") or ".", build.get("dockerfile") or "Dockerfile") if isinstance(build, dict) \
        else (build, "Dockerfile")
    return os.path.join(slice_dir, *[TREE_VARIABLE.sub(lambda var: trees.get(var.group(1), var.group(0)), str(part))
                                     for part in parts])


def _from_hosts(dockerfile: str) -> list:
    """The registry host of each FROM image of one Dockerfile. --platform, scratch, and the names of earlier stages
    are skipped. ${NAME} and $NAME take the default of an ARG NAME=<default> line above."""
    if not os.path.isfile(dockerfile):
        return [f"unknown: no Dockerfile at {dockerfile}"]
    defaults, stages, hosts = {}, set(), []
    with open(dockerfile, encoding="utf-8", errors="replace") as lines:
        for line in lines:
            words = line.split()
            instruction = words[0].upper() if words else ""
            if instruction == "ARG" and len(words) > 1 and "=" in words[1]:
                name, default = words[1].split("=", 1)
                defaults = {**defaults, name: default.strip("\"'")}
            elif instruction == "FROM":
                image_words = [word for word in words[1:] if not word.startswith("--")] or ["scratch"]
                reference = ARG_REFERENCE.sub(lambda ref: defaults.get(ref.group(1) or ref.group(2), ref.group(0)),
                                              image_words[0])
                if reference.lower() not in stages | {"scratch"}:
                    hosts = hosts + [registry_host(reference)]
                if len(image_words) == 3 and image_words[1].upper() == "AS":
                    stages = stages | {image_words[2].lower()}
    return hosts


def _compose_services(compose) -> dict:
    services = compose.get("services") if isinstance(compose, dict) else None
    return {name: service or {} for name, service in (services or {}).items()}


def _tree_variables(plan: dict) -> dict:
    """{<APP>: chosen tree} for each service with a chosen tree, for ${WSTACK_TREE_<APP>}."""
    return {app_variable(app): service["chosen_tree"] for app, service in (plan.get("services") or {}).items()
            if (service or {}).get("chosen_tree")}


def registry_hosts(slice_: dict, trees: dict) -> list:
    """The sorted registry hosts of one slice: of each compose image: value, and of each FROM line of each
    Dockerfile that a compose build: names (ruling R26)."""
    hosts = set()
    for service in _compose_services(slice_.get("compose")).values():
        if service.get("image"):
            hosts = hosts | {registry_host(str(service["image"]))}
        if service.get("build"):
            hosts = hosts | set(_from_hosts(_dockerfile_path(service["build"], str(slice_.get("dir") or ""), trees)))
    return sorted(hosts)


def _swap_substitute(value: str, apps: list, infra_images: dict):
    """(kind, substitute text) of one swap value. The kind is None for a plain value or a local app."""
    for variable in WSTACK_VARIABLE.findall(value):
        if variable in INFRA_KINDS:
            kind = INFRA_KINDS[variable]
            image = infra_images.get(INFRA_IMAGE_KEYS.get(kind, kind))
            return kind, f"{value} ({kind}, {image or 'image not pinned'})"
        if variable.startswith(URL_VARIABLE_PREFIX):
            local_apps = [app for app in apps if URL_VARIABLE_PREFIX + app_variable(app) == variable]
            if local_apps:
                return None, f"{value} (local {local_apps[0]} through the recorder)"
            return "stub", f"{value} (stub)"
    return None, value


def _key_rows(app: str, app_keys: dict, stack_keys: dict, apps: list, catalog: dict, infra_images: dict) -> list:
    """(row, names) of each swap key with markers, each allow_real key, and each key that the key gate stops on. The
    names are the row's kind. A key that the gate stops on is real, with the gate reason, so no such key drops out of
    the table."""
    candidates = []
    groups = list((app_keys.get("files") or {}).items()) + [(ENV_GROUP, app_keys.get(ENV_GROUP) or {})]
    for group, paths in groups:
        for path, info in (paths or {}).items():
            ranked = ranked_entries(stack_keys, group, path)
            entry = ranked[0][2] if ranked else None
            verb, info = _verb_of(entry), info or {}
            resource = f"{group}: {path} ({info.get('ref') or 'literal'})"
            if verb is None or glob_allow_real_on_vault(ranked[0][1], entry, info):
                gate_reason = UNCLASSIFIED if verb is None else f"{UNCLASSIFIED}: {GLOB_REAL_ON_VAULT}"
                candidates = candidates + [(_row(app, resource, "real", "none", [gate_reason]), set())]
            elif verb == "allow" and info.get("markers"):
                candidates = candidates + [(_row(app, resource, "real", "none", [NEEDS_REAL]), set())]
            elif verb == "swap" and info.get("markers"):
                swap_value = "" if entry["swap"] is None else str(entry["swap"])
                kind, substitute = _swap_substitute(swap_value, apps, infra_images)
                candidates = candidates + [(_row(app, resource, "replaced", substitute, catalog.get(kind) or []),
                                            {kind} - {None})]
            elif verb == "allow_real":
                candidates = candidates + [(_row(app, resource, "real", "none", [entry["allow_real"]]), set())]
    return candidates


def _compose_rows(app: str, compose, catalog: dict) -> list:
    """(row, names) of each image-only compose service (a local substitute) and each linux/amd64 service."""
    candidates = []
    for name, service in sorted(_compose_services(compose).items()):
        if service.get("image") and not service.get("build"):
            candidates = candidates + [(_row(app, f"service: {name}", "replaced", str(service["image"]), []), {name})]
        if service.get("platform") == "linux/amd64":
            candidates = candidates + [(_row(app, f"cpu: linux/amd64 ({name})", "replaced", "emulation on arm64",
                                             catalog.get("emulated-amd64") or []), {"emulated-amd64"})]
    return candidates


def _with_gaps(app: str, candidates: list, stack_gaps) -> list:
    """The rows, each with the text of each stack.yaml gaps entry that its names name, then one not reproduced row
    for each gaps entry that names no row."""
    gaps = stack_gaps if isinstance(stack_gaps, dict) else {}
    named = set().union(*(names for _row_, names in candidates))
    rows = [dict(row, gaps=row["gaps"] + [str(gaps[name]) for name in sorted(names) if name in gaps])
            for row, names in candidates]
    return rows + [_row(app, str(name), "not reproduced", "none", [str(text)])
                   for name, text in gaps.items() if name not in named]


def _in_order(rows: list) -> list:
    return sorted(rows, key=lambda row: (STATUS_ORDER.index(row["status"]), row["resource"]))


def build_rows(plan: dict, keys: dict, slices: dict, catalog: dict, deny_list: list, vault_paths: list,
               infra_images: dict) -> list:
    """The table rows (ruling R25): the (all) rows, then each app in sorted order. Inside one service: real,
    replaced, blocked, then not reproduced, each sorted by resource text."""
    apps, trees = sorted(plan.get("services") or {}), _tree_variables(plan)
    stack_rows = [_row(ALL_SERVICES, "vault: " + ", ".join(sorted(vault_paths)), "real", "none", []),
                  _row(ALL_SERVICES, "internet egress", "real", "none", [EGRESS_GAP])]
    stack_rows = stack_rows + [_row(ALL_SERVICES, host, "blocked", "resolver NXDOMAIN", []) for host in set(deny_list)]
    rows = _in_order(stack_rows)
    for app in apps:
        slice_ = slices.get(app) or {}
        stack, slice_dir = slice_.get("stack") or {}, slice_.get("dir") or ""
        candidates = [(_row(app, f"image registry: {host}", "real", "none", []), set())
                      for host in registry_hosts(slice_, trees)]
        candidates = candidates + _key_rows(app, keys.get(app) or {}, stack.get("keys") or {}, apps, catalog,
                                            infra_images)
        candidates = candidates + _compose_rows(app, slice_.get("compose"), catalog)
        if isinstance(stack.get(CDN_KIND), dict):
            image = infra_images.get(INFRA_IMAGE_KEYS[CDN_KIND]) or "image not pinned"
            candidates = candidates + [(_row(app, f"cdn: bucket {stack[CDN_KIND].get('bucket')}", "replaced",
                                             f"cdn service (wstack-tools on {image})", catalog.get(CDN_KIND) or []),
                                        {CDN_KIND})]
        candidates = candidates + [(_row(app, f"http: {edge.get('to')}", "replaced", f"stubs: {slice_dir}/stubs/",
                                         catalog.get("stub") or []), {"stub"})
                                   for edge in plan.get("edges") or []
                                   if edge.get("class") == "stub" and edge.get("from") == app]
        rows = rows + _in_order(_with_gaps(app, candidates, stack.get("gaps")))
    return rows


def render_md(rows: list) -> str:
    """The rows as a Markdown table. A | in a cell becomes \\|, a newline becomes a space, and gaps join with ; ."""
    def cell(row: dict, column: str) -> str:
        text = "; ".join(map(str, row["gaps"])) if column == "gaps" else str(row[column])
        return NEWLINE.sub(" ", text).replace("|", "\\|")

    return HEADER + "".join("| " + " | ".join(cell(row, column) for column in COLUMNS) + " |\n" for row in rows)


def _tree_and_branch(entry) -> list:
    """[chosen tree path, branch] of a service or the env repo: the branch of the trees entry whose path is the
    chosen tree. Never the sha, because the tree approval covers each commit."""
    chosen = (entry or {}).get("chosen_tree")
    branches = [tree.get("branch") for tree in (entry or {}).get("trees") or []
                if isinstance(tree, dict) and tree.get("path") == chosen]
    return [chosen, branches[0] if branches else None]


def table_hash(plan: dict, slices: dict, keys: dict, catalog: dict, deny_list: list, vault_paths: list,
               infra_images: dict, stub_hashes: dict) -> str:
    """The sha256 hex of the table inputs, one named entry per input of spec section 8 (ruling R27)."""
    services, trees = plan.get("services") or {}, _tree_variables(plan)
    stacks = {app: slice_.get("stack") or {} for app, slice_ in slices.items()}
    # A stack with no cdn entry hashes as it did before the cdn existed: no cdn input, no cdn catalog entry.
    cdn_used = any(CDN_KIND in stack for stack in stacks.values())
    inputs = {
        "services": sorted(services),
        "trees": {"services": {app: _tree_and_branch(service) for app, service in services.items()},
                  "env_repo": _tree_and_branch(plan.get("env_repo"))},
        "stack_entries": {app: {"keys": stack.get("keys"), "gaps": stack.get("gaps"),
                                **({CDN_KIND: stack[CDN_KIND]} if CDN_KIND in stack else {})}
                          for app, stack in stacks.items()},
        "images": {"compose": {app: {name: service["image"] for name, service in
                                     _compose_services(slice_.get("compose")).items() if service.get("image")}
                               for app, slice_ in slices.items()},
                   "infra": infra_images,
                   "registry_hosts": {app: registry_hosts(slice_, trees) for app, slice_ in slices.items()}},
        "stubs": stub_hashes,
        "deny_list": sorted(deny_list),
        "key_sets": keys,
        "vault_paths": vault_paths,
        "catalog": catalog if cdn_used else {kind: gaps for kind, gaps in catalog.items() if kind != CDN_KIND},
    }
    return hashlib.sha256(json.dumps(inputs, sort_keys=True, separators=(",", ":")).encode("utf-8")).hexdigest()


def _load_object(path: str, writer: str) -> dict:
    if not os.path.isfile(path):
        raise BadCall(f"missing {path}: run {writer} first")
    data = load_json(path, None)
    if not isinstance(data, dict):
        raise BadCall(f"{path} is not a JSON object")
    return data


def _read_slice(service) -> dict:
    slice_dir = str((service or {}).get("slice_dir") or "")
    if not slice_dir:
        return {"dir": "", "stack": {}, "compose": {}}
    return {"dir": slice_dir, "stack": _yaml_json(os.path.join(slice_dir, "stack.yaml")),
            "compose": _yaml_json(os.path.join(slice_dir, "compose.yml"))}


def _deny_list(plan: dict, slices: dict) -> list:
    """The hosts of stack-deny.txt in the org folder, three levels above the root app's slice dir."""
    root_dir = (slices.get(plan.get("root")) or {}).get("dir")
    if not root_dir:
        return []
    path = os.path.normpath(os.path.join(root_dir, os.pardir, os.pardir, os.pardir, "stack-deny.txt"))
    try:
        with open(path, encoding="utf-8") as lines:
            return [line.strip() for line in lines if line.strip() and not line.strip().startswith("#")]
    except FileNotFoundError:  # expected: no deny file means no denied hosts
        return []


def _vault_paths(keys: dict) -> list:
    """The sorted Vault paths of a keys file: each app's vault_paths list (every path the render reads), and the
    part between vault: and # of each ref and short secret field."""
    groups = [group for app_keys in keys.values()
              for group in list((app_keys.get("files") or {}).values()) + [app_keys.get(ENV_GROUP) or {}]]
    refs = [(entry or {}).get("ref") for group in groups for entry in group.values()]
    refs = refs + [ref for app_keys in keys.values() for ref in app_keys.get("short_secret_fields") or []]
    listed = {str(path) for app_keys in keys.values() for path in app_keys.get("vault_paths") or []}
    return sorted(listed | {ref[len(VAULT_PREFIX):].split("#", 1)[0]
                            for ref in refs if isinstance(ref, str) and ref.startswith(VAULT_PREFIX)})


def _stub_hashes(slices: dict) -> dict:
    """{app: {path under stubs/: sha256 hex}} of every file under each slice's stubs/ folder."""
    stub_dirs = {app: os.path.join(slice_["dir"], "stubs") for app, slice_ in slices.items() if slice_["dir"]}
    paths = {app: [os.path.join(parent, name) for parent, _folders, names in os.walk(stubs_dir) for name in names]
             for app, stubs_dir in stub_dirs.items()}
    return {app: {os.path.relpath(path, stub_dirs[app]): hashlib.sha256(Path(path).read_bytes()).hexdigest()
                  for path in app_paths} for app, app_paths in paths.items()}


def table_text(stack_id: str, static: bool) -> str:
    """The text of substitutions.md: the inputs hash line, a blank line, and the table (ruling R28). The inputs hash
    is table_hash. The approval hash is the sha256 of this whole text, so the two never match."""
    if not STACK_ID.fullmatch(stack_id):
        raise BadCall(f"bad stack id: {stack_id}")
    folder = str(state_dir(stack_id))
    plan = _load_object(os.path.join(folder, "plan.json"), "stack-plan.sh")
    keys_name, render_call = ("keys-static.json", f"stack-render.sh {stack_id} --static") if static \
        else ("keys.json", f"stack-render.sh {stack_id}")
    keys = _load_object(os.path.join(folder, keys_name), render_call)
    slices = {app: _read_slice(service) for app, service in sorted((plan.get("services") or {}).items())}
    catalog = load_json(os.path.join(STACK_DIR, "gap-catalog.json"), {})
    infra_images = load_json(os.path.join(STACK_DIR, "images.json"), {})
    deny_list, vault_paths = _deny_list(plan, slices), _vault_paths(keys)
    rows = build_rows(plan, keys, slices, catalog, deny_list, vault_paths, infra_images)
    digest = table_hash(plan, slices, keys, catalog, deny_list, vault_paths, infra_images, _stub_hashes(slices))
    return f"Inputs hash: {digest}\n\n{render_md(rows)}"


def _text_sha(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def table_sha(stack_id: str, static: bool) -> str:
    """The sha256 hex that a user approves: the hash of the whole substitutions.md text."""
    return _text_sha(table_text(stack_id, static))


def main(argv: list) -> int:
    static = argv[2:] == ["--static"]
    if len(argv) not in (2, 3) or argv[0] not in ("write", "sha") or (len(argv) == 3 and not static):
        print(USAGE, file=sys.stderr)
        return 2
    try:
        text = table_text(argv[1], static)
    except (BadCall, ValueError) as error:  # handled: prints the error and returns 2
        print(f"stack-table: {error}", file=sys.stderr)
        return 2
    digest = _text_sha(text)
    if argv[0] == "sha":
        print(digest)
        return 0
    path = os.path.join(str(state_dir(argv[1])), "substitutions.md")
    descriptor, temp_path = tempfile.mkstemp(dir=os.path.dirname(path), prefix="substitutions.md.")
    try:
        with os.fdopen(descriptor, "wb") as handle:
            handle.write(text.encode("utf-8"))
        os.replace(temp_path, path)
    except BaseException:  # expected: cleanup, then it re-raises
        os.unlink(temp_path)
        raise
    print(f"{digest} {path}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
