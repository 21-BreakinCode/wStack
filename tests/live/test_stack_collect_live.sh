#!/usr/bin/env bash
# Live test of stack-logs.sh and stack-collect.sh (spec section 12, rulings R87-R92) on a real stack from stack-up.sh.
# Not run by run-all. Needs Docker, no Vault: the render volume gets a made-up secrets.list. A made-up service prints
# a made-up secret, its base64 form inside a JSON body, and an Authorization: Bearer header at start. It also sends
# the secret in a binary HTTP body through the recorder, in a Pub/Sub message, and the test adds a bucket and an
# object. Then no output and no bundle file may hold the secret, its base64 form, or the bearer value. It uses a temp
# HOME, made-up slices, and made-up git trees. Every name it creates starts with wstack-test-collect-.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$repo_root/tests/_assert.sh"
docker info >/dev/null 2>&1 || { echo "SKIP: Docker is not running"; exit 0; }

up_sh="$repo_root/scripts/stack-up.sh"
logs_sh="$repo_root/scripts/stack-logs.sh"
collect_sh="$repo_root/scripts/stack/stack-collect.sh"
stack_dir="$repo_root/scripts/stack"
run_id="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
stack_id="test-collect-$run_id"
project="wstack-$stack_id"
volume="$project-render" holder="$project-holder" network="$project-net"
labels=(--label "wstack.test=$run_id" --label "wstack.stack=$stack_id")
python_image="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["python"])' "$stack_dir/images.json")"
secret="made-up-T0ken-value-42"
secret_b64="$(printf '%s' "$secret" | base64)"
bearer="made-up-bearer-9f3k2"
label="[vault:secret/worker-a#token]"
quoted='made-up"Pa\ss&word-31' # a Vault value with a quote, a backslash, and an ampersand (ruling R95)
quoted_label="[vault:secret/worker-a#password]"
basic_b64="$(printf '%s' "made-up-user:made-up-pass-66" | base64)"
api_key="made-up-api-key-0x77" session="made-up-session-id-88" set_cookie="made-up-set-cookie-99"
query_token="made-up-query-token-55"
pin="987654321012" pin_label="[vault:secret/worker-a#pin]" # a Vault value as a JSON number (ruling R97)
redirect_token="made-up-at-12" attribute_token="made-up-attr-22" attribute_bearer="made-up-attr-21"
# every made-up value that no output and no bundle file may hold; word-31 is the tail of $quoted at any escape level
leak_args=(-e "$secret" -e "$secret_b64" -e "$bearer" -e word-31 -e "$basic_b64" -e "$api_key" -e "$session"
  -e "$set_cookie" -e "$query_token" -e "$pin" -e "$redirect_token" -e "$attribute_token" -e "$attribute_bearer")

work_dir="$(mktemp -d)"
work_dir="$(cd "$work_dir" && pwd -P)"
export DOCKER_CONFIG="${DOCKER_CONFIG:-$HOME/.docker}"
export HOME="$work_dir/home"
leftovers() {
  docker ps -aq --filter "label=com.docker.compose.project=$project"
  docker ps -aq --filter "label=wstack.stack=$stack_id"
  docker ps -aq --filter "name=$project"
  docker volume ls -q --filter "name=$project"
  docker network ls -q --filter "name=$project"
  docker images -q --filter "reference=$project-*"
}
cleanup() {
  local ids images
  ids="$(docker ps -aq --filter "label=com.docker.compose.project=$project"; docker ps -aq --filter "label=wstack.stack=$stack_id")"
  [ -z "$ids" ] || docker rm -f $ids >/dev/null 2>&1 || true
  docker volume rm "$volume" >/dev/null 2>&1 || true
  docker network rm "$network" >/dev/null 2>&1 || true
  images="$(docker images -q --filter "reference=$project-*")"
  [ -z "$images" ] || docker image rm -f $images >/dev/null 2>&1 || true
  rm -rf "$work_dir"
}
trap cleanup EXIT

tools_dockerfile="$stack_dir/images/tools.Dockerfile"
tools_image="wstack-tools:$(shasum -a 256 "$tools_dockerfile" | cut -c1-12)" # the stack-render.sh rule
docker image inspect "$tools_image" >/dev/null 2>&1 \
  || docker build -q -t "$tools_image" -f "$tools_dockerfile" "$stack_dir/images" >/dev/null

