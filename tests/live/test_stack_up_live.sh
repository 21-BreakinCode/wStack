#!/usr/bin/env bash
# Live test of stack-up.sh and --down with two made-up python:3.9-slim services that call each other through the
# recorder. Not run by run-all. Needs Docker, no Vault: it fills the render volume with made-up rendered files and
# writes keys.json itself, as tests/live/test_stack_swap_live.sh does. It uses a temp HOME, made-up slices, and
# made-up trees. Every name it creates starts with wstack-test-up-.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$repo_root/tests/_assert.sh"
docker info >/dev/null 2>&1 || { echo "SKIP: Docker is not running"; exit 0; }

up_sh="$repo_root/scripts/stack-up.sh"
stack_dir="$repo_root/scripts/stack"
run_id="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
stack_id="test-up-$run_id"
project="wstack-$stack_id"
volume="$project-render" holder="$project-holder" network="$project-net"
labels=(--label "wstack.test=$run_id" --label "wstack.stack=$stack_id")
python_image="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["python"])' "$stack_dir/images.json")"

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
  [ "$built_tools_image" = no ] || docker image rm "$tools_image" >/dev/null 2>&1 || true
  rm -rf "$work_dir"
}
tools_dockerfile="$stack_dir/images/tools.Dockerfile"
tools_image="wstack-tools:$(shasum -a 256 "$tools_dockerfile" | cut -c1-12)" # the stack-render.sh rule
built_tools_image=no # the test removes the tools image only if it built it (ruling R122)
trap cleanup EXIT

if ! docker image inspect "$tools_image" >/dev/null 2>&1; then
  docker build -q -t "$tools_image" -f "$tools_dockerfile" "$stack_dir/images" >/dev/null
  built_tools_image=yes
fi

echo "== the made-up render: volume, holder, and rendered files"
src="$work_dir/src"
mkdir -p "$src/example-service/files/example-config" "$src/worker-a"
printf '%s' '{"peer": "https://worker-a.acme.example"}' > "$src/example-service/files/example-config/config.json"
printf 'export LOG_LEVEL=info\n' > "$src/example-service/env"
printf 'export LOG_LEVEL=info\n' > "$src/worker-a/env"
docker volume create --driver local --opt type=tmpfs --opt device=tmpfs "${labels[@]}" "$volume" >/dev/null
docker run -d --name "$holder" "${labels[@]}" -v "$volume:/render:ro" --entrypoint sleep "$tools_image" infinity >/dev/null
docker run --rm "${labels[@]}" -v "$volume:/render" -v "$src:/src:ro" "$tools_image" \
  sh -c 'cp -R /src/. /render/ && find /render -type f -exec chmod 0644 {} +'

echo "== the made-up trees, slices, plan, and keys"
org_dir="$work_dir/vault/01Project/Acme"
state_dir="$HOME/.wstack/stacks/$stack_id"
mkdir -p "$state_dir" "$org_dir"
echo "deny.example" > "$org_dir/stack-deny.txt"
for app in example-service worker-a; do
  tree="$work_dir/trees/$app"
  mkdir -p "$tree" "$org_dir/Services/$app/stack"
  printf '%s\n' "FROM $python_image" 'COPY app.py /app/app.py' 'CMD ["python", "/app/app.py"]' > "$tree/Dockerfile"
  cat > "$tree/app.py" <<'PY'
"""A made-up service. It answers GET / with "ok <APP_NAME>". With the argument check, it calls its peer once: the URL
comes from the rendered config file at PEER_CONFIG, or from the environment variable that PEER_VARIABLE names."""
import http.server
import json
import os
import sys
import urllib.request

name = os.environ["APP_NAME"]
if sys.argv[1:] == ["check"]:
    config = os.environ.get("PEER_CONFIG")
    peer = json.load(open(config))["peer"] if config else os.environ[os.environ["PEER_VARIABLE"]]
    body = urllib.request.urlopen(peer + "/", timeout=3).read().decode()
    sys.exit(0 if body.startswith("ok ") and body != "ok " + name else 1)


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = ("ok " + name).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


