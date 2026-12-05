#!/usr/bin/env bash
# stack-up.sh with the fake docker of tests/fixtures/bin: the hard checks (ruling R59), the swap pass-through (R60),
# the files under the state folder (R61), the Docker step order and environment (R62, R63), ports.json (R64), the
# failure cleanup (R65), --down (R66), and the output rule (R67). No Docker, no Vault. yq must be on the PATH.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
work_dir="$(cd "$work_dir" && pwd -P)"
export HOME="$work_dir/home" DOCKER_CONFIG="$work_dir/docker-config"
export PATH="$repo_root/tests/fixtures/bin:$PATH"
export FAKE_LOG="$work_dir/docker.log" FAKE_ENV_LOG="$work_dir/docker-env.log"
export FAKE_ENV_NAMES_LOG="$work_dir/docker-env-names.log"
# Made-up host values (ruling R119): compose must not get the first, and gets the second because a secret names it.
export PROBE_HOST_SECRET=made-up-host-value PROBE_BUILD_TOKEN=made-up-build-value
# Ruling R142: a secret that only a running service mounts (PROBE_RUNTIME_TOKEN) gets no host value either.
export PROBE_RUNTIME_TOKEN=made-up-runtime-value
unset FAKE_DOCKER_FAIL FAKE_RESOLVER_IP FAKE_HOLDER_RUNNING FAKE_IMAGE_INSPECT_FILE
export FAKE_PS_JSON='{"Service":"example-api","Publishers":[{"URL":"0.0.0.0","TargetPort":8080,"PublishedPort":32768,"Protocol":"tcp"},{"URL":"::","TargetPort":8080,"PublishedPort":32768,"Protocol":"tcp"}]}
{"Service":"pubsub","Publishers":[{"URL":"0.0.0.0","TargetPort":8085,"PublishedPort":32769,"Protocol":"tcp"}]}
{"Service":"tools","Publishers":[]}'
mkdir -p "$HOME" "$DOCKER_CONFIG"
echo '{"auths": {"https://index.docker.io/v1/": {}}}' > "$DOCKER_CONFIG/config.json"

scripts="$repo_root/scripts"
stack_id="example-service-1a2b3c4d"
state_dir="$HOME/.wstack/stacks/$stack_id"
project="wstack-$stack_id"
org_dir="$work_dir/vault/01Project/Acme"
digest="sha256:2d97f6910b16bd338d3060f261f53f144965f755599aab1acda1e13cf1731b1b"
slice_of() { echo "$org_dir/Services/$1/stack"; }
tree_of() { echo "$work_dir/trees/$1"; }

for app in example-service worker-a; do
  mkdir -p "$(slice_of "$app")" "$(tree_of "$app")"
  echo "FROM python:3.9-slim@$digest" > "$(tree_of "$app")/Dockerfile"
