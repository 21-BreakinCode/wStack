#!/usr/bin/env bash
set -euo pipefail

# Spike S-a: render a values template with consul-template against the real Vault, then
# helm template, into a tmpfs volume. A static pass renders the same template against a
# throwaway dev Vault seeded with placeholders. The script prints key paths and counts only.
usage="usage: run.sh <env repo tree> <chart path> <values template path>"
[ "$#" -eq 3 ] || { echo "$usage"; exit 2; }
here="$(cd "$(dirname "$0")" && pwd)"
tree="$(cd "$1" && pwd)"
chart="$tree/$2"
template="$tree/$3"
token_file="$HOME/.vault-token"
[ -f "$chart/Chart.yaml" ] || { echo "FAIL: no Chart.yaml in the chart path"; exit 2; }
[ -f "$template" ] || { echo "FAIL: values template not found"; exit 2; }
[ -n "${VAULT_ADDR:-}" ] || { echo "FAIL: VAULT_ADDR is not set"; exit 2; }
[ -s "$token_file" ] || { echo "FAIL: $token_file is missing or empty"; exit 2; }

consul_template_image="hashicorp/consul-template:0.43.1@sha256:59228ff7d5b1273fc1a6ddfcd07f85abf442be0445cdb2fc0f0331bace797135"
vault_image="hashicorp/vault:2.2.2@sha256:dfa48c2fa2b0099ccb47681ec5c4804bf5aec9d6879ecfee07ad4b92a5427ad6"
helm_image="alpine/helm:4.3.2@sha256:a3b9d617c0c30a6c488cebb429c4ba83995a26dc2184599af5fd408a361b2e67"
yq_image="mikefarah/yq:4.30.8@sha256:cf6de587e3bf4e80e4395d82a6892e7897f5b5fb402e8243854d0bd7e0fa5bd1"
python_image="python:3.9-slim@sha256:2d97f6910b16bd338d3060f261f53f144965f755599aab1acda1e13cf1731b1b"

placeholder="wstack-placeholder"
dev_root_token="wstack-spike-dev-root" # root token of the throwaway dev Vault, not a real token
run_id="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
name="wstack-spike-render-$run_id"
label="wstack-spike-render=$run_id"
log="$(mktemp)"

cleanup() {
  local container_ids
  container_ids="$(docker ps -aq --filter "label=$label")"
  [ -z "$container_ids" ] || docker rm -f $container_ids >/dev/null 2>&1 || true
  docker network rm "$name" >/dev/null 2>&1 || true
  docker volume rm "$name" >/dev/null 2>&1 || true
  rm -f "$log"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
# the leak check reads this log, so it holds everything the script prints
exec > >(tee "$log") 2>&1

fail() { echo "FAIL: $1"; exit 1; }

# A fixed label for a failed render, from known phrases in its error file. Tool output can quote
# a Vault value, so no line of it ever reaches the terminal.
render_error_class() {
  docker run --rm --label "$label" -v "$name:/render:ro" --entrypoint sh "$consul_template_image" -c '
    error_file="/render/$0/render.err"
    if grep -qi "permission denied" "$error_file"; then echo "permission denied"
    elif grep -qi "no secret exists" "$error_file"; then echo "secret missing"
    elif grep -qiE "connection refused|no such host|i/o timeout|deadline exceeded|x509|tls" "$error_file"; then echo "vault unreachable"
    elif grep -qiE "parse|function|executing" "$error_file"; then echo "template error"
    else echo "unknown error"; fi' "$1" 2>/dev/null || echo "unknown error"
}

# One line per unique Vault path: <path><TAB><space-separated .Data.data fields>.
# shortcut: any end action closes the open with-secret block, so a nested if or range breaks the
# field scan. Parse the template actions properly once a values template nests them.
path_fields="$(awk '
  /with secret/ {
    if (!match($0, /secret \(print "[A-Za-z0-9_.\/-]+"\)/)) exit 1
    path = substr($0, RSTART + 15, RLENGTH - 17)
    inside = 1
    if (!(path in fields)) { order[++count] = path; fields[path] = "" }
  }
  inside {
    rest = $0
    while (match(rest, /\.Data\.data\.[A-Za-z0-9_]+/)) {
      field = substr(rest, RSTART + 11, RLENGTH - 11)
      if (index(fields[path] " ", " " field " ") == 0) fields[path] = fields[path] " " field
      rest = substr(rest, RSTART + RLENGTH)
    }
  }
  /[{][{]-? *end *-?[}][}]/ { inside = 0 }
  END { for (i = 1; i <= count; i++) print order[i] "\t" substr(fields[order[i]], 2) }
' "$template")" || fail "a with-secret line does not have the form: secret (print \"<path>\")"
block_count="$(grep -c 'with secret' "$template")"
path_count="$(printf '%s\n' "$path_fields" | grep -c .)"
echo "vault blocks: $block_count, unique paths: $path_count"

# a path the template reads as a whole map gets one placeholder field
seed_script="$(printf '%s\n' "$path_fields" | awk -F'\t' -v value="$placeholder" '{
  line = "vault kv put " $1
  field_count = split($2, field_names, " ")
  if (field_count == 0) line = line " placeholder=" value
  for (i = 1; i <= field_count; i++) line = line " " field_names[i] "=" value
  print line " >/dev/null 2>&1"
}')"
# the leak check reads every value of every path from this list
value_list_template="$(printf '%s\n' "$path_fields" | awk -F'\t' '
  BEGIN { printf "[" }
  { printf "%s{{ with secret \"%s\" }}{{ .Data.data | toJSON }}{{ else }}null{{ end }}", (NR > 1 ? "," : ""), $1 }
  END { print "]" }')"

