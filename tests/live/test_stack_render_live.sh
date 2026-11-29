#!/usr/bin/env bash
# Live test of stack-render.sh against a throwaway dev Vault that holds made-up secrets. Not run by run-all.
# Needs Docker. It never reads the real Vault: it unsets VAULT_ADDR, points it at its own dev Vault
# container, and stops unless a random root token proves that address is that container.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$repo_root/tests/_assert.sh"
docker info >/dev/null 2>&1 || { echo "SKIP: Docker is not running"; exit 0; }
unset VAULT_ADDR VAULT_TOKEN

render_sh="$repo_root/scripts/stack-render.sh"
fixture_dir="$repo_root/tests/fixtures/stack"
vault_image="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["vault"])' "$repo_root/scripts/stack/images.json")"
random_hex() { od -An -N6 -tx1 /dev/urandom | tr -d ' \n'; }
run_id="$(random_hex)"
stack_id="worker-a-${run_id:0:8}"
test_label="wstack.test=$run_id"
vault_name="wstack-test-vault-$run_id"
root_token="wstack-test-root-$(random_hex)"
# The two test secrets are random, so no test file holds them.
secret_bucket="made-up-bucket-$(random_hex)"
secret_token="made-up-token-$(random_hex)"
secret_leaf="made-up-leaf-$(random_hex)" # inside a JSON object field
short_project="p-${run_id:0:3}"
secret_item="made-up-item-$(random_hex)" # an item of a list field
secret_uri="made-up-uri-$(random_hex)" # a leaf of a nested map
volume="wstack-$stack_id-render"
holder="wstack-$stack_id-holder"

work_dir="$(mktemp -d)"
export DOCKER_CONFIG="${DOCKER_CONFIG:-$HOME/.docker}"
export HOME="$work_dir/home"
state_dir="$HOME/.wstack/stacks/$stack_id"
outputs="$work_dir/outputs.log"
mkdir -p "$state_dir"
cleanup() {
  docker rm -f "$holder" >/dev/null 2>&1 || true
  docker volume rm "$volume" >/dev/null 2>&1 || true
  local ids
  ids="$(docker ps -aq --filter "label=$test_label")"
  [ -z "$ids" ] || docker rm -f $ids >/dev/null 2>&1 || true
  rm -rf "$work_dir"
}
trap cleanup EXIT

docker run -d --name "$vault_name" --label "$test_label" --cap-add IPC_LOCK \
  -e "VAULT_DEV_ROOT_TOKEN_ID=$root_token" -e "VAULT_DEV_LISTEN_ADDRESS=0.0.0.0:8200" \
  "$vault_image" server -dev >/dev/null
vault_cli() { docker exec -e VAULT_ADDR=http://127.0.0.1:8200 -e "VAULT_TOKEN=$root_token" "$vault_name" vault "$@"; }
for attempt in $(seq 1 30); do vault_cli status >/dev/null 2>&1 && break; sleep 1; done
vault_ip="$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$vault_name")"
export VAULT_ADDR="http://$vault_ip:8200"
docker run --rm --label "$test_label" -e VAULT_ADDR -e "VAULT_TOKEN=$root_token" "$vault_image" vault token lookup >/dev/null 2>&1 \
  || { echo "FAIL: VAULT_ADDR does not reach this test's dev Vault"; exit 1; }
vault_cli kv put secret/acme/worker-a/storage "bucket=$secret_bucket" "project=$short_project" >/dev/null
# a lone - makes vault kv put read the whole data map as JSON from stdin, so cfg is a JSON object
printf '{"token": "%s", "cfg": {"db": {"password": "%s"}}, "ids": ["%s", "short"], "mongo": {"uri": "%s", "db": "dbx"}}' \
  "$secret_token" "$secret_leaf" "$secret_item" "$secret_uri" \
  | docker exec -i -e VAULT_ADDR=http://127.0.0.1:8200 -e "VAULT_TOKEN=$root_token" "$vault_name" vault kv put secret/acme/chat - >/dev/null
render_tokens="$work_dir/render-tokens" # outside HOME, for the leak check of the command output
new_render_token() { vault_cli token create -ttl=15m -field=token > "$HOME/.vault-token"; { cat "$HOME/.vault-token"; echo; } >> "$render_tokens"; }
new_render_token

