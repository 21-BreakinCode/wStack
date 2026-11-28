#!/usr/bin/env python3
"""The collectors of stack-collect.sh (spec section 12, rulings R88, R91, R92, and R95). har, taps, and storage run in
the tools container. har and taps print their JSON already redacted, string by string, so no text pass breaks the JSON.
storage prints raw names to the redact step there. windows, commits, and versions run on the host and read no service
output. Standard library only. An error prints one fixed line, because an error message can quote raw evidence."""
from __future__ import annotations

import base64
import json
import os
import re
import subprocess
import sys
import urllib.parse
import urllib.request
from datetime import datetime, timedelta

STACK_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, STACK_DIR)
from stack_redact import DEFAULT_SECRETS, load_secrets, redact_line  # noqa: E402

USAGE = """usage: stack_collect.py har <http.har> [<secrets list>]
       stack_collect.py taps <messages.jsonl> [<secrets list>]
       stack_collect.py storage <gcs host:port>
       stack_collect.py windows <results.json>
       stack_collect.py commits <plan.json>
       stack_collect.py versions <images.json> <docker version> <compose version>"""
TIME_FORMAT = "%Y-%m-%dT%H:%M:%S.%fZ"  # results.json writes tenths, Docker reads the microseconds this writes back
WINDOW_TAIL_S = 1
FOLDER_NAME = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_.-]*")
TIMEOUT_S = 10
REDACT_LOG = os.path.join(os.path.dirname(STACK_DIR), "redact-log.sh")
PAIR_LISTS = ("headers", "queryString", "params", "cookies")  # the HAR name and value lists of mitmproxy savehar
ALWAYS_REDACTED = ("authorization", "set-cookie")  # ruling R95: whatever the name list says
REDACTED = "[REDACTED]"


def decoded_text(data: bytes) -> str:
    """The text of data when it is UTF-8, else "<binary, N bytes>" (ruling R88)."""
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        return f"<binary, {len(data)} bytes>"


def _decoded_content(content: dict) -> dict:
    if content.get("encoding") != "base64":
        return content
    rest = {key: value for key, value in content.items() if key != "encoding"}
    return {**rest, "text": decoded_text(base64.b64decode(content.get("text") or ""))}


def decode_har(har: dict) -> dict:
    """The HAR with each base64 response body written as its text, without the encoding field (ruling R88). A secret
    inside a base64 body matches none of its own forms, so the redaction and the scan need the text."""
    log = har.get("log") or {}
    entries = [{**entry, "response": {**entry["response"],
                                      "content": _decoded_content(entry["response"].get("content") or {})}}
               if isinstance(entry.get("response"), dict) else entry for entry in log.get("entries") or []]
    return {**har, "log": {**log, "entries": entries}}


def decode_tap_line(line: dict) -> dict:
    """A tap line with data_b64 replaced by data, the decoded message (ruling R88)."""
    rest = {key: value for key, value in line.items() if key != "data_b64"}
    return {**rest, "data": decoded_text(base64.b64decode(line.get("data_b64") or ""))}


def secret_names():
    """The pattern of the secret_names= line of scripts/redact-log.sh, so the text redaction and the JSON redaction
    use one name list (ruling R95). A missing line raises, so the collector fails closed."""
    with open(REDACT_LOG, encoding="utf-8") as handle:
        match = re.search(r"^secret_names='([^']+)'$", handle.read(), re.M)
    if not match:
        raise ValueError("redact-log.sh has no secret_names line")
    return re.compile(f"(?:{match.group(1)})", re.I)


def _is_secret_pair(list_name: str, pair, names) -> bool:
    """A name and value pair with a secret value: every cookie, every Authorization and Set-Cookie header, and each
    pair whose name matches the name list."""
    if not (isinstance(pair, dict) and isinstance(pair.get("name"), str) and "value" in pair):
        return False
    name = pair["name"]
    return list_name == "cookies" or name.lower() in ALWAYS_REDACTED or bool(names.fullmatch(name))


def _secret_pair_values(value, names) -> list:
    """The values of the secret pairs anywhere in value."""
    if isinstance(value, list):
        return [found for item in value for found in _secret_pair_values(item, names)]
    if not isinstance(value, dict):
        return []
    in_lists = [str(pair["value"]) for key in PAIR_LISTS if isinstance(value.get(key), list)
                for pair in value[key] if _is_secret_pair(key, pair, names)]
    return in_lists + [found for item in value.values() for found in _secret_pair_values(item, names)]


def _redact_text(text: str, secrets: list, names) -> str:
    """A string that holds a JSON object or list, such as a body or a Pub/Sub message, is parsed, redacted the same
    way, and written back as JSON text. Any other string gets the value redaction."""
    if text.lstrip()[:1] in ("{", "["):
        try:
            return json.dumps(_redact_json(json.loads(text), secrets, names))
        except ValueError:
            pass
    return redact_line(text, secrets)


def _redact_member(key: str, item, secrets: list, names):
    if key in PAIR_LISTS and isinstance(item, list):
        return [{**pair, "value": REDACTED} if _is_secret_pair(key, pair, names) else _redact_json(pair, secrets, names)
                for pair in item]
    return _redact_json(item, secrets, names)


def _redact_json(value, secrets: list, names):
    if isinstance(value, dict):
        return {redact_line(key, secrets): _redact_member(key, item, secrets, names) for key, item in value.items()}
    if isinstance(value, list):
        return [_redact_json(item, secrets, names) for item in value]
    return _redact_text(value, secrets, names) if isinstance(value, str) else value


