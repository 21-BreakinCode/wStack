#!/usr/bin/env bash
# The substitution table: rows, Markdown, the table hash, and the write and sha CLI. No Docker, no Vault.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
stack_dir="$repo_root/scripts/stack"
table_py="$stack_dir/stack_table.py"
fixture_dir="$repo_root/tests/fixtures/stack"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
work_dir="$(cd "$work_dir" && pwd -P)"
digest_a="sha256:$(printf 'a%.0s' $(seq 1 64))"

# Trees with Dockerfiles. example-service: ARG defaults, --platform, an earlier stage, scratch, an unresolved
# ARG, localhost, and gcr.io. worker-a names a Dockerfile that does not exist.
trees="$work_dir/trees"
mkdir -p "$trees/example-service" "$trees/worker-a" "$trees/env-repo"
printf '%s\n' 'ARG BASE=ghcr.io/acme/base:1.0' 'ARG REGISTRY' 'FROM --platform=linux/amd64 ${BASE} AS build' \
  'FROM build' 'FROM scratch' 'FROM $REGISTRY/tool:1' 'FROM localhost/local:dev AS final' 'from gcr.io/acme/runtime:2' \
  > "$trees/example-service/Dockerfile"
printf '%s\n' 'FROM quay.io/acme/other:1' > "$trees/example-service/Dockerfile.other"

cat > "$work_dir/driver.py" <<'PY'
"""Test driver: builds one stack's table inputs, then prints the Markdown or the hash after one change."""
import copy, json, os, sys
stack_dir, work_dir, command = sys.argv[1:4]
sys.path.insert(0, stack_dir)
from stack_table import build_rows, render_md, table_hash

trees, slices_dir, digest = f"{work_dir}/trees", f"{work_dir}/slices", "sha256:" + "a" * 64
plan = {"root": "example-service", "edges": [
            {"from": "example-service", "to": "worker-a", "class": "real"},
            {"from": "example-service", "to": "legacy-d", "class": "stub"}],
        "services": {
            "example-service": {"slice_dir": f"{slices_dir}/example-service", "chosen_tree": f"{trees}/example-service",
                                "trees": [{"path": "/elsewhere", "branch": "main", "sha": "1" * 40},
                                          {"path": f"{trees}/example-service", "branch": "feat/x", "sha": "2" * 40}]},
            "worker-a": {"slice_dir": f"{slices_dir}/worker-a", "chosen_tree": f"{trees}/worker-a",
                         "trees": [{"path": f"{trees}/worker-a", "branch": "main", "sha": "3" * 40}]}},
        "env_repo": {"app": "env-repo", "chosen_tree": f"{trees}/env-repo",
                     "trees": [{"path": f"{trees}/env-repo", "branch": "development", "sha": "4" * 40}]}}
config = "example-config/config.yaml"
vault_bucket = "vault:secret/acme/example/storage#bucket"
keys = {"example-service": {
            "files": {config: {
                "storage.bucket": {"source": "vault", "ref": vault_bucket, "markers": ["vault", "bucket"]},
                "storage.name": {"source": "literal", "ref": None, "markers": []},
                "pubsub.host": {"source": "literal", "ref": None, "markers": ["host"]},
                "legacy.url": {"source": "literal", "ref": None, "markers": ["url"]},
                "worker.url": {"source": "literal", "ref": None, "markers": ["url"]},
                "alerts.chatToken": {"source": "vault", "ref": "vault:secret/acme/chat#token", "markers": ["vault"]},
                "timeout": {"source": "literal", "ref": None, "markers": []},
                "admin.email": {"source": "literal", "ref": None, "markers": ["email"]}},
                      "example-sa/sa.json": {"sa.json": {"source": "vault", "ref": "vault:secret/acme/sa#*", "markers": ["vault"]}}},
            "env": {"STORAGE_EMULATOR_HOST": {"source": "literal", "ref": None, "markers": ["host"]},
                    "NEW_KEY": {"source": "literal", "ref": None, "markers": []}},
            "short_secret_fields": []},
        "worker-a": {"files": {}, "env": {"LOG_LEVEL": {"source": "literal", "ref": None, "markers": []}},
                     "short_secret_fields": []}}
