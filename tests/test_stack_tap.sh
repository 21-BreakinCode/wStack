#!/usr/bin/env bash
# The Pub/Sub tap against a stdlib fake of the emulator REST paths: one tap per topic, no duplicate create, one JSONL
# line per message, acks, and counts-only output. Plain Python with a local fake server, no Docker.
set -euo pipefail
# test-lane: serial (it needs a picked port to stay closed)
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
work_dir="$(cd "$work_dir" && pwd -P)"

cat > "$work_dir/driver.py" <<'PY'
"""Test driver: prints one '<PASS|FAIL><TAB><label>' line per check."""
import base64, contextlib, io, json, os, re, socket, subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
stack_dir, work_dir = sys.argv[1:3]
sys.path.insert(0, stack_dir)
from stack_tap import tap_once

PROJECT = "wstack-local"
PAGE_SIZE = 2  # the fake pages the topic list, so the tap must follow nextPageToken


def check(label, condition):
    try:
        ok = bool(condition())
    except Exception as error:  # a check that raises is a failed check, with the reason in its label
        ok, label = False, f"{label} (raised {type(error).__name__}: {error})"
    print(f"{'PASS' if ok else 'FAIL'}\t{label}")


class Fake:
    topics = []
    subscriptions = {}  # name -> {"topic", "pending": [(ack id, message)]}
    creates = []
    acked = []
    pull_bodies = []
    failing_pulls = set()
    broken_pulls = set()  # these pulls close the connection in the middle of the reply
    next_id = 0


def publish(topic, data, attributes=None):
    message = {"data": base64.b64encode(data).decode(), "messageId": str(Fake.next_id)}
    if attributes:
        message["attributes"] = attributes
    for name, subscription in Fake.subscriptions.items():
        if subscription["topic"] == f"projects/{PROJECT}/topics/{topic}":
            Fake.next_id += 1
            subscription["pending"].append((f"{name}:{Fake.next_id}", message))


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def body(self):
        return json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")

    def do_GET(self):
        match = re.fullmatch(rf"/v1/projects/{PROJECT}/topics(?:\?pageToken=(\d*))?", self.path)
        if not match:
            return self.reply(404, {"error": {"code": 404}})
        start = int(match.group(1) or 0)
        page = {"topics": [{"name": f"projects/{PROJECT}/topics/{t}"} for t in Fake.topics[start:start + PAGE_SIZE]]}
        if start + PAGE_SIZE < len(Fake.topics):
            page["nextPageToken"] = str(start + PAGE_SIZE)
        self.reply(200, page if page["topics"] else {})

    def do_PUT(self):
        name = self.path.rsplit("/", 1)[1]
        Fake.creates.append(name)
        if name in Fake.subscriptions:
            return self.reply(409, {"error": {"code": 409, "status": "ALREADY_EXISTS"}})
        Fake.subscriptions[name] = {"topic": self.body()["topic"], "pending": []}
        self.reply(200, {"name": f"projects/{PROJECT}/subscriptions/{name}"})

    def do_POST(self):
        name, action = self.path.rsplit("/", 1)[1].split(":")
        body = self.body()
        if name not in Fake.subscriptions:
            return self.reply(404, {"error": {"code": 404, "status": "NOT_FOUND"}})
        pending = Fake.subscriptions[name]["pending"]
        if action == "acknowledge":
            Fake.acked += body["ackIds"]
            Fake.subscriptions[name]["pending"] = [item for item in pending if item[0] not in body["ackIds"]]
            return self.reply(200, {})
        Fake.pull_bodies.append(body)
        if name in Fake.failing_pulls:
            return self.reply(500, {"error": {"code": 500}})
        if name in Fake.broken_pulls:
            self.send_response(200)
            self.send_header("Content-Length", "100")
            self.end_headers()
            return self.wfile.write(b'{"receivedMessages"')  # HTTP/1.0: the connection closes after 19 of 100 bytes
        batch =[{"ackId": ack_id, "message": message} for ack_id, message in pending[:body["maxMessages"]]]
        self.reply(200, {"receivedMessages": batch} if batch else {})


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
emulator = f"127.0.0.1:{server.server_address[1]}"
out = f"{work_dir}/taps/messages.jsonl"
os.makedirs(os.path.dirname(out))


def run_once(taps, target=emulator):
    stdout, stderr = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
        new_taps = tap_once(target, PROJECT, out, taps)
    return new_taps, stdout.getvalue() + stderr.getvalue()


def lines():
    with open(out, encoding="utf-8") as handle:
        return [json.loads(line) for line in handle]


Fake.topics = ["orders-created", "orders-done", "video-ready"]
taps, output = run_once({})
check("one tap per topic, across topic list pages",
      lambda: Fake.creates == ["wstack-tap-orders-created", "wstack-tap-orders-done", "wstack-tap-video-ready"])
check("each tap subscribes to its own topic",
      lambda: Fake.subscriptions["wstack-tap-video-ready"]["topic"] == f"projects/{PROJECT}/topics/video-ready")
