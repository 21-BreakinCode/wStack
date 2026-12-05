#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
stack_dir="$repo_root/scripts/stack"
fixture_dir="$repo_root/tests/fixtures/stack"
values_tpl="$fixture_dir/env-repo/packages/worker-a/values-development.yml.tpl"

# stack_py <python statements> <template text>: runs them with stack_tpl imported, isolated from the cwd.
# In the statements, tpl is the template text and sys.argv[3] is a JSON function map.
stack_py() {
  python3 -I -c 'import json, sys; sys.path.insert(0, sys.argv[1]); from stack_tpl import *
tpl = sys.argv[2]
'"$1" "$stack_dir" "${2-}" "${3-}"
}
fixture_tpl="$(cat "$values_tpl")"
text_of() { stack_py 'print(static_values(tpl)[0])' "$1"; }
vault_of() { stack_py 'print(json.dumps(static_values(tpl)[1]))' "$1"; }
unsupported_of() { stack_py 'print(json.dumps(static_values(tpl)[2]))' "$1"; }
rename() { stack_py 'print(apply_render_map(tpl, json.loads(sys.argv[3])))' "$1" '{"b64enc": "sprig_b64enc", "toJson": "sprig_toJson"}'; }

echo "== static_values"
expected_vault='[["secret/acme/worker-a/storage", ["bucket", "project"]], ["secret/acme/chat", ["token"]]]'
expected_range='["range"]'
expected_field='[".Data.data.f"]'
expected_end='["end"]'
repeated_path_tpl='{{ with secret (print "p/a") }}{{ .Data.data.x }}{{ end }}{{ with secret (print "p/a") }}{{ .Data.data.y }}{{ end }}'
expected_merged='[["p/a", ["x", "y"]]]'
assert "static values hold the vault marker" \
  'text_of "$fixture_tpl" | grep_all -x "  bucket: vault:secret/acme/worker-a/storage#bucket"'
assert "static values drop with and end actions" \
  '! text_of "$fixture_tpl" | grep_all "{{"'
assert "static values keep the literal bucket" \
  'text_of "$fixture_tpl" | grep_all -x "  bucket: acme-archive-dev"'
assert "trim marks join the lines" \
  '[ "$(text_of "$fixture_tpl" | sed -n 3p)" = "  project: vault:secret/acme/worker-a/storage#project" ]'
assert "vault list has paths with fields in order" \
  '[ "$(vault_of "$fixture_tpl")" = "$expected_vault" ]'
assert "no unsupported actions on the fixture" \
  '[ "$(unsupported_of "$fixture_tpl")" = "[]" ]'
assert "range is listed as unsupported, its end is not" \
  '[ "$(unsupported_of "{{ range .Items }}x{{ end }}")" = "$expected_range" ]'
assert "static_values does not raise on unsupported actions" \
  'unsupported_of "{{ if .X }}{{ .Foo | b64enc }}{{ end }}" > /dev/null'
assert "a field outside a secret block is unsupported" \
  '[ "$(unsupported_of "{{ .Data.data.f }}")" = "$expected_field" ]'
assert "a stray end is unsupported" \
  '[ "$(unsupported_of "{{ end }}")" = "$expected_end" ]'
assert "a repeated path merges its fields" \
  '[ "$(vault_of "$repeated_path_tpl")" = "$expected_merged" ]'
range_tpl='ids:{{ with secret (print "p/a") }}{{ range .Data.data.ids }}
  - "{{ . }}"{{ end }}{{ end }}'
assert "a range over a field lists the field with a [] suffix" \
  '[ "$(vault_of "$range_tpl")" = "[[\"p/a\", [\"ids[]\"]]]" ]'
assert "a range over a field renders one item that holds the field marker" \
  '[ "$(text_of "$range_tpl")" = "$(printf "ids:\n  - \"vault:p/a#ids\"")" ]'
nested_tpl='uri: {{ with secret (print "p/a") }}{{ .Data.data.mongo.uri }}{{ end }}'
assert "a nested field is listed by its dotted name" \
  '[ "$(vault_of "$nested_tpl")" = "[[\"p/a\", [\"mongo.uri\"]]]" ]'
assert "a nested field renders the marker vault:<path>#<dotted name>" \
  '[ "$(text_of "$nested_tpl")" = "uri: vault:p/a#mongo.uri" ]'