done
echo "deny.example" > "$org_dir/stack-deny.txt"
example_compose() {  # [<extra environment line>]
  printf '%s\n' 'services:' '  example-api:' '    build: { context: "${WSTACK_TREE_EXAMPLE_SERVICE}", secrets: [probe-build-token] }' \
    '    secrets: [probe-runtime-token]' \
    '    labels: { wstack.app: example-service }' '    ports: ["8080"]' \
    '    command: ["sh", "-c", "echo $${WSTACK_URL_WORKER_A}"]' '    environment:' '      - LOG_FORMAT=json' \
    '      - WSTACK_URL_WORKER_A=http://stale.acme.example' '      - PASS_THROUGH' "${1:-}" \
    '    volumes: ["${WSTACK_RENDER_VOLUME}:/render:ro"]' 'secrets:' '  probe-build-token:' \
    '    environment: PROBE_BUILD_TOKEN' '  probe-runtime-token:' '    environment: PROBE_RUNTIME_TOKEN' >"$(slice_of example-service)/compose.yml"
}
worker_compose() {  # [<extra service lines>...]
  printf '%s\n' 'services:' '  worker-api:' '    build: ${WSTACK_TREE_WORKER_A}' '    labels: { wstack.app: worker-a }' \
    '    ports: ["8080"]' '    environment: { LOG_LEVEL: debug }' "$@" > "$(slice_of worker-a)/compose.yml"
}
example_stack() {  # [<swap value of worker.url>]
  local worker_url='${WSTACK_URL_WORKER_A}'
  [ $# -eq 0 ] || worker_url="$1"
  printf '%s\n' 'keys:' '  example-config/config.yaml:' '    storage.bucket: { swap: example-local }' \
    "    worker.url: { swap: \"$worker_url\" }" '  env:' '    LOG_LEVEL: { allow: a level name }' \
    > "$(slice_of example-service)/stack.yaml"
}
example_compose
worker_compose
example_stack
printf '%s\n' 'keys:' '  env:' '    LOG_LEVEL: { allow: a level name }' > "$(slice_of worker-a)/stack.yaml"

write_plan() {  # [<needs_approval of worker-a>]
  mkdir -p "$state_dir"
  python3 -I - "$state_dir/plan.json" "$stack_id" "$work_dir" "${1:-false}" <<'PY'
import json, sys
path, stack_id, work, worker_needs = sys.argv[1:5]
def service(app, needs):
    tree = f"{work}/trees/{app}"
    return {"repo_path": tree, "common_dir": f"{tree}/.git", "slice_dir": f"{work}/vault/01Project/Acme/Services/{app}/stack",
            "trees": [{"path": tree, "branch": f"feat/{app}"}], "chosen_tree": tree, "needs_approval": needs}
json.dump({"stack_id": stack_id, "status": "planned", "org": "Acme", "root": "example-service", "depth": 1,
           "services": {"example-service": service("example-service", False),
                        "worker-a": service("worker-a", worker_needs == "true")},
           "edges": [{"from": "example-service", "to": "worker-a", "class": "real"},
                     {"from": "example-service", "to": "legacy-d", "class": "stub"}]}, open(path, "w"))
PY
}
write_keys() {  # [<extra env key of worker-a> <its markers, comma separated>]
  python3 -I - "$state_dir/keys.json" "$@" <<'PY'
import json, sys
literal = {"source": "literal", "ref": None, "markers": []}
worker_env = {"LOG_LEVEL": literal}
if len(sys.argv) > 2:
    worker_env[sys.argv[2]] = dict(literal, markers=[m for m in sys.argv[3].split(",") if m])
json.dump({"example-service": {"files": {"example-config/config.yaml": {
               "storage.bucket": {"source": "vault", "ref": "vault:secret/acme/x#bucket", "markers": ["vault", "bucket"]},
               "worker.url": dict(literal, markers=["url"])}},
               "env": {"LOG_LEVEL": literal}, "short_secret_fields": [], "vault_paths": ["secret/acme/x"]},
           "worker-a": {"files": {}, "env": worker_env, "short_secret_fields": [], "vault_paths": []}}, open(sys.argv[1], "w"))
PY
}
write_plan
write_keys

approve() {  # [<scripts dir>]: writes the table and approves its hash, as the skill does
  local dir="${1:-$scripts}" written
  written="$(python3 "$dir/stack/stack_table.py" write "$stack_id")"
  "$BASH" "$dir/stack-confirm-subs.sh" "$stack_id" "${written%% *}" >/dev/null
}
table_sha() { python3 "$scripts/stack/stack_table.py" sha "$stack_id"; }
run_up() {  # [<scripts dir> --] <arguments>: sets out and status, with fresh fake logs
  local dir="$scripts"
  if [ "${2:-}" = -- ]; then dir="$1"; shift 2; fi
  : > "$FAKE_LOG"
  : > "$FAKE_ENV_LOG"
  : > "$FAKE_ENV_NAMES_LOG"
  local name
  # The compose calls run under env -i (ruling R119), so the fake docker reads the FAKE_* values from HOME.
  for name in FAKE_LOG FAKE_ENV_LOG FAKE_ENV_NAMES_LOG FAKE_PS_JSON FAKE_DOCKER_FAIL FAKE_RESOLVER_IP FAKE_HOLDER_RUNNING FAKE_IMAGE_INSPECT_FILE; do
    if [ -n "${!name+set}" ]; then printf '%s=%q\n' "$name" "${!name}"; fi
  done > "$HOME/.fake-docker.env"
  status=0
  out="$("$BASH" "$dir/stack-up.sh" "$@" 2>&1)" || status=$?
}
plan_status() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["status"])' "$state_dir/plan.json"; }
logged() { grep -qF -- "$1" "$FAKE_LOG"; }
line_of() { grep -nF -- "$1" "$FAKE_LOG" | head -n 1 | cut -d: -f1; }
# A hard check runs before any Docker call that changes state.
no_state_change() { ! grep -Eq '^docker (run|exec|rm|build|compose|volume rm|volume create)' "$FAKE_LOG"; }

echo "== bad calls and check 1"
run_up
assert "no argument exits 2" '[ "$status" = 2 ]'
run_up "../$stack_id"
assert "a stack id with a path part exits 2" '[ "$status" = 2 ]'
run_up "$stack_id" --task 2026-11-28-x
assert "--task without --task-dir exits 2" '[ "$status" = 2 ]'
run_up example-service-00000000
assert "check 1: no plan.json exits 2" '[ "$status" = 2 ] && [[ "$out" == *"plan.json"* ]]'