print("MADE-UP-START-LINE " + name, flush=True)
http.server.ThreadingHTTPServer(("", 8000), Handler).serve_forever()
PY
done
health='    healthcheck: { test: ["CMD", "python", "/app/app.py", "check"], interval: 2s, timeout: 5s, retries: 60 }'
printf '%s\n' 'services:' '  example-api:' '    build: ${WSTACK_TREE_EXAMPLE_SERVICE}' \
  '    labels: { wstack.app: example-service }' '    ports: ["8000"]' '    environment:' \
  '      APP_NAME: example-service' '      PEER_CONFIG: /render/example-service/files/example-config/config.json' \
  '    volumes: ["${WSTACK_RENDER_VOLUME}:/render:ro"]' "$health" > "$org_dir/Services/example-service/stack/compose.yml"
printf '%s\n' 'services:' '  worker-api:' '    build: ${WSTACK_TREE_WORKER_A}' '    labels: { wstack.app: worker-a }' \
  '    ports: ["8000"]' \
  '    environment: [APP_NAME=worker-a, PEER_VARIABLE=WSTACK_URL_EXAMPLE_SERVICE, WSTACK_URL_EXAMPLE_SERVICE=http://stale.acme.example]' \
  "$health" > "$org_dir/Services/worker-a/stack/compose.yml"
printf '%s\n' 'keys:' '  example-config/config.json:' '    peer: { swap: "${WSTACK_URL_WORKER_A}" }' '  env:' \
  '    LOG_LEVEL: { allow: a level name }' > "$org_dir/Services/example-service/stack/stack.yaml"
printf '%s\n' 'keys:' '  env:' '    LOG_LEVEL: { allow: a level name }' > "$org_dir/Services/worker-a/stack/stack.yaml"
python3 -I - "$state_dir" "$stack_id" "$work_dir" <<'PY'
import json, sys
state, stack_id, work = sys.argv[1:4]
def service(app):
    tree = f"{work}/trees/{app}"
    return {"repo_path": tree, "common_dir": f"{tree}/.git", "slice_dir": f"{work}/vault/01Project/Acme/Services/{app}/stack",
            "trees": [{"path": tree, "branch": "main"}], "chosen_tree": tree, "needs_approval": False}
json.dump({"stack_id": stack_id, "status": "planned", "org": "Acme", "root": "example-service", "depth": 1,
           "services": {app: service(app) for app in ("example-service", "worker-a")},
           "edges": [{"from": "example-service", "to": "worker-a", "class": "real"},
                     {"from": "worker-a", "to": "example-service", "class": "real"}]}, open(f"{state}/plan.json", "w"))
literal = {"source": "literal", "ref": None, "markers": []}
json.dump({"example-service": {"files": {"example-config/config.json": {"peer": dict(literal, markers=["url"])}},
                               "env": {"LOG_LEVEL": literal}, "short_secret_fields": [], "vault_paths": []},
           "worker-a": {"files": {}, "env": {"LOG_LEVEL": literal}, "short_secret_fields": [], "vault_paths": []}},
          open(f"{state}/keys.json", "w"))
PY
table_line="$(python3 "$stack_dir/stack_table.py" write "$stack_id")"
bash "$repo_root/scripts/stack-confirm-subs.sh" "$stack_id" "${table_line%% *}" >/dev/null

outputs="$work_dir/outputs.log"
run_up() {  # sets out and status, and keeps every output line for the leak check
  status=0
  out="$(bash "$up_sh" "$@" 2>&1)" || status=$?
  printf '%s\n' "$out" >> "$outputs"
  echo "$out" | sed 's/^/    | /'
}
service_id() { docker ps -q --filter "label=com.docker.compose.project=$project" --filter "label=com.docker.compose.service=$1"; }
port_of() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))[sys.argv[2]]["8000"])' "$state_dir/ports.json" "$1"; }
plan_status() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["status"])' "$state_dir/plan.json"; }

