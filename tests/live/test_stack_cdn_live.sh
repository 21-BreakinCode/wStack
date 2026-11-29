#!/usr/bin/env bash
# Live test of the cdn infra service. Not run by run-all. Needs Docker, no Vault. It writes the infra compose of a
# made-up stack whose slice declares cdn: { bucket: example-bucket }, starts gcs, resolver, and cdn from it, puts an
# object into the emulator, and fetches it over HTTPS from a client container that uses the resolver and trusts
# /render/cdn/ca-bundle.pem through SSL_CERT_FILE only. Every name it creates starts with wstack-test-cdn-.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$repo_root/tests/_assert.sh"
docker info >/dev/null 2>&1 || { echo "SKIP: Docker is not running"; exit 0; }

stack_dir="$repo_root/scripts/stack"
run_id="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
stack_id="wstack-test-cdn-$run_id"
work_dir="$(mktemp -d)"
work_dir="$(cd "$work_dir" && pwd -P)"
export DOCKER_CONFIG="${DOCKER_CONFIG:-$HOME/.docker}" # the compose plugin and the login stay with the real HOME
export HOME="$work_dir/home"
mkdir -p "$HOME"
python_image="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["python"])' "$stack_dir/images.json")"

python3 - "$stack_dir" "$stack_id" "$work_dir" <<'PY'
import json, os, sys
stack_dir, stack_id, work_dir = sys.argv[1:4]
sys.path.insert(0, stack_dir)
from stack_compose import compose_names, corefile, infra_compose
from stack_state import state_dir
plan = {"stack_id": stack_id, "root": "example-service", "services": {"example-service": {}}, "edges": []}
slices = {"example-service": {"dir": "", "stack": {"cdn": {"bucket": "example-bucket"}}, "compose": {}}}
images = json.load(open(os.path.join(stack_dir, "images.json")))
os.makedirs(state_dir(stack_id) / "resolver", exist_ok=True)
(state_dir(stack_id) / "resolver" / "Corefile").write_text(corefile([]), encoding="utf-8")
with open(os.path.join(work_dir, "infra.json"), "w", encoding="utf-8") as handle:
    json.dump(infra_compose(plan, images, [], slices), handle)
with open(os.path.join(work_dir, "names"), "w", encoding="utf-8") as handle:
    handle.write("\n".join(f"{key}={value}" for key, value in compose_names(stack_id).items()) + "\n")
PY
name_of() { sed -n "s/^$1=//p" "$work_dir/names"; }
project="$(name_of project)" network="$(name_of network)" volume="$(name_of volume)" tools_image="$(name_of tools_image)"
compose() { docker compose -p "$project" --project-directory "$work_dir" -f "$work_dir/infra.json" "$@"; }
cleanup() {
  compose down -v --remove-orphans >/dev/null 2>&1 || true
  docker volume rm "$volume" >/dev/null 2>&1 || true
  rm -rf "$work_dir"
}
trap cleanup EXIT

echo "== infra up"
docker image inspect "$tools_image" >/dev/null 2>&1 \
  || docker build -q -t "$tools_image" -f "$stack_dir/images/tools.Dockerfile" "$stack_dir/images" >/dev/null
docker volume create "$volume" >/dev/null
up_status=0
compose up -d --wait --wait-timeout 120 gcs resolver cdn >/dev/null 2>&1 || up_status=$?
assert "gcs, resolver, and cdn start, and cdn turns healthy" '[ "$up_status" = 0 ]'
resolver_ip="$(docker inspect -f "{{(index .NetworkSettings.Networks \"$network\").IPAddress}}" \
  "$(compose ps -q resolver)")"
cdn_id="$(compose ps -q cdn)"
assert "the cdn container holds no CA key" \
  '[ -z "$(docker exec "$cdn_id" sh -c "ls /tmp/wstack-cdn-*/ca.key 2>/dev/null")" ]'
assert "the cdn needs no internet: it resolves gcs on the stack network" \
  'docker exec "$cdn_id" python3 -c "import socket; socket.gethostbyname(\"gcs\")"'

echo "== a client that trusts the bundle"
cat > "$work_dir/client.py" <<'PY'
"""Runs in the client container. Prints one '<PASS|FAIL><TAB><label>' line per check."""
import json, os, ssl, urllib.error, urllib.request

GCS, CDN, BODY = "http://gcs:4443", "https://" + os.environ["WSTACK_CDN_HOST"], b"made-up image bytes"


def check(label, condition):
    try:
        ok = bool(condition())
    except Exception as error:  # a check that raises is a failed check, with the reason in its label
        ok, label = False, f"{label} (raised {type(error).__name__}: {error})"
    print(f"{'PASS' if ok else 'FAIL'}\t{label}", flush=True)


def call(url, method="GET", data=None, content_type=None):
    request = urllib.request.Request(url, data=data, method=method,
                                     headers={"Content-Type": content_type} if content_type else {})
    try:
        response = urllib.request.urlopen(request, timeout=10)
    except urllib.error.HTTPError as error:
        response = error
    return response.status, response.headers, response.read()


call(f"{GCS}/storage/v1/b", "POST", json.dumps({"name": "example-bucket"}).encode(), "application/json")
call(f"{GCS}/upload/storage/v1/b/example-bucket/o?uploadType=media&name=images/a%20b.png", "POST", BODY, "image/png")
status, headers, body = call(f"{CDN}/images/a%20b.png")
check("GET over HTTPS gives the object with its type and length",
      lambda: (status, headers["Content-Type"], headers["Content-Length"], body) == (200, "image/png", "19", BODY))
status, headers, body = call(f"{CDN}/images/a%20b.png", "HEAD")
check("HEAD gives the status, type, and length with no body",
      lambda: (status, headers["Content-Type"], headers["Content-Length"], body) == (200, "image/png", "19", b""))
check("a missing object is 404", lambda: call(f"{CDN}/images/missing.png")[0] == 404)
check("the default context trusts the cdn through SSL_CERT_FILE", lambda: ssl.get_default_verify_paths().cafile
      == "/render/cdn/ca-bundle.pem")
check("the bundle still trusts the system CAs", lambda: open("/render/cdn/ca-bundle.pem").read().count("BEGIN CERT") > 1)
check("no key is in the render volume", lambda: not any(
    "PRIVATE KEY" in open(os.path.join(folder, name), errors="replace").read()
    for folder, _dirs, names in os.walk("/render") for name in names))
PY
client_out="$(docker run --rm --network "$network" --dns "$resolver_ip" -v "$volume:/render:ro" \
  -v "$work_dir/client.py:/client.py:ro" -e WSTACK_CDN_HOST=cdn -e SSL_CERT_FILE=/render/cdn/ca-bundle.pem \
  "$python_image" python3 -I /client.py 2>&1)" || true
while IFS= read -r line; do
  case "$line" in
    PASS$'\t'*) assert "${line#*$'\t'}" true ;;
    FAIL$'\t'*) assert "${line#*$'\t'}" false ;;
    *) echo "$line" ;;
  esac
done <<< "$client_out"
assert "the client ran 6 checks" '[ "$(grep -c "^PASS" <<< "$client_out")" = 6 ]'
finish
