#!/usr/bin/env bash
# The runner helper library (Task 20 Part B, rulings R69-R74) against stdlib fakes on localhost: an app behind the
# recorder, the Pub/Sub emulator publish path, and the fake-gcs listing, plus temp tap, call log, and fault files.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
work_dir="$(cd "$work_dir" && pwd -P)"
export HOME="$work_dir/home"
mkdir -p "$HOME"

cat > "$work_dir/driver.py" <<'PY'
"""Test driver: prints one '<PASS|FAIL><TAB><label>' line per check."""
import base64, email.parser, email.policy, importlib.util, json, os, re, stat, sys, threading, time, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
SLOWDOWN = int(os.environ.get("WSTACK_TEST_SLOWDOWN", "1"))  # run-all.sh sets it when files share the CPU
helper_file, work_dir = sys.argv[1:3]

PROJECT = "wstack-local"
SECRET = "made-up-secret-body"
PAGE_SIZE = 2  # the fake pages the object list, so storage_list must follow nextPageToken


def check(label, condition):
    try:
        ok = bool(condition())
    except Exception as error:  # a check that raises is a failed check, with the reason in its label
        ok, label = False, f"{label} (raised {type(error).__name__}: {error})"
    print(f"{'PASS' if ok else 'FAIL'}\t{label}")


def raised(call):
    """The exception that call raises, or None."""
    try:
        call()
    except Exception as error:
        return error
    return None


class Fake:
    requests = []  # (method, path, headers, body)
    objects = {"videos-in": ["a/one.json", "a/two.json", "b/three.json", "b/four.json", "c/five.json"],
               "videos-out": []}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, code, body, content_type="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def handle_any(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        Fake.requests.append((self.command, self.path, dict(self.headers), body))
        if self.path == "/items/42":
            return self.reply(200, {"id": 42, "name": "made-up item"})
        if self.path in ("/secret-500", "/not-json"):
            return self.reply(500 if self.path == "/secret-500" else 200, SECRET.encode(), "text/plain")
        if self.path == "/cut":
            self.send_response(200)
            self.send_header("Content-Length", "100")
            self.end_headers()
            return self.wfile.write(SECRET.encode())  # HTTP/1.0: the connection closes after a short body
        if self.path == f"/v1/projects/{PROJECT}/topics/gone-topic:publish":
            return self.reply(404, {"error": {"code": 404, "message": SECRET}})
        if re.fullmatch(rf"/v1/projects/{PROJECT}/topics/[a-z-]+:publish", self.path):
            return self.reply(200, {"messageIds": ["7"]})
        if self.command == "POST" and self.path == f"/storage/v1/b?project={PROJECT}":
            name = json.loads(body)["name"]
            if name in Fake.objects:
                return self.reply(409, {"error": {"code": 409, "message": SECRET}})
            Fake.objects[name] = []
            return self.reply(200, {"name": name})
        upload = re.fullmatch(r"/upload/storage/v1/b/([^/?]+)/o\?uploadType=media&name=(.+)", self.path)
        if self.command == "POST" and upload:
            bucket, name = (urllib.parse.unquote(part) for part in upload.groups())
            if bucket == "full-bucket":
                return self.reply(507, {"error": {"code": 507, "message": SECRET}})
            if bucket not in Fake.objects:
                return self.reply(404, {"error": {"code": 404, "message": SECRET}})
            Fake.objects[bucket] = Fake.objects[bucket] + [name]
            return self.reply(200, {"name": name, "size": str(len(body))})
        listing = re.fullmatch(r"/storage/v1/b/([^/?]+)/o(?:\?pageToken=(\d+))?", self.path)
        if listing:
            names = Fake.objects.get(urllib.parse.unquote(listing.group(1)))
            if names is None:
                return self.reply(404, {"error": {"code": 404, "message": SECRET}})
            start = int(listing.group(2) or 0)
            page = {"kind": "storage#objects", "items": [{"name": name} for name in names[start:start + PAGE_SIZE]]}
            if start + PAGE_SIZE < len(names):
                page["nextPageToken"] = str(start + PAGE_SIZE)
            return self.reply(200, page if page["items"] else {"kind": "storage#objects"})
        self.reply(200, {})

    do_GET = do_POST = do_PUT = handle_any


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
host = f"127.0.0.1:{server.server_address[1]}"
recorder_dir, taps_dir = f"{work_dir}/recorder", f"{work_dir}/taps"
os.makedirs(recorder_dir)
os.makedirs(taps_dir)
fault_file, calls_file, tap_file = f"{recorder_dir}/fault.json", f"{recorder_dir}/calls.jsonl", f"{taps_dir}/messages.jsonl"
os.environ.update({
    "WSTACK_URL_WORKER_A": f"http://{host}", "WSTACK_PUBSUB_HOST": host, "WSTACK_GCS_HOST": host,
    "WSTACK_PROJECT": PROJECT, "WSTACK_RUN_ID": "run-20261129-0101",
    "WSTACK_RECORDER_PORTS": json.dumps({"stub": 18000, "client-c->worker-a": 18001, "worker-a->worker-b": 18002,
                                         "runner->worker-a": 18003, "worker-b->legacy-d": 18000}),
    "WSTACK_FAULT_FILE": fault_file, "WSTACK_CALLS_FILE": calls_file, "WSTACK_TAP_FILE": tap_file})