echo "== check 2: tree records"
write_plan true
run_up "$stack_id"
assert "a missing tree record exits 3 and prints the tree path and the reason" \
  '[ "$status" = 3 ] && [ "$out" = "$(tree_of worker-a): missing" ] && no_state_change'
write_plan

echo "== check 3: the key gate"
write_keys NEW_KEY ""
run_up "$stack_id"
assert "an unclassified key exits 3 and names it" \
  '[ "$status" = 3 ] && [[ "$out" == *"worker-a: unclassified key: env: NEW_KEY"* ]] && no_state_change'
printf '%s\n' 'keys:' '  env:' '    "*": { allow: a level name }' > "$(slice_of worker-a)/stack.yaml"
write_keys STORAGE_HOST host
run_up "$stack_id"
assert "a marked key under allow exits 3 and names it" \
  '[ "$status" = 3 ] && [[ "$out" == *"worker-a: a marked key needs swap or allow_real: env: STORAGE_HOST"* ]]'
printf '%s\n' 'keys:' '  env:' '    LOG_LEVEL: { allow: a level name }' > "$(slice_of worker-a)/stack.yaml"
write_keys

echo "== check 4: the table"
run_up "$stack_id"
sha="$(table_sha)"
assert "a missing table approval exits 3 and prints the hash" \
  '[ "$status" = 3 ] && [[ "$out" == *"$sha"* ]] && [[ "$out" == *"stack-confirm-subs.sh $stack_id $sha"* ]] && no_state_change'
worker_compose '  worker-tool:' '    image: ${MISSING_REGISTRY}/acme/tool:1' '  worker-init:' '    build: missing'
approve
run_up "$stack_id"
assert "an unresolved registry host exits 3 and names the row" \
  '[ "$status" = 3 ] && [[ "$out" == *"table row worker-a: image registry: unresolved: \${MISSING_REGISTRY}/acme/tool:1"* ]]'
assert "an unknown registry host exits 3 and names the row" \
  '[[ "$out" == *"table row worker-a: image registry: unknown: no Dockerfile at $(slice_of worker-a)/missing/Dockerfile"* ]]'
worker_compose
copy="$work_dir/scripts-copy"
cp -R "$scripts" "$copy"
python3 -I -c 'import json, sys
images = json.load(open(sys.argv[1])); images.pop("fake-gcs-server")
json.dump(images, open(sys.argv[1], "w"))' "$copy/stack/images.json"
example_stack '${WSTACK_GCS_HOST}'
approve "$copy"
run_up "$copy" -- "$stack_id"
assert "a substitute image that is not pinned exits 3 and names the row" \
  '[ "$status" = 3 ] && [[ "$out" == *"table row example-service: example-config/config.yaml: worker.url (literal): image not pinned"* ]]'
example_stack
approve

echo "== check 5: duplicate services"
worker_compose '  example-api:' '    image: python:3.9-slim@'"$digest"
approve
run_up "$stack_id"
assert "a compose service in two slices exits 3" \
  '[ "$status" = 3 ] && [[ "$out" == *"compose service example-api is in more than one slice: example-service, worker-a"* ]] && no_state_change'

echo "== check 6: Docker credentials"
worker_compose '  worker-tool:' "    image: registry.acme.example/acme/tool:1@$digest" \
  '  worker-cli:' "    image: europe-docker.pkg.dev/acme/tools/cli:1@$digest"
approve
run_up "$stack_id"
assert "a registry host with no credential exits 3 and names the docker login" \
  '[ "$status" = 3 ] && [[ "$out" == *"no Docker credential for registry.acme.example: run docker login registry.acme.example"* ]]'
assert "an Artifact Registry host names gcloud auth configure-docker, and docker.io needs none" \
  '[[ "$out" == *"no Docker credential for europe-docker.pkg.dev: run gcloud auth configure-docker europe-docker.pkg.dev"* ]] && [[ "$out" != *docker.io* ]] && no_state_change'
echo '{"auths": {"https://registry.acme.example/v2/": {}}, "credHelpers": {"europe-docker.pkg.dev": "gcloud"}}' \
  > "$DOCKER_CONFIG/config.json"
FAKE_DOCKER_FAIL="volume inspect" run_up "$stack_id"
assert "an auths entry with a scheme and a credHelpers entry pass, so the next check runs" \
  '[ "$status" = 3 ] && [[ "$out" != *"no Docker credential"* ]] && [[ "$out" == *"no render"* ]]'
worker_compose