example_stack = {
    "keys": {config: {"*": {"allow": "plain settings"}, "storage.bucket": {"swap": "example-local"},
                      "storage.name": {"swap": "example-local"}, "pubsub.host": {"swap": "${WSTACK_PUBSUB_HOST}"},
                      "*.url": {"allow": "a shorter glob loses"}, "legacy.url": {"swap": "${WSTACK_URL_LEGACY_D}"},
                      "worker.url": {"swap": "http://${WSTACK_URL_WORKER_A}/"},
                      "alerts.chatToken": {"allow_real": "the team reads alerts in the dev channel"}},
             "example-sa/*": {"*": {"allow_real": "a glob never makes a Vault key real"}},
             "env": {"STORAGE_EMULATOR_HOST": {"swap": "${WSTACK_GCS_HOST}"}}},
    "gaps": {"postgres": "development database version: 14.x", "fake-gcs-server": "buckets start empty",
             "autoscaling": "one replica only"}}
example_compose = {"services": {
    "api": {"build": "${WSTACK_TREE_EXAMPLE_SERVICE}", "image": f"python:3.9-slim@{digest}", "platform": "linux/amd64"},
    "postgres": {"image": f"postgres:14@{digest}"},
    "cache": {"image": f"registry.acme.example:5000/redis:7@{digest}"}}}
worker_compose = {"services": {"worker": {"build": {"context": "${WSTACK_TREE_WORKER_A}", "dockerfile": "docker/Dockerfile.dev"},
                                          "image": f"python:3.9-slim@{digest}", "platform": "linux/amd64"}}}
slices = {"example-service": {"dir": f"{slices_dir}/example-service", "stack": example_stack, "compose": example_compose},
          "worker-a": {"dir": f"{slices_dir}/worker-a", "compose": worker_compose,
                       "stack": {"keys": {"env": {"LOG_LEVEL": {"allow": "a level name"}}},
                                 "gaps": {"postgres": "development database version: 14.x"}}}}
catalog = json.load(open(f"{stack_dir}/gap-catalog.json"))
infra_images = {name: image for name, image in json.load(open(f"{stack_dir}/images.json")).items() if name != "fake-gcs-server"}
infra_images = dict(infra_images, **{"pubsub-emulator": f"example/pubsub-emulator:1.0@{digest}"})
deny_list = ["hooks.chat.example", "api.acme.example"]
vault_paths = ["secret/acme/chat", "secret/acme/example/storage"]
stub_hashes = {"example-service": {"legacy-d.json": "c" * 64}}

change = sys.argv[4] if len(sys.argv) > 4 else "none"
plan, keys, slices = copy.deepcopy(plan), copy.deepcopy(keys), copy.deepcopy(slices)
if change == "services":
    plan["services"]["worker-b"] = {"slice_dir": "", "chosen_tree": "", "trees": []}
elif change == "tree-branch":
    plan["services"]["worker-a"]["trees"][0]["branch"] = "feat/y"
elif change == "env-branch":
    plan["env_repo"]["trees"][0]["branch"] = "main"
elif change == "tree-sha":
    for entry in list(plan["services"].values()) + [plan["env_repo"]]:
        entry["trees"] = [dict(tree, sha="9" * 40) for tree in entry["trees"]]
elif change == "stack-keys":
    slices["worker-a"]["stack"]["keys"]["env"]["LOG_LEVEL"] = {"allow": "another reason"}
elif change == "stack-gaps":
    slices["worker-a"]["stack"]["gaps"]["postgres"] = "development database version: 15.x"
elif change == "compose-image":
    slices["example-service"]["compose"]["services"]["postgres"]["image"] = f"postgres:15@{digest}"
elif change == "infra-image":
    infra_images["coredns"] = f"coredns/coredns:1.12.1@{digest}"
elif change == "registry-host":
    slices["example-service"]["compose"]["services"]["api"]["build"] = {
        "context": "${WSTACK_TREE_EXAMPLE_SERVICE}", "dockerfile": "Dockerfile.other"}
elif change == "deny-list":
    deny_list = deny_list + ["metrics.acme.example"]
elif change == "vault-paths":
    vault_paths = vault_paths + ["secret/acme/more"]
elif change == "catalog":
    catalog = dict(catalog, stub=["canned responses", "no latency"])
elif change == "no-cdn-catalog":
    catalog = {kind: gaps for kind, gaps in catalog.items() if kind != "cdn"}
elif change in ("cdn", "cdn-swap"):
    slices["worker-a"]["stack"]["cdn"] = {"bucket": "example-bucket"}
    if change == "cdn-swap":
        keys["worker-a"]["env"]["PUBLIC_HOST"] = {"source": "literal", "ref": None, "markers": ["host"]}
        slices["worker-a"]["stack"]["keys"]["env"]["PUBLIC_HOST"] = {"swap": "${WSTACK_CDN_HOST}"}

