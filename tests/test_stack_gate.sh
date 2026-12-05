#!/usr/bin/env bash
set -euo pipefail
set +B  # bash 3.2 brace-expands a quoted "{"a": 1, "b": 2}" inside "$(...)", which splits the JSON of classify
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
stack_dir="$repo_root/scripts/stack"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

# markers_of <value> [vault]: prints the markers as JSON. Imports stack_gate isolated from the cwd.
markers_of() {
  python3 -I -c 'import json, sys; sys.path.insert(0, sys.argv[1]); from stack_gate import markers_for
print(json.dumps(markers_for(sys.argv[2], len(sys.argv) > 3)))' "$stack_dir" "$@"
}
has_marker() { markers_of "$1" | python3 -c 'import json, sys; sys.exit(0 if sys.argv[1] in json.load(sys.stdin) else 1)' "$2"; }

echo "== markers_for"
assert "url" 'has_marker "https://x.example/a" url'
assert "bucket" 'has_marker "gs://b" bucket'
assert "topic" 'has_marker "projects/p/topics/t" topic'
assert "subscription" 'has_marker "projects/p/subscriptions/s" subscription'
assert "project" 'has_marker "projects/my-proj-1" project'
assert "channel name" 'has_marker "#alerts" channel'
assert "channel id" 'has_marker "C0123ABCD45" channel'
assert "email" 'has_marker "dev@acme.example" email'
assert "host with port" 'has_marker "db.acme.example:5432" host'
assert "host fqdn" 'has_marker "api.acme.example" host'
assert "vault flag" 'markers_of "x" vault | grep_all "\"vault\""'
for plain in 30 hello true False /etc/app/config.yaml config.yaml 1.5; do
  assert "no marker: $plain" '[ "$(markers_of "$plain")" = "[]" ]'
done

echo "== key name and composite markers"
keyed_markers_of() { python3 -I -c 'import json, sys; sys.path.insert(0, sys.argv[1]); from stack_gate import markers_for
print(json.dumps(markers_for(sys.argv[2], False, sys.argv[3])))' "$stack_dir" "$1" "$2"; }
has_keyed() { keyed_markers_of "$1" "$2" | python3 -c 'import json, sys; sys.exit(0 if sys.argv[1] in json.load(sys.stdin) else 1)' "$3"; }
assert "project id under project key" 'has_keyed "my-proj-123456" gcp.project_id project'
assert "bucket name under bucket key" 'has_keyed "my-bucket" storage.bucket_name bucket'
assert "host name under host key" 'has_keyed "redis-master" cache.redis_host host'
assert "camelCase key" 'has_keyed "x" cache.redisHost host'
assert "topic key" 'has_keyed "t1" pubsub.topic topic'
assert "sub key is subscription" 'has_keyed "s1" pubsub.sub subscription'
assert "dsn key is url" 'has_keyed "x" db.dsn url'
assert "endpoint key is host" 'has_keyed "x" api.endpoint host'
assert "mail key is email" 'has_keyed "x" alerts.mail email'
assert "channel key" 'has_keyed "x" alerts.channel channel'
assert "neutral key gives none: project id" '[ "$(keyed_markers_of "my-proj-123456" app.name)" = "[]" ]'
assert "neutral key gives none: bucket" '[ "$(keyed_markers_of "my-bucket" app.name)" = "[]" ]'
assert "neutral key gives none: host" '[ "$(keyed_markers_of "redis-master" app.name)" = "[]" ]'
assert "jdbc url" 'has_marker "jdbc:postgresql://db.acme.example:5432/x" url'
assert "redis url" 'has_marker "redis://cache.acme.example:6379" url'
assert "broker list" 'has_marker "a.example:9092,b.example:9092" host'
assert "host:port/path" 'has_marker "db.acme.example:5432/x" host'
assert "user:pw@host:port" 'has_marker "user:pw@db.acme.example:5432" host'

echo "== markers_for prints nothing"
silent_check() {
  python3 -I -c 'import contextlib, io, sys; sys.path.insert(0, sys.argv[1]); from stack_gate import markers_for
class Boom:
    def __str__(self): raise ValueError("leak-me-123")
out, err = io.StringIO(), io.StringIO()
with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
    markers_for("hunter2-s3cret-token", True, "db.password")
    markers_for("https://user:pw@db.acme.example:5432/x", False, "db.url")
    try:
        markers_for(Boom(), False)
    except ValueError:
        pass
sys.exit(0 if out.getvalue() == "" and err.getvalue() == "" else 1)' "$stack_dir"
}
assert "no stdout or stderr from markers_for, also on a raise" 'silent_check'

echo "== classify"
keys_json='{"files": {"example-config/config.yaml": {
  "storage.bucket_name": {"source": "vault", "ref": "secret/a#b", "markers": ["vault", "bucket"]},
  "a.b.timeout": {"source": "literal", "ref": null, "markers": []}}},
 "env": {"STORAGE_HOST": {"source": "literal", "ref": null, "markers": ["host"]}}}'