echo "== the made-up render: volume, holder, env files, and secrets.list"
src="$work_dir/src"
mkdir -p "$src/example-service" "$src/worker-a"
printf 'export LOG_LEVEL=info\n' > "$src/example-service/env"
printf 'export LOG_LEVEL=info\n' > "$src/worker-a/env"
python3 -I - "$stack_dir" "$secret" "$quoted" "$pin" > "$src/secrets.list" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from stack_render import secret_forms
print("".join(f"vault:secret/worker-a#{field}\t{form}\n" for field, value in (("token", sys.argv[2]),
      ("password", sys.argv[3]), ("pin", sys.argv[4])) for form in sorted(secret_forms(value))), end="")
PY
docker volume create --driver local --opt type=tmpfs --opt device=tmpfs "${labels[@]}" "$volume" >/dev/null
docker run -d --name "$holder" "${labels[@]}" -v "$volume:/render:ro" --entrypoint sleep "$tools_image" infinity >/dev/null
docker run --rm "${labels[@]}" -v "$volume:/render" -v "$src:/src:ro" "$tools_image" \
  sh -c 'cp -R /src/. /render/ && find /render -type f -exec chmod 0644 {} + && chmod 0600 /render/secrets.list'
rm -f "$src/secrets.list"

echo "== the made-up git trees, slices, plan, and keys"
org_dir="$work_dir/vault/01Project/Acme"
state_dir="$HOME/.wstack/stacks/$stack_id"
mkdir -p "$state_dir" "$org_dir"
: > "$org_dir/stack-deny.txt"
for app in example-service worker-a; do
  tree="$work_dir/trees/$app"
  mkdir -p "$tree" "$org_dir/Services/$app/stack"
  printf '%s\n' "FROM $python_image" 'COPY app.py /app/app.py' 'CMD ["python", "/app/app.py"]' > "$tree/Dockerfile"
  cat > "$tree/app.py" <<'PY'
"""A made-up service. At start it prints its made-up secret, the base64 form of it inside a JSON body, and an
Authorization header. GET /blob answers a binary body with the secret inside, so the recorder HAR stores it as base64."""
import base64
import http.server
import json
import os

secret, bearer = os.environ["MADE_UP_SECRET"], os.environ["MADE_UP_BEARER"]
print("MADE-UP-START-LINE token " + secret, flush=True)
print(json.dumps({"payload": base64.b64encode(secret.encode()).decode()}), flush=True)
print("Authorization: Bearer " + bearer, flush=True)


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        """/json answers a session cookie and a JSON body with a Vault value that has a quote, a backslash, and an &."""
        body = b"\x01" * 60 + b"token=" + secret.encode() + b"\x02" * 40 if self.path == "/blob" else b"ok"
        is_json = self.path.startswith("/json")
        if is_json:
            body = json.dumps({"detail": os.environ["MADE_UP_QUOTED"], "note": "missing token: please log in",
                               "pin": int(os.environ["MADE_UP_PIN"])}).encode()
        self.send_response(200)
        if is_json:
            self.send_header("Set-Cookie", "sid=" + os.environ["MADE_UP_SET_COOKIE"] + "; Path=/")
            self.send_header("Location", "http://example.invalid/cb?code=1&access_token=" + os.environ["MADE_UP_REDIRECT"])
        self.send_header("Content-Type", "application/json" if is_json else "application/octet-stream")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


http.server.ThreadingHTTPServer(("", 8000), Handler).serve_forever()
PY
  git -C "$tree" init -q -b main
  git -C "$tree" add Dockerfile app.py
  git -C "$tree" -c user.name=t -c user.email=t@example.invalid commit -q -m "made-up service"
  printf '%s\n' 'services:' "  ${app%%-*}-api:" "    build: \${WSTACK_TREE_$(echo "$app" | tr 'a-z-' 'A-Z_')}" \
    "    labels: { wstack.app: $app }" '    ports: ["8000"]' \
    "    environment: { MADE_UP_SECRET: $secret, MADE_UP_BEARER: $bearer, MADE_UP_QUOTED: '$quoted'," \
    "      MADE_UP_SET_COOKIE: $set_cookie, MADE_UP_PIN: '$pin', MADE_UP_REDIRECT: $redirect_token }" \
    > "$org_dir/Services/$app/stack/compose.yml"
  printf '%s\n' 'keys:' '  env:' '    LOG_LEVEL: { allow: a level name }' > "$org_dir/Services/$app/stack/stack.yaml"
