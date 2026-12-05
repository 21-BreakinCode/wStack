#!/usr/bin/env bash
# The swap step: swap_plan on the host, apply_swaps on a temp render folder, and the plan and apply CLIs.
# No Docker, no Vault. yq must be on the PATH, as for tests/test_stack_plan.sh.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
stack_dir="$repo_root/scripts/stack"
swap_py="$stack_dir/stack_swap.py"
swap_sh="$repo_root/scripts/stack-swap.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
work_dir="$(cd "$work_dir" && pwd -P)"
export HOME="$work_dir/home"
mkdir -p "$HOME"
# yq 4.30.8 -i writes the whole file to /tmp first, outside the render volume. This yq logs and refuses -i.
real_yq="$(command -v yq)"
mkdir -p "$work_dir/bin"
printf '%s\n' '#!/usr/bin/env bash' 'for arg in "$@"; do case "$arg" in -i|--inplace|--inplace=*)' \
  "  echo refused >> $(printf %q "$work_dir/yq-in-place.log"); exit 97 ;; esac; done" \
  "exec $(printf %q "$real_yq") \"\$@\"" > "$work_dir/bin/yq"
chmod +x "$work_dir/bin/yq"
export PATH="$work_dir/bin:$PATH"

cat > "$work_dir/driver.py" <<'PY'
"""Test driver: prints one '<PASS|FAIL><TAB><label>' line per check."""
import json, os, shlex, subprocess, sys
stack_dir, work_dir = sys.argv[1:3]
sys.path.insert(0, stack_dir)
from stack_compose import recorder_ports
from stack_swap import _leaf_segments, _joined, apply_swaps, swap_plan
from stack_tpl import _leaf_paths


def check(label, condition):
    try:
        ok = bool(condition())
    except Exception as error:  # a check that raises is a failed check, with the reason in its label
        ok, label = False, f"{label} (raised {type(error).__name__}: {error})"
    print(f"{'PASS' if ok else 'FAIL'}\t{label}")


print("== swap_plan")
config, vault_group = "example-config/config.yaml", "example-[vault:secret/acme/x#file]/config.yaml"
vault_path = "[vault:secret/acme/x#name].bucket"
plan = {"stack_id": "example-service-1a2b3c4d", "root": "example-service",
        "services": {"example-service": {}, "worker-a": {}},
        "edges": [{"from": "example-service", "to": "worker-a", "class": "real"},
                  {"from": "example-service", "to": "legacy-d", "class": "stub"}]}
literal = {"source": "literal", "ref": None, "markers": []}
keys = {"example-service": {
            "files": {config: {path: literal for path in ("storage.bucket", "storage.hosts[1]", "worker.url", "retries",
                                                         "timeout", "alerts.token", vault_path)},
                      vault_group: {"bucket": literal}},
            "env": {name: literal for name in ("STORAGE_EMULATOR_HOST", "LEGACY_URL", "OTHER_URL", "LOG_LEVEL")}},
        "worker-a": {"files": {}, "env": {"LOG_LEVEL": literal}}}
example_keys = {
    config: {"*": {"allow": "plain settings"}, "storage.bucket": {"swap": "example-local"},
             "storage.hosts[[]1]": {"swap": "${WSTACK_GCS_HOST}"}, "worker.url": {"swap": "${WSTACK_URL_WORKER_A}/v1"},
             "retries": {"swap": 3}, "alerts.token": {"allow_real": "the team reads alerts"}, "*.bucket": {"swap": "b"}},
    "example-*/config.yaml": {"bucket": {"swap": "b"}},
    "env": {"STORAGE_EMULATOR_HOST": {"swap": "${WSTACK_GCS_HOST}"}, "LEGACY_URL": {"swap": "${WSTACK_URL_LEGACY_D}"},
            "OTHER_URL": {"swap": "http://${WSTACK_URL_WORKER_B}/"}, "LOG_LEVEL": {"allow": "a level name"}}}
slices = {"example-service": {"dir": "", "stack": {"keys": example_keys}, "compose": {}},
          "worker-a": {"dir": "", "stack": {"keys": {"env": {"LOG_LEVEL": {"allow": "a level name"}}}},
                       "compose": {"services": {"worker": {"labels": {"wstack.app": "worker-a"}, "ports": ["8080"]}}}}}