echo "== up"
started="$(date +%s)"
run_up "$stack_id"
echo "  up took $(( $(date +%s) - started )) s"
assert "stack-up.sh exits 0 and plan.json says up" '[ "$status" = 0 ] && [ "$(plan_status)" = up ]'
assert "ports.json has an entry for each of the two services" \
  '[ -n "$(port_of example-api)" ] && [ -n "$(port_of worker-api)" ]'
assert "each service answers on its ports.json host port" \
  '[ "$(curl -s "http://127.0.0.1:$(port_of example-api)/")" = "ok example-service" ] && [ "$(curl -s "http://127.0.0.1:$(port_of worker-api)/")" = "ok worker-a" ]'
assert "both services are healthy: each called the other through the recorder (swapped file, merged env)" \
  '[ "$(docker inspect -f "{{.State.Health.Status}}" "$(service_id example-api)" "$(service_id worker-api)" | sort -u)" = healthy ]'
assert "the swap wrote the recorder listener into the rendered file" \
  '[ "$(docker exec "$holder" cat /render/example-service/files/example-config/config.json | python3 -c "import json, sys; print(json.load(sys.stdin)[\"peer\"])")" = "http://recorder:18001" ]'
assert "the recorder folder belongs to the recorder user" \
  '[ "$(docker exec "$holder" stat -c %u /render/recorder)" = 1000 ] && docker exec "$holder" test -d /render/taps'
resolver_ip="$(docker inspect -f "{{(index .NetworkSettings.Networks \"$network\").IPAddress}}" "$(service_id resolver)")"
assert "the services use the running resolver as their DNS server" \
  '[ -n "$resolver_ip" ] && [ "$(docker inspect -f "{{index .HostConfig.Dns 0}}" "$(service_id example-api)")" = "$resolver_ip" ] && [[ "$out" == *"resolver at $resolver_ip"* ]]'
docker exec "$(service_id example-api)" python -c 'import socket
try:
    socket.getaddrinfo("probe.deny.example", 80)
except OSError:
    pass' >/dev/null 2>&1 || true
# The logs go into a variable first: grep -q in a pipe can end docker logs early, and pipefail then fails the check.
resolver_log="$(docker logs "$(service_id resolver)" 2>&1)"
service_log="$(docker logs "$(service_id example-api)" 2>&1)"
assert "a deny list host from a service gets NXDOMAIN from the resolver" \
  'grep -q "probe.deny.example. .*NXDOMAIN" <<< "$resolver_log"'
assert "the services printed their start lines, and stack-up.sh printed none" \
  '[[ "$service_log" == *MADE-UP-START-LINE* ]] && ! grep -q MADE-UP-START-LINE "$outputs"'
run_up "$stack_id"
assert "a second up while up exits 2" '[ "$status" = 2 ]'

echo "== down"
run_up "$stack_id" --down
assert "--down exits 0 and plan.json says down" '[ "$status" = 0 ] && [ "$(plan_status)" = down ]'
assert "--down removes the network" '! docker network inspect "$network" >/dev/null 2>&1'
assert "--down removes the render volume and the holder" \
  '! docker volume inspect "$volume" >/dev/null 2>&1 && ! docker inspect "$holder" >/dev/null 2>&1'
assert "--down leaves no container of the project" '[ -z "$(docker ps -aq --filter "label=com.docker.compose.project=$project")" ]'
assert "R160: --down keeps the index entries and confirmed/" \
  'grep -qF "\"$stack_id\"" "$HOME/.wstack/stacks/index.json" && [ -n "$(ls "$state_dir/confirmed")" ]'
assert "no output line holds the made-up rendered value" '! grep -qF "worker-a.acme.example" "$outputs"'
images="$(docker images -q --filter "reference=$project-*")"
[ -z "$images" ] || docker image rm -f $images >/dev/null
[ "$built_tools_image" = no ] || docker image rm "$tools_image" >/dev/null 2>&1 || true
assert "nothing named $project is left after --down and the image removal" '[ -z "$(leftovers)" ]'
assert "R122: a tools image that the test built is removed (built here: $built_tools_image)" \
  '[ "$built_tools_image" = no ] || ! docker image inspect "$tools_image" >/dev/null 2>&1'
finish