echo "== check 7: the render"
FAKE_DOCKER_FAIL="volume inspect" run_up "$stack_id"
assert "a missing render volume exits 3" \
  '[ "$status" = 3 ] && [[ "$out" == *"no render for stack $stack_id: run stack-render.sh $stack_id first"* ]] && no_state_change'
FAKE_HOLDER_RUNNING=false run_up "$stack_id"
assert "a holder container that does not run exits 3" '[ "$status" = 3 ] && [[ "$out" == *"no render for stack $stack_id"* ]]'

echo "== check 8: WSTACK_URL_ in a compose file"
example_compose '      - PEER=${WSTACK_URL_WORKER_A}'
run_up "$stack_id"
assert "a compose.yml that names \${WSTACK_URL_ exits 3" \
  '[ "$status" = 3 ] && [[ "$out" == *'"'"'example-service: compose.yml uses ${WSTACK_URL_...}: read it from the service environment'"'"'* ]] && no_state_change'
example_compose '      - PEER=$$${WSTACK_URL_WORKER_A}'
run_up "$stack_id"
assert "R122: a literal dollar sign before \${WSTACK_URL_ is still an interpolation, so check 8 exits 3" \
  '[ "$status" = 3 ] && [[ "$out" == *"example-service: compose.yml uses"* ]]'
example_compose

echo "== R60: the swap step"
example_stack '${WSTACK_NOPE}'
approve
run_up "$stack_id"
assert "a swap plan error exits 3, before any compose call" \
  '[ "$status" = 3 ] && [[ "$out" == *"unknown variable WSTACK_NOPE"* ]] && ! logged "docker compose"'
example_stack
FAKE_DOCKER_FAIL=run run_up "$stack_id"
assert "a swap apply failure exits 1, starts nothing, and keeps the render" \
  '[ "$status" = 1 ] && [[ "$out" == *"stack-swap: apply failed"* ]] && ! logged "docker compose" && ! logged "volume rm"'
assert "a failure before infra up keeps plan.json planned" '[ "$(plan_status)" = planned ]'

echo "== up"
mkdir -p "$state_dir/runs/2026-11-28T00-00-00"
printf '%s\n' 'keys:' '  env:' '    LOG_LEVEL: { allow: a level name }' '    OLD_KEY: { allow: a key the render no longer has }' \
  > "$(slice_of worker-a)/stack.yaml"
approve
# R143: example-service runs from a git tree, so built.json holds its tree id. worker-a's tree is no git tree.
git -C "$(tree_of example-service)" init -q -b feat/example-service
git -C "$(tree_of example-service)" add Dockerfile
git -C "$(tree_of example-service)" -c user.name=t -c user.email=t@example.invalid commit -q -m "made-up commit"
run_up "$stack_id"
assert "up exits 0" '[ "$status" = 0 ]'
assert "R143: up writes built.json with each tree id at build time, and null for a tree that git cannot read" \
  '[ "$(python3 -c "import json, sys; b = json.load(open(sys.argv[1])); print(b[\"example-service\"], b[\"worker-a\"])" "$state_dir/built.json")" = "$(git -C "$(tree_of example-service)" rev-parse "HEAD^{tree}") None" ]'
assert "check 3: a stale stack.yaml entry prints a note and does not stop" \
  '[[ "$out" == *"worker-a: note: stack.yaml entry matches no rendered key: env: OLD_KEY"* ]]'
echo "$out" | sed 's/^/    | /'
infra="$state_dir/compose/infra.json"
example_file="$state_dir/compose/example-service.json"
worker_file="$state_dir/compose/worker-a.json"
compose_head="docker compose -p $project --project-directory $state_dir/compose"
assert "R62: infra up uses the infra file only" \
  'logged "$compose_head -f $infra up -d --wait"'
assert "R62: services up uses every compose file, builds, and waits 300 s" \
  'logged "$compose_head -f $infra -f $example_file -f $worker_file up -d --build --wait --wait-timeout 300"'
assert "R62: the resolver IP comes from the resolver container on the stack network" \
  'logged "$compose_head -f $infra ps -q resolver" && logged "{{(index .NetworkSettings.Networks \"$project-net\").IPAddress}} fake-resolver-id"'
assert "R62 order: infra up, then the resolver inspect, then services up" \
  '[ "$(line_of " -f $infra up -d --wait")" -lt "$(line_of "fake-resolver-id")" ] && [ "$(line_of "fake-resolver-id")" -lt "$(line_of "up -d --build")" ]'
assert "R62: the recorder and taps folders are made before infra up, owned by the recorder user" \
  'logged "--entrypoint id" && logged "mkdir -p /render/recorder /render/taps && chown \"\$1\" /render/recorder sh 1000" && [ "$(line_of "chown")" -lt "$(line_of " -f $infra up -d --wait")" ]'
