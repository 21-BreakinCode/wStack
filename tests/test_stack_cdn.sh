#!/usr/bin/env bash
# The cdn proxy on the host: a fake gcs upstream (python http.server), stack_cdn.py in front of it with its own CA,
# and GET, HEAD, and 404 over HTTPS that trusts only the written CA. No Docker. openssl must be on the PATH.
set -euo pipefail
# test-lane: serial (it picks free ports, then binds them later)
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
cdn_py="$repo_root/scripts/stack/stack_cdn.py"
work_dir="$(mktemp -d)"
upstream_pid="" cdn_pid=""
cleanup() {
  if [ -n "$cdn_pid" ]; then kill "$cdn_pid" 2>/dev/null || true; fi
  if [ -n "$upstream_pid" ]; then kill "$upstream_pid" 2>/dev/null || true; fi
  rm -rf "$work_dir"
}
trap cleanup EXIT
free_port() { python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }

# http.server decodes %2F, so the media download path of images/a.png is this file
object_dir="$work_dir/gcs/storage/v1/b/example-bucket/o/images"
mkdir -p "$object_dir" "$work_dir/out"
printf 'made-up image bytes' > "$object_dir/a.png"
upstream_port="$(free_port)" cdn_port="$(free_port)"
python3 -m http.server "$upstream_port" --bind 127.0.0.1 --directory "$work_dir/gcs" >/dev/null 2>&1 &
upstream_pid=$!
python3 "$cdn_py" --upstream "http://127.0.0.1:$upstream_port" --bucket example-bucket --host localhost \
  --port "$cdn_port" --out "$work_dir/out" > "$work_dir/cdn.log" 2>&1 &
cdn_pid=$!
for _ in $(seq 1 100); do
  if [ -s "$work_dir/out/ca-bundle.pem" ]; then break; fi
  python3 -c 'import time; time.sleep(0.1)'
done

# fetch <method> <path>: prints "<status> <content type> <content length> <body>" over HTTPS trusting ca.pem only
fetch() {
  python3 - "$1" "https://localhost:$cdn_port$2" "$work_dir/out/ca.pem" <<'PY'
import ssl, sys, urllib.error, urllib.request
method, url, ca_file = sys.argv[1:4]
context = ssl.create_default_context(cafile=ca_file)
try:
    response = urllib.request.urlopen(urllib.request.Request(url, method=method), context=context, timeout=5)
except urllib.error.HTTPError as error:
    response = error
print(response.status, response.headers.get("Content-Type"), response.headers.get("Content-Length"),
      response.read().decode())
PY
}

status_of() { fetch GET "$1" | head -1 | cut -d" " -f1; }
assert "the cdn writes ca.pem and ca-bundle.pem" '[ -s "$work_dir/out/ca.pem" ] && [ -s "$work_dir/out/ca-bundle.pem" ]'
assert "the bundle holds the system CAs and then the cdn CA" \
  '[ "$(grep -c "BEGIN CERTIFICATE" "$work_dir/out/ca-bundle.pem")" -gt 1 ] && [ "$(tail -c "$(wc -c < "$work_dir/out/ca.pem")" "$work_dir/out/ca-bundle.pem")" = "$(cat "$work_dir/out/ca.pem")" ]'
assert "no key file is in the out folder" '! grep -rl "PRIVATE KEY" "$work_dir/out"'
get_out="$(fetch GET /images/a.png)"
assert "GET passes the status, type, length, and body of the bucket object" \
  '[ "$get_out" = "200 image/png 19 made-up image bytes" ]'
assert "a query string is dropped" '[ "$(fetch GET "/images/a.png?v=2")" = "$get_out" ]'
assert "HEAD passes the status, type, and length with no body" '[ "$(fetch HEAD /images/a.png)" = "200 image/png 19 " ]'
assert "a missing object is 404" '[ "$(status_of /images/missing.png)" = 404 ]'
assert "the bare host is 404" '[ "$(status_of /)" = 404 ]'
san="$(openssl s_client -connect "127.0.0.1:$cdn_port" -servername localhost </dev/null 2>/dev/null \
  | openssl x509 -noout -ext subjectAltName 2>/dev/null || true)"
assert "the server certificate SAN is the host name" 'grep -q "DNS:localhost" <<< "$san"'
kill "$upstream_pid"
wait "$upstream_pid" 2>/dev/null || true
upstream_pid=""
assert "an upstream that is down gives 502" '[ "$(status_of /images/a.png)" = 502 ]'

bad_status=0
python3 "$cdn_py" --upstream http://127.0.0.1:9 --bucket "Bad Bucket" --host localhost --port 1 --out "$work_dir/x" \
  >/dev/null 2>&1 || bad_status=$?
assert "a bad bucket name exits 2" '[ "$bad_status" = 2 ]'
finish
