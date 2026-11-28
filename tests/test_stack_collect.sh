#!/usr/bin/env bash
# The collector parts of stack-collect.sh that need no Docker: the base64 decoding of HAR bodies and tap lines (ruling
# R88), the scenario windows (R92), the commits of the chosen trees (R92), the storage listing against a stdlib fake
# of fake-gcs-server, the CLI error lines, and the bad calls of stack-logs.sh and stack-collect.sh.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
work_dir="$(cd "$work_dir" && pwd -P)"

cat > "$work_dir/driver.py" <<'PY'
"""Test driver: prints one '<PASS|FAIL><TAB><label>' line per check."""
import base64, copy, json, os, subprocess, sys, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
stack_dir, work_dir = sys.argv[1:3]
sys.path.insert(0, stack_dir)
from stack_collect import commits, decode_har, decode_tap_line, storage_listing, windows

SECRET = "made-up-T0ken-value-42"
CLI = [sys.executable, "-I", f"{stack_dir}/stack_collect.py"]


def check(label, condition):
    try:
        ok = bool(condition())
    except Exception as error:  # a check that raises is a failed check, with the reason in its label
        ok, label = False, f"{label} (raised {type(error).__name__}: {error})"
    print(f"{'PASS' if ok else 'FAIL'}\t{label}")


def b64(data):
    return base64.b64encode(data).decode()


# R88: HAR bodies
binary_body = b"\x01" * 60 + b"token=" + SECRET.encode() + b"\x02" * 40
har = {"log": {"version": "1.2", "entries": [
    {"request": {"url": "http://recorder:18001/blob"},
     "response": {"status": 200, "content": {"size": 128, "mimeType": "application/octet-stream",
                                              "text": b64(binary_body), "encoding": "base64"}}},
    {"response": {"status": 200, "content": {"size": 4, "text": b64(b"\xff\xfe\x00\x81"), "encoding": "base64"}}},
    {"response": {"status": 200, "content": {"size": 2, "mimeType": "text/plain", "text": "ok"}}},
    {"request": {"url": "http://recorder:18001/dropped"}},
]}}
har_before = copy.deepcopy(har)
decoded = decode_har(har)
entries = decoded["log"]["entries"]
check("a base64 body with UTF-8 bytes becomes its text",
      lambda: entries[0]["response"]["content"]["text"] == binary_body.decode())
check("the encoding field of a decoded body is gone",
      lambda: all("encoding" not in entry.get("response", {}).get("content", {}) for entry in entries))
check("a base64 body that is not UTF-8 becomes <binary, N bytes>",
      lambda: entries[1]["response"]["content"]["text"] == "<binary, 4 bytes>")
check("the other content fields and a text body stay as they were",
      lambda: entries[0]["response"]["content"]["mimeType"] == "application/octet-stream"
      and entries[2] == har_before["log"]["entries"][2])
check("an entry with no response stays as it was", lambda: entries[3] == har_before["log"]["entries"][3])
check("decode_har does not change its input", lambda: har == har_before)
check("the secret is in the decoded HAR text and not in the raw one",
      lambda: SECRET in json.dumps(decoded) and SECRET not in json.dumps(har))

# R88: tap lines
tap_line = {"topic": "orders-created", "tap_started": "t0", "received": "t1",
            "data_b64": b64(json.dumps({"order": 1, "token": SECRET}).encode()), "attributes": {"kind": "made-up"}}
tap_before = copy.deepcopy(tap_line)
decoded_line = decode_tap_line(tap_line)
check("a tap line gets data with the decoded message and loses data_b64",
      lambda: json.loads(decoded_line["data"])["token"] == SECRET and "data_b64" not in decoded_line)
check("the other tap fields stay", lambda: {key: decoded_line[key] for key in ("topic", "tap_started", "received",
                                                                               "attributes")}
      == {key: tap_before[key] for key in ("topic", "tap_started", "received", "attributes")})
check("a tap message that is not UTF-8 becomes <binary, N bytes>",
      lambda: decode_tap_line({**tap_line, "data_b64": b64(b"\xc3\x28\xa0")})["data"] == "<binary, 3 bytes>")
check("decode_tap_line does not change its input", lambda: tap_line == tap_before)

# R92: scenario windows
rows = [{"file": "features/video-optimize.py", "scenario": "round_trip_completes", "result": "pass",
         "started": "2026-11-29T04:20:31.2Z", "duration_s": 12.5},
        {"file": "features/video-optimize.py", "scenario": "legacy_path", "result": "not runnable", "started": None,
         "duration_s": 0},
        {"file": "/abs/features/orders.py", "scenario": "publish_fails", "result": "fail",
         "started": "2026-11-29T23:59:59.9Z", "duration_s": 0.4}]