def redact_evidence(value, secrets: list, names):
    """value with each string redacted at its own escape level, so a JSON-escaped secret is plain text again when it
    is matched (ruling R95). Each secret pair value becomes [REDACTED]. That value is also replaced in every other
    string, raw, after its auth scheme, and URL-encoded, for example a query value inside the request URL."""
    found = _secret_pair_values(value, names)
    forms = {form for text in found for form in (text, text.partition(" ")[2], urllib.parse.quote(text, safe=""),
                                                 urllib.parse.quote_plus(text)) if form}
    # the pair forms come first, so a Vault form that is also a pair value keeps its Vault label
    return _redact_json(value, [(form, REDACTED) for form in sorted(forms)] + list(secrets), names)


def _names(url: str) -> list:
    """The item names of one JSON API list, across its pages."""
    names, token = [], None
    while True:
        page_url = url + (f"?{urllib.parse.urlencode({'pageToken': token})}" if token else "")
        with urllib.request.urlopen(page_url, timeout=TIMEOUT_S) as response:
            page = json.load(response)
        names = names + [item["name"] for item in page.get("items") or []]
        token = page.get("nextPageToken")
        if not token:
            return names


def storage_listing(host: str) -> dict:
    """{bucket: [object names]} from fake-gcs-server at host, names only (ruling R91)."""
    base = f"http://{host}/storage/v1/b"
    return {bucket: sorted(_names(f"{base}/{urllib.parse.quote(bucket, safe='')}/o"))
            for bucket in sorted(_names(base))}


def _window(row: dict) -> tuple:
    folder = f"{os.path.splitext(os.path.basename(str(row['file'])))[0]}.{row['scenario']}"
    if not FOLDER_NAME.fullmatch(folder):
        raise ValueError(f"not a plain folder name: {folder}")
    start = datetime.strptime(row["started"], TIME_FORMAT)
    end = start + timedelta(seconds=float(row.get("duration_s") or 0) + WINDOW_TAIL_S)
    return folder, start.strftime(TIME_FORMAT), end.strftime(TIME_FORMAT)


def windows(rows: list) -> list:
    """(folder, since, until) for each results.json row with a start time (ruling R92). The folder is
    <file stem>.<scenario>. The window ends 1 s after the scenario ends."""
    return [_window(row) for row in rows if row.get("started")]


def _git(path: str, *args: str) -> str:
    return subprocess.run(["git", "-C", path, *args], check=True, capture_output=True, text=True).stdout.strip()


def tree_state(path: str) -> dict:
    """The path, branch (null when detached), sha, and dirty state of one tree, from live git. A tree that git cannot
    read gets nulls, so a lost tree does not stop the bundle."""
    try:
        return {"path": path, "branch": _git(path, "branch", "--show-current") or None,
                "sha": _git(path, "rev-parse", "HEAD"), "dirty": bool(_git(path, "status", "--porcelain"))}
    except (subprocess.CalledProcessError, OSError):
        return {"path": path, "branch": None, "sha": None, "dirty": None}


def commits(plan: dict) -> dict:
    """{app: tree state} of the chosen tree of each service and of the env repo (ruling R92)."""
    env_repo = plan.get("env_repo") or {}
    owners = {**(plan.get("services") or {}), **({env_repo["app"]: env_repo} if env_repo.get("app") else {})}
    return {app: tree_state(owner["chosen_tree"]) for app, owner in sorted(owners.items())
            if (owner or {}).get("chosen_tree")}


def _load(path: str):
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def _print_har(path: str, secrets_path: str) -> None:
    redacted = redact_evidence(decode_har(_load(path)), load_secrets(secrets_path), secret_names())
    print(json.dumps(redacted, indent=2))


def _print_taps(path: str, secrets_path: str) -> None:
    if not os.path.exists(path):  # the tap writes no file until a message comes
        return
    secrets, names = load_secrets(secrets_path), secret_names()
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            if line.strip():
                print(json.dumps(redact_evidence(decode_tap_line(json.loads(line)), secrets, names)))


def main(argv: list) -> int:
    secrets_path = argv[2] if len(argv) == 3 else DEFAULT_SECRETS
    commands = {
        ("har", 2): lambda: _print_har(argv[1], secrets_path),
        ("har", 3): lambda: _print_har(argv[1], secrets_path),
        ("taps", 2): lambda: _print_taps(argv[1], secrets_path),
        ("taps", 3): lambda: _print_taps(argv[1], secrets_path),
        ("storage", 2): lambda: print(json.dumps(storage_listing(argv[1]), indent=2)),
        ("windows", 2): lambda: print("".join(f"{folder}\t{since}\t{until}\n"
                                              for folder, since, until in windows(_load(argv[1]))), end=""),
        ("commits", 2): lambda: print(json.dumps(commits(_load(argv[1])), indent=2)),
        ("versions", 4): lambda: print(json.dumps({"images": _load(argv[1]), "docker": argv[2], "compose": argv[3]},
                                                  indent=2)),
    }
    command = commands.get((argv[0] if argv else "", len(argv)))
    if command is None:
        print(USAGE, file=sys.stderr)
        return 2
    try:
        command()
    except Exception:  # an error message can quote raw evidence, so only a fixed line leaves
        print(f"stack-collect: {argv[0]} failed", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