if command == "md":
    print(render_md(build_rows(plan, keys, slices, catalog, deny_list, vault_paths, infra_images)), end="")
elif command == "hash":
    print(table_hash(plan, slices, keys, catalog, deny_list, vault_paths, infra_images, stub_hashes))
elif command == "escape":
    print(render_md([{"service": "a|b", "resource": "line one\nline two", "status": "real", "substitute": "none",
                      "gaps": ["first", "second | third"]}]), end="")
PY
drv() { python3 -I "$work_dir/driver.py" "$stack_dir" "$work_dir" "$@"; }

echo "== rows and Markdown"
md="$work_dir/table.md"
drv md > "$md"
es_slice="$work_dir/slices/example-service"
has_row() { grep -qxF "$1" "$md"; }
row_count() { grep -cF "$1" "$md" || true; }
rows_without_5_cells() { awk -F' \\| ' 'NR > 2 && NF != 5' "$md"; }
replaced_key_rows() { grep -cE '^\| example-service \| [^|]* \((literal|vault:[^)]*)\) \| replaced \|' "$md" || true; }
assert "the header has the 5 columns" \
  '[ "$(sed -n 1p "$md")" = "| service | remote resource | status | local substitute | known gaps |" ] && [ "$(sed -n 2p "$md")" = "|---|---|---|---|---|" ]'
assert "every row has 5 cells" '[ -z "$(rows_without_5_cells)" ]'
assert "one real Vault row with the sorted paths" \
  'has_row "| (all) | vault: secret/acme/chat, secret/acme/example/storage | real | none |  |" && [ "$(row_count "| vault: ")" = 1 ]'
assert "one real egress row" \
  'has_row "| (all) | internet egress | real | none | the deny list and the key gate do not stop a hard-coded IP address |"'
assert "one blocked row per deny host" \
  'has_row "| (all) | api.acme.example | blocked | resolver NXDOMAIN |  |" && has_row "| (all) | hooks.chat.example | blocked | resolver NXDOMAIN |  |" && [ "$(row_count "| blocked |")" = 2 ]'
assert "a swapped Vault key shows its vault:<path>#<field> source" \
  'has_row "| example-service | example-config/config.yaml: storage.bucket (vault:secret/acme/example/storage#bucket) | replaced | example-local |  |"'
assert "one replaced row per swapped key with markers, and none for a swap without markers" \
  '[ "$(replaced_key_rows)" = 5 ] && ! grep -qF "storage.name" "$md"'
assert "the pubsub swap names its kind and pinned image, with the catalog gaps" \
  'has_row "| example-service | example-config/config.yaml: pubsub.host (literal) | replaced | \${WSTACK_PUBSUB_HOST} (pubsub-emulator, example/pubsub-emulator:1.0@$digest_a) | no dead-letter topic; no IAM; different ack deadline; topics created by the stack |"'
assert "a missing image shows image not pinned, and a gaps entry named by the kind joins the row" \
  'has_row "| example-service | env: STORAGE_EMULATOR_HOST (literal) | replaced | \${WSTACK_GCS_HOST} (fake-gcs-server, image not pinned) | no IAM; anonymous credentials; not byte-identical to GCS; buckets start empty |"'
assert "a URL of an app outside the stack is a stub, and an exact key beats a glob" \
  'has_row "| example-service | example-config/config.yaml: legacy.url (literal) | replaced | \${WSTACK_URL_LEGACY_D} (stub) | canned responses |"'
assert "a URL of an app in the stack goes to the local app through the recorder, with no catalog gaps" \
  'has_row "| example-service | example-config/config.yaml: worker.url (literal) | replaced | http://\${WSTACK_URL_WORKER_A}/ (local worker-a through the recorder) |  |"'
assert "an allow_real key is real with its reason" \
  'has_row "| example-service | example-config/config.yaml: alerts.chatToken (vault:secret/acme/chat#token) | real | none | the team reads alerts in the dev channel |"'
assert "a glob allow_real Vault key is real and names the gate reason" \
  'has_row "| example-service | example-sa/sa.json: sa.json (vault:secret/acme/sa#*) | real | none | unclassified key: a Vault value needs an exact allow_real entry |"'
assert "a key with no stack.yaml entry is real and named unclassified" \
  'has_row "| example-service | env: NEW_KEY (literal) | real | none | unclassified key |"'