check("one window per row with a start time, folder <file stem>.<scenario>",
      lambda: [window[0] for window in windows(rows)] == ["video-optimize.round_trip_completes", "orders.publish_fails"])
check("the window runs from the start to 1 s after the end",
      lambda: windows(rows)[0][1:] == ("2026-11-29T04:20:31.200000Z", "2026-11-29T04:20:44.700000Z"))
check("a window end crosses midnight", lambda: windows(rows)[1][2] == "2026-11-30T00:00:01.300000Z")


def raises_value_error(call):
    try:
        call()
    except ValueError:
        return True
    return False


check("a scenario name that is not a plain name is refused",
      lambda: raises_value_error(lambda: windows([{**rows[0], "scenario": "../escape"}])))
check("a start time in another format is refused",
      lambda: raises_value_error(lambda: windows([{**rows[0], "started": "2026-11-29 04:20:31"}])))

# R92: commits from live git
def git(path, *args):
    return subprocess.run(["git", "-C", path, *args], check=True, capture_output=True, text=True).stdout.strip()


trees = {}
for app, branch in (("example-service", "main"), ("env-repo", "release")):
    tree = os.path.join(work_dir, "trees", app)
    os.makedirs(tree)
    git(tree, "init", "-q", "-b", branch)
    with open(os.path.join(tree, "README"), "w") as handle:
        handle.write("made-up\n")
    git(tree, "add", "README")
    git(tree, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "init")
    trees[app] = tree
with open(os.path.join(trees["env-repo"], "README"), "a") as handle:
    handle.write("an edit\n")
plan = {"services": {"example-service": {"repo_path": trees["example-service"], "chosen_tree": trees["example-service"]},
                     "worker-a": {"repo_path": "/nowhere/worker-a", "chosen_tree": "/nowhere/worker-a"}},
        "env_repo": {"app": "env-repo", "repo_path": trees["env-repo"], "chosen_tree": trees["env-repo"]}}
found = commits(plan)
check("commits has each service and the env repo", lambda: sorted(found) == ["env-repo", "example-service", "worker-a"])
check("a clean tree: path, branch, sha, and dirty false",
      lambda: found["example-service"] == {"path": trees["example-service"], "branch": "main",
                                           "sha": git(trees["example-service"], "rev-parse", "HEAD"), "dirty": False})
check("an edited tree is dirty, with its own branch",
      lambda: found["env-repo"]["dirty"] is True and found["env-repo"]["branch"] == "release")
check("a tree that git cannot read gets nulls and stops nothing",
      lambda: found["worker-a"] == {"path": "/nowhere/worker-a", "branch": None, "sha": None, "dirty": None})


# storage listing against a fake of the fake-gcs-server JSON API
class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        pages = {"/storage/v1/b": {"items": [{"name": "videos-out", "id": "x"}, {"name": "videos-in", "id": "y"}]},
                 "/storage/v1/b/videos-in/o": {"items": [{"name": "a/one.json", "size": "3", "md5Hash": "h"}],
                                               "nextPageToken": "p2"},
                 "/storage/v1/b/videos-in/o?pageToken=p2": {"items": [{"name": "a/two.json", "size": "9"}]},
                 "/storage/v1/b/videos-out/o": {}}
        page = pages.get(self.path)
        data = json.dumps(page).encode()
        self.send_response(200 if page is not None else 404)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
gcs = f"127.0.0.1:{server.server_address[1]}"
check("storage lists bucket and object names only, across object pages",
      lambda: storage_listing(gcs) == {"videos-in": ["a/one.json", "a/two.json"], "videos-out": []})
storage_cli = subprocess.run(CLI + ["storage", gcs], capture_output=True, text=True)
check("the storage command prints the listing as JSON",
      lambda: storage_cli.returncode == 0 and json.loads(storage_cli.stdout)["videos-out"] == [])
server.shutdown()

# the command line
har_path, taps_path = os.path.join(work_dir, "http.har"), os.path.join(work_dir, "messages.jsonl")
with open(har_path, "w") as handle:
    json.dump(har, handle)
with open(taps_path, "w") as handle:
    handle.write(json.dumps(tap_line) + "\n" + json.dumps({**tap_line, "data_b64": b64(b"second")}) + "\n")
har_cli = subprocess.run(CLI + ["har", har_path], capture_output=True, text=True)
check("the har command prints the decoded HAR",
      lambda: har_cli.returncode == 0 and json.loads(har_cli.stdout) == decoded)
taps_cli = subprocess.run(CLI + ["taps", taps_path], capture_output=True, text=True)
check("the taps command prints one decoded line per message",
      lambda: [json.loads(line)["data"] for line in taps_cli.stdout.splitlines()] == [decoded_line["data"], "second"])
