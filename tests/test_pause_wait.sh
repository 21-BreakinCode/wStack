#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
script="$repo_root/scripts/pause-wait.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"
mkdir -p "$HOME"

touch "$work_dir/a" "$work_dir/b"
rc=0; /bin/bash "$script" 5 "$work_dir/a" "$work_dir/b" >/dev/null || rc=$?
assert "files that exist exit 0 at once" '[ "$rc" -eq 0 ]'

( sleep 2; touch "$work_dir/late" ) &
rc=0; /bin/bash "$script" 10 "$work_dir/late" >/dev/null || rc=$?
wait
assert "a file made after 2 seconds exits 0" '[ "$rc" -eq 0 ]'

rc=0; out="$(/bin/bash "$script" 3 "$work_dir/a" "$work_dir/never" 2>/dev/null)" || rc=$?
assert "a file that never appears exits 1 after the limit and prints its path" '[ "$rc" -eq 1 ] && [ "$out" = "$work_dir/never" ]'

rc=0; /bin/bash "$script" abc "$work_dir/a" >/dev/null 2>&1 || rc=$?
assert "a bad seconds value exits 2" '[ "$rc" -eq 2 ]'
rc=0; /bin/bash "$script" 0 "$work_dir/a" >/dev/null 2>&1 || rc=$?
assert "zero seconds exits 2" '[ "$rc" -eq 2 ]'
rc=0; /bin/bash "$script" 5 >/dev/null 2>&1 || rc=$?
assert "no file exits 2" '[ "$rc" -eq 2 ]'
finish