done
python3 -I - "$state_dir" "$stack_id" "$work_dir" <<'PY'
import json, sys
state, stack_id, work = sys.argv[1:4]
def service(app):
    tree = f"{work}/trees/{app}"
    return {"repo_path": tree, "common_dir": f"{tree}/.git", "slice_dir": f"{work}/vault/01Project/Acme/Services/{app}/stack",
            "trees": [{"path": tree, "branch": "main"}], "chosen_tree": tree, "needs_approval": False}
json.dump({"stack_id": stack_id, "status": "planned", "org": "Acme", "root": "example-service", "depth": 1,
           "services": {app: service(app) for app in ("example-service", "worker-a")},
           "edges": [{"from": "example-service", "to": "worker-a", "class": "real"}]}, open(f"{state}/plan.json", "w"))
literal = {"source": "literal", "ref": None, "markers": []}
json.dump({app: {"files": {}, "env": {"LOG_LEVEL": literal}, "short_secret_fields": [], "vault_paths": []}
           for app in ("example-service", "worker-a")}, open(f"{state}/keys.json", "w"))
PY
table_line="$(python3 "$stack_dir/stack_table.py" write "$stack_id")"
bash "$repo_root/scripts/stack-confirm-subs.sh" "$stack_id" "${table_line%% *}" >/dev/null

outputs="$work_dir/outputs.log"
run() {  # sets out and status, and keeps every output line for the leak check
  status=0
  out="$("$@" 2>&1)" || status=$?
  printf '%s\n' "$out" >> "$outputs"
  echo "$out" | sed 's/^/    | /'
}
utc_tenths() {  # <offset in seconds>: a results.json start time (ruling R92)
  python3 -c 'import datetime, sys
t = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=float(sys.argv[1]))
print(t.strftime("%Y-%m-%dT%H:%M:%S.") + str(t.microsecond // 100000) + "Z")' "$1"
}
host_port() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))[sys.argv[2]][sys.argv[3]])' "$state_dir/ports.json" "$1" "$2"; }
in_volume() { docker exec "$holder" sh -c "$1" 2>/dev/null || true; }  # counts only, never file text
raw_har_base64_bodies() { in_volume "grep -c '\"encoding\": \"base64\"' /render/recorder/http.har"; }
json_text() { python3 -c 'import json, sys; print(json.dumps(json.load(open(sys.argv[1]))))' "$1"; }
json_files_parse() {
  python3 -c 'import json, sys
json.load(open(sys.argv[1]))
[json.loads(line) for line in open(sys.argv[2])]' "$bundle/http.har" "$bundle/pubsub.jsonl" 2>/dev/null
}
har_pair_check() {  # prints ok, or the first pair that kept its value
  python3 -I - "$bundle/http.har" <<'PY'
import json, sys
entries = json.load(open(sys.argv[1]))["log"]["entries"]
blob = [entry for entry in entries if "/blob" in entry["request"]["url"]][0]
call = [entry for entry in entries if "/json" in entry["request"]["url"]][0]
def value(pairs, name):
    return [pair["value"] for pair in pairs if pair["name"].lower() == name][0]
checks = {"bearer": value(blob["request"]["headers"], "authorization"),
          "basic": value(call["request"]["headers"], "authorization"),
          "api key": value(call["request"]["headers"], "x-api-key"),
          "cookie header": value(call["request"]["headers"], "cookie"),
          "set-cookie": value(call["response"]["headers"], "set-cookie"),
          "token query": value(call["request"]["queryString"], "token")}
checks.update({f"cookie {pair['name']}": pair["value"] for pair in call["request"]["cookies"] + call["response"]["cookies"]})
kept = [name for name, found in checks.items() if found != "[REDACTED]"]
url_ok = "token=[REDACTED]&page=2" in call["request"]["url"] and value(call["request"]["queryString"], "page") == "2"
# R97: the Location value outside the pair rules, and a Vault value that the body holds as a JSON number
location_ok = value(call["response"]["headers"], "location").endswith("&access_token=[REDACTED]")
pin_ok = json.loads(call["response"]["content"]["text"])["pin"] == "[vault:secret/worker-a#pin]"
all_ok = not kept and url_ok and location_ok and pin_ok and len(checks) == 8
print("ok" if all_ok else f"kept: {kept}, url {url_ok}, location {location_ok}, pin {pin_ok}, count {len(checks)}")
PY
}
pubsub_attributes() {  # the attributes of the second message
  python3 -c 'import json, sys
print(json.dumps([json.loads(line) for line in open(sys.argv[1])][1]["attributes"], sort_keys=True))' \
    "$bundle/pubsub.jsonl"
}
parity_in_tools_image() {  # ruling R97: the Python name rules against redact-log.sh with GNU sed, the sed of the step
  docker run --rm "${labels[@]}" --network none --read-only --tmpfs /tmp -v "$repo_root/scripts:/scripts:ro" \
    -v "$repo_root/tests/fixtures/stack:/fixtures:ro" "$tools_image" \
    python -I /fixtures/name_rules_parity.py /scripts/stack /scripts/redact-log.sh /tmp
}
bundle_files=(logs/example-service.log logs/worker-a.log logs/orders.round_trip/worker-a.log
  logs/orders.round_trip/example-service.log logs/orders.late_check/worker-a.log http.har pubsub.jsonl storage.json
  resolver.log commits.json versions.json)