assert "a range over a nested field lists the dotted name with a [] suffix" \
  '[ "$(vault_of "{{ with secret (print \"p/a\") }}{{ range .Data.data.cfg.ids }}{{ . }}{{ end }}{{ end }}")" = "[[\"p/a\", [\"cfg.ids[]\"]]]" ]'
assert "a range over a field is not unsupported" \
  '[ "$(unsupported_of "$range_tpl")" = "[]" ]'
piped_tpl='hook: {{ with secret (print "secret/acme/alerts") }}{{ .Data.data.webhook_url | sprig_b64enc }}{{ end }}'
assert "a field read through a pipe is listed as a read of that field" \
  '[ "$(vault_of "$piped_tpl")" = "[[\"secret/acme/alerts\", [\"webhook_url\"]]]" ]'
assert "a field read through a pipe renders the plain marker" \
  '[ "$(text_of "$piped_tpl")" = "hook: vault:secret/acme/alerts#webhook_url" ]'
assert "a nested field read through two pipes is listed by its dotted name" \
  '[ "$(vault_of "{{ with secret (print \"p/a\") }}{{ .Data.data.cfg.key | quote | sprig_b64enc }}{{ end }}")" = "[[\"p/a\", [\"cfg.key\"]]]" ]'
assert "a pipe that starts with another value is still unsupported" \
  '[ "$(unsupported_of "{{ with secret (print \"p/a\") }}{{ .Values.x | sprig_b64enc }}{{ end }}")" = "[\".Values.x\"]" ]'

echo "== apply_render_map"
assert "renames a function inside an action" \
  '[ "$(rename "{{ .A | b64enc }}")" = "{{ .A | sprig_b64enc }}" ]'
assert "keeps a longer word that contains the name" \
  '[ "$(rename "{{ xb64enc .A | b64encode }}")" = "{{ xb64enc .A | b64encode }}" ]'
assert "leaves plain text alone" \
  '[ "$(rename "b64enc {{ .A }} toJson")" = "b64enc {{ .A }} toJson" ]'
assert "renames two functions in one action" \
  '[ "$(rename "{{ .A | toJson | b64enc }}")" = "{{ .A | sprig_toJson | sprig_b64enc }}" ]'

echo "== flatten_manifests (manifests_to_json.sh, one yq call)"
manifests_json="$(mktemp)"
trap 'rm -f "$manifests_json"' EXIT
bash "$stack_dir/manifests_to_json.sh" "$fixture_dir/rendered-manifests.yaml" > "$manifests_json"
# flat <python expression over the flattened dict "flat"> prints its JSON
flat() {
  python3 -I -c 'import json, sys; sys.path.insert(0, sys.argv[1]); from stack_tpl import *
flat = flatten_manifests(json.load(open(sys.argv[2])))
print(json.dumps('"$1"'))' "$stack_dir" "$manifests_json"
}
config_yaml='flat["files"]["worker-config/config.yaml"]'
expected_vault_key='{"source": "vault", "ref": "vault:secret/acme/worker-a/storage#bucket", "markers": []}'
expected_literal_key='{"source": "literal", "ref": null, "markers": []}'
expected_env_names='["STORAGE_HOST", "CHAT_TOKEN", "FROM_REF", "SWEEP_MODE"]'
assert "storage.bucket is a vault key" \
  '[ "$(flat "$config_yaml[\"storage.bucket\"]")" = "$expected_vault_key" ]'
assert "the literal bucket is a literal key" \
  '[ "$(flat "$config_yaml[\"archive.bucket\"]")" = "$expected_literal_key" ]'
assert "list items use [n] indexes" \
  '[ "$(flat "\"storage.replicas[1]\" in $config_yaml")" = "true" ]'
assert "a JSON entry is parsed into leaf keys" \
  '[ "$(flat "list(flat[\"files\"][\"worker-config/settings.json\"])")" = "[\"mode\"]" ]'
assert "a plain text entry is one key" \
  '[ "$(flat "list(flat[\"files\"][\"worker-config/run.txt\"])")" = "[\"run.txt\"]" ]'
assert "a data secret is decoded to find the vault marker" \
  '[ "$(flat "flat[\"files\"][\"worker-secret/token\"][\"token\"][\"source\"]")" = "\"vault\"" ]'
assert "a stringData secret is a literal key" \
  '[ "$(flat "flat[\"files\"][\"worker-secret/plain\"][\"plain\"][\"source\"]")" = "\"literal\"" ]'
assert "a stringData .yml secret is parsed into leaf keys" \
  '[ "$(flat "sorted(flat[\"files\"][\"worker-secret/app.yml\"])")" = "[\"tracker.token\", \"tracker.url\"]" ]'
