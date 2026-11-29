#!/usr/bin/env bash
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
project="wstack-spike-recorder"
work="$(mktemp -d)"
export CONTROL_DIR="$work/control" OUT_DIR="$work/out"
mkdir -p "$CONTROL_DIR" "$OUT_DIR"
chmod 777 "$CONTROL_DIR" "$OUT_DIR"
compose=(docker compose -p "$project" -f "$here/compose.yml")
trap '"${compose[@]}" down -v >/dev/null 2>&1; rm -rf "$work"' EXIT

fail() { echo "FAIL: $1"; exit 1; }
status() { curl -s -o /dev/null -w '%{http_code}' "$1"; }

echo '{"9002": {"status": 503, "count": 1}}' > "$CONTROL_DIR/fault.json"
chmod 666 "$CONTROL_DIR/fault.json"
"${compose[@]}" up -d
# wait until the recorder answers a stub call, which never reaches a backend
ready=no
for _ in $(seq 1 30); do
  [ "$(status "http://127.0.0.1:9001/stub/orders" 2>/dev/null || true)" = "200" ] && ready=yes && break
  sleep 1
done
[ "$ready" = "yes" ] || fail "recorder did not answer a stub call within 30 seconds"
traversal_code="$(curl -s --path-as-is -o /dev/null -w '%{http_code}' "http://127.0.0.1:9001/stub/..%2Fx")"
# the readiness and traversal calls made HAR entries, so restart for a clean HAR and wait again
"${compose[@]}" restart -t 30 recorder >/dev/null
rm -f "$OUT_DIR/http.har"
# connect to each listener from inside the container: a bare connect makes no HTTP flow, so no HAR entry
ready=no
for _ in $(seq 1 30); do
  "${compose[@]}" exec -T recorder python -c 'import socket; [socket.create_connection(("127.0.0.1", port), 1).close() for port in (9001, 9002, 9003)]' >/dev/null 2>&1 && ready=yes && break
  sleep 1
done
[ "$ready" = "yes" ] || fail "recorder did not restart its 3 listeners within 30 seconds"

codes=()
for port in 9001 9001 9002 9002 9003 9003; do
  codes+=("$port=$(status "http://127.0.0.1:$port/hello")")
done
stub_body="$(curl -s "http://127.0.0.1:9001/stub/orders")"
echo "codes: ${codes[*]}"
echo "stub body: $stub_body"
echo "traversal status: $traversal_code"
echo "fault file after: $(cat "$CONTROL_DIR/fault.json")"

"${compose[@]}" stop -t 30 recorder >/dev/null
[ -s "$OUT_DIR/http.har" ] || fail "HAR file is missing or empty after stop"
entries="$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["log"]["entries"]))' "$OUT_DIR/http.har")"
echo "har entries: $entries"

[ "$entries" = "7" ] || fail "HAR holds $entries entries, expected 7"
[ "${codes[2]}" = "9002=503" ] || fail "first call to 9002 was ${codes[2]}, expected 503"
[ "${codes[3]}" = "9002=200" ] || fail "second call to 9002 was ${codes[3]}, expected 200"
[ "$stub_body" = "$(cat "$here/stubs/orders.json")" ] || fail "stub body differs from stubs/orders.json"
[ "$traversal_code" != "200" ] || fail "stub name with .. was served"
echo "PASS: all criteria met"