spec = importlib.util.spec_from_file_location("wstack_stack", helper_file)  # the runner loads it this way
helper = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helper)
stack = helper.stack

check("stack.injected starts false (R73)", lambda: stack.injected is False)
check("run_id comes from WSTACK_RUN_ID (R69)", lambda: stack.run_id == "run-20261129-0101")

# http
answer = stack.http("worker-a", "GET", "/items/42")
check("http returns the fake's JSON and status",
      lambda: answer.status == 200 and answer.json() == {"id": 42, "name": "made-up item"})
check("http goes to WSTACK_URL_<APP> with the path", lambda: Fake.requests[-1][:2] == ("GET", "/items/42"))
missing = raised(lambda: stack.http("legacy-d", "GET", "/items/42"))
check("an app name maps to its upper-case variable with _ for -",
      lambda: isinstance(missing, KeyError) and "WSTACK_URL_LEGACY_D" in str(missing))
stack.http("worker-a", "PUT", "/items/42", json={"status": "done"}, headers={"X-Made-Up": "one"})
method, path, headers, body = Fake.requests[-1]
check("json= sends a JSON body with its content type",
      lambda: method == "PUT" and json.loads(body) == {"status": "done"}
      and headers["Content-Type"] == "application/json")
check("headers= arrive", lambda: headers["X-Made-Up"] == "one")
video = b"\x00\x01\r\n--made-up video bytes"
stack.http("worker-a", "POST", "/folders",
           files={"video": ("clip one.mp4", video), "meta": ("meta.json", b'{"folder": "a"}')})
method, path, headers, body = Fake.requests[-1]
upload = email.parser.BytesParser(policy=email.policy.HTTP).parsebytes(
    f"Content-Type: {headers['Content-Type']}\r\n\r\n".encode() + body)
parts = [(part.get_param("name", header="content-disposition"), part.get_filename(), part.get_payload(decode=True),
          part.get_content_type()) for part in upload.iter_parts()]
check("multipart files arrive with their field names, file names, bytes, and types",
      lambda: headers["Content-Type"].startswith("multipart/form-data; boundary=")
      and parts == [("video", "clip one.mp4", video, "video/mp4"),
                    ("meta", "meta.json", b'{"folder": "a"}', "application/json")])
check("json= and files= together is an error",
      lambda: isinstance(raised(lambda: stack.http("worker-a", "POST", "/x", json={}, files={"f": ("a", b"")})),
                         ValueError))

# R74: no error text holds a response body
server_error = stack.http("worker-a", "GET", "/secret-500")
check("an error status comes back as a Response that keeps the body for the scenario (R74)",
      lambda: server_error.status == 500 and server_error.text == SECRET)
not_json = raised(lambda: stack.http("worker-a", "GET", "/not-json").json())
check(".json() on a non-JSON body raises with no body in its text (R74)",
      lambda: not_json is not None and SECRET not in str(not_json) and SECRET not in repr(not_json))
cut = raised(lambda: stack.http("worker-a", "GET", "/cut"))
check("a reply cut short raises with no body in its text (R74)",
      lambda: cut is not None and SECRET not in str(cut) and SECRET not in repr(cut))

# publish
stack.injected = False
message_id = stack.publish("orders-created", b"made-up order")
method, path, headers, body = Fake.requests[-1]
check("publish posts base64 data to /v1/projects/<p>/topics/<t>:publish",
      lambda: (method, path) == ("POST", f"/v1/projects/{PROJECT}/topics/orders-created:publish")
      and json.loads(body) == {"messages": [{"data": base64.b64encode(b"made-up order").decode()}]})
