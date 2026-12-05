#!/usr/bin/env bash
# The host prepare step and the container write step of stack_render.py, without Docker.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
render_py="$repo_root/scripts/stack/stack_render.py"
fixture_dir="$repo_root/tests/fixtures/stack"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

random_hex() { od -An -N6 -tx1 /dev/urandom | tr -d ' \n'; }

# A copy of the fixture env repo with a second package that reads one more field of secret/acme/chat.
env_tree="$work_dir/env-repo"
cp -R "$fixture_dir/env-repo" "$env_tree"
mkdir -p "$env_tree/packages/worker-b"
printf 'apiVersion: v2\nname: worker-b\nversion: 0.1.0\n' > "$env_tree/packages/worker-b/Chart.yaml"
printf '%s\n' 'hook: {{ with secret (print "secret/acme/chat") }}{{ .Data.data.webhook }}{{ end }}' \
  > "$env_tree/packages/worker-b/values.yml.tpl"
printf '%s\n' 'namespace: {{ $.Deploy.Namespace }}' 'root: {{ .Deploy.Namespace }}' 'encoded: {{ "x" | b64enc }}' \
  'quoted: {{ "profile environment" }}' 'braces: {{ "}}" }}' 'plain: b64enc' \
  >> "$env_tree/packages/worker-a/values-development.yml.tpl"

# write_slice <name> <stack.yaml text>
write_slice() { mkdir -p "$work_dir/slices/$1"; printf '%s\n' "$2" > "$work_dir/slices/$1/stack.yaml"; }
worker_a_stack='env_source:
  app: env-repo
  chart: packages/worker-a
  values: packages/worker-a/values-development.yml.tpl
render:
  functions: { b64enc: sprig_b64enc }
  values: { image.tag: wstack-local, image.pullPolicy: Never }
  data: { namespace: acme-dev }'
write_slice worker-a "$worker_a_stack"
write_slice worker-b 'env_source:
  app: env-repo
  chart: packages/worker-b
  values: packages/worker-b/values.yml.tpl'
write_slice client-c 'gaps:
  postgres: "no env source in this slice"'

# write_plan <plan file> <env tree> <app>...
write_plan() {
  python3 -c 'import json, sys
plan_file, env_tree, slices_dir = sys.argv[1:4]
services = {app: {"slice_dir": slices_dir + "/" + app} for app in sys.argv[4:]}
json.dump({"stack_id": "worker-a-0000aaaa", "services": services, "env_repo": {"chosen_tree": env_tree}}, open(plan_file, "w"))' \
    "$1" "$2" "$work_dir/slices" "${@:3}"
}

echo "== prepare"
plan="$work_dir/plan.json"
prep="$work_dir/prep"
write_plan "$plan" "$env_tree" worker-a worker-b client-c
prepare_out="$(python3 "$render_py" prepare "$plan" "$prep")"
expected_apps="$(printf 'worker-a\tpackages/worker-a\tpackages/worker-a/values-development.yml.tpl\nworker-b\tpackages/worker-b\tpackages/worker-b/values.yml.tpl')"
assert "prepare prints the env repo tree" '[ "$prepare_out" = "$env_tree" ]'
assert "apps.tsv lists each app with an env_source, with its chart and values template" '[ "$(cat "$prep/apps.tsv")" = "$expected_apps" ]'
assert "function map renames inside actions" 'grep -qF "{{ \"x\" | sprig_b64enc }}" "$prep/worker-a/values.tpl"'
assert "function map leaves plain text" 'grep -qx "plain: b64enc" "$prep/worker-a/values.tpl"'
assert "render.data replaces a \$-rooted field by its last name" 'grep -qx "namespace: {{ \"acme-dev\" }}" "$prep/worker-a/values.tpl"'
assert "render.data replaces a root .X.Y field outside a with block" 'grep -qx "root: {{ \"acme-dev\" }}" "$prep/worker-a/values.tpl"'
assert "a plain action with no forbidden whole word passes" 'grep -qx "quoted: {{ \"profile environment\" }}" "$prep/worker-a/values.tpl"'
assert "a plain action with }} inside a string passes" 'grep -qxF "braces: {{ \"}}\" }}" "$prep/worker-a/values.tpl"'
assert "secret reads stay in the template" 'grep -qF "{{ .Data.data.bucket }}" "$prep/worker-a/values.tpl"'
assert "render.values become a nested override file" \
  '[ "$(python3 -c "import json,sys; print(json.dumps(json.load(open(sys.argv[1])), sort_keys=True))" "$prep/worker-a/overrides.json")" = "{\"image\": {\"pullPolicy\": \"Never\", \"tag\": \"wstack-local\"}}" ]'
assert "an app without render.values gets an empty override file" '[ "$(cat "$prep/worker-b/overrides.json")" = "{}" ]'
assert "value list reads every path of the app as a whole map" \
  'grep -qF "\"secret/acme/chat\": {{ with secret \"secret/acme/chat\" }}{{ .Data.data | toJSON }}" "$prep/worker-a/value-list.tpl" && grep -qF "secret/acme/worker-a/storage" "$prep/worker-a/value-list.tpl"'
assert "seed puts each field marker as its placeholder, as JSON on stdin" \
  'grep -qF "{\"bucket\": \"vault:secret/acme/worker-a/storage#bucket\", \"project\": \"vault:secret/acme/worker-a/storage#project\"}'"'"' | vault kv put secret/acme/worker-a/storage - >/dev/null" "$prep/seed.sh"'
assert "seed merges the fields of a path read by two apps into one put" \
  '[ "$(grep -c "kv put secret/acme/chat " "$prep/seed.sh")" = 1 ] && grep -qF "{\"token\": \"vault:secret/acme/chat#token\", \"webhook\": \"vault:secret/acme/chat#webhook\"}" "$prep/seed.sh"'