infra_env="$(grep '^up: ' "$FAKE_ENV_LOG" | head -n 1 || true)"
services_env="$(grep '^up: ' "$FAKE_ENV_LOG" | tail -n 1 || true)"
assert "R62: infra up has the tree, volume, network, and project values, and no resolver IP" \
  '[[ "$infra_env" == *"WSTACK_TREE_WORKER_A=$(tree_of worker-a) "* && "$infra_env" == *"WSTACK_RENDER_VOLUME=$project-render "* && "$infra_env" == *"WSTACK_NETWORK=$project-net "* && "$infra_env" == *"WSTACK_PROJECT=wstack-local "* && "$infra_env" != *WSTACK_RESOLVER_IP* ]]'
assert "R62: services up adds the resolver IP, and no compose call gets a WSTACK_URL_ value" \
  '[[ "$services_env" == *"WSTACK_RESOLVER_IP=172.18.0.53 "* ]] && ! grep -q WSTACK_URL_ "$FAKE_ENV_LOG"'
assert "R119: no compose call gets a host variable outside the allow-list" \
  '[ -s "$FAKE_ENV_NAMES_LOG" ] && ! grep -qw PROBE_HOST_SECRET "$FAKE_ENV_NAMES_LOG"'
assert "R142: no compose call gets the variable of a secret that only a running service mounts" \
  '! grep -qw PROBE_RUNTIME_TOKEN "$FAKE_ENV_NAMES_LOG"'
assert "R119, R142: every compose call keeps DOCKER_CONFIG, HOME, PATH, and the variable that a build secret names" \
  '! grep -v " DOCKER_CONFIG .*HOME .*PATH .*PROBE_BUILD_TOKEN " "$FAKE_ENV_NAMES_LOG"'
assert "R63: one tap starts in the tools container" \
  'logged "docker exec -d fake-tools-id python3 /scripts/stack_tap.py --emulator pubsub:8085 --project wstack-local --out /render/taps/messages.jsonl --interval 5"'
assert "R64: ports.json maps each service with a published port to its container and host ports" \
  '[ "$(python3 -c "import json, sys; print(json.load(open(sys.argv[1])))" "$state_dir/ports.json")" = "{'"'"'example-api'"'"': {'"'"'8080'"'"': 32768}, '"'"'pubsub'"'"': {'"'"'8085'"'"': 32769}}" ]'
assert "R65: index.json has each service repo with its chosen branch, and plan.json says up" \
  '[ "$(python3 -c "import json, sys; print(sorted(json.load(open(sys.argv[1])).items()))" "$HOME/.wstack/stacks/index.json")" = "[('"'"'$(tree_of example-service)/.git'"'"', {'"'"'$stack_id'"'"': '"'"'feat/example-service'"'"'}), ('"'"'$(tree_of worker-a)/.git'"'"', {'"'"'$stack_id'"'"': '"'"'feat/worker-a'"'"'})]" ] && [ "$(plan_status)" = up ]'
up_index="$(cat "$HOME/.wstack/stacks/index.json")"
assert "R61: the Corefile blocks the deny list host" \
  'grep -qF "deny\\.example" "$state_dir/resolver/Corefile"'
assert "R76: the resolver mounts the resolver folder and reads /etc/coredns/Corefile" \
  'python3 -c "import json, sys