full_yaml='{"example-config/config.yaml": {"storage.bucket_name": {"swap": "local"}, "*.timeout": {"allow": "a number"}},
 "env": {"STORAGE_HOST": {"allow_real": "shared"}}}'
classify() {
  python3 -I -c 'import json, sys; sys.path.insert(0, sys.argv[1]); from stack_gate import classify
print(json.dumps(classify(json.loads(sys.argv[2]), json.loads(sys.argv[3])), sort_keys=True))' "$stack_dir" "$1" "$2"
}
field() { python3 -c 'import json, sys; print(json.dumps(json.load(sys.stdin)[sys.argv[1]]))' "$1"; }
full_result="$(classify "$keys_json" "$full_yaml")"
assert "full yaml: all four empty" '[ "$full_result" = "{\"malformed\": [], \"needs_real\": [], \"stale_entries\": [], \"unclassified\": []}" ]'
missing_yaml='{"example-config/config.yaml": {"storage.bucket_name": {"swap": "local"}}, "env": {"STORAGE_HOST": {"allow_real": "shared"}}}'
assert "removed entry is unclassified" '[ "$(classify "$keys_json" "$missing_yaml" | field unclassified)" = "[\"example-config/config.yaml: a.b.timeout\"]" ]'
allow_yaml='{"example-config/config.yaml": {"storage.bucket_name": {"allow": "why"}, "*.timeout": {"allow": "n"}}, "env": {"STORAGE_HOST": {"swap": "x"}}}'
assert "marked key under allow needs real" '[ "$(classify "$keys_json" "$allow_yaml" | field needs_real)" = "[\"example-config/config.yaml: storage.bucket_name\"]" ]'
stale_yaml='{"example-config/config.yaml": {"storage.bucket_name": {"swap": "l"}, "*.timeout": {"allow": "n"}, "gone.key": {"swap": "l"}}, "other/file": {"x": {"swap": "l"}}, "env": {"STORAGE_HOST": {"swap": "x"}}}'
assert "unmatched entries are stale" '[ "$(classify "$keys_json" "$stale_yaml" | field stale_entries)" = "[\"example-config/config.yaml: gone.key\", \"other/file: x\"]" ]'
assert "glob *.timeout matches a.b.timeout" '[ "$(classify "$keys_json" "$full_yaml" | field unclassified)" = "[]" ]'
env_only_yaml='{"example-config/config.yaml": {"storage.bucket_name": {"swap": "l"}, "*.timeout": {"allow": "n"}, "STORAGE_HOST": {"swap": "x"}}}'
assert "env key matches only env entries" '[ "$(classify "$keys_json" "$env_only_yaml" | field unclassified)" = "[\"env: STORAGE_HOST\"]" ]'
bad_yaml='{"example-config/config.yaml": {"storage.bucket_name": {"swap": "l"}, "*.timeout": {"allow": ""}}, "env": {"STORAGE_HOST": {"swap": "x", "allow": "y"}}}'
bad_result="$(classify "$keys_json" "$bad_yaml")"
assert "empty reason and two verbs are malformed" '[ "$(echo "$bad_result" | field malformed)" = "[\"example-config/config.yaml: *.timeout\", \"env: STORAGE_HOST\"]" ]'
assert "malformed match is not also unclassified" '[ "$(echo "$bad_result" | field unclassified)" = "[]" ]'
assert "non-dict entry is malformed" '[ "$(classify "$keys_json" "{\"env\": {\"STORAGE_HOST\": \"swap\"}}" | field malformed)" = "[\"env: STORAGE_HOST\"]" ]'
shadow_yaml='{"example-config/config.yaml": {"*": {"allow_real": "broad"}, "storage.bucket_name": {"swap": "local"}, "*.timeout": {"allow": "n"}}, "env": {"STORAGE_HOST": {"swap": "x"}}}'
assert "exact swap beats earlier broad allow_real" '[ "$(classify "$keys_json" "$shadow_yaml" | field needs_real)" = "[]" ]'
assert "shadowed entries are not stale" '[ "$(classify "$keys_json" "$shadow_yaml" | field stale_entries)" = "[]" ]'
longer_yaml='{"example-config/config.yaml": {"*": {"swap": "broad"}, "storage.*": {"allow": "narrow"}, "a.b.timeout": {"swap": "x"}}, "env": {"STORAGE_HOST": {"swap": "x"}}}'
assert "longer glob beats shorter (allow wins on marked key)" '[ "$(classify "$keys_json" "$longer_yaml" | field needs_real)" = "[\"example-config/config.yaml: storage.bucket_name\"]" ]'
vault_file_keys='{"files": {"example-sa/sa.json": {"sa.json": {"source": "vault", "ref": "vault:secret/acme/sa#*", "markers": ["vault"]}},
  "example-config/config.yaml": {"a.b.timeout": {"source": "literal", "ref": null, "markers": []}}}, "env": {}}'
