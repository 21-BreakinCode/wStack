#!/usr/bin/env bash
# Live test of the recorder addon in the pinned mitmproxy image, with the recorder service that stack_compose.py
# builds: a stub answer, a status fault with count 2, a delay fault, a drop fault, and the HAR after a graceful stop.
# Not run by run-all. Needs Docker. It publishes container ports only and removes its compose project on exit.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$repo_root/tests/_assert.sh"
docker info >/dev/null 2>&1 || { echo "SKIP: Docker is not running"; exit 0; }

project_prefix="wstack-test-recorder-"
project="$project_prefix$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
work_dir="$(mktemp -d)"
work_dir="$(cd "$work_dir" && pwd -P)"
compose=(docker compose -p "$project" -f "$work_dir/compose.json")
cleanup() {
  "${compose[@]}" down -v --remove-orphans >/dev/null 2>&1 || true
  rm -rf "$work_dir"
}
trap cleanup EXIT

stub_dir="$work_dir/slices/example-service/stubs"
# the calling slice holds its edge stub: /stub/example-service/legacy-d reads /stubs/example-service/legacy-d.json
mkdir -p "$stub_dir" "$work_dir/render/recorder"
printf '{"orders": 3, "source": "legacy-d stub"}\n' > "$stub_dir/legacy-d.json"
# the recorder runs as the mitmproxy user, which writes the fault file and the HAR into a folder the host user owns
chmod 777 "$work_dir/render/recorder"
fault_file="$work_dir/render/recorder/fault.json"
har_file="$work_dir/render/recorder/http.har"
cat > "$work_dir/backend.py" <<'PY'
import http.server


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = b"hello from worker-a\n"
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


http.server.ThreadingHTTPServer(("0.0.0.0", 8000), Handler).serve_forever()
PY

# The recorder service comes from stack_compose.py. The render volume is a bind of a temp folder here.
python3 -I -c 'import json, sys
repo_root, work_dir = sys.argv[1:3]
sys.path.insert(0, repo_root + "/scripts/stack")
from stack_compose import _recorder_service
images = json.load(open(repo_root + "/scripts/stack/images.json"))
backend = {"image": images["python"], "command": ["python", "-u", "/backend.py"], "ports": ["8000"],
           "labels": {"wstack.app": "worker-a"}, "volumes": [work_dir + "/backend.py:/backend.py:ro"]}
slices = {"example-service": {"dir": work_dir + "/slices/example-service"},
          "worker-a": {"compose": {"services": {"worker-a": backend}}}}
edges = [{"from": "example-service", "to": "worker-a", "class": "real"},
         {"from": "example-service", "to": "legacy-d", "class": "stub"}]
recorder = _recorder_service(images, edges, slices, work_dir + "/render")
compose = {"services": {"worker-a": backend, "recorder": {**recorder, "depends_on": ["worker-a"]}}}
json.dump(compose, open(work_dir + "/compose.json", "w"), indent=2)
print("recorder command:", " ".join(recorder["command"]))' "$repo_root" "$work_dir"

"${compose[@]}" up -d >/dev/null 2>"$work_dir/up.log" || { cat "$work_dir/up.log"; exit 1; }
# connects <service> <python> <port>...: a bare connect from inside the container makes no HAR entry (spike S-b)
connects() {
  local service="$1" python="$2"
  shift 2
  "${compose[@]}" exec -T "$service" "$python" -c 'import socket, sys
for port in sys.argv[1:]:
    socket.create_connection(("127.0.0.1", int(port)), 1).close()' "$@" >/dev/null 2>&1
}
ready=no
for _ in $(seq 1 60); do
  if connects recorder python3 18000 18001 && connects worker-a python 8000; then
    ready=yes
    break
  fi
  sleep 1
done
assert "the recorder and the backend are ready within 60 seconds" '[ "$ready" = yes ]'
[ "$ready" = yes ] || { "${compose[@]}" logs --no-color 2>&1 | tail -20; finish; exit 1; }
stub_port="$("${compose[@]}" port recorder 18000)"
edge_port="$("${compose[@]}" port recorder 18001)"
stub_url="http://127.0.0.1:${stub_port##*:}"
edge_url="http://127.0.0.1:${edge_port##*:}"

# call <url>: sets code, seconds, body, content_type, and curl_exit
call() {
  curl_exit=0
  local meta
  meta="$(curl -s --path-as-is --max-time 20 -o "$work_dir/body" \
    -w '%{http_code} %{time_total} %{content_type}' "$1")" || curl_exit=$?
  read -r code seconds content_type <<< "$meta"
  body="$(cat "$work_dir/body" 2>/dev/null || true)"
  rm -f "$work_dir/body"
  echo "  $1 -> code=$code seconds=$seconds curl_exit=$curl_exit body=$(printf '%s' "$body" | tr '\n' ' ')"
}

echo "== stub answer"
call "$stub_url/stub/example-service/legacy-d"
assert "the stub base URL answers 200 with the .json fixture" \
  '[ "$code" = 200 ] && [ "$body" = "$(cat "$stub_dir/legacy-d.json")" ]'
assert "the stub answer has the content type application/json" '[ "$content_type" = application/json ]'
call "$stub_url/stub/example-service/missing"
assert "a missing stub answers 404 from the addon, not 502 from the closed upstream" \
  '[ "$code" = 404 ] && [ "$body" = "wstack: no stub" ]'