echo "== prepare refuses a bad slice with exit 2 and a clear line"
# prepare_fails <label> <expected stderr text> <plan env tree>: worker-a uses $bad_stack
prepare_fails() {
  local status=0 err expected="$2"
  write_slice worker-a "$bad_stack"
  write_plan "$work_dir/bad-plan.json" "$3" worker-a
  err="$(python3 "$render_py" prepare "$work_dir/bad-plan.json" "$work_dir/bad-prep-$RANDOM" 2>&1 >/dev/null)" || status=$?
  assert "$1" '[ "$status" = 2 ] && [[ "$err" == *"$expected"* ]]'
}
bad_stack="${worker_a_stack/packages\/worker-a$'\n'/packages/nope$'\n'}"
prepare_fails "missing chart" "worker-a: chart missing: packages/nope" "$env_tree"
bad_stack="${worker_a_stack/values-development.yml.tpl/nope.tpl}"
prepare_fails "missing values template" "worker-a: values template missing: packages/worker-a/nope.tpl" "$env_tree"
bad_stack="$worker_a_stack"
prepare_fails "missing env repo tree" "env repo tree missing: $work_dir/no-tree" "$work_dir/no-tree"
bad_stack="${worker_a_stack/packages\/worker-a$'\n'/../outside$'\n'}"
prepare_fails "chart outside the env repo tree" "worker-a: chart is outside the env repo tree: ../outside" "$env_tree"
printf '%s\n' 'x: {{ with secret "secret/acme/raw" }}{{ .Data.data.k }}{{ end }}' > "$env_tree/packages/worker-a/raw.tpl"
bad_stack="${worker_a_stack/values-development.yml.tpl/raw.tpl}"
prepare_fails "a secret read that the static scan cannot see" "worker-a: packages/worker-a/raw.tpl:1: unsupported secret read" "$env_tree"
# bad_template <label> <expected problem> <template lines>...: the problem is on the last line of bad.tpl
bad_template() {
  local label="$1" problem="$2"
  shift 2
  printf '%s\n' 'a: 1' "$@" > "$env_tree/packages/worker-a/bad.tpl"
  bad_stack="${worker_a_stack/values-development.yml.tpl/bad.tpl}"
  prepare_fails "$label" "worker-a: packages/worker-a/bad.tpl:$(($# + 1)): $problem" "$env_tree"
}
forbidden() { printf 'word %s is not allowed in a template action' "$1"; }
bad_template "function file is refused" "$(forbidden file)" 'token: {{ file "/vault-token" }}'
bad_template "function plugin is refused" "$(forbidden plugin)" 'x: {{ plugin "/bin/sh" "-c" "id" }}'
bad_template "function writeToFile is refused" "$(forbidden writeToFile)" 'x: {{ writeToFile "/tmp/x" "" "" "0644" }}'
bad_template "function executeTemplate is refused" "$(forbidden executeTemplate)" 'x: {{ executeTemplate "y" }}'
bad_template "function env is refused" "$(forbidden env)" 'x: {{ env "HOME" }}'
bad_template "a forbidden word without spaces is refused" "$(forbidden file)" 'x: {{file "/vault-token"}}'
bad_template "a forbidden word after a pipe is refused" "$(forbidden file)" 'x: {{ "/vault-token" | file }}'
bad_template "a forbidden word in parentheses is refused" "$(forbidden file)" 'x: {{ print (file "/vault-token") }}'
bad_template "a char constant does not hide a forbidden word" "$(forbidden file)" \
  "x: {{ print '\"' (file \"/vault-token\") }}"
bad_template "a raw string does not hide a forbidden word" "$(forbidden env)" \
  'x: {{ print `"` (env "HOME") "x" }}'
bad_template "a forbidden word inside a string literal is refused too" "$(forbidden plugin)" 'x: {{ "plugin" }}'
bad_template "a char constant does not hide a bare secret read" "unsupported secret read" \
  "x: {{ print '\"' (secret \"acme/raw\") }}"
bad_template "}} inside a string does not end the action early" "$(forbidden file)" 'x: {{ print "}}" (file "/t") }}'
bad_template "}} inside a string before a pipe does not end the action early" "$(forbidden file)" 'x: {{ "}}" | file }}'
bad_template "}} inside a raw string does not end the action early" "$(forbidden file)" \
  'x: {{ print `}}` (file "/t") }}'
bad_template "}} inside a char constant does not end the action early" "$(forbidden file)" \
  "x: {{ print '}}' (file \"/t\") }}"
bad_template "}} inside a string does not hide a bare secret read" "unsupported secret read" \
  'x: {{ print "}}" (secret "a/b") }}'
bad_template "an unclosed string is refused" "unclosed literal in a template action" 'x: {{ print "abc }}'
bad_template "an unclosed comment is refused" "unclosed literal in a template action" 'x: {{/* no end }}'
bad_template "an unclosed action is refused" "unclosed literal in a template action" 'x: {{ print "a"'
bad_template "a \$.X.Y chain without render.data names its line" 'no render.data for $.Deploy.Cluster' \
  'ns: {{ $.Deploy.Namespace }}' 'cluster: {{ $.Deploy.Cluster }}'
bad_template "a root .X.Y chain without render.data names its line" 'no render.data for .Deploy.Region' \
  'region: {{ .Deploy.Region }}'
bad_template "a \$.X.Y chain inside a with secret block is root data too" 'no render.data for $.Deploy.Zone' \
  'x: {{ with secret (print "secret/acme/chat") }}{{ .Data.data.token }}{{ $.Deploy.Zone }}{{ end }}'
uncovered="secret path not covered by the static scan"
bad_template "a nested with secret read is refused" "$uncovered" \
  'x: {{ with secret (print "secret/acme/one") }}{{ with secret (print "secret/acme/two") }}{{ .Data.data.x }}{{ end }}{{ end }}'
bad_template "a with secret read in an else branch is refused" "$uncovered" \
  'x: {{ with secret (print "secret/acme/one") }}{{ .Data.data.x }}{{ else }}{{ with secret (print "secret/acme/two") }}{{ .Data.data.y }}{{ end }}{{ end }}'
bad_template "a with secret read after a tab left trim mark is refused" "$uncovered" \
  $'x: {{-\twith secret (print "secret/acme/one") }}{{ .Data.data.x }}{{ end }}'
bad_template "a with secret read after a newline left trim mark is refused" "$uncovered" \
  'x: {{-' 'with secret (print "secret/acme/one") }}{{ .Data.data.x }}{{ end }}'
bad_template "a with secret read before a tab right trim mark is refused" "$uncovered" \
  $'x: {{ with secret (print "secret/acme/one")\t-}}{{ .Data.data.x }}{{ end }}'
bad_template "a with secret path that holds }} is refused" "$uncovered" \
  'x: {{ with secret (print "secret/acme/a}}b") }}{{ .Data.data.x }}{{ end }}'
bad_template "a with secret path with a backslash escape is refused" "unsupported secret read" \
  'x: {{ with secret (print "secret/acme\x2fone") }}{{ .Data.data.x }}{{ end }}'
bad_template "an auth/ path is refused" "secret path auth/... is not allowed" \
  'x: {{ with secret (print "auth/token/lookup-self") }}{{ .Data.id }}{{ end }}'
bad_template "a sys/ path is refused" "secret path sys/... is not allowed" \
  'x: {{ with secret (print "sys/mounts") }}{{ .Data.data.x }}{{ end }}'
only_kv2="only .Data.data.<field> reads are allowed"
bad_template "a KV version 1 read .Data.<field> is refused" "$only_kv2" \
  'x: {{ with secret (print "secret/acme/one") }}{{ .Data.password }}{{ end }}'
bad_template "index .Data is refused" "$only_kv2" \
  'x: {{ with secret (print "secret/acme/one") }}{{ index .Data "password" }}{{ end }}'
bad_template "the bare dot in a with secret block is refused" "$only_kv2" \
  'x: {{ with secret (print "kv1/acme/one") }}{{ . | toJSON }}{{ end }}'
bad_template "range .Data.data is refused" "$only_kv2" \
  'x: {{ with secret (print "secret/acme/one") }}{{ range .Data.data }}{{ . }}{{ end }}{{ end }}'