check("publish returns the message id", lambda: message_id == "7")
check("a publish marks the scenario injected (R72)", lambda: stack.injected is True)
publish_error = raised(lambda: stack.publish("gone-topic", b"made-up order"))
check("a publish error names the status and no body",
      lambda: publish_error is not None and "404" in str(publish_error) and SECRET not in str(publish_error))


# wait_message
def tap_line(topic, data):
    return json.dumps({"topic": topic, "tap_started": "2026-11-29T01:00:00Z", "received": "2026-11-29T01:00:01Z",
                       "data_b64": base64.b64encode(data).decode(), "attributes": {}}) + "\n"


def append(path, text):
    with open(path, "a", encoding="utf-8") as handle:
        handle.write(text)


is_order = lambda line: base64.b64decode(line["data_b64"]).startswith(b"made-up order")
check("wait_message on a missing tap file raises TimeoutError",
      lambda: isinstance(raised(lambda: stack.wait_message("orders-created", is_order, 0.2)), TimeoutError))
append(tap_file, tap_line("orders-done", b"made-up order zero") + tap_line("orders-created", b"made-up other")
       + tap_line("orders-created", b"made-up order one") + tap_line("orders-created", b"made-up order two"))
first = stack.wait_message("orders-created", is_order, 1)
check("wait_message returns the first matching line of that topic",
      lambda: first == json.loads(tap_line("orders-created", b"made-up order one")))
began = time.monotonic()
timeout_error = raised(lambda: stack.wait_message("orders-created", lambda line: False, 0.4))
elapsed = time.monotonic() - began
check("wait_message raises TimeoutError after its timeout",
      lambda: isinstance(timeout_error, TimeoutError) and 0.4 <= elapsed < 2 * SLOWDOWN)
check("the timeout text names the topic and no data",
      lambda: "orders-created" in str(timeout_error) and "made-up" not in str(timeout_error))
late = tap_line("late-topic", b"made-up late")
append(tap_file, late[:30])
check("a line still being written is skipped",
      lambda: isinstance(raised(lambda: stack.wait_message("late-topic", lambda line: True, 0.2)), TimeoutError))
threading.Timer(0.3, append, (tap_file, late[30:])).start()
check("a message that arrives during the wait is found",
      lambda: stack.wait_message("late-topic", lambda line: True, 5) == json.loads(late))

# storage_list (R73)
check("storage_list follows nextPageToken and returns the object names",
      lambda: stack.storage_list("videos-in") == Fake.objects["videos-in"])
check("an empty bucket lists no names", lambda: stack.storage_list("videos-out") == [])
missing_bucket = raised(lambda: stack.storage_list("no-such-bucket"))
check("a storage error names the status and no body",
      lambda: missing_bucket is not None and "404" in str(missing_bucket) and SECRET not in str(missing_bucket))

# calls (R70)
check("calls before any call log is empty", lambda: stack.calls("client-c->worker-a") == [])
call_rows = [{"port": 18001, "method": "POST", "path": "/folders", "status": 200, "injected": None,
              "time": "2026-11-29T01:00:02Z"},
             {"port": 18002, "method": "GET", "path": "/jobs", "status": 200, "injected": None,
              "time": "2026-11-29T01:00:03Z"},
             {"port": 18001, "method": "POST", "path": "/folders", "status": 503, "injected": "status:503",
              "time": "2026-11-29T01:00:04Z"}]
append(calls_file, "".join(json.dumps(row) + "\n" for row in call_rows) + '{"port": 18001, "meth')
check("calls returns the call log lines of that edge's port, in order",
      lambda: stack.calls("client-c->worker-a") == [call_rows[0], call_rows[2]]
      and stack.calls("worker-a->worker-b") == [call_rows[1]])
check("a runner edge with no calls returns none", lambda: stack.calls("runner->worker-a") == [])
unknown = raised(lambda: stack.calls("legacy-d->worker-b"))
check("calls on an unknown edge raises KeyError with the edge name",
      lambda: isinstance(unknown, KeyError) and "legacy-d->worker-b" in str(unknown))

# inject (R71)
check("inject with no fault file writes one entry",
      lambda: stack.inject("worker-a->worker-b", {"drop": True}, 1) is None
      and json.load(open(fault_file)) == {"18002": {"drop": True, "count": 1}})