resolver = json.load(open(sys.argv[1]))[\"services\"][\"resolver\"]
assert resolver[\"command\"] == [\"-conf\", \"/etc/coredns/Corefile\"]
assert [v[\"source\"] for v in resolver[\"volumes\"] if v[\"target\"] == \"/etc/coredns\"] == [sys.argv[2]]" "$infra" "$state_dir/resolver"'
assert "R63: the tools service mounts scripts/stack read-only at /scripts" \
  'python3 -c "import json, sys
tools = json.load(open(sys.argv[1]))[\"services\"][\"tools\"]
assert [v for v in tools[\"volumes\"] if isinstance(v, dict) and v[\"target\"] == \"/scripts\" and v[\"read_only\"]]" "$infra"'
assert "R61: a list environment becomes a map, wStack values win, and slice values stay" \
  'python3 -c "import json, sys
env = json.load(open(sys.argv[1]))[\"services\"][\"example-api\"][\"environment\"]
assert env[\"WSTACK_URL_WORKER_A\"] == \"http://recorder:18001\", env
assert env[\"WSTACK_URL_LEGACY_D\"] == \"http://recorder:18000/stub/example-service/legacy-d\"
assert env[\"LOG_FORMAT\"] == \"json\" and env[\"PASS_THROUGH\"] is None and env[\"WSTACK_PROJECT\"] == \"wstack-local\"
worker = json.load(open(sys.argv[2]))[\"services\"][\"worker-api\"][\"environment\"]
assert worker[\"LOG_LEVEL\"] == \"debug\" and \"WSTACK_URL_WORKER_A\" not in worker" "$example_file" "$worker_file"'
assert "R67: no compose output reaches the script output" '[[ "$out" != *"fake compose output"* ]]'
assert "R67: the output names the steps and counts" \
  '[[ "$out" == *"stack-up: infra up"* && "$out" == *"stack-up: services up"* && "$out" == *"stack-up: wrote ports.json for 2 services"* && "$out" == *"stack-up: stack $stack_id is up"* ]]'

run_up "$stack_id"
assert "check 1: a stack that is up exits 2" \
  '[ "$status" = 2 ] && [[ "$out" == *"stack $stack_id is up: run stack-up.sh $stack_id --down first"* ]] && no_state_change'

echo "== --down"
run_up "$stack_id" --down
assert "--down exits 0" '[ "$status" = 0 ]'
assert "R66: --down runs compose down with every compose file, then removes the holder and the volume" \
  'logged "$compose_head -f $infra -f $example_file -f $worker_file down -v --remove-orphans" && logged "docker rm -f $project-holder" && logged "docker volume rm $project-render" && [ "$(line_of "down -v")" -lt "$(line_of "rm -f")" ] && [ "$(line_of "rm -f")" -lt "$(line_of "volume rm")" ]'
assert "R160: --down keeps the index entries and sets status down" \
  '[ "$(cat "$HOME/.wstack/stacks/index.json")" = "$up_index" ] && [ "$(plan_status)" = down ]'
assert "R66: --down keeps confirmed/ and runs/" '[ -n "$(ls "$state_dir/confirmed")" ] && [ -d "$state_dir/runs/2026-11-28T00-00-00" ]'
run_up "$stack_id" --down
assert "--down of a stack that is down runs every step and exits 0" '[ "$status" = 0 ] && logged "down -v" && logged "volume rm"'
for failing in down rm "volume rm"; do
  run_up "$stack_id"
  FAKE_DOCKER_FAIL="$failing" run_up "$stack_id" --down
  assert "R66: with $failing failing, --down exits 1 and runs every later step" \
    '[ "$status" = 1 ] && logged "rm -f $project-holder" && logged "volume rm $project-render" && [ "$(cat "$HOME/.wstack/stacks/index.json")" = "$up_index" ] && [ "$(plan_status)" = down ]'
done

echo "== --forget (rulings R134 to R137)"
hook_repo="$work_dir/hook-repo/.git"
mkdir -p "$hook_repo/hooks"
echo "# wstack pre-push hook" > "$hook_repo/hooks/pre-push"
echo '{}' > "$HOME/.wstack/stacks/index.json"  # --down kept the entries of the earlier up (R160)
for forget_id in forget-a-1 forget-b-2; do
  mkdir -p "$HOME/.wstack/stacks/$forget_id/runs"
  echo '{"status": "planned"}' > "$HOME/.wstack/stacks/$forget_id/plan.json"
  python3 "$scripts/stack/stack_state.py" index-add "$hook_repo" "$forget_id" feat/x
done
python3 -I - "$HOME/.wstack/stacks/hooks.json" "$hook_repo" "$hook_repo/hooks/pre-push" <<'PY'
import hashlib, json, sys
path, common_dir, hook_file = sys.argv[1:4]
digest = hashlib.sha256(open(hook_file, "rb").read()).hexdigest()
json.dump({common_dir: {"file": hook_file, "sha256": digest, "stacks": ["forget-a-1", "forget-b-2"]}}, open(path, "w"))
PY
index_ids() { python3 -c 'import json, sys; print(sorted(sid for s in json.load(open(sys.argv[1])).values() for sid in s))' "$HOME/.wstack/stacks/index.json"; }
run_up forget-a-1 --forget
assert "R134: --forget of a stack that a hook lists exits 4, names the uninstall command, and changes nothing" \
  '[ "$status" = 4 ] && [[ "$out" == *"run stack-hooks.sh uninstall forget-a-1 first"* ]] && [ -d "$HOME/.wstack/stacks/forget-a-1" ] && [ "$(index_ids)" = "['"'"'forget-a-1'"'"', '"'"'forget-b-2'"'"']" ]'
"$BASH" "$scripts/stack-hooks.sh" uninstall forget-a-1 >/dev/null
run_up forget-a-1 --forget
assert "R137: --forget of the first stack exits 0, drops its folder and index entry, and the hook stays for the second" \
  '[ "$status" = 0 ] && [ ! -e "$HOME/.wstack/stacks/forget-a-1" ] && [ "$(index_ids)" = "['"'"'forget-b-2'"'"']" ] && [ -f "$hook_repo/hooks/pre-push" ]'
"$BASH" "$scripts/stack-hooks.sh" uninstall forget-b-2 >/dev/null
assert "R137: uninstalling the second stack removes the hook" '[ ! -e "$hook_repo/hooks/pre-push" ]'
echo '{"status": "up"}' > "$HOME/.wstack/stacks/forget-b-2/plan.json"
run_up forget-b-2 --forget
assert "R135: --forget of a stack that is up runs --down first, then drops the folder" \
  '[ "$status" = 0 ] && logged "down -v --remove-orphans" && logged "volume rm wstack-forget-b-2-render" && [ ! -e "$HOME/.wstack/stacks/forget-b-2" ]'
assert "R137: the index has no entry for either id" '[ "$(index_ids)" = "[]" ]'
mkdir -p "$HOME/.wstack/stacks/forget-c-3"
echo '{"status": "up"}' > "$HOME/.wstack/stacks/forget-c-3/plan.json"
FAKE_DOCKER_FAIL=down run_up forget-c-3 --forget
assert "R135: a failed --down stops --forget with exit 1 and deletes nothing" \
  '[ "$status" = 1 ] && [ -d "$HOME/.wstack/stacks/forget-c-3" ]'
echo '{"status": "down"}' > "$HOME/.wstack/stacks/forget-c-3/plan.json"  # what the old --down left after a failure
run_up forget-c-3 --forget
assert "R147: a second --forget removes the holder and the render volume, whatever plan.json says" \
  '[ "$status" = 0 ] && logged "docker rm -f wstack-forget-c-3-holder" && logged "volume rm wstack-forget-c-3-render" && [ ! -e "$HOME/.wstack/stacks/forget-c-3" ]'
mkdir -p "$HOME/.wstack/stacks/forget-d-4"
run_up forget-d-4 --forget
assert "R147: --forget with no plan.json still removes the holder and the render volume" \
  '[ "$status" = 0 ] && logged "docker rm -f wstack-forget-d-4-holder" && logged "volume rm wstack-forget-d-4-render" && [ ! -e "$HOME/.wstack/stacks/forget-d-4" ]'
run_up "../$stack_id" --forget
assert "R136: a stack id with a path part exits 2" '[ "$status" = 2 ]'

echo "== R65: a failure after infra up"
write_plan

echo "== command lint: command_skips_image_cmd"
cat > "$work_dir/lint_unit.py" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from stack_up import command_skips_image_cmd as skips
shell = {"Cmd": ["/bin/sh", "-c", "Xvfb :99  -screen 0 1280x1024x24 & yarn start"]}
copied = {"entrypoint": ["sh", "-c", ". /render/worker-a/env && Xvfb :99 -screen 0 1280x1024x24 & yarn start"]}
assert skips(shell, copied) is None
stale = {"entrypoint": ["sh", "-c", ". /render/worker-a/env && yarn start"]}
assert skips(shell, stale) == "Xvfb :99 -screen 0 1280x1024x24 & yarn start"
exec_form = {"Cmd": ["node", "server.js", "--port", "80"]}
assert skips(exec_form, {"command": "sh -c '. /render/a/env && node server.js   --port 80'"}) is None
assert skips(exec_form, {"command": ["sh", "-c", "node other.js"]}) == "node server.js --port 80"
assert skips({"Cmd": None}, stale) is None and skips({}, stale) is None
assert skips(shell, {**stale, "labels": {"wstack.cmd": "own"}}) is None
assert skips(shell, {**stale, "labels": ["wstack.app=worker-a", "wstack.cmd=own"]}) is None
assert skips(shell, {**stale, "labels": {"wstack.cmd": "image"}}) is not None
gunicorn = {"Cmd": ["/bin/sh", "-c", "gunicorn 'app.main:create_app()' -w 1 -b 0.0.0.0:80"]}
assert skips(gunicorn, {"command": ["gunicorn", "app.main:create_app()", "-w", "1", "-b", "0.0.0.0:80"]}) is None
assert skips(gunicorn, {"command": ["gunicorn", "app.main:create_app()", "-w", "4"]}) is not None
assert skips(gunicorn, {"command": ["sh", "-c", "echo 'open quote"]}) is not None
exec_shell = {"Cmd": ["sh", "-c", "Xvfb :99 -screen 0 1280x1024x24 & yarn start"]}
assert skips(exec_shell, {"entrypoint": ["sh", "-c", ". /render/worker-a/env; Xvfb :99 -screen 0 1280x1024x24 & yarn start"]}) is None
assert skips(exec_shell, {"entrypoint": ["sh", "-c", ". /render/worker-a/env; yarn start"]}) == "Xvfb :99 -screen 0 1280x1024x24 & yarn start"
assert skips({"Cmd": ["bash", "-c", "make run"]}, {"command": ["bash", "-c", "source x && make run"]}) is None
PY
assert "the comparison: shell-form and exec-form CMD, whitespace runs, entrypoint, no CMD" \
  'python3 "$work_dir/lint_unit.py" "$scripts/stack"'

echo "== command lint: stack-up.sh"
lint_inspect="$work_dir/image-inspect.json"
write_plan
example_image="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["services"]["example-api"]["image"])' "$example_file")"
printf '[{"RepoTags":["%s:latest"],"Config":{"Cmd":["/bin/sh","-c","made-up-server --port 80"],"Env":["MADE_UP_SECRET=never-printed"]}}]\n' \
  "$example_image" > "$lint_inspect"
FAKE_IMAGE_INSPECT_FILE="$lint_inspect" run_up "$stack_id"
assert "a slice command without the image CMD gets one warning, exit stays 0, and no image env prints" \
  '[ "$status" = 0 ] && [ "$(grep -c "the slice command does not run the image CMD" <<< "$out")" = 1 ] && [[ "$out" == *"stack-up: example-service/example-api: the slice command does not run the image CMD: made-up-server --port 80"* ]] && [[ "$out" != *never-printed* ]] && [ "$(grep -c "^docker image inspect $project-" "$FAKE_LOG")" = 1 ] && [ "$(plan_status)" = up ]'
run_up "$stack_id" --down
echo '{}' > "$HOME/.wstack/stacks/index.json"
write_plan
run_up "$stack_id"
assert "with no image data, up prints no lint warning" '[ "$status" = 0 ] && [[ "$out" != *"image CMD"* ]]'
run_up "$stack_id" --down
echo '{}' > "$HOME/.wstack/stacks/index.json"
write_plan
for failing in up exec ps; do
  FAKE_DOCKER_FAIL="$failing" run_up "$stack_id"
  assert "with $failing failing, up exits 1, plan.json keeps planned, and nothing is in the index" \
    '[ "$status" = 1 ] && [ "$(plan_status)" = planned ] && [ "$(cat "$HOME/.wstack/stacks/index.json")" = "{}" ]'
  assert "with $failing failing, compose down, the holder, and the render volume are removed" \
    'logged "$compose_head -f $infra -f $example_file -f $worker_file down -v --remove-orphans" && logged "docker rm -f $project-holder" && logged "docker volume rm $project-render"'
done
FAKE_DOCKER_FAIL=up run_up "$stack_id"
echo "$out" | sed 's/^/    | /'
assert "a failed infra up prints one docker error line and no compose output" \
  '[[ "$out" == *"stack-up: docker error: infra up"* ]] && [[ "$out" != *"fake compose output"* ]] && [[ "$out" != *"fake docker"* ]]'
assert "R120: a cleanup that removed everything says so" \
  '[[ "$out" == *"stack-up: removed the stack, the holder container, and the render volume"* ]]'
FAKE_DOCKER_FAIL="up -d --build,volume rm" run_up "$stack_id"
assert "R120: a cleanup that cannot remove the render volume names --down, and does not say removed" \
  '[ "$status" = 1 ] && [[ "$out" == *"stack-up: docker error: services up"* ]] && [[ "$out" == *"stack-up: the render volume may remain: run stack-up.sh $stack_id --down"* ]] && [[ "$out" != *"removed the stack"* ]]'
FAKE_RESOLVER_IP="" run_up "$stack_id"
assert "an empty resolver IP is a docker error, with the cleanup" \
  '[ "$status" = 1 ] && [[ "$out" == *"stack-up: docker error: resolver ip"* ]] && logged "volume rm" && ! logged "up -d --build"'
python3 -c 'import sys
sys.path.insert(0, sys.argv[1])
import stack_up
def failed_write(path, data):
    raise OSError("made-up write failure")
stack_up.write_json_atomic = failed_write
try:
    stack_up.mark(sys.argv[2], "up")
except OSError:
    pass' "$scripts/stack" "$stack_id"
assert "R122: mark up writes the status first, so a failed status write adds no index entry" \
  '[ "$(cat "$HOME/.wstack/stacks/index.json")" = "{}" ] && [ "$(plan_status)" = planned ]'
finish