bad_template "the bare dot in the else branch of a range over a field is refused" "$only_kv2" \
  'x: {{ with secret (print "secret/acme/one") }}{{ range .Data.data.ids }}{{ . }}{{ else }}{{ . }}{{ end }}{{ end }}'
bad_template "a field of an item of a range over a field is refused" "$only_kv2" \
  'x: {{ with secret (print "secret/acme/one") }}{{ range .Data.data.ids }}{{ .name }}{{ end }}{{ end }}'
bad_template "a range over a field not directly inside the with secret block is refused" "$only_kv2" \
  'x: {{ with secret (print "secret/acme/one") }}{{ if true }}{{ range .Data.data.ids }}{{ . }}{{ end }}{{ end }}{{ end }}'
bad_template ".Data alone is refused" "$only_kv2" \
  'x: {{ with secret (print "secret/acme/one") }}{{ .Data }}{{ end }}'
bad_template "a nested read outside a with secret block is refused" 'no render.data for .Data.data.cfg.password' \
  'x: {{ .Data.data.cfg.password }}'
bad_template "a nested \$.Data read is refused" "$only_kv2" \
  'x: {{ with secret (print "secret/acme/one") }}{{ $.Data.data.cfg.password }}{{ end }}'
bad_template "\$.Data is refused" "$only_kv2" \
  'x: {{ with secret (print "secret/acme/one") }}{{ $.Data.data.x }}{{ end }}'
# whole_map_passes <label> <template line>: prepare exits 0 when worker-a also maps toJson to sprig_toJson
whole_map_passes() {
  local status=0 good_stack="${worker_a_stack/values-development.yml.tpl/whole.tpl}"
  printf '%s\n' "$2" > "$env_tree/packages/worker-a/whole.tpl"
  write_slice worker-a "${good_stack/b64enc: sprig_b64enc/b64enc: sprig_b64enc, toJson: sprig_toJson}"
  write_plan "$work_dir/whole-plan.json" "$env_tree" worker-a
  python3 "$render_py" prepare "$work_dir/whole-plan.json" "$work_dir/whole-prep-$RANDOM" >/dev/null 2>&1 || status=$?
  assert "$1" '[ "$status" = 0 ]'
}
whole_map_passes "a whole-map read .Data.data | toJson passes" \
  'x: {{ with secret (print "secret/acme/one") }}{{ .Data.data | toJson }}{{ end }}'
whole_map_passes "a whole-map read .Data.data | toJson | b64enc passes" \
  'x: {{ with secret (print "secret/acme/one") }}{{ .Data.data | toJson | b64enc }}{{ end }}'
whole_map_passes "a range over a list field with a bare dot item passes" \
  "$(printf '%s\n' 'ids:' '  {{- with secret (print "secret/acme/worker-a/blocklist") }}' '  {{- range .Data.data.product_ids }}' \
    '  - "{{ . }}"' '  {{- end }}' '  {{- end }}')"
list_prep="$work_dir/list-prep"
python3 "$render_py" prepare "$work_dir/whole-plan.json" "$list_prep" >/dev/null
assert "seed gives a range field a list of one field marker" \
  'grep -qF "{\"product_ids\": [\"vault:secret/acme/worker-a/blocklist#product_ids\"]}" "$list_prep/seed.sh"'
whole_map_passes "a nested read .Data.data.<a>.<b> passes" \
  'x: {{ with secret (print "secret/acme/worker-a/db") }}{{ .Data.data.mongo.uri }}{{ .Data.data.mongo.pool.size }}{{ end }}'
nested_prep="$work_dir/nested-prep"
python3 "$render_py" prepare "$work_dir/whole-plan.json" "$nested_prep" >/dev/null
assert "seed gives a nested field a nested map with the marker vault:<path>#<dotted name>" \
  'grep -qF "{\"mongo\": {\"uri\": \"vault:secret/acme/worker-a/db#mongo.uri\", \"pool\": {\"size\": \"vault:secret/acme/worker-a/db#mongo.pool.size\"}}}" "$nested_prep/seed.sh"'
whole_map_passes "a field read through a pipe passes" \
  'hook: {{ with secret (print "secret/acme/alerts") }}{{ .Data.data.webhook_url | b64enc }}{{ end }}'
piped_prep="$work_dir/piped-prep"
python3 "$render_py" prepare "$work_dir/whole-plan.json" "$piped_prep" >/dev/null
assert "seed holds a field read through a pipe, not the placeholder" \
  'grep -qF "{\"webhook_url\": \"vault:secret/acme/alerts#webhook_url\"}" "$piped_prep/seed.sh"'
whole_map_passes "a whole-map read next to field reads of the same path passes" \
  'x: {{ with secret (print "secret/acme/sa") }}{{ .Data.data | toJson | b64enc }}{{ .Data.data.type }}{{ .Data.data.client_email | quote }}{{ end }}'
both_prep="$work_dir/both-prep"
python3 "$render_py" prepare "$work_dir/whole-plan.json" "$both_prep" >/dev/null
assert "seed of a path read whole and by field holds every named field" \
  'grep -qF "{\"type\": \"vault:secret/acme/sa#type\", \"client_email\": \"vault:secret/acme/sa#client_email\"}" "$both_prep/seed.sh"'
