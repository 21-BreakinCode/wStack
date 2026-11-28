"""The key gate: markers for one value, and the check of rendered keys against stack.yaml `keys`.
Standard library only. markers_for runs on real values in the render container: it never logs or
prints a value. classify runs on the host on keys.json, which holds key paths and markers only."""
from __future__ import annotations

import fnmatch
import json
import re
import sys

VERBS = ("swap", "allow", "allow_real")
ENV_GROUP = "env"
URL = re.compile(r"^[a-z][a-z0-9+.-]*://\S+$", re.I)
BUCKET_URL = re.compile(r"^(gs|s3)://", re.I)
TOPIC = re.compile(r"^projects/[^/]+/topics/[^/]+$")
SUBSCRIPTION = re.compile(r"^projects/[^/]+/subscriptions/[^/]+$")
PROJECT = re.compile(r"^projects/[^/]+$")
EMAIL = re.compile(r"^[^@\s/]+@[^@\s/]+\.[a-z]{2,}$", re.I)
CHANNEL_NAME = re.compile(r"^#[\w-]+$")
CHANNEL_ID = re.compile(r"^[CGD](?=[A-Z0-9]*\d)[A-Z0-9]{8,}$")
HOST_PORT = re.compile(r"^[a-z0-9-]+(\.[a-z0-9-]+)*:\d{2,5}$", re.I)
IPV4 = re.compile(r"^\d{1,3}(\.\d{1,3}){3}(:\d+)?$")
FQDN = re.compile(r"^[a-z0-9-]+(\.[a-z0-9-]+)+\.([a-z]{2,})$", re.I)
# shortcut: a file name such as config.yaml looks like a host, so these extensions are skipped; add more if one slips through
FILE_EXTENSIONS = {"yaml", "yml", "json", "txt", "log", "conf", "cfg", "py", "js", "sh", "md", "xml",
                   "csv", "pem", "key", "crt", "toml", "ini", "tpl", "properties", "env", "html"}


def _looks_like_host(value: str) -> bool:
    if HOST_PORT.match(value) or IPV4.match(value):
        return True
    return bool(FQDN.match(value)) and value.rsplit(".", 1)[1].lower() not in FILE_EXTENSIONS


def markers_for(value: str, from_vault: bool) -> list[str]:
    """Return the markers of one value: vault, url, host, bucket, topic, subscription, project, email, channel."""
    text = str(value).strip()
    markers = ["vault"] if from_vault else []
    if BUCKET_URL.match(text):
        markers.append("bucket")
    elif URL.match(text):
        markers.append("url")
    elif _looks_like_host(text):
        markers.append("host")
    for marker, pattern in (("topic", TOPIC), ("subscription", SUBSCRIPTION), ("project", PROJECT),
                            ("email", EMAIL), ("channel", CHANNEL_NAME), ("channel", CHANNEL_ID)):
        if pattern.match(text) and marker not in markers:
            markers.append(marker)
    return markers


def _verb_of(entry: object) -> str | None:
    """Return the entry's verb, or None when it is not exactly one valid verb."""
    if not isinstance(entry, dict) or len(entry) != 1:
        return None
    verb, reason = next(iter(entry.items()))
    if verb not in VERBS:
        return None
    if verb != "swap" and not (isinstance(reason, str) and reason.strip()):
        return None
    return verb


def _entry_label(group: str, glob: str) -> str:
    return f"{group}: {glob}"


def classify(keys: dict, stack_yaml_keys: dict) -> dict:
    """Check keys.json content for one service against that service's stack.yaml `keys` block."""
    unclassified: list[str] = []
    needs_real: list[str] = []
    malformed: list[str] = []
    used: set = set()
    stack_yaml_keys = stack_yaml_keys or {}

    for group, entries in stack_yaml_keys.items():
        for glob, entry in (entries or {}).items():
            if _verb_of(entry) is None:
                malformed.append(_entry_label(group, glob))

    def match_entry(group_pattern_test, path: str):
        for group, entries in stack_yaml_keys.items():
            if not group_pattern_test(group):
                continue
            for glob, entry in (entries or {}).items():
                if fnmatch.fnmatchcase(path, glob):
                    used.add((group, glob))
                    return entry
        return None

    key_groups = [(file_group, paths, lambda group, file_group=file_group: group != ENV_GROUP and fnmatch.fnmatchcase(file_group, group))
                  for file_group, paths in (keys.get("files") or {}).items()]
    key_groups.append((ENV_GROUP, keys.get(ENV_GROUP) or {}, lambda group: group == ENV_GROUP))
    for key_group, paths, group_test in key_groups:
        for path, info in paths.items():
            label = _entry_label(key_group, path)
            entry = match_entry(group_test, path)
            if entry is None:
                unclassified.append(label)
            elif _verb_of(entry) == "allow" and (info or {}).get("markers"):
                needs_real.append(label)

    stale_entries = [_entry_label(group, glob)
                     for group, entries in stack_yaml_keys.items()
                     for glob in (entries or {}) if (group, glob) not in used]
    return {"unclassified": unclassified, "needs_real": needs_real,
            "stale_entries": stale_entries, "malformed": malformed}


def _load_json(path: str) -> object:
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def main(argv: list[str]) -> int:
    if len(argv) != 5 or argv[1] != "classify":
        print("usage: stack_gate.py classify <keys.json> <stack.json> <app>", file=sys.stderr)
        return 2
    _, _, keys_path, stack_path, app = argv
    try:
        all_keys = _load_json(keys_path)
        stack_yaml_keys = _load_json(stack_path)
    except (OSError, ValueError) as error:
        print(f"stack_gate: cannot read input: {error}", file=sys.stderr)
        return 2
    if not isinstance(all_keys, dict) or app not in all_keys or not isinstance(stack_yaml_keys, dict):
        print(f"stack_gate: no keys for app {app} or stack json is not an object", file=sys.stderr)
        return 2
    result = classify(all_keys[app], stack_yaml_keys)
    print(json.dumps(result, indent=2))
    return 1 if (result["unclassified"] or result["needs_real"] or result["malformed"]) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