env_tree="$work_dir/env-repo"
cp -R "$fixture_dir/env-repo" "$env_tree"
values_tpl="$env_tree/packages/worker-a/values-development.yml.tpl"
cp "$values_tpl" "$work_dir/values.orig"
slice_dir="$work_dir/slices/worker-a"
mkdir -p "$slice_dir"
cp "$fixture_dir/vault/01Project/Acme/Services/worker-a/stack/stack.yaml" "$slice_dir/stack.yaml"
python3 -c 'import json, sys
json.dump({"stack_id": sys.argv[2], "status": "planned", "services": {"worker-a": {"slice_dir": sys.argv[3]}},
           "env_repo": {"app": "env-repo", "chosen_tree": sys.argv[4]}}, open(sys.argv[1], "w"))' \
  "$state_dir/plan.json" "$stack_id" "$slice_dir" "$env_tree"

# render [--static]: sets out and status, and keeps every output line for the leak check
render() {
  status=0
  out="$(bash "$render_sh" "$stack_id" "$@" 2>&1)" || status=$?
  printf '%s\n' "$out" >> "$outputs"
  echo "  output: $(printf '%s' "$out" | tr '\n' '|')"
}
volume_exists() { docker volume inspect "$volume" >/dev/null 2>&1; }
# the volumes, networks, and containers of static runs (their names add a run id)
static_leftovers() {
  docker volume ls -q --filter "name=wstack-$stack_id-static"
  docker network ls -q --filter "name=wstack-$stack_id-static"
  docker ps -aq --filter "name=wstack-$stack_id-static"
}
in_holder() { docker exec "$holder" "$@"; }
# key_sources <keys file>: "<group> <path> <source> <ref>" per key of worker-a, sorted
key_sources() { python3 -c 'import json, sys
files = json.load(open(sys.argv[1]))["worker-a"]["files"]
for group, paths in sorted(files.items()):
    for path, entry in sorted(paths.items()):
        print(group, path, entry["source"], entry["ref"])' "$1"; }
key_paths() { python3 -c 'import json, sys
keys = json.load(open(sys.argv[1]))
print(sorted((app, group, path) for app, groups in keys.items() for group, paths in (groups.get("files") or {}).items() for path in paths))' "$1"; }

# Ruling R149: a real render needs the static render and the approval of its table first, as stack-build.sh does.
# A static render deletes its keys file first, so a failed one needs this again before the next real render.
approve_static_table() {
  render --static
  [ "$status" = 0 ] || { echo "FAIL: the static render before the approval exits $status"; exit 1; }
  local written
  written="$(python3 "$repo_root/scripts/stack/stack_table.py" write "$stack_id" --static)"
  bash "$repo_root/scripts/stack-confirm-subs.sh" "$stack_id" "${written%% *}" >/dev/null
}

echo "== real render"
approve_static_table
render
expected_sources="worker-config/config.yaml alerts.chatToken vault vault:secret/acme/chat#token
worker-config/config.yaml archive.bucket literal None
worker-config/config.yaml storage.bucket vault vault:secret/acme/worker-a/storage#bucket
worker-config/config.yaml storage.project vault vault:secret/acme/worker-a/storage#project"
assert "render exits 0" '[ "$status" = 0 ]'
assert "keys.json has the fixture keys with the right sources" '[ "$(key_sources "$state_dir/keys.json")" = "$expected_sources" ]'
assert "keys.json lists the short secret field by name" 'grep -qF "\"vault:secret/acme/worker-a/storage#project\"" "$state_dir/keys.json"'
assert "the volume exists" 'volume_exists'
assert "the volume is a tmpfs" 'in_holder grep -q " /render tmpfs " /proc/mounts'
assert "the rendered file holds the real value" 'in_holder grep -qF "$secret_bucket" /render/worker-a/files/worker-config/config.yaml'
assert "secrets.list lists the leaf of a JSON object field as a secret of that field" \
  'in_holder grep -qxF "$(printf "vault:secret/acme/chat#cfg\t%s" "$secret_leaf")" /render/secrets.list'
assert "secrets.list holds the base64 form" \
  'in_holder grep -qF "$(printf %s "$secret_token" | base64)" /render/secrets.list'
assert "the env file exists" 'in_holder test -f /render/worker-a/env'
sleep 5
assert "after 5 s with no other container, the holder keeps the rendered files" \
  '[ "$(in_holder find /render/worker-a/files -type f | wc -l | tr -d " ")" -gt 0 ]'

echo "== static render"
render --static
assert "static render exits 0" '[ "$status" = 0 ]'
assert "keys-static.json and keys.json hold the same key paths" \
  '[ -s "$state_dir/keys-static.json" ] && [ "$(key_paths "$state_dir/keys-static.json")" = "$(key_paths "$state_dir/keys.json")" ]'
assert "the static render leaves no volume, network, or container" '[ -z "$(static_leftovers)" ]'
assert "the static render keeps the real volume" 'volume_exists'

echo "== volume in use"
volume_user="wstack-test-user-$run_id"
docker run -d --name "$volume_user" --label "$test_label" -v "$volume:/render:ro" --entrypoint sleep "$vault_image" 300 >/dev/null
render
assert "a volume in use exits 2" '[ "$status" = 2 ] && [[ "$out" == *"is in use"* ]]'
assert "a volume in use keeps the holder and its files" \
  '[ "$(in_holder find /render/worker-a/files -type f | wc -l | tr -d " ")" -gt 0 ]'
docker rm -f "$volume_user" >/dev/null

echo "== revoked token"
vault_cli token revoke "$(cat "$HOME/.vault-token")" >/dev/null
render
assert "a revoked token exits 1" '[ "$status" = 1 ]'
assert "a revoked token prints permission denied" '[[ "$out" == *"permission denied"* ]]'
assert "a revoked token leaves no volume" '! volume_exists'
assert "a revoked token leaves no holder" '! docker inspect "$holder" >/dev/null 2>&1'
assert "a failed render leaves no keys.json" '[ ! -e "$state_dir/keys.json" ]'
new_render_token

echo "== a tool error that quotes a value"
printf '%s\n' '{{ fail .Values.storage.bucket }}' > "$env_tree/packages/worker-a/templates/fail.yaml"
render
assert "the chart error exits 1 with helm error" '[ "$status" = 1 ] && [[ "$out" == *"helm error"* ]]'
assert "the chart error output does not hold the value" '[[ "$out" != *"$secret_bucket"* ]]'
assert "the chart error leaves no volume" '! volume_exists'
assert "a failed real render prints no tool error line" '[[ "$out" != *"detail:"* ]] && [[ "$out" != *"hint:"* ]]'
render --static
assert "a failed static render exits 1 with helm error" '[ "$status" = 1 ] && [[ "$out" == *"helm error"* ]]'
assert "a failed static render prints the first helm error line, with the placeholder" \
  '[[ "$out" == *"stack-render: worker-a: detail: Error: "*"vault:secret/acme/worker-a/storage#bucket"* ]]'
printf '%s\n' '{{ .Values.nothere.tag }}' > "$env_tree/packages/worker-a/templates/fail.yaml"
render --static
assert "a static nil values key prints the nil pointer line and the render.values hint" \
  '[ "$status" = 1 ] && [[ "$out" == *"detail: "*"nil pointer evaluating"* ]] && [[ "$out" == *"hint: a nil values key usually means a missing render.values entry"* ]]'
assert "a failed static render leaves no keys-static.json" '[ ! -e "$state_dir/keys-static.json" ]'
assert "a failed static render leaves no volume, network, or container" '[ -z "$(static_leftovers)" ]'
rm "$env_tree/packages/worker-a/templates/fail.yaml"
approve_static_table

echo "== a missing render.data entry"
values_path="packages/worker-a/values-development.yml.tpl"
data_line="$(( $(wc -l < "$values_tpl") + 1 ))"
printf '%s\n' 'namespace: {{ $.Deploy.Namespace }}' >> "$values_tpl"
render
assert "a missing render.data entry exits 2 and names the template line" \
  '[ "$status" = 2 ] && [[ "$out" == *"worker-a: $values_path:$data_line: no render.data for \$.Deploy.Namespace"* ]]'
render --static
assert "a static render names the same template line" \
  '[ "$status" = 2 ] && [[ "$out" == *"worker-a: $values_path:$data_line: no render.data for \$.Deploy.Namespace"* ]]'
yq -i '.render.data.namespace = "acme-dev"' "$slice_dir/stack.yaml"
approve_static_table
render
assert "render.data fills the template data" '[ "$status" = 0 ]'
cp "$work_dir/values.orig" "$values_tpl"

echo "== <no value> backstop"
# the dev Vault has no field nofield, so only the real render gives <no value>
printf '%s\n' 'extra:' '  {{- with secret (print "secret/acme/chat") }}' '  missing: {{ .Data.data.nofield }}' '  {{- end }}' \
  >> "$values_tpl"
approve_static_table
render
assert "a <no value> line exits 1 with template error and names the template file" \
  '[ "$status" = 1 ] && [[ "$out" == *"worker-a: template error in $values_path"* ]]'
assert "a <no value> line leaves no volume" '! volume_exists'
cp "$work_dir/values.orig" "$values_tpl"

echo "== a range over a list field"
printf '%s\n' 'ids:' '  {{- with secret (print "secret/acme/chat") }}' '  {{- range .Data.data.ids }}' '  - "{{ . }}"' \
  '  {{- end }}' '  {{- end }}' >> "$values_tpl"
printf '%s\n' 'apiVersion: v1' 'kind: ConfigMap' 'metadata:' '  name: worker-ids' 'data:' '  ids.yaml: |' \
  '{{ toYaml .Values.ids | indent 4 }}' > "$env_tree/packages/worker-a/templates/ids.yaml"
# list_sources <keys file>: "<path> <source> <ref>" per key of the worker-ids/ids.yaml group
list_sources() { python3 -c 'import json, sys
for path, entry in sorted(json.load(open(sys.argv[1]))["worker-a"]["files"]["worker-ids/ids.yaml"].items()):
    print(path, entry["source"], entry["ref"])' "$1"; }
approve_static_table
assert "a static render gives one list item, marked as a Vault value of its field" \
  '[ "$(list_sources "$state_dir/keys-static.json")" = "[0] vault vault:secret/acme/chat#ids" ]'
render
# item [1] is under MIN_SECRET_LENGTH, so only the approved static keys file tells that it came from Vault
assert "a real render lists each item as a Vault value of its field, a short item too" \
  '[ "$status" = 0 ] && [ "$(list_sources "$state_dir/keys.json")" = "$(printf "[0] vault vault:secret/acme/chat#ids\n[1] vault vault:secret/acme/chat#ids")" ]'
assert "secrets.list holds a list item under its field ref" \
  'in_holder grep -qxF "$(printf "vault:secret/acme/chat#ids\t%s" "$secret_item")" /render/secrets.list'
cp "$work_dir/values.orig" "$values_tpl"
rm "$env_tree/packages/worker-a/templates/ids.yaml"

echo "== a nested field read"
printf '%s\n' 'nested:' '  {{- with secret (print "secret/acme/chat") }}' '  uri: {{ .Data.data.mongo.uri }}' '  db: {{ .Data.data.mongo.db }}' \
  '  {{- end }}' >> "$values_tpl"
printf '%s\n' 'apiVersion: v1' 'kind: ConfigMap' 'metadata:' '  name: worker-nested' 'data:' '  nested.yaml: |' \
  '{{ toYaml .Values.nested | indent 4 }}' > "$env_tree/packages/worker-a/templates/nested.yaml"
# nested_source <keys file>: "<path> <source> <ref>" per key of the worker-nested/nested.yaml group
nested_source() { python3 -c 'import json, sys
for path, entry in sorted(json.load(open(sys.argv[1]))["worker-a"]["files"]["worker-nested/nested.yaml"].items()):
    print(path, entry["source"], entry["ref"])' "$1"; }
approve_static_table
assert "a static render marks a nested leaf as a Vault value of its top field" \
  '[ "$(nested_source "$state_dir/keys-static.json")" = "$(printf "db vault vault:secret/acme/chat#mongo\nuri vault vault:secret/acme/chat#mongo")" ]'
render
assert "a real render marks a nested leaf as a Vault value of its top field, a 3-character leaf too" \
  '[ "$status" = 0 ] && [ "$(nested_source "$state_dir/keys.json")" = "$(printf "db vault vault:secret/acme/chat#mongo\nuri vault vault:secret/acme/chat#mongo")" ]'
assert "secrets.list holds a nested leaf under its top field ref" \
  'in_holder grep -qxF "$(printf "vault:secret/acme/chat#mongo\t%s" "$secret_uri")" /render/secrets.list'
cp "$work_dir/values.orig" "$values_tpl"
rm "$env_tree/packages/worker-a/templates/nested.yaml"

echo "== an env var with valueFrom secretKeyRef"
printf '%s\n' 'apiVersion: v1' 'kind: Secret' 'metadata:' '  name: worker-env' 'data:' \
  '  token: {{ .Values.alerts.chatToken | b64enc }}' '---' 'apiVersion: apps/v1' 'kind: Deployment' 'metadata:' '  name: worker' \
  'spec:' '  template:' '    spec:' '      containers:' '        - name: worker' '          env:' '            - name: CHAT_TOKEN' \
  '              valueFrom:' '                secretKeyRef: {name: worker-env, key: token}' \
  > "$env_tree/packages/worker-a/templates/env.yaml"
env_ref() { python3 -c 'import json, sys; entry = json.load(open(sys.argv[1]))["worker-a"]["env"]["CHAT_TOKEN"]; print(entry["source"], entry["ref"])' "$1"; }
approve_static_table
assert "a static render resolves a secretKeyRef env var to its Vault marker" \
  '[ "$(env_ref "$state_dir/keys-static.json")" = "vault vault:secret/acme/chat#token" ]'
render
assert "a real render resolves a secretKeyRef env var as a Vault value" \
  '[ "$status" = 0 ] && [ "$(env_ref "$state_dir/keys.json")" = "vault vault:secret/acme/chat#token" ]'
assert "the env file holds the resolved value" \
  '[ "$(in_holder sh -c ". /render/worker-a/env; printf %s \"\$CHAT_TOKEN\"")" = "$secret_token" ]'
rm "$env_tree/packages/worker-a/templates/env.yaml"

echo "== a field read through a pipe"
secret_hook="made-up-hook-$(random_hex)"
vault_cli kv put secret/acme/alerts "webhook_url=$secret_hook" >/dev/null
printf '%s\n' 'hook:' '  {{- with secret (print "secret/acme/alerts") }}' '  url: {{ .Data.data.webhook_url | sprig_b64enc }}' \
  '  {{- end }}' >> "$values_tpl"
printf '%s\n' 'apiVersion: v1' 'kind: Secret' 'metadata:' '  name: worker-hook' 'data:' '  url: {{ .Values.hook.url }}' \
  > "$env_tree/packages/worker-a/templates/hook.yaml"
hook_source() { python3 -c 'import json, sys; entry = json.load(open(sys.argv[1]))["worker-a"]["files"]["worker-hook/url"]["url"]; print(entry["source"], entry["ref"])' "$1"; }
approve_static_table
assert "a static render seeds a field read through a pipe and marks its key as that field" \
  '[ "$(hook_source "$state_dir/keys-static.json")" = "vault vault:secret/acme/alerts#webhook_url" ]'
render
assert "a real render marks the piped field key as that Vault field" \
  '[ "$status" = 0 ] && [ "$(hook_source "$state_dir/keys.json")" = "vault vault:secret/acme/alerts#webhook_url" ]'
cp "$work_dir/values.orig" "$values_tpl"
rm "$env_tree/packages/worker-a/templates/hook.yaml"

echo "== leak check"
secret_forms=("$secret_hook" "$(printf %s "$secret_hook" | base64)" "$secret_bucket" "$secret_token" "$secret_leaf" "$secret_item" "$secret_uri" "$(printf %s "$secret_bucket" | base64)"
  "$(printf %s "$secret_token" | base64)" "$(printf %s "$secret_leaf" | base64)")
for form in "${secret_forms[@]}"; do
  assert "no secret form in the temp HOME" '! grep -rqF -- "$form" "$HOME"'
  assert "no secret form in the command output" '! grep -qF -- "$form" "$outputs"'
done
while IFS= read -r token; do
  assert "no render token in the command output" '! grep -qF -- "$token" "$outputs"'
done < "$render_tokens"
finish
