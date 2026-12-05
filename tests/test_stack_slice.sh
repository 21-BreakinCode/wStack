#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
slice_py="$repo_root/scripts/stack/stack_slice.py"
fixture_dir="$repo_root/tests/fixtures/stack"
mapped_apps="env-repo,example-service,worker-a,worker-b,client-c,legacy-d"

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

# Prints the lint errors of one slice dir. The exit code is the lint exit code.
lint_slice() {
  yq -o=json "$1/compose.yml" > "$work_dir/compose.json"
  yq -o=json "$1/stack.yaml" > "$work_dir/stack.json"
  python3 "$slice_py" "$1" "$work_dir/compose.json" "$work_dir/stack.json" "$mapped_apps"
}

for app_dir in "$fixture_dir"/vault/01Project/Acme/Services/*/stack; do
  app="$(basename "$(dirname "$app_dir")")"
  good_out="$(lint_slice "$app_dir" 2>&1)" && good_status=0 || good_status=$?
  assert "good slice $app has no errors" '[ "$good_status" = 0 ] && [ -z "$good_out" ]'
done

expect_one_error() {  # <slice name> <rule text>
  local out status=0 rule="$2"
  out="$(lint_slice "$fixture_dir/bad-slices/$1" 2>&1)" || status=$?
  assert "bad slice $1 exits 1" '[ "$status" = 1 ]'
  assert "bad slice $1 has exactly one error" '[ "$(echo "$out" | wc -l | tr -d " ")" = 1 ]'
  assert "bad slice $1 names its rule" 'echo "$out" | grep_all ": $rule:"'
}
expect_one_error container-name "container_name"
expect_one_error fixed-port "fixed host port"
expect_one_error public-port "host address not 127.0.0.1"
expect_one_error image-not-pinned "image not pinned"
expect_one_error env-app-not-mapped "env_source app not mapped"
expect_one_error partial-header "partial feature header"
expect_one_error missing-stub "missing stub path"
expect_one_error syntax-error "syntax error"

# platform: linux/amd64 is in every good fixture, so the good slices above prove it passes.
assert "good fixture sets platform linux/amd64" 'grep -q "platform: linux/amd64" "$fixture_dir/vault/01Project/Acme/Services/worker-a/stack/compose.yml"'

port_cases="$(PYTHONPATH="$repo_root/scripts/stack" python3 - "$fixture_dir/vault/01Project/Acme/Services/worker-a/stack" <<'PY'
import sys
from stack_slice import lint
slice_dir = sys.argv[1]
stack_yaml = {"env_source": {"app": "env-repo"}}
def errors(port):
    compose = {"services": {"api": {"build": ".", "ports": [port]}}}
    return len(lint(slice_dir, compose, stack_yaml, {"env-repo"}))
cases = {"ip and host port": errors("127.0.0.1:8080:8000"), "long syntax": errors({"target": 8000, "published": 8080}),
         "bare string": errors("8000"), "bare int": errors(8000), "ip, empty host port": errors("127.0.0.1::8000"),
         "ipv6 short": errors("[::]::8000"), "ipv6 short with host port": errors("[::]:8000:8000"),
         "ipv6 loopback short": errors("::1::8000"), "ipv6 long": errors({"target": 8000, "host_ip": "::"}),
         "loopback long": errors({"target": 8000, "host_ip": "127.0.0.1"})}
print(",".join(str(cases[key]) for key in ["ip and host port", "long syntax", "bare string", "bare int", "ip, empty host port"]))
print(",".join(str(cases[key]) for key in ["ipv6 short", "ipv6 short with host port", "ipv6 loopback short", "ipv6 long", "loopback long"]))
PY
)"
assert "port syntaxes: fixed fail, bare container ports pass" '[ "$(echo "$port_cases" | sed -n 1p)" = "1,1,0,0,0" ]'
assert "IPv6 host addresses fail, loopback long syntax passes (R163)" '[ "$(echo "$port_cases" | sed -n 2p)" = "1,1,1,1,0" ]'

malformed="$(PYTHONPATH="$repo_root/scripts/stack" python3 - "$fixture_dir/vault/01Project/Acme/Services/worker-a/stack" <<'PY2'
import sys
from stack_slice import lint
slice_dir = sys.argv[1]
good_compose = {"services": {"api": {"build": "."}}}
good_stack = {"env_source": {"app": "env-repo"}}
cases = [lint(slice_dir, good_compose, {}, {"env-repo"}),
         lint(slice_dir, {"services": None}, good_stack, {"env-repo"}),
         lint(slice_dir, good_compose, ["a list"], {"env-repo"})]
for errors in cases:
    print(len(errors), errors[0].split(": ")[1])
PY2
)"
assert "stack.yaml without env_source gives one error" '[ "$(echo "$malformed" | sed -n 1p)" = "1 missing env_source" ]'
assert "compose services null gives one error" '[ "$(echo "$malformed" | sed -n 2p)" = "1 compose has no services" ]'
assert "stack.yaml not a mapping gives one error" '[ "$(echo "$malformed" | sed -n 3p)" = "1 stack.yaml is not a mapping" ]'

outside_cases="$(PYTHONPATH="$repo_root/scripts/stack" python3 - "$fixture_dir/vault/01Project/Acme/Services/worker-a/stack" <<'PY3'
import sys
from stack_slice import lint
slice_dir = sys.argv[1]
compose = {"services": {"api": {"build": "."}}}
for outside in (["worker-b", "client-c"], "worker-b", ["worker-b", 3]):
    errors = lint(slice_dir, compose, {"env_source": {"app": "env-repo"}, "outside": outside}, {"env-repo"})
    print(len(errors), errors[0].split(": ")[1] if errors else "-")
PY3
)"
assert "outside as a list of app names passes" '[ "$(echo "$outside_cases" | sed -n 1p)" = "0 -" ]'
assert "outside as a string gives one error" '[ "$(echo "$outside_cases" | sed -n 2p)" = "1 outside not a list of app names" ]'
assert "outside with a number gives one error" '[ "$(echo "$outside_cases" | sed -n 3p)" = "1 outside not a list of app names" ]'

cdn_cases="$(PYTHONPATH="$repo_root/scripts/stack" python3 - "$fixture_dir/vault/01Project/Acme/Services/worker-a/stack" <<'PY4'
import sys
from stack_slice import lint
slice_dir = sys.argv[1]
compose = {"services": {"api": {"build": "."}}}
for cdn in ({"bucket": "example-bucket"}, "example-bucket", {"bucket": "Bad Bucket"}, {}):
    errors = lint(slice_dir, compose, {"env_source": {"app": "env-repo"}, "cdn": cdn}, {"env-repo"})
    print(len(errors), errors[0].split(": ")[1] if errors else "-")
PY4
)"
assert "cdn with a bucket name passes" '[ "$(echo "$cdn_cases" | sed -n 1p)" = "0 -" ]'
assert "cdn as a string gives one error" '[ "$(echo "$cdn_cases" | sed -n 2p)" = "1 cdn not a bucket mapping" ]'
assert "cdn with a bad bucket name gives one error" '[ "$(echo "$cdn_cases" | sed -n 3p)" = "1 cdn not a bucket mapping" ]'
assert "cdn with no bucket gives one error" '[ "$(echo "$cdn_cases" | sed -n 4p)" = "1 cdn not a bucket mapping" ]'

bad_call_status=0
python3 "$slice_py" >/dev/null 2>&1 || bad_call_status=$?
assert "bad call exits 2" '[ "$bad_call_status" = 2 ]'
finish