seed_of() { python3 -I -c 'import json, sys; sys.path.insert(0, sys.argv[1]); from stack_render import seed_script
print(seed_script({"p/a": json.loads(sys.argv[2])}).splitlines()[1])' "$repo_root/scripts/stack" "$1"; }
assert "seed: a map wins over a string and a list wins over a string, in either order" \
  '[ "$(seed_of "[\"m\", \"m.u\", \"i[]\", \"i\", \"j\", \"j[]\"]")" = "printf '"'"'%s'"'"' '"'"'{\"m\": {\"u\": \"vault:p/a#m.u\"}, \"i\": [\"vault:p/a#i\"], \"j\": [\"vault:p/a#j\"]}'"'"' | vault kv put p/a - >/dev/null" ]'
# rename_fails <target>: render.functions maps readIt to <target>
rename_fails() {
  printf '%s\n' 'x: {{ with readIt (print "secret/acme/one") }}{{ .Data.data.x }}{{ end }}' > "$env_tree/packages/worker-a/bad.tpl"
  bad_stack="${worker_a_stack/values-development.yml.tpl/bad.tpl}"
  bad_stack="${bad_stack/b64enc: sprig_b64enc/readIt: $1}"
  prepare_fails "render.functions may not map to $1" "worker-a: render.functions may not map to $1" "$env_tree"
}
for refused_target in secret file plugin writeToFile executeTemplate env; do rename_fails "$refused_target"; done
bad_stack='gaps: {}'
prepare_fails "nothing to render" "no service in the plan has an env_source" "$env_tree"
write_slice worker-a "$worker_a_stack"

echo "== write"
bucket_value="made-up-bucket-$(random_hex)"
token_value="made-up-token-$(random_hex)"
cert_line_one="cert-one-$(random_hex)"
cert_line_two="cert-two-$(random_hex)"
object_leaf="object-leaf-$(random_hex)"
string_leaf="string-leaf-$(random_hex)"
list_item="list-item-$(random_hex)"
render_dir="$work_dir/render"
cron_token="made-up-cron-$(random_hex)"
mkdir -p "$render_dir/.work/worker-a" "$render_dir/.work/worker-b" "$work_dir/write-in"
printf 'worker-a\tpackages/worker-a\nworker-b\tpackages/worker-b\n' > "$work_dir/write-in/apps.tsv"
# worker-b reads one Vault path, and its value reaches only an initContainer env, so no key holds it.
# Its chart renders no ConfigMap and no Secret: its only key is a literal Deployment env var.
python3 -c 'import json, sys
out, cron_token = sys.argv[1:3]
cron_job = {"kind": "CronJob", "metadata": {"name": "nightly"}, "spec": {"jobTemplate": {"spec": {"template": {"spec": {
    "initContainers": [{"name": "job", "env": [{"name": "TOKEN", "value": cron_token}]}]}}}}}}
deployment = {"kind": "Deployment", "metadata": {"name": "worker"}, "spec": {"template": {"spec": {
    "containers": [{"name": "worker", "env": [{"name": "LOG_LEVEL", "value": "info"}]}]}}}}
for name, data in (("manifests.raw.json", [deployment, cron_job]), ("manifests.json", [deployment, cron_job]),
                   ("value-list.json", {"secret/acme/worker-b/cron": {"token": cron_token}})):
    json.dump(data, open(f"{out}/{name}", "w"))' "$render_dir/.work/worker-b" "$cron_token"
# Raw and parsed manifests as the yq step writes them, and the value list as consul-template writes it.
python3 - "$render_dir/.work/worker-a" "$bucket_value" "$token_value" "$cert_line_one" "$cert_line_two" \
  "$object_leaf" "$string_leaf" "$list_item" <<'PY'
import base64, json, sys
out, bucket, token, cert_one, cert_two, object_leaf, string_leaf, list_item = sys.argv[1:9]
config_text = f"storage:\n  bucket: {bucket}\n  project: p-1\n  {bucket}: keyed\n  dsn: postgres://u:{token}@db/x\narchive:\n  bucket: acme-archive-dev\n"
config_map = {"storage": {"bucket": bucket, "project": "p-1", bucket: "keyed", "dsn": f"postgres://u:{token}@db/x"},
              "archive": {"bucket": "acme-archive-dev"}}
secret = {"kind": "Secret", "metadata": {"name": "worker-secret"}, "data": {"token": base64.b64encode(token.encode()).decode()},
          "stringData": {"plain": "plain-text-value"}}
deployment = {"kind": "Deployment", "metadata": {"name": "worker"}, "spec": {"template": {"spec": {"containers": [
    {"name": "worker", "env": [{"name": "STORAGE_HOST", "value": "storage.acme.example:443"},
                               {"name": "GREETING", "value": "it's $HOME"}, {"name": "PORT", "value": 8080},
                               {"name": "SECRET_TOKEN", "valueFrom": {"secretKeyRef": {"name": "worker-secret", "key": "token"}}},
                               {"name": "PLAIN_REF", "valueFrom": {"secretKeyRef": {"name": "worker-secret", "key": "plain"}}},
                               {"name": "CONFIG_TEXT", "valueFrom": {"configMapKeyRef": {"name": "worker-config", "key": "config.yaml"}}},
                               {"name": "POD_NAME", "valueFrom": {"fieldRef": {"fieldPath": "metadata.name"}}},
                               {"name": "MISSING_REF", "valueFrom": {"secretKeyRef": {"name": "no-such-secret", "key": "x"}}}]}]}}}}
raw = [{"kind": "ConfigMap", "metadata": {"name": "worker-config"}, "data": {"config.yaml": config_text}}, secret, deployment, None]
parsed = [{"kind": "ConfigMap", "metadata": {"name": "worker-config"}, "data": {"config.yaml": config_map}}, secret, deployment, None]
value_list = {"secret/acme/worker-a/storage": {"bucket": bucket, "project": "p-1"},
              "secret/acme/chat": {"token": token, "cert": f"{cert_one}\n{cert_two}\n",
                                   "cfg": {"db": {"password": object_leaf}, "port": 5432},
                                   "sa": json.dumps({"key": string_leaf}), "ids": [list_item, "short"]}}
for name, data in (("manifests.raw.json", raw), ("manifests.json", parsed), ("value-list.json", value_list)):
    json.dump(data, open(f"{out}/{name}", "w"))
PY
keys_file="$work_dir/state/keys.json"
mkdir -p "$work_dir/state"
write_out="$(python3 "$render_py" write "$work_dir/write-in" "$render_dir" "$keys_file")"
files_dir="$render_dir/worker-a/files"
# key_field <group> <path> <field>: one field of one key entry of worker-a in keys.json, as JSON
key_field() { python3 -c 'import json, sys
keys = json.load(open(sys.argv[1]))["worker-a"]
group = keys["env"] if sys.argv[2] == "env" else keys["files"][sys.argv[2]]
print(json.dumps(group[sys.argv[3]][sys.argv[4]]))' "$keys_file" "$@"; }
config_group="worker-config/config.yaml"
token_ref_name="vault:secret/acme/chat#token"
storage_ref='"vault:secret/acme/worker-a/storage#bucket"'
assert "write prints counts only" '[ "$write_out" = "rendered 2 services, 16 keys" ]'
# vault_paths_of <app>: the vault_paths field of one app in keys.json, as JSON
vault_paths_of() { python3 -c 'import json, sys; print(json.dumps(json.load(open(sys.argv[1]))[sys.argv[2]].get("vault_paths")))' "$keys_file" "$1"; }
assert "the keys file lists the sorted Vault paths that the render reads, per app" \
  '[ "$(vault_paths_of worker-a)" = "[\"secret/acme/chat\", \"secret/acme/worker-a/storage\"]" ]'
assert "the keys file lists a Vault path whose value reaches no key" \
  '[ "$(vault_paths_of worker-b)" = "[\"secret/acme/worker-b/cron\"]" ] && ! grep -qF "$cron_token" "$keys_file"'
assert "an app with only Deployment env and no ConfigMap or Secret gets its env file" \
  '[ "$(cat "$render_dir/worker-b/env")" = "export LOG_LEVEL=info" ] && [ ! -e "$render_dir/worker-b/files" ]'
assert "the keys file lists the env keys of an app with no files" \
  '[ "$(python3 -c "import json,sys; keys = json.load(open(sys.argv[1]))[\"worker-b\"]; print(json.dumps([keys[\"files\"], sorted(keys[\"env\"])]))" "$keys_file")" = "[{}, [\"LOG_LEVEL\"]]" ]'
assert "ConfigMap file holds the raw text" '[ "$(cat "$files_dir/worker-config/config.yaml")" = "$(printf "storage:\n  bucket: %s\n  project: p-1\n  %s: keyed\n  dsn: postgres://u:%s@db/x\narchive:\n  bucket: acme-archive-dev" "$bucket_value" "$bucket_value" "$token_value")" ]'
assert "Secret file holds the decoded value" '[ "$(cat "$files_dir/worker-secret/token")" = "$token_value" ]'
# cronjob_env: the env that _rendered_files reads from one CronJob, as JSON
cronjob_env() { python3 -I -c 'import json, sys; sys.path.insert(0, sys.argv[1]); from stack_render import _rendered_files
job = {"kind": "CronJob", "metadata": {"name": "sweep"}, "spec": {"jobTemplate": {"spec": {"template": {"spec": {
    "containers": [{"name": "sweep", "env": [{"name": "SWEEP_MODE", "value": "full"}]}]}}}}}}
print(json.dumps(_rendered_files([job])[1]))' "$(dirname "$render_py")"; }
assert "a CronJob container env reaches the env file" '[ "$(cronjob_env)" = "{\"SWEEP_MODE\": \"full\"}" ]'
assert "env file sources to the exact values" \
  '[ "$(env -i bash -c ". \"\$1\"; printf \"%s|%s|%s\" \"\$STORAGE_HOST\" \"\$GREETING\" \"\$PORT\"" _ "$render_dir/worker-a/env")" = "storage.acme.example:443|it'"'"'s \$HOME|8080" ]'
# env_of <name>: the value of one env var after the env file of worker-a is sourced, or UNSET
env_of() { env -i bash -c '. "$1"; printf %s "${!2-UNSET}"' _ "$render_dir/worker-a/env" "$1"; }
assert "a secretKeyRef env var gets the decoded data value of the Secret" '[ "$(env_of SECRET_TOKEN)" = "$token_value" ]'
assert "a secretKeyRef env var gets the stringData value of the Secret" '[ "$(env_of PLAIN_REF)" = "plain-text-value" ]'
assert "a configMapKeyRef env var gets the raw ConfigMap text" \
  '[ "$(env_of CONFIG_TEXT)" = "$(cat "$files_dir/worker-config/config.yaml")" ]'
assert "a fieldRef env var and a ref to no Secret of the chart stay out of the env file" \
  '[ "$(env_of POD_NAME)" = UNSET ] && [ "$(env_of MISSING_REF)" = UNSET ]'
assert "a secretKeyRef env key is a Vault key with its ref" '[ "$(key_field env SECRET_TOKEN ref)" = "\"$token_ref_name\"" ]'
assert "a configMapKeyRef env key that holds a Vault value is vault" '[ "$(key_field env CONFIG_TEXT source)" = "\"vault\"" ]'
assert "a fieldRef env key and an unresolved ref stay in the gate as literal keys" \
  '[ "$(key_field env POD_NAME source)" = "\"literal\"" ] && [ "$(key_field env MISSING_REF ref)" = "null" ]'
swap_errors="$(python3 -I -c 'import json, sys; sys.path.insert(0, sys.argv[1]); from stack_swap import apply_swaps
print(json.dumps(apply_swaps(sys.argv[2], {"worker-a": [{"group": "env", "path": "SECRET_TOKEN", "value": "swapped-token"}]})))' \
  "$repo_root/scripts/stack" "$render_dir")"
assert "a swap replaces a resolved secretKeyRef env var" '[ "$swap_errors" = "[]" ] && [ "$(env_of SECRET_TOKEN)" = "swapped-token" ]'
assert "a vault key has source vault and its ref" '[ "$(key_field "$config_group" storage.bucket ref)" = "$storage_ref" ]'
assert "a vault key is marked vault and by its key name" \
  '[ "$(key_field "$config_group" storage.bucket markers)" = "[\"vault\", \"bucket\"]" ]'
assert "a literal key has source literal" '[ "$(key_field "$config_group" archive.bucket source)" = "\"literal\"" ]'
assert "a short vault value still marks its exact key" '[ "$(key_field "$config_group" storage.project source)" = "\"vault\"" ]'
assert "a composite value that holds a vault value is vault" \
  '[ "$(key_field "$config_group" storage.dsn ref)" = "\"vault:secret/acme/chat#token\"" ]'
assert "a Secret key is vault" '[ "$(key_field "worker-secret/token" token source)" = "\"vault\"" ]'
assert "an env key is marked by its value" '[ "$(key_field env STORAGE_HOST markers)" = "[\"host\"]" ]'
assert "a key name that holds a vault value is redacted" \
  '[ "$(key_field "$config_group" "storage.[vault:secret/acme/worker-a/storage#bucket]" source)" = "\"literal\"" ]'
# redacted_names <key name>: the key name and its group name after _redacted_keys, with a Vault field type of
# "service_account" (a plain identifier) and a Vault field key of "Ab3xY9-made-up" (not one)
redacted_names() { python3 -I -c 'import json, sys; sys.path.insert(0, sys.argv[1]); from stack_render import _redacted_keys
keys = {"files": {"sa/" + sys.argv[2]: {sys.argv[2]: {}}}, "env": {}}
redactable = [("vault:secret/acme/sa#key", "Ab3xY9-made-up"), ("vault:secret/acme/sa#name", "twenty_letters_plain"),
              ("vault:secret/acme/sa#type", "service_account")]
files = _redacted_keys(keys, redactable)["files"]
print(" ".join([list(files)[0], list(list(files.values())[0])[0]]))' "$repo_root/scripts/stack" "$1"; }
assert "a key name keeps a Vault value that is a plain lowercase identifier" \
  '[ "$(redacted_names gcs_service_account_json_path)" = "sa/gcs_service_account_json_path gcs_service_account_json_path" ]'
assert "a key name still redacts a Vault value with a digit or an uppercase letter" \
  '[ "$(redacted_names token_Ab3xY9-made-up)" = "sa/token_[vault:secret/acme/sa#key] token_[vault:secret/acme/sa#key]" ]'
assert "a key name still redacts a lowercase Vault value of 20 characters" \
  '[ "$(redacted_names x_twenty_letters_plain)" = "sa/x_[vault:secret/acme/sa#name] x_[vault:secret/acme/sa#name]" ]'
assert "short secret fields are listed by name" \
  '[ "$(python3 -c "import json,sys; print(json.dumps(json.load(open(sys.argv[1]))[\"worker-a\"][\"short_secret_fields\"]))" "$keys_file")" = "[\"vault:secret/acme/worker-a/storage#project\"]" ]'
assert "keys.json holds no vault value" \
  '! grep -qF "$bucket_value" "$keys_file" && ! grep -qF "$token_value" "$keys_file" && ! grep -qF "$cert_line_one" "$keys_file"'
token_b64="$(printf %s "$token_value" | base64)"
token_ref="vault:secret/acme/chat#token"
assert "secrets.list holds the raw value with its ref" 'grep -qxF "$(printf "%s\t%s" "$token_ref" "$token_value")" "$render_dir/secrets.list"'
assert "secrets.list holds the base64 form" 'grep -qxF "$(printf "%s\t%s" "$token_ref" "$token_b64")" "$render_dir/secrets.list"'
assert "secrets.list holds the URL-encoded form" \
  'grep -qxF "$(printf "%s\t%s" "vault:secret/acme/chat#cert" "${cert_line_one}%0A${cert_line_two}%0A")" "$render_dir/secrets.list"'
assert "secrets.list holds the JSON-escaped form" \
  'grep -qxF "$(printf "%s\t%s" "vault:secret/acme/chat#cert" "${cert_line_one}\\n${cert_line_two}\\n")" "$render_dir/secrets.list"'
# forms_of <value>: the secret forms of one value, one per line, as the render builds them
forms_of() { python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); from stack_render import secret_forms
print("\n".join(sorted(secret_forms(sys.argv[2]))))' "$repo_root/scripts/stack" "$1"; }
go_escape_value='made-up"p&ss<w0rd>9'
assert "a value with & and < has the Go JSON escape form, as Go encoding/json writes it" \
  'forms_of "$go_escape_value" | grep_all -xF '"'"'made-up\"p\u0026ss\u003cw0rd\u003e9'"'"
assert "a value with & and < keeps its plain JSON-escaped form" \
  'forms_of "$go_escape_value" | grep_all -xF '"'"'made-up\"p&ss<w0rd>9'"'"
assert "secrets.list holds each line of a multi-line value" \
  'grep -qxF "$(printf "%s\t%s" "vault:secret/acme/chat#cert" "$cert_line_two")" "$render_dir/secrets.list"'
assert "secrets.list leaves out a value under 8 characters as a form of its own" \
  '! cut -f2 "$render_dir/secrets.list" | grep_all -x "p-1"'
assert "secrets.list holds a leaf of a JSON object field" \
  'grep -qxF "$(printf "%s\t%s" "vault:secret/acme/chat#cfg" "$object_leaf")" "$render_dir/secrets.list"'
assert "secrets.list holds a leaf of a string field that holds JSON" \
  'grep -qxF "$(printf "%s\t%s" "vault:secret/acme/chat#sa" "$string_leaf")" "$render_dir/secrets.list"'
assert "secrets.list holds an item of a list field under the field ref" \
  'grep -qxF "$(printf "%s\t%s" "vault:secret/acme/chat#ids" "$list_item")" "$render_dir/secrets.list"'
# static_list_ref <key value>: the ref that the gate gives a key, against a static value list with a list field
static_list_ref() { python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from stack_render import _key_entry_for, _vault_values
key_entry = _key_entry_for(_vault_values({"secret/acme/one": {"ids": ["vault:secret/acme/one#ids"]}}))
print(key_entry(sys.argv[2], "blocklist.ids[0]")["ref"])' "$repo_root/scripts/stack" "$1"; }
assert "the gate marks a static list item key as a Vault value of its field" \
  '[ "$(static_list_ref "vault:secret/acme/one#ids")" = "vault:secret/acme/one#ids" ]'
# static_nested_ref <key value>: the ref that the gate gives a key, against a static value list with a nested field
static_nested_ref() { python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); from stack_render import _key_entry_for, _vault_values
key_entry = _key_entry_for(_vault_values({"secret/acme/one": {"mongo": {"uri": "vault:secret/acme/one#mongo.uri"}}}))
print(key_entry(sys.argv[2], "mongo.uri")["ref"])' "$repo_root/scripts/stack" "$1"; }
assert "the gate marks a static nested key as a Vault value of its top field" \
  '[ "$(static_nested_ref "vault:secret/acme/one#mongo.uri")" = "vault:secret/acme/one#mongo" ]'
compact_line="$(printf 'vault:secret/acme/chat#cfg\t{"db":{"password":"%s"},"port":5432}' "$object_leaf")"
assert "secrets.list holds the compact JSON form of an object field, keys sorted as Go writes them" \
  'grep -qxF "$compact_line" "$render_dir/secrets.list"'
indented_b64="$(printf '{\n  "db": {\n    "password": "%s"\n  },\n  "port": 5432\n}' "$object_leaf" | base64 | tr -d '\n')"
assert "secrets.list holds the base64 form of the indented JSON form of an object field" \
  'grep -qxF "$(printf "%s\t%s" "vault:secret/acme/chat#cfg" "$indented_b64")" "$render_dir/secrets.list"'
whole_map_ref="vault:secret/acme/worker-a/storage#*"
whole_map_text="$(printf '{"bucket":"%s","project":"p-1"}' "$bucket_value")"
assert "secrets.list holds the compact JSON form of a whole data map under <path>#*" \
  'grep -qxF "$(printf "%s\t%s" "$whole_map_ref" "$whole_map_text")" "$render_dir/secrets.list"'
assert "secrets.list holds the base64 form of the compact whole data map" \
  'grep -qxF "$(printf "%s\t%s" "$whole_map_ref" "$(printf %s "$whole_map_text" | base64 | tr -d "\n")")" "$render_dir/secrets.list"'
assert "a whole data map does not list a field value again under <path>#*" \
  '! grep -qxF "$(printf "%s\t%s" "$whole_map_ref" "$bucket_value")" "$render_dir/secrets.list"'
assert "the work folder is removed" '[ ! -e "$render_dir/.work" ]'

echo "== a real write keeps the static vault source of a short list item and a short nested leaf"
short_dir="$work_dir/short-render"
mkdir -p "$short_dir/.work/worker-a"
printf 'worker-a\tpackages/worker-a\n' > "$work_dir/write-in/apps.tsv"
python3 -c 'import json, sys
out, static_file = sys.argv[1:3]
raw = [{"kind": "ConfigMap", "metadata": {"name": "short"}, "data": {"config.yaml": "ids: [abc, def]\nmongo: {uri: xyz}\nlevel: low\nbucket: acme-videos-dev\ntoken: made-up-token-1\n"}}]
parsed = [{"kind": "ConfigMap", "metadata": {"name": "short"}, "data": {"config.yaml": {"ids": ["abc", "def"], "mongo": {"uri": "xyz"}, "level": "low",
                                                                                      "bucket": "acme-videos-dev", "token": "made-up-token-1"}}}]
for name, data in (("manifests.raw.json", raw), ("manifests.json", parsed),
                   ("value-list.json", {"secret/acme/one": {"ids": ["abc", "def"], "mongo": {"uri": "xyz"}, "user": "acme-videos-dev",
                                                            "token": "made-up-token-1"}})):
    json.dump(data, open(f"{out}/{name}", "w"))
vault = lambda ref: {"source": "vault", "ref": ref, "markers": ["vault"]}
json.dump({"worker-a": {"files": {"short/config.yaml": {"ids[0]": vault("vault:secret/acme/one#ids"),
    "mongo.uri": vault("vault:secret/acme/one#mongo"), "level": {"source": "literal", "ref": None, "markers": []},
    "bucket": {"source": "literal", "ref": None, "markers": ["bucket"]}, "token": vault("vault:secret/acme/one#token")}}, "env": {}}},
    open(static_file, "w"))' "$short_dir/.work/worker-a" "$work_dir/short-static.json"
cp -R "$short_dir/.work" "$work_dir/short-work-copy"
python3 "$render_py" write "$work_dir/write-in" "$short_dir" "$work_dir/short-keys.json" "$work_dir/short-static.json" >/dev/null
# short_entry <keys file> <path>: "<source> <ref> <markers>" of one key of the short/config.yaml group
short_entry() { python3 -c 'import json, sys; entry = json.load(open(sys.argv[1]))["worker-a"]["files"]["short/config.yaml"][sys.argv[2]]
print(entry["source"], entry["ref"], ",".join(entry["markers"]))' "$1" "$2"; }
assert "a 3-character list item keeps the static vault source, ref, and vault marker at every index" \
  '[ "$(short_entry "$work_dir/short-keys.json" "ids[0]")" = "vault vault:secret/acme/one#ids vault" ] && [ "$(short_entry "$work_dir/short-keys.json" "ids[1]")" = "vault vault:secret/acme/one#ids vault" ]'
assert "a 3-character nested leaf keeps the static vault source of its own key" \
  '[ "$(short_entry "$work_dir/short-keys.json" mongo.uri)" = "vault vault:secret/acme/one#mongo vault,url" ]'
assert "a key that the static render marked literal stays literal" \
  '[ "$(short_entry "$work_dir/short-keys.json" level)" = "literal None " ]'
assert "a static literal key stays literal when its real value equals a Vault value" \
  '[ "$(short_entry "$work_dir/short-keys.json" bucket)" = "literal None bucket" ]'
assert "a static vault key whose real value equals a Vault value stays vault" \
  '[ "$(short_entry "$work_dir/short-keys.json" token)" = "vault vault:secret/acme/one#token vault" ]'
assert "the short values stay out of secrets.list, by the MIN_SECRET_LENGTH rule" \
  '! cut -f2 "$short_dir/secrets.list" | grep_all -xE "abc|def|xyz"'
rm -rf "$short_dir/.work" && mv "$work_dir/short-work-copy" "$short_dir/.work"
python3 "$render_py" write "$work_dir/write-in" "$short_dir" "$work_dir/short-keys-alone.json" >/dev/null
assert "without the static keys file, the short list item reads as literal" \
  '[ "$(short_entry "$work_dir/short-keys-alone.json" "ids[1]")" = "literal None " ]'

echo "== write refuses names that would leave the folder or run in the env file"
printf 'worker-a\tpackages/worker-a\n' > "$work_dir/write-in/apps.tsv"
mkdir -p "$render_dir/.work/worker-a"
cp "$work_dir/state/keys.json" "$work_dir/keys-before.json"
python3 -c 'import json, sys
manifests = [{"kind": "Deployment", "metadata": {"name": "w"}, "spec": {"template": {"spec": {"containers": [
    {"name": "w", "env": [{"name": "X=$(touch /tmp/p)", "value": "1"}]}]}}}}]
for name in ("manifests.raw.json", "manifests.json"):
    json.dump(manifests, open(sys.argv[1] + "/" + name, "w"))
json.dump({}, open(sys.argv[1] + "/value-list.json", "w"))' "$render_dir/.work/worker-a"
write_status=0
python3 "$render_py" write "$work_dir/write-in" "$render_dir" "$keys_file" >/dev/null 2>&1 || write_status=$?
assert "a bad env name stops the write" '[ "$write_status" != 0 ]'
python3 -c 'import json, sys
manifests = [{"kind": "ConfigMap", "metadata": {"name": ".."}, "data": {"x": "y"}}]
for name in ("manifests.raw.json", "manifests.json"):
    json.dump(manifests, open(sys.argv[1] + "/" + name, "w"))' "$render_dir/.work/worker-a"
write_status=0
python3 "$render_py" write "$work_dir/write-in" "$render_dir" "$keys_file" >/dev/null 2>&1 || write_status=$?
assert "a ConfigMap name of .. stops the write" '[ "$write_status" != 0 ] && [ ! -e "$render_dir/worker-a/x" ]'
echo '[]' > "$render_dir/.work/worker-a/manifests.raw.json"
echo '[]' > "$render_dir/.work/worker-a/manifests.json"
rm "$render_dir/.work/worker-a/value-list.json"
write_status=0
python3 "$render_py" write "$work_dir/write-in" "$render_dir" "$keys_file" >/dev/null 2>&1 || write_status=$?
assert "a missing value list stops the write, so no Vault value reads as literal" '[ "$write_status" != 0 ]'

echo "== stack-render.sh bad calls exit 2 before any Docker call"
fake_home="$work_dir/home"
mkdir -p "$fake_home/.wstack/stacks/worker-a-0000aaaa"
echo '{}' > "$fake_home/.wstack/stacks/worker-a-0000aaaa/plan.json"
# bad_call <label> <expected stderr text> <VAULT_ADDR> <stack-render.sh arguments>...
bad_call() {
  local label="$1" expected="$2" vault_addr="$3" status=0 err
  shift 3
  err="$(HOME="$fake_home" VAULT_ADDR="$vault_addr" bash "$repo_root/scripts/stack-render.sh" "$@" 2>&1)" || status=$?
  assert "$label" '[ "$status" = 2 ] && [[ "$err" == *"$expected"* ]]'
}
bad_call "no arguments" "usage: stack-render.sh" ""
bad_call "an unknown flag" "usage: stack-render.sh" "" worker-a-0000aaaa --real
bad_call "a stack id with a slash" "bad stack id" "" ../worker-a
bad_call "no plan" "no plan.json for stack worker-a-1111bbbb" "" worker-a-1111bbbb
bad_call "a real render without VAULT_ADDR" "VAULT_ADDR is not set" "" worker-a-0000aaaa
bad_call "a real render without a token file" ".vault-token is missing or empty" "http://127.0.0.1:1" worker-a-0000aaaa

echo "== a Docker setup failure prints one fixed line and exits 1"
fake_bin="$work_dir/fake-bin"
mkdir -p "$fake_bin"
cat > "$fake_bin/docker" <<'SH'
#!/usr/bin/env bash
# A fake docker: it logs each call and fails volume create with a message of its own.
echo "$*" >> "$FAKE_DOCKER_LOG"
case "$1 ${2:-}" in
  "volume create") echo "fake-docker-message" >&2; exit 1 ;;
  "volume inspect") exit 1 ;;
esac
SH
chmod +x "$fake_bin/docker"
write_plan "$fake_home/.wstack/stacks/worker-a-0000aaaa/plan.json" "$env_tree" worker-a
docker_log="$work_dir/fake-docker.log"
docker_status=0
docker_out="$(PATH="$fake_bin:$PATH" FAKE_DOCKER_LOG="$docker_log" HOME="$fake_home" \
  bash "$repo_root/scripts/stack-render.sh" worker-a-0000aaaa --static 2>&1)" || docker_status=$?
assert "a failed volume create exits 1" '[ "$docker_status" = 1 ]'
assert "a failed volume create prints only the docker error line" '[ "$docker_out" = "stack-render: docker error: volume create" ]'
assert "the trap cleanup runs after the failed volume create" 'grep -q "^ps -aq --filter label=wstack.render-run=" "$docker_log"'

echo "== R149: a real render reads Vault only after the static table approval"
fake_state="$fake_home/.wstack/stacks/worker-a-0000aaaa"
printf 'made-up-token' > "$fake_home/.vault-token"
# real_render: sets real_out and real_status, with a fresh fake docker log
real_render() {
  : > "$docker_log"
  real_status=0
  real_out="$(PATH="$fake_bin:$PATH" FAKE_DOCKER_LOG="$docker_log" HOME="$fake_home" VAULT_ADDR=http://127.0.0.1:9 \
    bash "$repo_root/scripts/stack-render.sh" worker-a-0000aaaa 2>&1)" || real_status=$?
}
not_approved_line="stack-render: the static table of stack worker-a-0000aaaa is not approved: run stack-build.sh"
real_render
assert "R149: without keys-static.json, a real render exits 3 and makes no Docker call" \
  '[ "$real_status" = 3 ] && [[ "$real_out" == *"$not_approved_line"* ]] && [ ! -s "$docker_log" ]'
echo '{"worker-a": {"files": {}, "env": {}, "short_secret_fields": [], "vault_paths": []}}' > "$fake_state/keys-static.json"
real_render
assert "R149: a static table with no approval record exits 3 and makes no Docker call" \
  '[ "$real_status" = 3 ] && [ "$real_out" = "$not_approved_line" ] && [ ! -s "$docker_log" ]'
static_written="$(HOME="$fake_home" python3 "$repo_root/scripts/stack/stack_table.py" write worker-a-0000aaaa --static)"
HOME="$fake_home" bash "$repo_root/scripts/stack-confirm-subs.sh" worker-a-0000aaaa "${static_written%% *}" >/dev/null
real_render
assert "R149: with the static table approved, the real render goes on to Docker" \
  '[ "$real_status" = 1 ] && [ "$real_out" = "stack-render: docker error: volume create" ] && grep -q "^volume create" "$docker_log"'
# The reported case: stack-build wrote and approved the static table, then a slice of the stack changed (a second
# session edited it) before this check hashed the sources again.
worker_slice="$work_dir/slices/worker-a/stack.yaml"
cp "$worker_slice" "$work_dir/worker-a-stack.yaml.good"
printf '%s\n' 'gaps:' '  autoscaling: one replica only' >> "$worker_slice"
real_render
assert "a slice change after the static approval exits 3, says the table changed, and makes no Docker call" \
  '[ "$real_status" = 3 ] && [ "$real_out" = "stack-render: the static table of stack worker-a-0000aaaa changed after its approval: a slice, a tree, or keys-static.json changed. Run stack-build.sh again" ] && [ ! -s "$docker_log" ]'
cp "$work_dir/worker-a-stack.yaml.good" "$worker_slice"

echo "== a render step failure prints the tool error line in static mode only"
cat > "$fake_bin/docker" <<'SH'
#!/usr/bin/env bash
# A fake docker: every call works, except the render step, which prints detail and hint lines and a label.
echo "$*" >> "$FAKE_DOCKER_LOG"
case "$*" in
  *"render_in_container.sh render"*)
    printf '%s\n' "worker-a: detail: Error: template: x.yaml:3:9: executing \"x.yaml\" at <.Values.image.tag>: nil pointer evaluating interface {}.tag" \
      "worker-a: hint: a nil values key usually means a missing render.values entry, for example image.tag" "worker-a: helm error"
    exit 1 ;;
  "volume inspect"*) exit 1 ;;
esac
SH
render_step_out() { # <stack-render.sh arguments>...: sets step_out and step_status
  : > "$docker_log"
  step_status=0
  step_out="$(PATH="$fake_bin:$PATH" FAKE_DOCKER_LOG="$docker_log" HOME="$fake_home" VAULT_ADDR=http://127.0.0.1:9 \
    bash "$repo_root/scripts/stack-render.sh" "$@" 2>&1)" || step_status=$?
}
# the real render goes first: a static render deletes keys-static.json, so the approval no longer holds
render_step_out worker-a-0000aaaa
assert "real: a render step failure prints only the label line" \
  '[ "$step_status" = 1 ] && [ "$step_out" = "stack-render: render failed: exit 1, worker-a: helm error" ]'
assert "real: the render step is not called in static mode" \
  'grep -q "render_in_container.sh render /vault-token$" "$docker_log"'
render_step_out worker-a-0000aaaa --static
assert "static: a render step failure exits 1 with the label line first" \
  '[ "$step_status" = 1 ] && [ "$(printf "%s\n" "$step_out" | head -n 1)" = "stack-render: render failed: exit 1, worker-a: helm error" ]'
assert "static: the tool error line follows" \
  '[[ "$step_out" == *"stack-render: worker-a: detail: Error: template: x.yaml:3:9: executing"*"nil pointer evaluating interface {}.tag"* ]]'
assert "static: the render.values hint follows" \
  '[[ "$step_out" == *"stack-render: worker-a: hint: a nil values key usually means a missing render.values entry, for example image.tag"* ]]'
assert "static: the render step is called in static mode" \
  'grep -q "render_in_container.sh render /render/.work/dev-token static$" "$docker_log"'
# seed_placeholder_kept: the file groups of static keys after the seed filter, as JSON
seed_placeholder_kept() { python3 -I -c 'import json, sys; sys.path.insert(0, sys.argv[1]); from stack_render import _without_seed_placeholders as f
keys = {"files": {"sa/sa.json": {"placeholder": {"source": "vault", "ref": "vault:secret/acme/sa#placeholder", "markers": ["vault"]}},
                  "cfg/config.yaml": {"placeholder": {"source": "literal", "ref": None, "markers": []}}}, "env": {}}
print(json.dumps(sorted(f(keys)["files"])))' "$(dirname "$render_py")"; }
assert "the static keys drop the seed placeholder of a whole-secret read, and keep a literal key named placeholder" \
  '[ "$(seed_placeholder_kept)" = "[\"cfg/config.yaml\"]" ]'
# static_ref_wins: the ref of a real Vault key when two Vault fields hold its value, as JSON
static_ref_wins() { python3 -I -c 'import json, sys; sys.path.insert(0, sys.argv[1]); from stack_render import _static_vault_sources as f
real = {"files": {"cfg/app.yml": {"alerts.url": {"source": "vault", "ref": "vault:secret/acme/alerts#other", "markers": ["vault"]}}}, "env": {}}
static = {"files": {"cfg/app.yml": {"alerts.url": {"source": "vault", "ref": "vault:secret/acme/alerts#webhook_url", "markers": []}}}, "env": {}}
print(json.dumps(f(real, static)["files"]["cfg/app.yml"]["alerts.url"]["ref"]))' "$(dirname "$render_py")"; }
assert "a real Vault key takes the ref that the static render named" \
  '[ "$(static_ref_wins)" = "\"vault:secret/acme/alerts#webhook_url\"" ]'
finish
