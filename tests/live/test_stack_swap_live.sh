#!/usr/bin/env bash
# Live test of stack-swap.sh against a made-up render volume. Not run by run-all. Needs Docker, no Vault.
# It fills a tmpfs volume with made-up rendered files from the tools container, runs stack-swap.sh against a temp
# HOME, and checks the files in a container. Every name it creates starts with wstack-test-swap-.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$repo_root/tests/_assert.sh"
docker info >/dev/null 2>&1 || { echo "SKIP: Docker is not running"; exit 0; }

swap_sh="$repo_root/scripts/stack-swap.sh"
stack_dir="$repo_root/scripts/stack"
run_id="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
stack_id="test-swap-$run_id"
no_volume_id="$stack_id-novol"
volume="wstack-$stack_id-render"
holder="wstack-$stack_id-holder"
labels=(--label "wstack.test=$run_id" --label "wstack.stack=$stack_id")

work_dir="$(mktemp -d)"
work_dir="$(cd "$work_dir" && pwd -P)"
export DOCKER_CONFIG="${DOCKER_CONFIG:-$HOME/.docker}"
export HOME="$work_dir/home"
cleanup() {
  local ids
  ids="$(docker ps -aq --filter "label=wstack.test=$run_id"; docker ps -aq --filter "label=wstack.stack=$stack_id")"
  [ -z "$ids" ] || docker rm -f $ids >/dev/null 2>&1 || true
  docker volume rm "$volume" >/dev/null 2>&1 || true
  docker volume rm "wstack-$no_volume_id-render" >/dev/null 2>&1 || true
  rm -rf "$work_dir"
}
trap cleanup EXIT

tools_dockerfile="$stack_dir/images/tools.Dockerfile"
tools_image="wstack-tools:$(shasum -a 256 "$tools_dockerfile" | cut -c1-12)" # the stack-render.sh rule
docker image inspect "$tools_image" >/dev/null 2>&1 \
  || docker build -q -t "$tools_image" -f "$tools_dockerfile" "$stack_dir/images" >/dev/null
assert "the tools image has yq 4.30.8" \
  '[[ "$(docker run --rm "${labels[@]}" "$tools_image" yq --version)" == *"version v4.30.8" ]]'

echo "== fill the volume with made-up rendered files"
src="$work_dir/src"
app_src="$src/example-service"
mkdir -p "$app_src/files/example-config" "$app_src/files/example-secret" "$src/worker-a"
printf '%s\n' '# made-up dev config' 'storage:' '  bucket: acme-dev-bucket-1 # the dev bucket' '  hosts:' \
  '    - storage.acme.example' '    - storage-2.acme.example' 'timeout: 30' > "$app_src/files/example-config/config.yaml"
printf '%s' '{"pubsub":{"host":"pubsub.acme.example:443"},"retries":1,"worker":{"url":"https://worker-a.acme.example"}}' \
  > "$app_src/files/example-config/settings.json"
printf '%s' 'made-up-dev-token-123' > "$app_src/files/example-secret/token"
python3 -I -c 'import shlex, sys
pairs = [("STORAGE_EMULATOR_HOST", "storage.acme.example"), ("LEGACY_URL", "https://legacy-d.acme.example"),
         ("MULTI", "dev line one\ndev line two"), ("LOG_LEVEL", "info")]
open(sys.argv[1], "w").write("".join(f"export {name}={shlex.quote(value)}\n" for name, value in pairs))' "$app_src/env"
printf 'export LOG_LEVEL=info\n' > "$src/worker-a/env"
docker volume create --driver local --opt type=tmpfs --opt device=tmpfs "${labels[@]}" "$volume" >/dev/null
docker run -d --name "$holder" "${labels[@]}" -v "$volume:/render:ro" --entrypoint sleep "$tools_image" infinity >/dev/null
docker run --rm "${labels[@]}" -v "$volume:/render" -v "$src:/src:ro" "$tools_image" \
  sh -c 'cp -R /src/. /render/ && find /render -type f -exec chmod 0644 {} +'

echo "== the made-up stack"
state_dir="$HOME/.wstack/stacks/$stack_id"
slices="$work_dir/slices"
mkdir -p "$state_dir" "$slices/example-service" "$slices/worker-a"
printf '%s\n' 'keys:' '  example-config/config.yaml:' '    "*": { allow: plain settings }' \
  '    storage.bucket: { swap: example-local }' '    "storage.hosts[[]1]": { swap: "${WSTACK_GCS_HOST}" }' \
  '  example-config/settings.json:' '    pubsub.host: { swap: "${WSTACK_PUBSUB_HOST}" }' '    retries: { swap: 3 }' \
  '    worker.url: { swap: "${WSTACK_URL_WORKER_A}/v1" }' '  example-secret/token:' '    token: { swap: stub-token }' \
  '  env:' '    STORAGE_EMULATOR_HOST: { swap: "${WSTACK_GCS_HOST}" }' '    LEGACY_URL: { swap: "${WSTACK_URL_LEGACY_D}" }' \
  '    "*": { allow: plain settings }' > "$slices/example-service/stack.yaml"