docker volume create --driver local --opt type=tmpfs --opt device=tmpfs --opt o=size=64m --label "$label" "$name" >/dev/null
# the tmpfs is unmounted, and its files are lost, when the last container that mounts it stops
docker run -d --name "$name-holder" --label "$label" -v "$name:/render:ro" --entrypoint sleep \
  "$consul_template_image" 900 >/dev/null
docker network create --internal --label "$label" "$name" >/dev/null
docker run -d --name "$name-vault" --label "$label" --network "$name" --cap-add IPC_LOCK \
  -e "VAULT_DEV_ROOT_TOKEN_ID=$dev_root_token" -e "VAULT_DEV_LISTEN_ADDRESS=0.0.0.0:8200" \
  "$vault_image" server -dev >/dev/null

seed_status=0
{
  echo 'set -e'
  echo 'echo "volume /render: $(grep " /render " /proc/mounts | cut -d " " -f 1,3)"'
  echo 'for attempt in $(seq 1 30); do vault status >/dev/null 2>&1 && break; sleep 1; done'
  printf '%s\n' "$seed_script"
  echo 'printf %s "$VAULT_TOKEN" > /render/dev-token'
  echo "echo \"seeded $path_count paths\""
} | docker run -i --rm --label "$label" --network "$name" -v "$name:/render" \
  -e "VAULT_ADDR=http://$name-vault:8200" -e "VAULT_TOKEN=$dev_root_token" \
  --entrypoint sh "$vault_image" -s || seed_status=$?
[ "$seed_status" -eq 0 ] || fail "dev Vault seed failed (exit $seed_status)"

# render_values <pass> <token file inside the container> [docker run options]
# The values template calls Sprig functions by their plain names. consul-template has them only
# with a sprig_ prefix, so the render renames the two that the template uses.
render_values() {
  local pass="$1" container_token_file="$2" status=0
  shift 2
  printf '%s\n' "$value_list_template" | docker run -i --rm --label "$label" -v "$name:/render" \
    -v "$template:/in/values.tpl:ro" "$@" --entrypoint sh "$consul_template_image" -c '
      set -e
      mkdir -m 1777 "/render/$0"
      cat > "/render/$0/value-list.tpl"
      sed -e "s/| *b64enc/| sprig_b64enc/g" -e "s/| *toJson/| sprig_toJson/g" /in/values.tpl > "/render/$0/values.tpl"
      timeout 120 consul-template -once -log-level=warn -vault-renew-token=false -vault-retry=false \
        -vault-agent-token-file="$1" \
        -template "/render/$0/values.tpl:/render/$0/values.yml" \
        -template "/render/$0/value-list.tpl:/render/$0/value-list.json" > "/render/$0/render.err" 2>&1
      echo "$0 render: ok, unresolved <no value> lines: $(grep -c "<no value>" "/render/$0/values.yml" || true)"
    ' "$pass" "$container_token_file" || status=$?
  [ "$status" -eq 0 ] || fail "$pass render failed (exit $status, $(render_error_class "$pass"))"
}

# The chart needs image.tag, and the values template does not set it. Key sets do not depend on it.
# helm and yq errors can quote a value, so their output stays in the volume.
helm_template() {
  local pass="$1" status=0
  docker run --rm --label "$label" -v "$name:/render" -v "$chart:/chart:ro" --entrypoint sh "$helm_image" -c '
      set -e
      helm template wstack-spike /chart -f "/render/$0/values.yml" --set image.tag=wstack-spike \
        > "/render/$0/manifests.yml" 2> "/render/$0/helm.err"
      echo "$0 helm template: ok, $(grep -c "^kind:" "/render/$0/manifests.yml") objects"
    ' "$pass" || status=$?
  [ "$status" -eq 0 ] || fail "$pass helm template failed (exit $status, helm error)"
  # manifests to one JSON array, with each ConfigMap data entry parsed as YAML
  docker run --rm --label "$label" -v "$name:/render" --entrypoint sh "$yq_image" -c \
    'yq ea -o=json -I=0 "$1" "/render/$0/manifests.yml" > "/render/$0/manifests.json" 2> "/render/$0/yq.err"' \
    "$pass" '[.] | (.[] | select(.kind == "ConfigMap") | .data[]) |= from_yaml' || status=$?
  [ "$status" -eq 0 ] || fail "$pass manifest to JSON failed (exit $status, yq error)"
}

render_values static /render/dev-token --network "$name" -e "VAULT_ADDR=http://$name-vault:8200"
helm_template static
render_values real /vault-token -e VAULT_ADDR -v "$token_file:/vault-token:ro"
helm_template real

keys_status=0
docker run --rm --label "$label" -v "$name:/render:ro" -v "$here:/spike:ro" "$python_image" \
  python -I /spike/keys.py /render/static/manifests.json /render/real/manifests.json || keys_status=$?

echo "leak check: start"
marker_in_log=no
for attempt in $(seq 1 50); do grep -qx 'leak check: start' "$log" && marker_in_log=yes && break; sleep 0.1; done
[ "$marker_in_log" = "yes" ] || fail "the log did not reach the leak check marker within 5 seconds"
leak_status=0
docker run --rm --label "$label" -v "$name:/render:ro" -v "$here:/spike:ro" \
  -v "$token_file:/vault-token:ro" -v "$log:/log:ro" -v "$template:/in/values.tpl:ro" "$python_image" \
  python -I /spike/leaks.py /render/real/value-list.json /vault-token /log /in/values.tpl || leak_status=$?

[ "$keys_status" -eq 0 ] || fail "the real key set differs from the static key set"
[ "$leak_status" -eq 0 ] || fail "the log holds a Vault value"
echo "PASS: real key set equals static key set, no Vault value in the log"