with open(fault_file, "w") as handle:
    json.dump({"18002": {"status": 500, "count": 1}, "18001": {"delay": 1, "count": 3}}, handle)
stack.injected = False
stack.inject("client-c->worker-a", {"status": 503}, 2)
check("inject sets the edge's port entry to the fault plus count and keeps the other entries",
      lambda: json.load(open(fault_file)) == {"18002": {"status": 500, "count": 1},
                                              "18001": {"status": 503, "count": 2}})
check("inject marks the scenario injected", lambda: stack.injected is True)
check("the fault file is readable by the recorder user (0644)",
      lambda: stat.S_IMODE(os.stat(fault_file).st_mode) == 0o644)
check("inject leaves no temp file", lambda: sorted(os.listdir(recorder_dir)) == ["calls.jsonl", "fault.json"])
before = open(fault_file).read()
stack.injected = False
stub_error = raised(lambda: stack.inject("stub", {"status": 503}, 1))
check("inject on a stub edge raises ValueError (R71)",
      lambda: isinstance(stub_error, ValueError) and "stub edges have no fault listener" in str(stub_error))
real_stub_error = raised(lambda: stack.inject("worker-b->legacy-d", {"status": 503}, 1))
check("inject on a real stub edge name raises ValueError (R96)",
      lambda: isinstance(real_stub_error, ValueError) and "stub edges have no fault listener" in str(real_stub_error))
unknown = raised(lambda: stack.inject("legacy-d->worker-b", {"status": 503}, 1))
check("inject on an unknown edge raises KeyError with the edge name",
      lambda: isinstance(unknown, KeyError) and "legacy-d->worker-b" in str(unknown))
bad_forms = [({"status": 503, "delay": 1}, 1), ({"crash": True}, 1), ("status:503", 1), ({"status": 503}, 0)]
check("a fault that is not one of status, delay, drop, or a count below 1 raises ValueError",
      lambda: all(isinstance(raised(lambda: stack.inject("client-c->worker-a", fault, count)), ValueError)
                  for fault, count in bad_forms))
check("a refused inject changes no file and marks nothing",
      lambda: open(fault_file).read() == before and stack.injected is False)

# wait_until
attempts = []
check("wait_until returns when the check is true",
      lambda: stack.wait_until(lambda: attempts.append(1) or len(attempts) == 3, 5, 0.05) is None
      and len(attempts) == 3)


def failing_check():
    attempts.append(1)
    raise ValueError(f"made-up reason {len(attempts)}")


attempts = []
began = time.monotonic()
until_error = raised(lambda: stack.wait_until(failing_check, 0.3, 0.05))
elapsed = time.monotonic() - began
check("wait_until raises TimeoutError with the last exception text",
      lambda: isinstance(until_error, TimeoutError) and f"made-up reason {len(attempts)}" in str(until_error)
      and len(attempts) > 1 and 0.3 <= elapsed < 2 * SLOWDOWN)
check("wait_until on a check that stays false raises TimeoutError",
      lambda: isinstance(raised(lambda: stack.wait_until(lambda: False, 0.1, 0.05)), TimeoutError))

# R157: a scenario starts with no fault and no log line of an earlier scenario
append(calls_file, "\n")  # ends the partial call line above
stack.inject("client-c->worker-a", {"status": 503}, 3)
stack._start_scenario()
check("R157: a new scenario starts with an empty fault file, not injected",
      lambda: json.load(open(fault_file)) == {} and stack.injected is False
      and stat.S_IMODE(os.stat(fault_file).st_mode) == 0o644)
check("R157: calls() reads no line of an earlier scenario", lambda: stack.calls("client-c->worker-a") == [])
check("R157: wait_message reads no line of an earlier scenario",
      lambda: isinstance(raised(lambda: stack.wait_message("orders-created", is_order, 0.2)), TimeoutError))
append(calls_file, json.dumps(call_rows[0]) + "\n")
append(tap_file, tap_line("orders-created", b"made-up order three"))
check("R157: calls() and wait_message read the lines of this scenario",
      lambda: stack.calls("client-c->worker-a") == [call_rows[0]]
      and stack.wait_message("orders-created", is_order, 1) == json.loads(tap_line("orders-created",
                                                                                    b"made-up order three")))
