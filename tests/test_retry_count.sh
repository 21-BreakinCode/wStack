#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
script="$repo_root/scripts/retry-count.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
run_log="$work_dir/run-log.md"
sed 's/{{task_id}}/t1/' "$repo_root/templates/run-log.md" >"$run_log"

run() { set +e; out="$(bash "$script" "$@" 2>"$work_dir/err")"; rc=$?; set -e; err="$(cat "$work_dir/err")"; }

run "$run_log" "unit tests" 3
assert "first try of a key goes on" '[ $rc = 0 ] && [ "$out" = "retry: unit tests, try 1 of 3" ]'
run "$run_log" "correctness src/parser.py:40" 3
run "$run_log" "security src/auth.py:12" 3
assert "P8: three different findings do not stop" '[ $rc = 0 ] && [ "$out" = "retry: security src/auth.py:12, try 1 of 3" ]'
assert "each try is one retry line with its key" '[ "$(grep -c " retry key: " "$run_log")" = 3 ] && grep -qE "^- [0-9T:-]+Z retry key: unit tests$" "$run_log"'

run "$run_log" "correctness  src/parser.py:40 " 3
assert "the same key with other spaces counts as the same key" '[ $rc = 0 ] && [ "$out" = "retry: correctness src/parser.py:40, try 2 of 3" ]'
run "$run_log" "correctness src/parser.py:40" 3
assert "P8: one finding three times stops" '[ $rc = 1 ] && printf "%s\n" "$out" | grep_all -xF "stop: correctness src/parser.py:40 reached the retry limit 3"'

echo "- 2026-12-06T10:00:00Z step retries reset" >>"$run_log"
run "$run_log" "correctness src/parser.py:40" 3
assert "a retries reset step line starts the count again" '[ $rc = 0 ] && [ "$out" = "retry: correctness src/parser.py:40, try 1 of 3" ]'

for odd_key in 'correctness C:\path\new.py:3' 'design src/[a-z]*.py:1 (a.b)'; do
  run "$run_log" "$odd_key" 3; run "$run_log" "$odd_key" 3
  assert "F3: the key \"$odd_key\" counts itself, try 2" '[ $rc = 0 ] && [ "$out" = "retry: $odd_key, try 2 of 3" ]'
  run "$run_log" "$odd_key" 3
  assert "F3: the key \"$odd_key\" stops on the third try" '[ $rc = 1 ] && printf "%s\n" "$out" | grep_all -xF -- "stop: $odd_key reached the retry limit 3"'
done
run "$run_log" 'design src/a.py:1 (a.b)' 3
assert "F3: regex characters in a key match only themselves" '[ $rc = 0 ] && [ "$out" = "retry: design src/a.py:1 (a.b), try 1 of 3" ]'

run "$run_log" "x" 0
assert "a bad limit exits 2" '[ $rc = 2 ] && [[ "$err" == retry-count.sh:* ]]'
run "$run_log" "  " 3
assert "an empty key exits 2" '[ $rc = 2 ]'
run "$work_dir/none.md" "x" 3
assert "a missing run log exits 2" '[ $rc = 2 ]'
run "$run_log" "x"
assert "a missing argument exits 2" '[ $rc = 2 ]'

finish
