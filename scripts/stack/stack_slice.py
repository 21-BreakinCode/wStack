#!/usr/bin/env python3
"""Lint a stack slice (stack.yaml, compose.yml, stubs/, features/) before approval."""
from __future__ import annotations

import glob
import json
import os
import re
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "runner"))
from stack_runner import parse_headers  # noqa: E402

USAGE = "usage: stack_slice.py <slice_dir> <compose.json> <stack.json> <mapped_apps_csv>"
PINNED_IMAGE = re.compile(r"^\S+:[^/@\s]+@sha256:[0-9a-f]{64}$")
STUBS_PREFIXES = ("./stubs/", "stubs/")
CDN_BUCKET = re.compile(r"[a-z0-9][a-z0-9._-]{1,220}[a-z0-9]")  # a GCS bucket name


def _has_fixed_host_port(port) -> bool:
    if isinstance(port, dict):
        return bool(port.get("published"))
    parts = str(port).split("/")[0].split(":")
    host_port = {2: parts[0], 3: parts[1] if len(parts) > 1 else ""}.get(len(parts), "")
    return bool(host_port)


def _host_ip(port) -> str:
    if isinstance(port, dict):
        return str(port.get("host_ip") or "")
    parts = str(port).split("/")[0].rsplit(":", 2)  # rsplit: an IPv6 address holds colons itself
    return parts[0] if len(parts) == 3 else ""


def _mounted_stub_paths(service: dict) -> list:
    paths = []
    for volume in service.get("volumes") or []:
        source = volume.get("source", "") if isinstance(volume, dict) else str(volume).split(":")[0]
        if source.startswith(STUBS_PREFIXES):
            paths.append(source)
    return paths


def _stub_paths_in(value) -> list:
    """Every string under stack.yaml that starts with stubs/."""
    if isinstance(value, str):
        return [value] if value.startswith(STUBS_PREFIXES) else []
    children = value.values() if isinstance(value, dict) else value if isinstance(value, list) else []
    return [path for child in children for path in _stub_paths_in(child)]


def _lint_compose(slice_dir: str, compose: dict) -> list:
    errors = []
    for name, service in (compose.get("services") or {}).items():
        if "container_name" in service:
            errors.append("compose.yml: container_name: service %s sets container_name" % name)
        image = service.get("image")
        if image is not None and not PINNED_IMAGE.match(str(image)):
            errors.append("compose.yml: image not pinned: service %s uses %s, needs tag and @sha256 digest" % (name, image))
        for port in service.get("ports") or []:
            if _has_fixed_host_port(port):
                errors.append("compose.yml: fixed host port: service %s publishes %s" % (name, json.dumps(port)))
            if _host_ip(port) not in ("", "127.0.0.1"):  # ruling R162
                errors.append("compose.yml: host address not 127.0.0.1: service %s publishes %s"
                              % (name, json.dumps(port)))
        for stub_path in _mounted_stub_paths(service):
            if not os.path.exists(os.path.join(slice_dir, stub_path)):
                errors.append("compose.yml: missing stub path: service %s mounts %s" % (name, stub_path))
    return errors


def _lint_features(slice_dir: str) -> list:
    errors = []
    for feature_path in sorted(glob.glob(os.path.join(slice_dir, "features", "*.py"))):
        feature_file = os.path.relpath(feature_path, slice_dir)
        try:
            scenarios = parse_headers(feature_path)
        except (SyntaxError, ValueError, OSError) as error:  # handled: appends a named error line
            errors.append("%s: syntax error: line %s: %s" % (feature_file, getattr(error, "lineno", None), getattr(error, "msg", error)))
            continue
        for scenario in scenarios:
            if not scenario["complete"]:
                missing = [field for field in ("given", "when", "then", "edges", "kind") if not scenario[field]]
                errors.append("%s: partial feature header: %s lacks %s" % (feature_file, scenario["name"], ", ".join(missing)))
    return errors


def lint(slice_dir: str, compose: dict, stack_yaml: dict, mapped_apps: set) -> list:
    """One error line per problem: `<file>: <rule>: <detail>`."""
    if not isinstance(stack_yaml, dict):
        return ["stack.yaml: stack.yaml is not a mapping: got %s" % type(stack_yaml).__name__]
    errors = []
    if not (compose or {}).get("services"):
        errors.append("compose.yml: compose has no services: services is missing or empty")
    else:
        errors += _lint_compose(slice_dir, compose)
    env_source = stack_yaml.get("env_source")
    env_app = env_source.get("app") if isinstance(env_source, dict) else None
    if env_app is None:
        errors.append("stack.yaml: missing env_source: env_source.app is required")
    elif env_app not in mapped_apps:
        errors.append("stack.yaml: env_source app not mapped: %s is not in the Service Mapping" % env_app)
    outside = stack_yaml.get("outside", [])
    if not isinstance(outside, list) or not all(isinstance(app, str) for app in outside):
        errors.append("stack.yaml: outside not a list of app names: got %s" % json.dumps(outside))
    cdn = stack_yaml.get("cdn")
    if cdn is not None and not (isinstance(cdn, dict) and CDN_BUCKET.fullmatch(str(cdn.get("bucket") or ""))):
        errors.append("stack.yaml: cdn not a bucket mapping: want { bucket: <bucket name> }, got %s" % json.dumps(cdn))
    for stub_path in _stub_paths_in(stack_yaml):
        if not os.path.exists(os.path.join(slice_dir, stub_path)):
            errors.append("stack.yaml: missing stub path: %s" % stub_path)
    return errors + _lint_features(slice_dir)


def main(argv: list) -> int:
    if len(argv) != 5:
        print(USAGE, file=sys.stderr)
        return 2
    try:
        with open(argv[2], encoding="utf-8") as compose_file, open(argv[3], encoding="utf-8") as stack_file:
            compose, stack_yaml = json.load(compose_file) or {}, json.load(stack_file) or {}
    except (OSError, ValueError) as error:  # handled: prints the error and returns 2
        print("stack_slice.py: cannot read input: %s" % error, file=sys.stderr)
        return 2
    errors = lint(argv[1], compose, stack_yaml, set(argv[4].split(",")))
    for error in errors:
        print(error)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