result = swap_plan(plan, keys, slices, recorder_ports(plan["edges"], slices))
planned = {(swap["group"], swap["path"]): swap["value"] for swap in result["swaps"].get("example-service", [])}
check("${WSTACK_GCS_HOST} expands from service_env", lambda: planned[(config, "storage.hosts[1]")] == "gcs:4443"
      and planned[("env", "STORAGE_EMULATOR_HOST")] == "gcs:4443")
check("${WSTACK_URL_WORKER_A} expands to the recorder listener, other text stays",
      lambda: planned[(config, "worker.url")] == "http://recorder:18001/v1")
check("${WSTACK_URL_LEGACY_D} of a stub edge expands to the stub route",
      lambda: planned[("env", "LEGACY_URL")] == "http://recorder:18000/stub/example-service/legacy-d")
check("a plain value stays, and a number keeps its JSON type",
      lambda: planned[(config, "storage.bucket")] == "example-local" and planned[(config, "retries")] == 3)
check("an allow or allow_real key gets no swap, and an app with no swap is left out",
      lambda: not {(config, "timeout"), (config, "alerts.token"), ("env", "LOG_LEVEL")} & set(planned)
      and "worker-a" not in result["swaps"])
check("an unknown variable is an error line and gets no swap",
      lambda: "example-service: env: OTHER_URL: unknown variable WSTACK_URL_WORKER_B" in result["errors"]
      and ("env", "OTHER_URL") not in planned)
check("a [vault: key path is an error line",
      lambda: f"example-service: {config}: {vault_path}: a swapped key name holds a Vault value" in result["errors"])
check("a [vault: group is an error line",
      lambda: f"example-service: {vault_group}: bucket: a swapped key name holds a Vault value" in result["errors"]
      and not any(vault_group in group or "[vault:" in path for group, path in planned))
check("exactly 3 error lines", lambda: len(result["errors"]) == 3)
cdn_keys = {"worker-a": {"files": {}, "env": {"PUBLIC_HOST": literal}}}
cdn_stack = {"keys": {"env": {"PUBLIC_HOST": {"swap": "https://${WSTACK_CDN_HOST}/"}}}}
cdn_slices = dict(slices, **{"worker-a": dict(slices["worker-a"], stack=dict(cdn_stack, cdn={"bucket": "example-bucket"}))})
no_cdn_slices = dict(slices, **{"worker-a": dict(slices["worker-a"], stack=cdn_stack)})
ports = recorder_ports(plan["edges"], slices)
check("${WSTACK_CDN_HOST} expands to the cdn host when a slice declares cdn",
      lambda: swap_plan(plan, cdn_keys, cdn_slices, ports)["swaps"]["worker-a"]
      == [{"group": "env", "path": "PUBLIC_HOST", "value": "https://cdn/"}])
check("${WSTACK_CDN_HOST} is an unknown variable when no slice declares cdn",
      lambda: swap_plan(plan, cdn_keys, no_cdn_slices, ports)["errors"]
      == ["worker-a: env: PUBLIC_HOST: unknown variable WSTACK_CDN_HOST"])

print("== apply_swaps")
render = os.path.join(work_dir, "render")
app_dir = os.path.join(render, "example-service")
fixture = {
    "files/example-config/config.yaml": "# made-up dev config\nstorage:\n  bucket: acme-dev-bucket-1 # the dev bucket\n"
                                        "  hosts:\n    - storage.acme.example\n    - storage-2.acme.example\ntimeout: 30\n",
    "files/example-config/settings.json": '{"pubsub":{"host":"pubsub.acme.example:443"},"retries":1}',
    "files/example-config/odd.json": '{"a.b": "odd-dev-value-1", "a": {"b": "odd-dev-value-2"}}',
    "files/example-config/broken.yaml": "key: [unclosed-dev-value\n",
    "files/example-secret/token": "made-up-dev-token-123",
    # a ConfigMap file whose top-level key has the data key's name: the render gave leaf paths, mode and other
    "files/example-config/mode": "mode: dev-mode-value\nother: keep-me-dev\n",
    # a Secret whose content is a JSON map: the render gave one whole-file key, creds.json
    "files/example-secret/creds.json": '{"type": "made-up-dev-account", "key": "made-up-dev-key"}',
    "env": "".join(f"export {name}={shlex.quote(value)}\n" for name, value in (
        ("STORAGE_EMULATOR_HOST", "storage.acme.example"), ("MULTI", "dev line one\ndev line 'two'"), ("LOG_LEVEL", "info"))),
}
for relative, text in fixture.items():
    os.makedirs(os.path.dirname(os.path.join(app_dir, relative)), exist_ok=True)
    with open(os.path.join(app_dir, relative), "w", encoding="utf-8") as handle:
        handle.write(text)