assert "a marked key under allow is real and names the gate reason" \
  'has_row "| example-service | example-config/config.yaml: admin.email (literal) | real | none | a marked key needs swap or allow_real |"'
assert "an allow key gives no row" '! grep -qF ": timeout (" "$md" && ! grep -qF "LOG_LEVEL" "$md"'
assert "an image-only compose service is a substitute, and a gaps entry named by the service joins it" \
  'has_row "| example-service | service: postgres | replaced | postgres:14@$digest_a | development database version: 14.x |"'
assert "a built compose service gives no substitute row" '! grep -qF "service: api" "$md" && ! grep -qF "service: worker |" "$md"'
assert "a linux/amd64 service gives an emulation row with the emulated-amd64 gap" \
  'has_row "| worker-a | cpu: linux/amd64 (worker) | replaced | emulation on arm64 | runs under emulation on arm64 |"'
assert "a stub edge from the app gives an http row with its stubs folder" \
  'has_row "| example-service | http: legacy-d | replaced | stubs: $es_slice/stubs/ | canned responses |" && ! grep -qF "http: worker-a" "$md"'
assert "an unmatched gaps entry gives a not reproduced row" \
  'has_row "| example-service | autoscaling | not reproduced | none | one replica only |" && has_row "| worker-a | postgres | not reproduced | none | development database version: 14.x |"'
registry_row() { has_row "| $1 | image registry: $2 | real | none |  |"; }
assert "a registry host from an ARG default in a FROM line" 'registry_row example-service ghcr.io'
assert "a registry host from a lower-case from line" 'registry_row example-service gcr.io'
assert "localhost is a registry host" 'registry_row example-service localhost'
assert "a registry host with a port from a compose image" 'registry_row example-service registry.acme.example:5000'
assert "a compose image with no registry part is docker.io, once per app" \
  'registry_row example-service docker.io && [ "$(grep -c "^| example-service | image registry: docker.io |" "$md")" = 1 ]'
assert "an ARG with no default leaves the reference unresolved" 'registry_row example-service "unresolved: \$REGISTRY/tool:1"'
assert "a missing Dockerfile gives an unknown host" \
  'registry_row worker-a "unknown: no Dockerfile at $work_dir/trees/worker-a/docker/Dockerfile.dev"'