printf '%s\n' 'keys:' '  env:' '    LOG_LEVEL: { allow: a level name }' > "$slices/worker-a/stack.yaml"
printf '%s\n' 'services:' '  worker:' '    labels: { wstack.app: worker-a }' '    ports: ["8080"]' > "$slices/worker-a/compose.yml"
python3 -I -c 'import json, sys
state, slices, sid = sys.argv[1:4]
json.dump({"stack_id": sid, "root": "example-service",
           "services": {app: {"slice_dir": f"{slices}/{app}"} for app in ("example-service", "worker-a")},
           "edges": [{"from": "example-service", "to": "worker-a", "class": "real"},
                     {"from": "example-service", "to": "legacy-d", "class": "stub"}]}, open(f"{state}/plan.json", "w"))
literal = {"source": "literal", "ref": None, "markers": []}
group = lambda *paths: {path: literal for path in paths}
json.dump({"example-service": {"files": {"example-config/config.yaml": group("storage.bucket", "storage.hosts[0]",
                                                                             "storage.hosts[1]", "timeout"),
                                         "example-config/settings.json": group("pubsub.host", "retries", "worker.url"),
                                         "example-secret/token": group("token")},
                               "env": group("STORAGE_EMULATOR_HOST", "LEGACY_URL", "MULTI", "LOG_LEVEL")},
           "worker-a": {"files": {}, "env": group("LOG_LEVEL")}}, open(f"{state}/keys.json", "w"))' \
  "$state_dir" "$slices" "$stack_id"

cat > "$work_dir/check.py" <<'PY'
"""Runs in the tools container on the volume, read-only. Prints one '<PASS|FAIL><TAB><label>' line per check."""
import json, os, shlex, subprocess
app = "/render/example-service"


def check(label, condition):
    try:
        ok = bool(condition())
    except Exception as error:
        ok, label = False, f"{label} (raised {type(error).__name__})"
    print(f"{'PASS' if ok else 'FAIL'}\t{label}")


def text(relative):
    with open(os.path.join("/render", relative), encoding="utf-8") as handle:
        return handle.read()


config_path = f"{app}/files/example-config/config.yaml"
config = json.loads(subprocess.run(["yq", "-o=json", config_path], capture_output=True, check=True).stdout)
settings = json.loads(text("example-service/files/example-config/settings.json"))
env = dict(word.split("=", 1) for word in shlex.split(text("example-service/env"))[1::2])
check("a YAML leaf in a nested map is swapped", lambda: config["storage"]["bucket"] == "example-local")
check("a YAML leaf at a list index gets ${WSTACK_GCS_HOST}, the other item stays",
      lambda: config["storage"]["hosts"] == ["storage.acme.example", "gcs:4443"])
check("an allow key in YAML stays, and the comments stay",
      lambda: config["timeout"] == 30 and "# made-up dev config" in text("example-service/files/example-config/config.yaml"))
check("JSON leaves are swapped: ${WSTACK_PUBSUB_HOST}, a number, and ${WSTACK_URL_WORKER_A}",
      lambda: settings == {"pubsub": {"host": "pubsub:8085"}, "retries": 3, "worker": {"url": "http://recorder:18001/v1"}})
check("a whole-file key is swapped", lambda: text("example-service/files/example-secret/token") == "stub-token")
check("env lines are swapped: ${WSTACK_GCS_HOST} and the stub route of ${WSTACK_URL_LEGACY_D}",
      lambda: env["STORAGE_EMULATOR_HOST"] == "gcs:4443"
      and env["LEGACY_URL"] == "http://recorder:18000/stub/example-service/legacy-d")
check("env lines with no swap stay", lambda: env["LOG_LEVEL"] == "info" and env["MULTI"] == "dev line one\ndev line two"
      and text("worker-a/env") == "export LOG_LEVEL=info\n")
modes = {os.path.join(parent, name): oct(os.stat(os.path.join(parent, name)).st_mode & 0o777)
         for parent, _dirs, names in os.walk("/render") for name in names}
check("every file keeps mode 0644", lambda: len(modes) == 5 and set(modes.values()) == {"0o644"})
PY

# run_swap <stack id>: sets out and status, and keeps every output line for the leak check
outputs="$work_dir/outputs.log"
# A docker on the PATH that logs the arguments of each docker run of stack-swap.sh, then runs the real docker.
real_docker="$(command -v docker)"
mkdir -p "$work_dir/bin"
printf '%s\n' '#!/usr/bin/env bash' \
  "[ \"\${1:-}\" != run ] || printf '%s\\n' \"\$*\" >> $(printf %q "$work_dir/docker-runs.log")" \
  "exec $(printf %q "$real_docker") \"\$@\"" > "$work_dir/bin/docker"