missing = subprocess.run(CLI + ["taps", os.path.join(work_dir, "none.jsonl")], capture_output=True, text=True)
check("no tap file prints nothing and exits 0", lambda: missing.returncode == 0 and missing.stdout == "")
with open(taps_path, "w") as handle:
    handle.write('{"data_b64": "not json ' + SECRET + "\n")
broken = subprocess.run(CLI + ["taps", taps_path], capture_output=True, text=True)
check("a broken input exits 1 with one fixed line and no content",
      lambda: broken.returncode == 1 and broken.stderr == "stack-collect: taps failed\n" and SECRET not in broken.stdout)
no_har = subprocess.run(CLI + ["har", os.path.join(work_dir, "none.har")], capture_output=True, text=True)
check("a missing HAR exits 1", lambda: no_har.returncode == 1 and no_har.stderr == "stack-collect: har failed\n")
results_path = os.path.join(work_dir, "results.json")
with open(results_path, "w") as handle:
    json.dump(rows, handle)
windows_cli = subprocess.run(CLI + ["windows", results_path], capture_output=True, text=True)
check("the windows command prints <folder> TAB <since> TAB <until> lines",
      lambda: windows_cli.stdout.splitlines()[0]
      == "video-optimize.round_trip_completes\t2026-11-29T04:20:31.200000Z\t2026-11-29T04:20:44.700000Z")
versions_cli = subprocess.run(CLI + ["versions", f"{stack_dir}/images.json", "29.1.0", "5.5.0"],
                              capture_output=True, text=True)
check("the versions command prints images.json and both versions",
      lambda: json.loads(versions_cli.stdout)["docker"] == "29.1.0" and json.loads(versions_cli.stdout)["compose"]
      == "5.5.0" and "mitmproxy" in json.loads(versions_cli.stdout)["images"])
check("a bad call exits 2", lambda: subprocess.run(CLI + ["har"], capture_output=True).returncode == 2)
PY

check_out="$(python3 -I "$work_dir/driver.py" "$repo_root/scripts/stack" "$work_dir" 2>&1)" || true
while IFS= read -r line; do
  case "$line" in
    PASS$'\t'*) assert "${line#*$'\t'}" true ;;
    FAIL$'\t'*) assert "${line#*$'\t'}" false ;;
    *) echo "$line" ;;
  esac
done <<< "$check_out"
assert "the driver ran 30 checks" '[ "$(printf "%s\n" "$check_out" | grep -c "^PASS\|^FAIL")" = 30 ]'

echo "== bad calls (no Docker)"
export HOME="$work_dir/home"
logs_sh="$repo_root/scripts/stack-logs.sh"
collect_sh="$repo_root/scripts/stack/stack-collect.sh"
call_status() { local status=0; "$@" >/dev/null 2>&1 || status=$?; echo "$status"; }
echo '[]' > "$work_dir/results.json"
mkdir -p "$work_dir/full-bundle" && touch "$work_dir/full-bundle/old.log"
assert "stack-logs.sh with one argument exits 2" '[ "$(call_status bash "$logs_sh" example-1a2b3c4d)" = 2 ]'
assert "stack-logs.sh with a bad stack id exits 2" '[ "$(call_status bash "$logs_sh" "../x" worker-a)" = 2 ]'
assert "stack-logs.sh with a bad --since value exits 2" \
  '[ "$(call_status bash "$logs_sh" example-1a2b3c4d worker-a --since "1h;x")" = 2 ]'
assert "stack-logs.sh for a stack with no compose files exits 2" \
  '[ "$(call_status bash "$logs_sh" example-1a2b3c4d worker-a)" = 2 ]'
assert "stack-collect.sh with two arguments exits 2" \
  '[ "$(call_status bash "$collect_sh" example-1a2b3c4d "$work_dir/bundle")" = 2 ]'
assert "stack-collect.sh with no results file exits 2" \
  '[ "$(call_status bash "$collect_sh" example-1a2b3c4d "$work_dir/bundle" "$work_dir/none.json")" = 2 ]'
assert "stack-collect.sh refuses a bundle folder that is not empty, and keeps it" \
  '[ "$(call_status bash "$collect_sh" example-1a2b3c4d "$work_dir/full-bundle" "$work_dir/results.json")" = 2 ] && [ -f "$work_dir/full-bundle/old.log" ]'
assert "stack-collect.sh for a stack with no compose files exits 2" \
  '[ "$(call_status bash "$collect_sh" example-1a2b3c4d "$work_dir/bundle" "$work_dir/results.json")" = 2 ]'
finish