bundle_has_every_file() { local file; for file in "${bundle_files[@]}"; do [ -f "$bundle/$file" ] || return 1; done; }

echo "== up"
first_started="$(utc_tenths -3)"
up_epoch="$(date +%s)"
run bash "$up_sh" "$stack_id"
assert "stack-up.sh exits 0" '[ "$status" = 0 ]'

echo "== traffic: a binary body through the recorder, a Pub/Sub message, a bucket"
recorder_port="$(host_port recorder 18001)"
pubsub="http://127.0.0.1:$(host_port pubsub 8085)/v1/projects/wstack-local"
gcs="http://127.0.0.1:$(host_port gcs 4443)"
blob_size="$(curl -s -o /dev/null -w '%{size_download}' -H "Authorization: Bearer $bearer" "http://127.0.0.1:$recorder_port/blob")"
assert "the binary body comes back through the recorder" '[ "$blob_size" = 128 ]'
json_cookie="$(curl -s -o /dev/null -c - -H "Authorization: Basic $basic_b64" -H "X-Api-Key: $api_key" \
  -H "Cookie: session=$session" "http://127.0.0.1:$recorder_port/json?token=$query_token&page=2" \
  | grep -c "$set_cookie" || true)"
assert "the JSON call with Basic, API-key, and cookie headers gets its Set-Cookie through the recorder" \
  '[ "$json_cookie" = 1 ]'
curl -s -X PUT "$pubsub/topics/orders-created" >/dev/null
for _ in $(seq 1 40); do
  curl -s "$pubsub/subscriptions" | grep -q wstack-tap-orders-created && break
  sleep 0.5
done
# message 2 is JSON that holds $quoted JSON-escaped, so the tap line would hold it escaped twice (ruling R95)
messages_json="$(python3 -c 'import base64, json, sys
data = [json.dumps({"order": 1, "detail": sys.argv[1]}), json.dumps({"order": 2, "detail": sys.argv[2], "note": "token: abc"})]
attributes = [{}, {"authorization": "Bearer " + sys.argv[3], "api_key": sys.argv[4], "kind": "made-up"}]
print(json.dumps({"messages": [{"data": base64.b64encode(text.encode()).decode(), **({"attributes": extra} if extra else {})}
                               for text, extra in zip(data, attributes)]}))' \
  "$secret" "$quoted" "$attribute_bearer" "$attribute_token")"
curl -s -X POST "$pubsub/topics/orders-created:publish" -H 'Content-Type: application/json' \
  -d "$messages_json" >/dev/null
curl -s -X POST "$gcs/storage/v1/b?project=wstack-local" -H 'Content-Type: application/json' \
  -d '{"name": "example-bucket"}' >/dev/null
curl -s -X POST "$gcs/upload/storage/v1/b/example-bucket/o?uploadType=media&name=orders/one.json" \
  -H 'Content-Type: application/json' --data-binary '{"order": 1}' >/dev/null