glob_real_on_vault="example-sa/sa.json: sa.json (a Vault value needs an exact allow_real entry)"
assert "a glob allow_real does not cover a Vault key" \
  '[ "$(classify "$vault_file_keys" "{\"example-sa/*\": {\"*\": {\"allow_real\": \"broad\"}}, \"example-config/config.yaml\": {\"*\": {\"allow_real\": \"x\"}}}" | field unclassified)" = "[\"$glob_real_on_vault\"]" ]'
assert "a glob allow_real still covers a literal key" \
  '[ "$(classify "$vault_file_keys" "{\"example-sa/sa.json\": {\"sa.json\": {\"swap\": \"x\"}}, \"example-config/config.yaml\": {\"*\": {\"allow_real\": \"x\"}}}" | field unclassified)" = "[]" ]'
assert "an exact allow_real covers a Vault key" \
  '[ "$(classify "$vault_file_keys" "{\"example-sa/sa.json\": {\"sa.json\": {\"allow_real\": \"the dev key\"}}, \"example-config/config.yaml\": {\"*\": {\"allow\": \"n\"}}}" | field unclassified)" = "[]" ]'
assert "a glob swap covers a Vault key" \
  '[ "$(classify "$vault_file_keys" "{\"example-sa/sa.json\": {\"*\": {\"swap\": \"x\"}}, \"example-config/config.yaml\": {\"*\": {\"allow\": \"n\"}}}" | field unclassified)" = "[]" ]'
assert "a glob allow_real on a Vault key is used, so it is not stale" \
  '[ "$(classify "$vault_file_keys" "{\"example-sa/sa.json\": {\"*\": {\"allow_real\": \"broad\"}}, \"example-config/config.yaml\": {\"*\": {\"allow\": \"n\"}}}" | field stale_entries)" = "[]" ]'

echo "== CLI"
printf '{"app-x": %s}' "$keys_json" > "$work_dir/keys.json"
printf '%s' "$full_yaml" > "$work_dir/full.json"
printf '%s' "$missing_yaml" > "$work_dir/missing.json"
gate_cli() { python3 -I "$stack_dir/stack_gate.py" "$@"; }
exit_of() { set +e; "$@" >/dev/null 2>&1; local code=$?; set -e; echo "$code"; }
assert "cli exit 0 when clean" '[ "$(exit_of gate_cli classify "$work_dir/keys.json" "$work_dir/full.json" app-x)" = 0 ]'
assert "cli prints json" '[ "$(gate_cli classify "$work_dir/keys.json" "$work_dir/full.json" app-x | field unclassified)" = "[]" ]'
assert "cli exit 1 on unclassified" '[ "$(exit_of gate_cli classify "$work_dir/keys.json" "$work_dir/missing.json" app-x)" = 1 ]'
assert "cli exit 2 on unknown app" '[ "$(exit_of gate_cli classify "$work_dir/keys.json" "$work_dir/full.json" nope)" = 2 ]'
assert "cli exit 2 on missing file" '[ "$(exit_of gate_cli classify "$work_dir/none.json" "$work_dir/full.json" app-x)" = 2 ]'
assert "cli exit 2 on bad usage" '[ "$(exit_of gate_cli classify)" = 2 ]'
finish