quoted_value = "it's a \"local\" value"
swaps = {"example-service": [
    {"group": "example-config/settings.json", "path": "pubsub.host", "value": "pubsub:8085"},
    {"group": "example-config/settings.json", "path": "retries", "value": 3},
    {"group": "example-config/config.yaml", "path": "storage.bucket", "value": "example-local"},
    {"group": "example-config/config.yaml", "path": "storage.hosts[1]", "value": "gcs:4443"},
    {"group": "example-config/config.yaml", "path": "timeout", "value": quoted_value},
    {"group": "example-secret/token", "path": "token", "value": "stub-token"},
    {"group": "example-config/mode", "path": "mode", "value": "LOCAL"},
    {"group": "example-secret/creds.json", "path": "creds.json", "value": '{"type": "stub"}'},
    {"group": "env", "path": "STORAGE_EMULATOR_HOST", "value": "gcs:4443"},
    {"group": "env", "path": "LOG_LEVEL", "value": quoted_value}]}


def read(relative):
    with open(os.path.join(app_dir, relative), "rb") as handle:
        return handle.read()


def yaml_file(relative):
    return json.loads(subprocess.run(["yq", "-o=json", os.path.join(app_dir, relative)], capture_output=True,
                                     check=True, text=True).stdout)


errors = apply_swaps(render, swaps)
check("a run with good swaps gives no error line", lambda: errors == [])
settings = read("files/example-config/settings.json").decode()
check("a JSON file leaf is set and the file is written back with 2-space indent",
      lambda: json.loads(settings) == {"pubsub": {"host": "pubsub:8085"}, "retries": 3}
      and settings == json.dumps({"pubsub": {"host": "pubsub:8085"}, "retries": 3}, indent=2))
config_yaml = yaml_file("files/example-config/config.yaml")
check("a YAML file leaf in a nested map is set", lambda: config_yaml["storage"]["bucket"] == "example-local")
check("a YAML file leaf at a list index is set, and the other item stays",
      lambda: config_yaml["storage"]["hosts"] == ["storage.acme.example", "gcs:4443"])
check("a YAML string value with quotes stays one string", lambda: config_yaml["timeout"] == quoted_value)
check("the YAML comments stay", lambda: b"# made-up dev config" in read("files/example-config/config.yaml"))
check("a whole-file key gets the value as the whole file", lambda: read("files/example-secret/token") == b"stub-token")
check("no yq call writes in place (yq -i copies the whole file to its temp folder first)",
      lambda: not os.path.exists(os.path.join(work_dir, "yq-in-place.log")))
check("a key path equal to the data key is a leaf when the file is a map that has it, and the other keys stay",
      lambda: yaml_file("files/example-config/mode") == {"mode": "LOCAL", "other": "keep-me-dev"})
check("a key path equal to the data key is the whole file when no leaf has it (a Secret with JSON content)",
      lambda: read("files/example-secret/creds.json") == b'{"type": "stub"}')
env_lines = read("env").decode()
env_values = dict(word.split("=", 1) for word in shlex.split(env_lines)[1::2])
check("an env line gets the shell-quoted value",
      lambda: env_lines.splitlines()[0] == "export STORAGE_EMULATOR_HOST=gcs:4443"
      and env_values["LOG_LEVEL"] == quoted_value
      and f"export LOG_LEVEL={shlex.quote(quoted_value)}\n" in env_lines)
check("an env line with no swap stays, a multi-line value too",
      lambda: f"export MULTI={shlex.quote(chr(10).join(['dev line one', 'dev line ' + chr(39) + 'two' + chr(39)]))}\n"
      in env_lines and len(env_values) == 3)
snapshot = {relative: read(relative) for relative in fixture}
second_errors = apply_swaps(render, swaps)
check("a second run changes no file", lambda: second_errors == [] and {r: read(r) for r in fixture} == snapshot)

bad_swaps = {"example-service": [
    {"group": "example-config/config.yaml", "path": "storage.missing", "value": "x"},
    {"group": "example-config/odd.json", "path": "a.b", "value": "x"},
    {"group": "example-config/broken.yaml", "path": "key", "value": "x"},
    {"group": "env", "path": "NOT_THERE", "value": "x"},
    {"group": "../example-config/config.yaml", "path": "storage.bucket", "value": "x"}],
    "..": [{"group": "env", "path": "LOG_LEVEL", "value": "x"}]}