# stack.stub: per-scenario stub content in the render volume, read by the recorder
stub_file = f"{work_dir}/render/stubs/runtime.json"
os.environ["WSTACK_STUB_FILE"] = stub_file
stack._start_scenario()
stack.stub("legacy-d", "orders/1", {"id": 1})
stack.stub("legacy-d", "report.txt", "made-up report", status=503)
stack.stub("legacy-e", "blob", b"\x00\x01")
stubs = json.load(open(stub_file))
check("stack.stub writes one entry per <to app>/<path> with status, base64 body, and content type",
      lambda: stubs == {"legacy-d/orders/1": {"status": 200, "body_b64": base64.b64encode(b'{"id": 1}').decode(),
                                              "content_type": "application/json"},
                        "legacy-d/report.txt": {"status": 503, "body_b64": base64.b64encode(b"made-up report").decode(),
                                                "content_type": "text/plain"},
                        "legacy-e/blob": {"status": 200, "body_b64": "AAE=",
                                          "content_type": "application/octet-stream"}})
check("the stub file is readable by the recorder user (0644)",
      lambda: stat.S_IMODE(os.stat(stub_file).st_mode) == 0o644)
check("stack.stub does not mark the scenario injected: it replaces an app outside the stack",
      lambda: stack.injected is False)
bad_paths = ["", "/orders", "../x", "a/../b", "a/..", "a%2e%2e/b", "a%2Fb", "a\\b", "a\x00b", "a?b=1"]
check("stack.stub refuses an empty, absolute, .., encoded, backslash, NUL, or query path",
      lambda: all(isinstance(raised(lambda path=path: stack.stub("legacy-d", path, "x")), ValueError)
                  for path in bad_paths))
check("stack.stub refuses a bad app name, a bad status, and a body that is not bytes, str, dict, or list",
      lambda: all(isinstance(error, ValueError) for error in (
          raised(lambda: stack.stub("../legacy-d", "a", "x")), raised(lambda: stack.stub("legacy-d", "a", "x", status=99)),
          raised(lambda: stack.stub("legacy-d", "a", "x", status=True)), raised(lambda: stack.stub("legacy-d", "a", 3)))))
check("a refused stub changes the stub file not at all", lambda: json.load(open(stub_file)) == stubs)
stack._start_scenario()
check("a new scenario removes every runtime stub", lambda: not os.path.exists(stub_file))
stack._start_scenario()
check("a new scenario with no stub file is fine", lambda: not os.path.exists(stub_file))
# storage_put: uploads bytes to the storage emulator, and creates the bucket first
put_result = stack.storage_put("videos-new", "a/b c.bin", b"\x00made-up bytes")
creates = [r for r in Fake.requests if r[0] == "POST" and r[1].startswith("/storage/v1/b?")]
uploads = [r for r in Fake.requests if r[1].startswith("/upload/")]
check("storage_put creates a missing bucket, then uploads the bytes under the object name, and returns None",
      lambda: put_result is None and json.loads(creates[-1][3]) == {"name": "videos-new"}
      and uploads[-1][1] == "/upload/storage/v1/b/videos-new/o?uploadType=media&name=a%2Fb%20c.bin"
      and uploads[-1][3] == b"\x00made-up bytes" and stack.storage_list("videos-new") == ["a/b c.bin"])
stack.storage_put("videos-in", "d/six.json", b"{}")
check("storage_put into a bucket that exists goes on after the 409 of the create",
      lambda: stack.storage_list("videos-in")[-1] == "d/six.json")
Fake.objects["full-bucket"] = []
put_error = raised(lambda: stack.storage_put("full-bucket", "x", b"x"))
check("a non-2xx upload raises with the status and no body",
      lambda: isinstance(put_error, RuntimeError) and "507" in str(put_error) and SECRET not in str(put_error))
check("storage_put takes bytes only",
      lambda: isinstance(raised(lambda: stack.storage_put("videos-in", "x", "text")), TypeError))
server.shutdown()
PY

check_out="$(python3 -I "$work_dir/driver.py" "$repo_root/scripts/stack/runner/wstack_stack.py" "$work_dir" 2>&1)" || true
while IFS= read -r line; do
  case "$line" in
    PASS$'\t'*) assert "${line#*$'\t'}" true ;;
    FAIL$'\t'*) assert "${line#*$'\t'}" false ;;
    *) echo "$line" ;;
  esac
done <<< "$check_out"
assert "the driver ran 58 checks" '[ "$(printf "%s\n" "$check_out" | grep -c "^PASS\|^FAIL")" = 58 ]'
finish