for _ in $(seq 1 40); do
  [ "$(in_volume 'wc -l < /render/taps/messages.jsonl')" = 2 ] && break
  sleep 0.5
done
assert "the tap wrote both messages" '[ "$(in_volume "wc -l < /render/taps/messages.jsonl")" = 2 ]'
sleep 1
duration_s="$(( $(date +%s) - up_epoch + 3 ))"
late_started="$(utc_tenths 0)"
python3 -I - "$work_dir/results.json" "$first_started" "$duration_s" "$late_started" <<'PY'
import json, sys
path, first, duration, late = sys.argv[1:5]
row = {"file": "features/orders.py", "given": "g", "when": "w", "then": "t", "edges": [["example-service", "worker-a"]],
       "kind": "happy", "injected": False, "substitutes": []}
json.dump([{**row, "scenario": "round_trip", "result": "pass", "started": first, "duration_s": float(duration)},
           {**row, "scenario": "legacy_path", "result": "not runnable", "started": None, "duration_s": 0.0},
           {**row, "scenario": "late_check", "result": "pass", "started": late, "duration_s": 0.0}],
          open(path, "w"))
PY
sleep 2  # the late window ends 1 s after its start, before the collect reads it

echo "== stack-logs.sh"
run bash "$logs_sh" "$stack_id" worker-a
logs_out="$out"
assert "stack-logs.sh exits 0 and prints the start line, with the label in place of the secret" \
  '[ "$status" = 0 ] && grep -qF "MADE-UP-START-LINE token $label" <<< "$logs_out"'
assert "stack-logs.sh output holds no made-up value: no secret, base64 form, bearer, query token, or other" \
  '! grep -qF "${leak_args[@]}" <<< "$logs_out"'
assert "the base64 form became the label, and the header value is redacted" \
  'grep -qF "\"payload\": \"$label\"" <<< "$logs_out" && grep -qF "Authorization: [REDACTED]" <<< "$logs_out"'
run bash "$logs_sh" "$stack_id" worker-a --since "$late_started"
assert "stack-logs.sh --since leaves out the earlier start line" \
  '[ "$status" = 0 ] && ! grep -q MADE-UP-START-LINE <<< "$out"'

echo "== stack-collect.sh"
assert "the raw HAR in the volume does not exist before the collect" \
  '[ "$(in_volume "test -e /render/recorder/http.har && echo yes")" != yes ]'
bundle="$work_dir/bundle"
run bash "$collect_sh" "$stack_id" "$bundle" "$work_dir/results.json"
assert "stack-collect.sh exits 0" '[ "$status" = 0 ]'
assert "the raw HAR holds the binary body as base64, so the test covers ruling R88" \
  '[ "$(raw_har_base64_bodies)" -ge 1 ]'
assert "the bundle has every listed file" bundle_has_every_file
assert "no window folder for a row without a start time" '[ ! -e "$bundle/logs/orders.legacy_path" ]'
assert "no bundle file holds a made-up secret, its base64 form, a pair value, or the quoted value at any escape level" \
  '! grep -rqF "${leak_args[@]}" "$bundle"'
assert "the app log and the scenario window hold the start line with the label" \
  'grep -qF "MADE-UP-START-LINE token $label" "$bundle/logs/worker-a.log" && grep -qF "MADE-UP-START-LINE token $label" "$bundle/logs/orders.round_trip/worker-a.log"'
assert "the late window leaves out the start line" '! grep -q MADE-UP-START-LINE "$bundle/logs/orders.late_check/worker-a.log"'
assert "http.har: the decoded body shows the label" \
  'grep -qF "token=$label" "$bundle/http.har" && ! grep -q "\"encoding\": \"base64\"" "$bundle/http.har"'
assert "http.har and every pubsub.jsonl line parse as JSON" 'json_files_parse'
assert "http.har: Bearer, Basic, API-key, Cookie, Set-Cookie, every cookie, the token query, and Location are redacted" \
  '[ "$(har_pair_check)" = ok ]'
assert "pubsub.jsonl: the attributes authorization and api_key are [REDACTED], and kind stays" \
  '[ "$(pubsub_attributes)" = "{\"api_key\": \"[REDACTED]\", \"authorization\": \"[REDACTED]\", \"kind\": \"made-up\"}" ]'