bad_errors = apply_swaps(render, bad_swaps)
check("a missing YAML leaf is an error line",
      lambda: "example-service: example-config/config.yaml: storage.missing: key not in the rendered file" in bad_errors)
check("an ambiguous path is an error line",
      lambda: "example-service: example-config/odd.json: a.b: ambiguous key path" in bad_errors)
check("a file that is not JSON or YAML is an error line",
      lambda: "example-service: example-config/broken.yaml: key: the rendered file is not JSON or YAML" in bad_errors)
check("a missing env name is an error line",
      lambda: "example-service: env: NOT_THERE: key not in the rendered file" in bad_errors)
check("an app or group that is not a plain file name is an error line",
      lambda: "example-service: ../example-config/config.yaml: storage.bucket: not a plain file name" in bad_errors
      and "..: env: LOG_LEVEL: not a plain file name" in bad_errors)
check("exactly 6 error lines", lambda: len(bad_errors) == 6)
check("a failed swap changes no file", lambda: {r: read(r) for r in fixture} == snapshot)
dev_values = ["acme-dev-bucket-1", "storage.acme.example", "storage-2.acme.example", "pubsub.acme.example",
              "odd-dev-value", "unclosed-dev-value", "made-up-dev-token-123", "dev line", "info", "30",
              "dev-mode-value", "keep-me-dev", "made-up-dev-account", "made-up-dev-key"]
check("no error line holds a value from the fixture files",
      lambda: not [value for value in dev_values for line in bad_errors if value in line])

print("== key paths")
sample = {"a": {"b": [1, {"c": 2}], "": {"d": 3}}, "e.f": [], "g": {}}
check("_joined of each _leaf_segments leaf gives the stack_tpl._leaf_paths paths",
      lambda: [_joined(segments) for segments in _leaf_segments(sample)] == [path for path, _ in _leaf_paths(sample, "")])
check("a top-level list index joins as [0]", lambda: [_joined(s) for s in _leaf_segments([5])] == ["[0]"])
PY

driver_status=0
driver_out="$(python3 -I "$work_dir/driver.py" "$stack_dir" "$work_dir" 2>&1)" || driver_status=$?
while IFS= read -r line; do
  case "$line" in
    PASS$'\t'*) assert "${line#*$'\t'}" true ;;
    FAIL$'\t'*) assert "${line#*$'\t'}" false ;;
    *) echo "$line" ;;
  esac
done <<< "$driver_out"
assert "the driver ran to the end" '[ "$driver_status" = 0 ]'

echo "== plan CLI"
stack_id="example-service-1a2b3c4d"
state_dir="$HOME/.wstack/stacks/$stack_id"
slices_dir="$work_dir/slices"
mkdir -p "$state_dir" "$slices_dir/example-service" "$slices_dir/worker-a"
printf '%s\n' 'keys:' '  example-config/config.yaml:' '    storage.bucket: { swap: example-local }' \
  '    "*": { allow: plain settings }' '  env:' '    STORAGE_EMULATOR_HOST: { swap: "${WSTACK_GCS_HOST}" }' \
  > "$slices_dir/example-service/stack.yaml"
printf '%s\n' 'keys:' '  env:' '    LOG_LEVEL: { allow: a level name }' > "$slices_dir/worker-a/stack.yaml"
python3 -c 'import json, sys
state, slices, sid = sys.argv[1:4]
json.dump({"stack_id": sid, "root": "example-service", "edges": [],
           "services": {app: {"slice_dir": f"{slices}/{app}"} for app in ("example-service", "worker-a")}},
          open(f"{state}/plan.json", "w"))
literal = {"source": "literal", "ref": None, "markers": []}
json.dump({"example-service": {"files": {"example-config/config.yaml": {"storage.bucket": literal, "timeout": literal}},
                               "env": {"STORAGE_EMULATOR_HOST": literal}},
           "worker-a": {"files": {}, "env": {"LOG_LEVEL": literal}}}, open(f"{state}/keys.json", "w"))' \
  "$state_dir" "$slices_dir" "$stack_id"
swaps_file="$state_dir/swaps.json"
run() {  # sets out and status
  status=0
  out="$("$@" 2>&1)" || status=$?
}
run python3 "$swap_py" plan "$stack_id"
assert "plan exits 0 and prints a count line" \
  '[ "$status" = 0 ] && [ "$out" = "stack-swap: planned 2 swaps for 1 services into $swaps_file" ]'
