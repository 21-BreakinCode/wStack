#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$repo_root/tests/_assert.sh"
script="$repo_root/scripts/prune-jobs.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"
now="20261129-120000"

out="$(/bin/bash "$script" --now "$now")"
assert "no ~/.wstack exits 0 with no output" '[ -z "$out" ]'

jobs="$HOME/.wstack/jobs"; pauses="$HOME/.wstack/pauses"
mkdir -p "$jobs/a-20261101-000000.continued-20261114-000000" \
  "$jobs/a-20261101-000000.continued-20261116-130000" \
  "$jobs/a-20261029-000000" "$pauses" "$work_dir/outside"
printf x >"$jobs/a-20261029-000000/job.md"
printf x >"$pauses/a-20261101-000000.resumed-20261114-000000.md"
printf x >"$work_dir/outside/keep.txt"
ln -s "$work_dir/outside" "$jobs/b-20261101-000000.continued-20261101-000000"

out="$(/bin/bash "$script" --now "$now")"
assert "a continued job of 15 days is deleted" '[ ! -e "$jobs/a-20261101-000000.continued-20261114-000000" ]'
assert "deleted names the continued job" 'grep -qxF "deleted $jobs/a-20261101-000000.continued-20261114-000000" <<<"$out"'
assert "a continued job of 13 days stays" '[ -d "$jobs/a-20261101-000000.continued-20261116-130000" ]'
assert "a resumed note of 15 days is deleted" '[ ! -e "$pauses/a-20261101-000000.resumed-20261114-000000.md" ]'
assert "an open job of 31 days is listed, not deleted" '[ -d "$jobs/a-20261029-000000" ] && grep -qxF "stale $jobs/a-20261029-000000" <<<"$out"'
assert "a symlink is never followed" '[ -f "$work_dir/outside/keep.txt" ] && [ -L "$jobs/b-20261101-000000.continued-20261101-000000" ]'
rc=0; /bin/bash "$script" --now bad 2>/dev/null || rc=$?
assert "a bad --now exits 2" '[ "$rc" = 2 ]'
rc=0; /bin/bash "$script" --bogus 2>/dev/null || rc=$?
assert "an unknown argument exits 2" '[ "$rc" = 2 ]'
finish
