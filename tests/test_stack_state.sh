#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"; mkdir -p "$HOME"
cli=(python3 "$repo_root/scripts/stack/stack_state.py")

tree_path="/w/example service"
expected_hash="$(printf '%s' "$tree_path" | shasum -a 1 | cut -c1-40)"
stack_id="$("${cli[@]}" stack-id example-service "$tree_path")"
assert "stack id format" '[ "$stack_id" = "example-service-${expected_hash:0:8}" ]'
state_dir="$("${cli[@]}" state-dir "$stack_id")"
assert "state dir under HOME" '[ "$state_dir" = "$HOME/.wstack/stacks/$stack_id" ]'
assert "tree record name" '[ "$("${cli[@]}" tree-record-name "$tree_path")" = "tree-$expected_hash" ]'

"${cli[@]}" index-add /repo/.git "$stack_id" feature-x
assert "stacks-for same branch" '[ "$("${cli[@]}" index-stacks-for /repo/.git feature-x)" = "$stack_id" ]'
assert "stacks-for other branch empty" '[ -z "$("${cli[@]}" index-stacks-for /repo/.git other)" ]'
"${cli[@]}" index-remove "$stack_id"
assert "index entry removed" '! grep -q "$stack_id" "$HOME/.wstack/stacks/index.json"'

python3 - "$repo_root/scripts/stack" "$work_dir/out/a.json" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import stack_state
stack_state.write_json_atomic(Path(sys.argv[2]), {"k": 1})
PY
assert "write_json_atomic leaves no temp file" '[ "$(ls "$work_dir/out")" = "a.json" ]'

rc=0; "${cli[@]}" state-dir _leading 2>/dev/null || rc=$?
assert "state-dir refuses a leading underscore, exit 2" '[ "$rc" -eq 2 ]'
rc=0; "${cli[@]}" state-dir "a/../b" 2>/dev/null || rc=$?
assert "state-dir refuses a slash, exit 2" '[ "$rc" -eq 2 ]'
assert "STACK_ID is the one pattern" 'python3 -c "import sys; sys.path.insert(0, sys.argv[1]); import stack_state as s; assert s.STACK_ID.fullmatch(\"a_b.c-1\") and not s.STACK_ID.fullmatch(\"_a\")" "$repo_root/scripts/stack"'

rc=0; "${cli[@]}" bogus 2>/dev/null || rc=$?
assert "bad command exits 2" '[ "$rc" -eq 2 ]'
finish