chmod +x "$work_dir/bin/docker"
run_swap() {
  status=0
  out="$(PATH="$work_dir/bin:$PATH" bash "$swap_sh" "$1" 2>&1)" || status=$?
  printf '%s\n' "$out" >> "$outputs"
  echo "  output: $(printf '%s' "$out" | tr '\n' '|')"
}
in_volume() { docker run --rm "${labels[@]}" --network none -v "$volume:/render:ro" -v "$work_dir:/work:ro" "$tools_image" "$@"; }
file_hashes() { in_volume sh -c 'find /render -type f | sort | xargs sha256sum'; }

echo "== swap"
run_swap "$stack_id"
assert "stack-swap.sh exits 0 and prints the counts" \
  '[ "$status" = 0 ] && [ "$out" = "stack-swap: planned 8 swaps for 1 services into $state_dir/swaps.json
stack-swap: applied 8 swaps" ]'
check_out="$(in_volume python -I /work/check.py 2>&1)" || true
while IFS= read -r line; do
  case "$line" in
    PASS$'\t'*) assert "${line#*$'\t'}" true ;;
    FAIL$'\t'*) assert "${line#*$'\t'}" false ;;
    *) echo "$line" ;;
  esac
done <<< "$check_out"
assert "the check ran 8 checks" '[ "$(printf "%s\n" "$check_out" | grep -c "^PASS")" = 8 ]'
assert "no apply container is left" \
  '[ "$(docker ps -a --filter "label=wstack.stack=$stack_id" --format "{{.Names}}")" = "$holder" ]'
apply_runs() { grep -F "stack_swap.py apply" "$work_dir/docker-runs.log" || true; }
assert "the apply container is read-only with a memory /tmp, and the swaps succeeded in it" \
  '[ "$(apply_runs | wc -l | tr -d " ")" = 1 ] && [[ "$(apply_runs)" == *" --read-only --tmpfs /tmp "* ]]'

before="$(file_hashes)"
run_swap "$stack_id"
assert "a second run exits 0 and changes no file" '[ "$status" = 0 ] && [ "$(file_hashes)" = "$before" ]'

echo "== failures"
# a swapped key that keys.json has but the rendered file does not: a stale stack.yaml
python3 -I -c 'import json, sys
keys_path, stack_path = sys.argv[1:3]
keys = json.load(open(keys_path))
keys["example-service"]["files"]["example-config/config.yaml"]["storage.gone"] = {"source": "literal", "ref": None, "markers": []}
json.dump(keys, open(keys_path, "w"))
lines = open(stack_path).read().splitlines()
lines.insert(lines.index("  example-config/settings.json:"), "    storage.gone: { swap: x }")
open(stack_path, "w").write("\n".join(lines) + "\n")' "$state_dir/keys.json" "$slices/example-service/stack.yaml"
run_swap "$stack_id"
assert "a leaf missing from the file exits 1 and names app, group, and key path" \
  '[ "$status" = 1 ] && [[ "$out" == *"example-service: example-config/config.yaml: storage.gone: key not in the rendered file"* ]]'
assert "the failed run changed no file" '[ "$(file_hashes)" = "$before" ]'

no_volume_state="$HOME/.wstack/stacks/$no_volume_id"
mkdir -p "$no_volume_state"
cp "$state_dir/keys.json" "$no_volume_state/keys.json"
python3 -I -c 'import json, sys
plan = json.load(open(sys.argv[1]))
json.dump(dict(plan, stack_id=sys.argv[3]), open(sys.argv[2], "w"))' "$state_dir/plan.json" "$no_volume_state/plan.json" "$no_volume_id"
run_swap "$no_volume_id"
assert "no render volume exits 2, and stack-swap.sh creates no volume" \
  '[ "$status" = 2 ] && [ "$out" = "stack-swap: planned 9 swaps for 1 services into $no_volume_state/swaps.json
stack-swap: no volume wstack-$no_volume_id-render: run stack-render.sh $no_volume_id first" ] && ! docker volume inspect "wstack-$no_volume_id-render" >/dev/null 2>&1'

dev_values=(acme-dev-bucket-1 storage.acme.example storage-2.acme.example pubsub.acme.example worker-a.acme.example
  legacy-d.acme.example made-up-dev-token-123 "dev line")
leaks=""
for value in "${dev_values[@]}"; do ! grep -qF "$value" "$outputs" || leaks="$leaks $value"; done
assert "no output line holds a rendered value" '[ -z "$leaks" ]'
finish