swaps_json() { python3 -c 'import json, sys; print(json.dumps(json.load(open(sys.argv[1])), sort_keys=True))' "$swaps_file"; }
expected_swaps='{"example-service": [{"group": "example-config/config.yaml", "path": "storage.bucket", "value": "example-local"}, {"group": "env", "path": "STORAGE_EMULATOR_HOST", "value": "gcs:4443"}]}'
assert "plan writes swaps.json with each swap" '[ "$(swaps_json)" = "$expected_swaps" ]'
assert "plan leaves no temp file" '[ "$(ls "$state_dir" | grep -c "^swaps.json")" = 1 ]'

printf '%s\n' '    OTHER: { swap: "${WSTACK_NOPE}" }' >> "$slices_dir/example-service/stack.yaml"
python3 -c 'import json, sys
path = sys.argv[1]
keys = json.load(open(path))
keys["example-service"]["env"]["OTHER"] = {"source": "literal", "ref": None, "markers": []}
json.dump(keys, open(path, "w"))' "$state_dir/keys.json"
run python3 "$swap_py" plan "$stack_id"
assert "a plan error exits 3 and prints the error line" \
  '[ "$status" = 3 ] && [ "$out" = "example-service: env: OTHER: unknown variable WSTACK_NOPE" ]'
assert "a plan error removes the old swaps.json" '[ ! -e "$swaps_file" ]'
run bash "$swap_sh" "$stack_id"
assert "stack-swap.sh exits 3 on a plan error, before any Docker call" \
  '[ "$status" = 3 ] && [ "$out" = "example-service: env: OTHER: unknown variable WSTACK_NOPE" ]'

run python3 "$swap_py" plan "bad/id"
assert "plan exits 2 on a bad stack id" '[ "$status" = 2 ]'
run python3 "$swap_py" plan "no-such-stack"
assert "plan exits 2 with no plan.json" '[ "$status" = 2 ] && [[ "$out" == *"run stack-plan.sh first"* ]]'
run python3 "$swap_py"
assert "no arguments exit 2 with the usage" '[ "$status" = 2 ] && [[ "$out" == usage:* ]]'
run bash "$swap_sh"
assert "stack-swap.sh with no arguments exits 2" '[ "$status" = 2 ] && [[ "$out" == usage:* ]]'
run bash "$swap_sh" "bad/id"
assert "stack-swap.sh with a bad stack id exits 2" '[ "$status" = 2 ] && [ "$out" = "stack-swap: bad stack id: bad/id" ]'

echo "== apply CLI"
mkdir -p "$work_dir/cli-render/worker-a"
printf 'export LOG_LEVEL=info\n' > "$work_dir/cli-render/worker-a/env"
printf '%s' '{"worker-a": [{"group": "env", "path": "LOG_LEVEL", "value": "debug"}]}' > "$work_dir/good.json"
printf '%s' '{"worker-a": [{"group": "env", "path": "NOPE", "value": "debug"}]}' > "$work_dir/bad.json"
run python3 "$swap_py" apply "$work_dir/cli-render" "$work_dir/good.json"
assert "apply exits 0 and prints a count line" \
  '[ "$status" = 0 ] && [ "$out" = "stack-swap: applied 1 swaps" ] && [ "$(cat "$work_dir/cli-render/worker-a/env")" = "export LOG_LEVEL=debug" ]'
run python3 "$swap_py" apply "$work_dir/cli-render" "$work_dir/bad.json"
assert "apply exits 1 and prints the error line" \
  '[ "$status" = 1 ] && [ "$out" = "worker-a: env: NOPE: key not in the rendered file" ]'
printf 'not json' > "$work_dir/broken.json"
run python3 "$swap_py" apply "$work_dir/cli-render" "$work_dir/broken.json"
assert "apply exits 1 with a fixed line on a bad swaps file" '[ "$status" = 1 ] && [ "$out" = "stack-swap: apply failed" ]'

echo "== tools image"
yq_pin="$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["yq"])' "$stack_dir/images.json")"
assert "tools.Dockerfile copies yq from the yq pin" \
  'grep -qx "COPY --from=$yq_pin /usr/bin/yq /usr/local/bin/yq" "$stack_dir/images/tools.Dockerfile"'
finish