call "$stub_url/stub/example-service/../../etc/passwd"
assert "a .. stub path answers 400" '[ "$code" = 400 ] && [ "$body" = "wstack: bad stub path" ]'

echo "== status fault with count 2"
printf '{"18001": {"status": 503, "count": 2}}\n' > "$fault_file"
call "$edge_url/status-1"
assert "the first call gets the injected 503" '[ "$code" = 503 ] && [ "$body" = "wstack: injected 503" ]'
call "$edge_url/status-2"
assert "the second call gets the injected 503" '[ "$code" = 503 ] && [ "$body" = "wstack: injected 503" ]'
call "$edge_url/status-3"
assert "the third call reaches the backend" '[ "$code" = 200 ] && [ "$body" = "hello from worker-a" ]'
assert "the fault file ends with count 0" \
  '[ "$(python3 -c "import json, sys; print(json.load(open(sys.argv[1]))[\"18001\"][\"count\"])" "$fault_file")" = 0 ]'

echo "== delay fault"
printf '{"18001": {"delay": 2, "count": 1}}\n' > "$fault_file"
call "$edge_url/delay-1"
assert "the delayed call reaches the backend" '[ "$code" = 200 ] && [ "$body" = "hello from worker-a" ]'
assert "the delayed call takes at least 2 seconds" \
  'python3 -c "import sys; sys.exit(float(sys.argv[1]) < 2)" "$seconds"'
call "$edge_url/delay-2"
assert "the next call is not delayed" 'python3 -c "import sys; sys.exit(float(sys.argv[1]) >= 2)" "$seconds"'

echo "== drop fault"
printf '{"18001": {"drop": true, "count": 1}}\n' > "$fault_file"
call "$edge_url/drop-1"
assert "the dropped call sees a closed connection with no answer" \
  '[ "$code" = 000 ] && { [ "$curl_exit" = 52 ] || [ "$curl_exit" = 56 ]; }'
call "$edge_url/drop-2"
assert "the next call reaches the backend" '[ "$code" = 200 ] && [ "$body" = "hello from worker-a" ]'

echo "== HAR after a graceful stop"
"${compose[@]}" stop -t 30 recorder >/dev/null 2>&1
assert "the HAR file exists after the stop" '[ -s "$har_file" ]'
# one line per entry: <path> <status> <x-wstack-injected value or ->
har_lines="$(python3 -c 'import json, sys, urllib.parse
for entry in json.load(open(sys.argv[1]))["log"]["entries"]:
    headers = {h["name"].lower(): h["value"] for h in entry["response"]["headers"]}
    path = urllib.parse.urlsplit(entry["request"]["url"]).path
    print(path, entry["response"]["status"], headers.get("x-wstack-injected", "-"))' "$har_file" 2>&1 || true)"
printf '%s\n' "$har_lines" | sed 's/^/  har: /'
has_line() { printf '%s\n' "$har_lines" | grep -qxF -- "$1"; }
assert "the HAR has the stub answer" 'has_line "/stub/example-service/legacy-d 200 -"'
assert "the HAR marks both injected 503 answers" \
  'has_line "/status-1 503 status:503" && has_line "/status-2 503 status:503"'
assert "the HAR marks the delayed call" 'has_line "/delay-1 200 delay:2"'
assert "the HAR has the calls after each fault with no mark" \
  'has_line "/status-3 200 -" && has_line "/delay-2 200 -" && has_line "/drop-2 200 -"'
assert "the HAR has the dropped call with status 0" 'has_line "/drop-1 0 -"'
assert "exactly 3 HAR entries carry the injected header" \
  '[ "$(printf "%s\n" "$har_lines" | grep -cE " (status|delay):")" = 3 ]'

echo "== call log"
calls_file="$work_dir/render/recorder/calls.jsonl"
# one line per call: <path> <status> <injected or -> <port>
call_lines="$(python3 -c 'import json, sys
for line in open(sys.argv[1]):
    entry = json.loads(line)
    print(entry["path"], entry["status"], entry["injected"] or "-", entry["port"])' "$calls_file" 2>&1 || true)"
printf '%s\n' "$call_lines" | sed 's/^/  call: /'
has_call() { printf '%s\n' "$call_lines" | grep -qxF -- "$1"; }
assert "calls.jsonl has one line per call (10 calls)" '[ "$(wc -l < "$calls_file" | tr -d " ")" = 10 ]'
assert "the call log marks the injected status answers" \
  'has_call "/status-1 503 status:503 18001" && has_call "/status-2 503 status:503 18001"'
assert "the call log has the delayed call and the dropped call with status 0" \
  'has_call "/delay-1 200 delay:2 18001" && has_call "/drop-1 0 drop 18001"'
assert "the call log has the stub call on port 18000" 'has_call "/stub/example-service/legacy-d 200 - 18000"'

echo "== cleanup"
"${compose[@]}" down -v --remove-orphans >/dev/null 2>&1
leftovers="$(docker ps -aq --filter "name=$project_prefix"
  docker network ls -q --filter "name=$project_prefix"
  docker volume ls -q --filter "name=$project_prefix")"
assert "nothing named $project_prefix* is left" '[ -z "$leftovers" ]'
finish
