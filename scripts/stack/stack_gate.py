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
GLOB_CHARS = re.compile(r"[*?\[]")
GLOB_REAL_ON_VAULT = "a Vault value needs an exact allow_real entry"
UNCLASSIFIED = "unclassified key"
NEEDS_REAL = "a marked key needs swap or allow_real"
URL = re.compile(r"^[a-z][a-z0-9+.-]*(:[a-z0-9+.-]+)*://\S+$", re.I)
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


def _has_host_token(text: str) -> bool:
    """True when a comma or space separated token is host:port, a host, or has user:pw@ and a /path around it."""
    for token in re.split(r"[,\s]+", text):
        host_part = token.rsplit("@", 1)[-1].split("/", 1)[0]
        if host_part and _looks_like_host(host_part):
            return True
    return False


KEY_WORD_MARKERS = {"bucket": "bucket", "project": "project", "topic": "topic", "subscription": "subscription",
                    "sub": "subscription", "host": "host", "hostname": "host", "endpoint": "host", "addr": "host",
                    "url": "url", "uri": "url", "dsn": "url", "channel": "channel", "email": "email", "mail": "email"}


def _markers_from_key(key_path: str) -> list[str]:
    last_segment = key_path.rsplit(".", 1)[-1]
    spaced = re.sub(r"(?<=[a-z0-9])(?=[A-Z])", " ", last_segment)
    words = [word.lower() for word in re.split(r"[\s_-]+", spaced) if word]
    return [KEY_WORD_MARKERS[word] for word in words if word in KEY_WORD_MARKERS]


def markers_for(value: str, from_vault: bool, key_path: str = "") -> list[str]:
    """Return the markers of one value and its key name: vault, url, host, bucket, topic, subscription,
    project, email, channel. Never prints or logs the value."""
    text = str(value).strip()
    markers = ["vault"] if from_vault else []
    if BUCKET_URL.match(text):
        markers.append("bucket")
    elif URL.match(text):
        markers.append("url")
    elif _has_host_token(text):
        markers.append("host")
    for marker, pattern in (("topic", TOPIC), ("subscription", SUBSCRIPTION), ("project", PROJECT),
                            ("email", EMAIL), ("channel", CHANNEL_NAME), ("channel", CHANNEL_ID)):
        if pattern.match(text):
            markers.append(marker)
    markers.extend(_markers_from_key(key_path))
    return list(dict.fromkeys(markers))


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


def ranked_entries(stack_yaml_keys: dict, key_group: str, path: str) -> list:
    """(group, glob, entry) of each stack.yaml `keys` entry that matches one key, best first: an exact path beats
    any glob, a longer glob beats a shorter one, then stack.yaml order. key_group is the file group or env."""
    def group_matches(group: str) -> bool:
        if key_group == ENV_GROUP:
            return group == ENV_GROUP
        return group != ENV_GROUP and fnmatch.fnmatchcase(key_group, group)

    matches = [(group, glob, entry)
               for group, entries in (stack_yaml_keys or {}).items() if group_matches(group)
               for glob, entry in (entries or {}).items() if fnmatch.fnmatchcase(path, glob)]
    return sorted(matches, key=lambda match: (bool(GLOB_CHARS.search(match[1])), -len(match[1])))  # stable on ties


def glob_allow_real_on_vault(glob: str, entry: object, key_info: dict) -> bool:
    """True when a glob allow_real entry is the best match of a Vault key. A glob such as * would let a whole real
    credential file into the stack, so a Vault key needs an exact allow_real entry, or a swap."""
    return (_verb_of(entry) == "allow_real" and bool(GLOB_CHARS.search(glob))
            and (key_info or {}).get("source") == "vault")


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

    key_groups = list((keys.get("files") or {}).items()) + [(ENV_GROUP, keys.get(ENV_GROUP) or {})]
    for key_group, paths in key_groups:
        for path, info in paths.items():
            label = _entry_label(key_group, path)
            matches = ranked_entries(stack_yaml_keys, key_group, path)
            used.update((group, glob) for group, glob, _ in matches)
            if not matches:
                unclassified.append(label)
            elif glob_allow_real_on_vault(matches[0][1], matches[0][2], info):
                unclassified.append(f"{label} ({GLOB_REAL_ON_VAULT})")
            elif _verb_of(matches[0][2]) == "allow" and (info or {}).get("markers"):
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
    except (OSError, ValueError) as error:  # handled: prints the error and returns 2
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