check("the taps map holds a start time per topic",
      lambda: sorted(taps) == Fake.topics and all(re.match(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d", t) for t in taps.values()))
check("no messages writes no file", lambda: not os.path.exists(out))

taps_before = dict(taps)
taps_again, _ = run_once(taps)
check("a second pass creates no tap again", lambda: len(Fake.creates) == 3 and taps_again == taps_before)
check("the pass does not change the taps map it got", lambda: taps == taps_before)

Fake.topics = Fake.topics + ["folder-done"]
taps, _ = run_once(taps)
check("a new topic gets its tap in the next pass, and only it",
      lambda: Fake.creates[3:] == ["wstack-tap-folder-done"] and "folder-done" in taps)

publish("orders-created", b"made-up order one", {"source": "client-c"})
publish("orders-created", b"made-up order two")
publish("orders-created", b"made-up order three", {"source": "worker-b", "kind": "retry"})
publish("video-ready", b"made-up video")
for number in range(150):
    publish("folder-done", f"made-up folder {number}".encode())
taps, output = run_once(taps)
rows = lines()
by_topic = lambda topic: [row for row in rows if row["topic"] == topic]
check("one line per message", lambda: len(rows) == 154)
check("each line has exactly the five fields",
      lambda: all(set(row) == {"topic", "tap_started", "received", "data_b64", "attributes"} for row in rows))
check("data and attributes are copied, with {} for no attributes",
      lambda: [(base64.b64decode(row["data_b64"]), row["attributes"]) for row in by_topic("orders-created")]
      == [(b"made-up order one", {"source": "client-c"}), (b"made-up order two", {}),
          (b"made-up order three", {"source": "worker-b", "kind": "retry"})])
check("tap_started is the start time of the topic's tap",
      lambda: all(row["tap_started"] == taps[row["topic"]] for row in rows))
check("a backlog over the pull max is drained in one pass", lambda: len(by_topic("folder-done")) == 150)
check("every pull returns at once and asks for at most 100 messages",
      lambda: all(body == {"maxMessages": 100, "returnImmediately": True} for body in Fake.pull_bodies))
check("every pulled message is acked",
      lambda: len(Fake.acked) == 154 and all(not s["pending"] for s in Fake.subscriptions.values()))
check("the output holds counts and no message data",
      lambda: re.search(r"\b3\b", output) and "made-up" not in output
      and base64.b64encode(b"made-up order one").decode() not in output)

taps_restart, output = run_once({})
check("a tap that already exists (409) counts as a tap, with no error",
      lambda: sorted(taps_restart) == sorted(taps) and "409" not in output and "error" not in output.lower())

publish("video-ready", b"made-up video two")
publish("orders-done", b"made-up done")
Fake.failing_pulls = {"wstack-tap-orders-done"}
taps, output = run_once(taps)
check("a failing pull on one topic does not stop the other topics",
      lambda: [base64.b64decode(row["data_b64"]) for row in lines()[154:]] == [b"made-up video two"])
check("the failed topic's message is not acked",
      lambda: len(Fake.subscriptions["wstack-tap-orders-done"]["pending"]) == 1)
check("the error line names the topic and the status, and no data",
      lambda: "orders-done" in output and "500" in output and "made-up" not in output)

with socket.socket() as probe:
    probe.bind(("127.0.0.1", 0))
    closed = f"127.0.0.1:{probe.getsockname()[1]}"
check("an emulator that is down keeps the taps map and raises nothing",
      lambda: run_once(taps, closed)[0] == taps)

del Fake.subscriptions["wstack-tap-video-ready"]  # the emulator lost the tap, as after a restart
taps, output = run_once(taps)
check("a pull 404 drops the topic from the taps map", lambda: "video-ready" not in taps and "404" in output)
creates_before = len(Fake.creates)
taps, _ = run_once(taps)
publish("video-ready", b"made-up video three")
taps, _ = run_once(taps)
check("the next pass creates the tap again, and copies its messages",
      lambda: Fake.creates[creates_before:] == ["wstack-tap-video-ready"] and "video-ready" in taps
      and base64.b64decode(lines()[-1]["data_b64"]) == b"made-up video three")

publish("orders-created", b"made-up order four")
Fake.broken_pulls = {"wstack-tap-orders-created"}
count_before = len(lines())
try:
    taps, output = run_once(taps)
    raised = None
except Exception as error:  # the bug: an uncaught error ends the tap
    raised = type(error).__name__
check("a reply cut in the middle raises nothing", lambda: raised is None)
check("the error line names the error type, and no data",
      lambda: "orders-created: IncompleteRead" in output and "made-up" not in output)
Fake.broken_pulls = set()
taps, _ = run_once(taps)
check("the next pass copies the message of that topic",
      lambda: [base64.b64decode(row["data_b64"]) for row in lines()[count_before:]] == [b"made-up order four"])

Fake.failing_pulls = set()
Fake.topics = Fake.topics + ["late-topic"]
count_before = len(lines())
tap = subprocess.Popen([sys.executable, f"{stack_dir}/stack_tap.py", "--emulator", emulator, "--project", PROJECT,
                        "--out", out, "--interval", "0.2"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
try:
    deadline = time.time() + 10
    while "wstack-tap-late-topic" not in Fake.subscriptions and time.time() < deadline:
        time.sleep(0.05)
    publish("late-topic", b"made-up late message")
    while len(lines()) < count_before + 2 and time.time() < deadline:
        time.sleep(0.05)
finally:
    tap.terminate()
    cli_output = tap.communicate(timeout=10)[0].decode()
check("the stack-up command line taps a new topic and keeps polling",
      lambda: [base64.b64decode(row["data_b64"]) for row in lines()[count_before:]]
      == [b"made-up done", b"made-up late message"])
check("the command line output holds no data", lambda: "made-up" not in cli_output)
server.shutdown()
PY

check_out="$(python3 -I "$work_dir/driver.py" "$repo_root/scripts/stack" "$work_dir" 2>&1)" || true
while IFS= read -r line; do
  case "$line" in
    PASS$'\t'*) assert "${line#*$'\t'}" true ;;
    FAIL$'\t'*) assert "${line#*$'\t'}" false ;;
    *) echo "$line" ;;
  esac
done <<< "$check_out"
assert "the driver ran 27 checks" '[ "$(printf "%s\n" "$check_out" | grep -c "^PASS\|^FAIL")" = 27 ]'
finish