assert "scratch and an earlier stage name give no registry row" '[ "$(grep -c "| image registry: " "$md")" = 8 ]'
expected_order='(all) real internet egress
(all) real vault: secret/acme/chat, secret/acme/example/storage
(all) blocked api.acme.example
(all) blocked hooks.chat.example
example-service real env: NEW_KEY (literal)
example-service real example-config/config.yaml: admin.email (literal)
example-service real example-config/config.yaml: alerts.chatToken (vault:secret/acme/chat#token)
example-service real example-sa/sa.json: sa.json (vault:secret/acme/sa#*)
example-service real image registry: docker.io
example-service real image registry: gcr.io
example-service real image registry: ghcr.io
example-service real image registry: localhost
example-service real image registry: registry.acme.example:5000
example-service real image registry: unresolved: $REGISTRY/tool:1
example-service replaced cpu: linux/amd64 (api)
example-service replaced env: STORAGE_EMULATOR_HOST (literal)
example-service replaced example-config/config.yaml: legacy.url (literal)
example-service replaced example-config/config.yaml: pubsub.host (literal)
example-service replaced example-config/config.yaml: storage.bucket (vault:secret/acme/example/storage#bucket)
example-service replaced example-config/config.yaml: worker.url (literal)
example-service replaced http: legacy-d
example-service replaced service: cache
example-service replaced service: postgres
example-service not reproduced autoscaling
worker-a real image registry: docker.io
worker-a real image registry: unknown: no Dockerfile at '"$work_dir"'/trees/worker-a/docker/Dockerfile.dev
worker-a replaced cpu: linux/amd64 (worker)
worker-a not reproduced postgres'
actual_order="$(awk -F' \\| ' 'NR > 2 { sub(/^\| /, "", $1); print $1 " " $3 " " $2 }' "$md")"
assert "row order: (all) first, then apps sorted; real, replaced, blocked, not reproduced; then resource text" \
  '[ "$actual_order" = "$expected_order" ]'
assert "render_md escapes | and turns a newline into a space, and joins gaps with ;" \
  '[ "$(drv escape | sed -n 3p)" = "| a\|b | line one line two | real | none | first; second \| third |" ]'

echo "== table hash"
base_hash="$(drv hash none)"
hash_changes() { [ "$(drv hash "$1")" != "$base_hash" ]; }
assert "the hash is a sha256 hex" '[[ "$base_hash" =~ ^[0-9a-f]{64}$ ]]'
assert "hash input 1: the services" 'hash_changes services'
assert "hash input 2: the chosen tree branch of a service and of the env repo" 'hash_changes tree-branch && hash_changes env-branch'
assert "hash input 3: the stack.yaml keys and gaps entries" 'hash_changes stack-keys && hash_changes stack-gaps'
assert "hash input 4: a compose image, an infra image, and a registry host" \
  'hash_changes compose-image && hash_changes infra-image && hash_changes registry-host'
assert "hash input 6: the deny list" 'hash_changes deny-list'
assert "hash input 9: the Vault paths" 'hash_changes vault-paths'
assert "hash input 10: the gap catalog" 'hash_changes catalog'
assert "the cdn gap entry does not change the hash of a stack with no cdn" '[ "$(drv hash no-cdn-catalog)" = "$base_hash" ]'
assert "a slice cdn entry changes the hash" 'hash_changes cdn'
python_pin="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["python"])' "$stack_dir/images.json")"
cdn_gaps="no edge cache; no signed URLs; no custom headers or CORS rules from the real CDN; self-signed CA"
assert "a slice cdn entry gives a replaced cdn row with the cdn gaps" \
  'drv md cdn | grep_all -xF "| worker-a | cdn: bucket example-bucket | replaced | cdn service (wstack-tools on $python_pin) | $cdn_gaps |"'
assert "a swap to \${WSTACK_CDN_HOST} names the cdn and its pinned image, with the cdn gaps" \
  'drv md cdn-swap | grep_all -xF "| worker-a | env: PUBLIC_HOST (literal) | replaced | \${WSTACK_CDN_HOST} (cdn, $python_pin) | $cdn_gaps |"'
assert "no slice cdn entry gives no cdn row" '! drv md none | grep_all -F "cdn"'
assert "a new commit sha in a tree does not change the hash" '[ "$(drv hash tree-sha)" = "$base_hash" ]'

echo "== write and sha CLI"
export HOME="$work_dir/home"
stack_id="example-service-0000aaaa"
state="$HOME/.wstack/stacks/$stack_id"
mkdir -p "$state"
cp -R "$fixture_dir/vault" "$work_dir/vault"
org="$work_dir/vault/01Project/Acme"
printf '%s\n' '# hosts that the resolver answers NXDOMAIN for' '' 'api.acme.example' > "$org/stack-deny.txt"
printf '%s\n' 'FROM python:3.9-slim' > "$trees/worker-a/Dockerfile"
# table <args>...: runs the CLI, sets status, out, and err
table() {
  status=0
  out="$(python3 -I "$table_py" "$@" 2>"$work_dir/err")" || status=$?
  err="$(cat "$work_dir/err")"
}
table sha "$stack_id"
assert "no plan.json exits 2 and names the file and its command" \
  '[ "$status" = 2 ] && [ "$err" = "stack-table: missing $state/plan.json: run stack-plan.sh first" ]'
python3 -c 'import json, sys
org, trees = sys.argv[2:4]
services = {app: {"slice_dir": f"{org}/Services/{app}/stack", "chosen_tree": f"{trees}/{app}",
                  "trees": [{"path": f"{trees}/{app}", "branch": "main", "sha": "5" * 40}]}
            for app in ("example-service", "worker-a")}
json.dump({"stack_id": sys.argv[4], "root": "example-service", "services": services, "env_repo": {},
           "edges": [{"from": "example-service", "to": "legacy-d", "class": "stub"}]}, open(sys.argv[1], "w"))' \
  "$state/plan.json" "$org" "$trees" "$stack_id"
table sha "$stack_id"
assert "no keys.json exits 2 and names the file and its command" \
  '[ "$status" = 2 ] && [ "$err" = "stack-table: missing $state/keys.json: run stack-render.sh $stack_id first" ]'
table sha "$stack_id" --static
assert "no keys-static.json exits 2 and names the file and its command" \
  '[ "$status" = 2 ] && [ "$err" = "stack-table: missing $state/keys-static.json: run stack-render.sh $stack_id --static first" ]'
table sha ../x
assert "a bad stack id exits 2" '[ "$status" = 2 ] && [ "$err" = "stack-table: bad stack id: ../x" ]'
table sha
assert "no arguments exits 2 with the usage" '[ "$status" = 2 ] && [[ "$err" == usage:* ]]'
# write_keys <file> <extra env key>: keys of the fixture slices, with a Vault ref and a short secret field
write_keys() { python3 -c 'import json, sys
env = {"STORAGE_EMULATOR_HOST": {"source": "literal", "ref": None, "markers": ["host"]}}
env.update({sys.argv[2]: {"source": "literal", "ref": None, "markers": []}} if sys.argv[2] else {})
files = {"example-config/config.yaml": {"alerts.token": {"source": "vault", "ref": "vault:secret/acme/chat#token", "markers": ["vault"]}}}
json.dump({"example-service": {"files": files, "env": env, "short_secret_fields": ["vault:secret/acme/short#pin"]},
           "worker-a": {"files": {}, "env": {}, "short_secret_fields": []}}, open(sys.argv[1], "w"))' "$1" "${2:-}"; }
write_keys "$state/keys.json"
write_keys "$state/keys-static.json"
table write "$stack_id"
write_out="$out"
subs="$state/substitutions.md"
file_sha="$(python3 -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$subs")"
assert "write prints the file sha256 and the file path" '[ "$status" = 0 ] && [ "$write_out" = "$file_sha $subs" ]'
table sha "$stack_id"
assert "sha prints the same sha256 as write" '[ "$status" = 0 ] && [ "$out" = "$file_sha" ]'
assert "the file starts with the inputs hash line, a blank line, and the header" \
  '[[ "$(sed -n 1p "$subs")" =~ ^Inputs\ hash:\ [0-9a-f]{64}$ ]] && [ -z "$(sed -n 2p "$subs")" ] && [ "$(sed -n 3p "$subs")" = "| service | remote resource | status | local substitute | known gaps |" ]'
assert "the deny list comes from stack-deny.txt in the org folder, without comments or blank lines" \
  'grep -qxF "| (all) | api.acme.example | blocked | resolver NXDOMAIN |  |" "$subs" && [ "$(grep -c "| blocked |" "$subs")" = 1 ]'
assert "the Vault paths come from the refs and short secret fields of the keys file" \
  'grep -qxF "| (all) | vault: secret/acme/chat, secret/acme/short | real | none |  |" "$subs"'
assert "the fixture slices give the stub row and the gcs swap" \
  'grep -qF "| example-service | http: legacy-d | replaced | stubs: $org/Services/example-service/stack/stubs/ |" "$subs" && grep -qF "| example-service | env: STORAGE_EMULATOR_HOST (literal) | replaced | \${WSTACK_GCS_HOST} (fake-gcs-server, " "$subs"'
# hash_line [--static]: the table hash line that write writes
hash_line() { table write "$stack_id" "$@"; sed -n 1p "$subs"; }
full_before="$(hash_line)"
printf '{"changed": true}\n' > "$org/Services/example-service/stack/stubs/legacy-d.json"
assert "hash input 5: the content of a stubs file" '[ "$(hash_line)" != "$full_before" ]'
full_before="$(hash_line)"
static_before="$(hash_line --static)"
write_keys "$state/keys-static.json" NEW_STATIC_KEY
assert "hash input 7: keys-static.json changes the static table hash, and not the full table hash" \
  '[ "$(hash_line --static)" != "$static_before" ] && [ "$(hash_line)" = "$full_before" ]'
static_before="$(hash_line --static)"
write_keys "$state/keys.json" NEW_RENDERED_KEY
assert "hash input 8: keys.json changes the full table hash" '[ "$(hash_line)" != "$full_before" ]'
assert "keys.json from an earlier full render does not feed the static table hash" \
  '[ "$(hash_line --static)" = "$static_before" ]'
# A values template block that reads a Vault path whose value reaches no key: the render lists it in vault_paths.
full_before="$(hash_line)"
python3 -c 'import json, sys
keys = json.load(open(sys.argv[1]))
keys["worker-a"]["vault_paths"] = ["secret/acme/worker-a/cron"]
json.dump(keys, open(sys.argv[1], "w"))' "$state/keys.json"
table write "$stack_id"
assert "a Vault path that feeds no key shows in the Vault row" \
  'grep -qxF "| (all) | vault: secret/acme/chat, secret/acme/short, secret/acme/worker-a/cron | real | none |  |" "$subs"'
assert "a block that reads a Vault path and feeds no key changes the table hash" '[ "$(hash_line)" != "$full_before" ]'
finish