assert "a leaf of a secret file keeps its vault marker" \
  '[ "$(flat "flat[\"files\"][\"worker-secret/app.yml\"][\"tracker.token\"][\"ref\"]")" = "\"vault:secret/acme/tracker#token\"" ]'
assert "a data .json secret is decoded and parsed into leaf keys" \
  '[ "$(flat "sorted(flat[\"files\"][\"worker-secret/sa.json\"])")" = "[\"token_uri\", \"type\"]" ]'
assert "a stringData .json secret is parsed into leaf keys" \
  '[ "$(flat "sorted(flat[\"files\"][\"worker-secret/example-service-account.json\"])")" = "[\"client_email\", \"type\"]" ]'
assert "a secret file with another name stays one key, so INI text does not stop the parse" \
  '[ "$(flat "list(flat[\"files\"][\"worker-secret/edgerc\"])")" = "[\"edgerc\"]" ]'
assert "env names come from the deployment and the cronjob" \
  '[ "$(flat "list(flat[\"env\"])")" = "$expected_env_names" ]'
assert "env vault marker is found" \
  '[ "$(flat "flat[\"env\"][\"CHAT_TOKEN\"][\"ref\"]")" = "\"vault:secret/acme/chat#token\"" ]'
assert "a valueFrom env var with no resolved value is a literal key" \
  '[ "$(flat "flat[\"env\"][\"FROM_REF\"][\"source\"]")" = "\"literal\"" ]'
assert "a valueFrom env var reads its resolved value" \
  '[ "$(python3 -I -c "import json, sys; sys.path.insert(0, sys.argv[1]); from stack_tpl import flatten_manifests
print(flatten_manifests(json.load(open(sys.argv[2])), None, {\"FROM_REF\": \"vault:secret/acme/chat#token\"})[\"env\"][\"FROM_REF\"][\"ref\"])" "$stack_dir" "$manifests_json")" = "vault:secret/acme/chat#token" ]'
assert "no literal value reaches the output" \
  '! flat "flat" | grep_all "acme-plain\|storage.acme.example"'

echo "== manifests_to_json.sh on the pinned yq image"
# the render container runs the pinned yq, which can read a regex escape differently than the local yq
if docker info >/dev/null 2>&1; then
  pinned_yq="$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["yq"])' "$stack_dir/images.json")"
  pinned_json="$(docker run --rm -v "$stack_dir:/scripts:ro" -v "$fixture_dir:/fixture:ro" --entrypoint sh "$pinned_yq" \
    /scripts/manifests_to_json.sh /fixture/rendered-manifests.yaml)"
  secret_entry_type() { printf '%s' "$pinned_json" | python3 -I -c 'import json, sys
secret = [m for m in json.load(sys.stdin) if m.get("kind") == "Secret"][0]
print(type(secret[sys.argv[1]][sys.argv[2]]).__name__)' "$1" "$2"; }
  assert "pinned yq parses a stringData .json secret" '[ "$(secret_entry_type stringData example-service-account.json)" = dict ]'
  assert "pinned yq parses a stringData .yml secret" '[ "$(secret_entry_type stringData app.yml)" = dict ]'
  assert "pinned yq decodes and parses a data .json secret" '[ "$(secret_entry_type data sa.json)" = dict ]'
  assert "pinned yq keeps a secret file with another name as text" '[ "$(secret_entry_type stringData edgerc)" = str ]'
else
  echo "  SKIP  Docker is not running: manifests_to_json.sh not checked on the pinned yq image"
fi

echo "== images"
images_json="$stack_dir/images.json"
image_ref() { python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$images_json" "$1"; }
for image_key in consul-template vault helm yq python coredns mitmproxy; do
  assert "images.json pins $image_key by tag and digest" '[[ "$(image_ref "$image_key")" =~ ^[a-z0-9./-]+:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}$ ]]'
done
assert "tools.Dockerfile FROM equals the python pin" \
  '[ "$(grep "^FROM " "$stack_dir/images/tools.Dockerfile")" = "FROM $(image_ref python)" ]'
assert "render.Dockerfile FROM equals the consul-template pin" \
  '[ "$(grep "^FROM " "$stack_dir/images/render.Dockerfile")" = "FROM $(image_ref consul-template)" ]'
assert "render.Dockerfile copies helm from the helm pin" \
  'grep -q "^COPY --from=$(image_ref helm) " "$stack_dir/images/render.Dockerfile"'
finish