parity_out="$(parity_in_tools_image 2>&1)" || true
assert "the Python name rules match redact-log.sh with GNU sed in the tools image" \
  '[ "$(grep -c "^PASS" <<< "$parity_out")" = 2 ] && ! grep -q "^FAIL" <<< "$parity_out"'
assert "the quoted Vault value has its label in the JSON body and in the JSON Pub/Sub message" \
  'grep -qF "$quoted_label" "$bundle/http.har" && grep -qF "$quoted_label" "$bundle/pubsub.jsonl"'
assert "pubsub.jsonl: the decoded message shows the label" \
  'grep -qF "$label" "$bundle/pubsub.jsonl" && ! grep -q data_b64 "$bundle/pubsub.jsonl"'
assert "storage.json lists the bucket and the object name" \
  '[ "$(json_text "$bundle/storage.json")" = "{\"example-bucket\": [\"orders/one.json\"]}" ]'
assert "resolver.log is not empty" '[ -s "$bundle/resolver.log" ]'
assert "commits.json has the live sha, the branch, and dirty false of each tree" \
  '[ "$(python3 -c "import json, sys; c = json.load(open(sys.argv[1]))[\"worker-a\"]; print(c[\"sha\"], c[\"branch\"], c[\"dirty\"])" "$bundle/commits.json")" = "$(git -C "$work_dir/trees/worker-a" rev-parse HEAD) main False" ]'
assert "versions.json has images.json and the Docker and Compose versions" \
  '[ "$(python3 -c "import json, sys; v = json.load(open(sys.argv[1])); print(bool(v[\"images\"][\"mitmproxy\"] and v[\"docker\"] and v[\"compose\"]))" "$bundle/versions.json")" = True ]'
new_recorder_port="$(host_port recorder 18001)"
blob_through_recorder() { curl -s -o /dev/null -w "%{size_download}" "http://127.0.0.1:$new_recorder_port/blob"; }
for _ in $(seq 1 20); do
  [ "$(blob_through_recorder)" = 128 ] && break
  sleep 0.5
done
recorder_id="$(docker ps -q --filter "label=com.docker.compose.project=$project" \
  --filter "label=com.docker.compose.service=recorder")"
docker_recorder_port="$(docker port "$recorder_id" 18001 | sed -n 's/^127\.0\.0\.1://p' | head -1)"
assert "the recorder runs again after the collect, on the host port of the new ports.json" \
  '[ "$(blob_through_recorder)" = 128 ] && [ "$new_recorder_port" = "$docker_recorder_port" ]'
assert "no log holds a Compose warning" '! grep -rq "level=warning" "$bundle/logs" && ! grep -q "level=warning" <<< "$logs_out"'

echo "== ruling R90: the scan is the last wall"
run env -u WSTACK_TEST WSTACK_TEST_SKIP_REDACT=1 bash "$collect_sh" "$stack_id" "$work_dir/bundle-ignored" \
  "$work_dir/results.json"
assert "outside test mode, WSTACK_TEST_SKIP_REDACT is ignored: exit 0 and a clean bundle" \
  '[ "$status" = 0 ] && grep -qF "$label" "$work_dir/bundle-ignored/logs/worker-a.log" && ! grep -rqF "$secret" "$work_dir/bundle-ignored"'
run env WSTACK_TEST=1 WSTACK_TEST_SKIP_REDACT=1 bash "$collect_sh" "$stack_id" "$work_dir/bundle-leak" "$work_dir/results.json"
assert "with the redact step off, the scan deletes the bundle and the script exits 1" \
  '[ "$status" = 1 ] && [ ! -e "$work_dir/bundle-leak" ] && grep -q "bundle is deleted" <<< "$out"'
assert "no output line holds a made-up value" \
  '! grep -qF "${leak_args[@]}" "$outputs"'

echo "== down"
run bash "$up_sh" "$stack_id" --down
assert "--down exits 0" '[ "$status" = 0 ]'
images="$(docker images -q --filter "reference=$project-*")"
[ -z "$images" ] || docker image rm -f $images >/dev/null
assert "nothing named $project is left after --down and the image removal" '[ -z "$(leftovers)" ]'
finish
