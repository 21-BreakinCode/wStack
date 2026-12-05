#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
script="$repo_root/scripts/list-pause-notes.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"
pauses="$HOME/.wstack/pauses"

assert "no pauses folder prints nothing" '[ -z "$(/bin/bash "$script" /w/app)" ]'
mkdir -p "$pauses"
printf -- '- folder: /w/app\n' >"$pauses/app-20261122-090000.md"
printf -- '- folder: /w/app\n' >"$pauses/app-20261122-180000.md"
printf -- '- folder: /w/app\n' >"$pauses/app-20261121-230000.md.resumed-20261122-100000.md"
printf -- '- folder: /w/other\n' >"$pauses/other-20261123-100000.md"
printf -- '- folder: /w/app\n' >"$pauses/app-notes.md"
printf -- '- folder: /w/app2\n' >"$pauses/app2-20261124-100000.md"
printf -- '- folder: /w/my app\n' >"$pauses/my app-20261124-110000.md"
out="$(/bin/bash "$script" /w/app)"
assert "two notes listed" '[ "$(wc -l <<<"$out" | tr -d " ")" = 2 ]'
assert "newest first" '[ "$(sed -n 1p <<<"$out")" = "$pauses/app-20261122-180000.md" ]'
assert "older second" '[ "$(sed -n 2p <<<"$out")" = "$pauses/app-20261122-090000.md" ]'
assert "other folder excluded" '! grep -q other <<<"$out"'
assert "prefix folder app2 is not listed for app" '! grep -q app2 <<<"$out"'
assert "folder with a space is found" '[ "$(/bin/bash "$script" "/w/my app")" = "$pauses/my app-20261124-110000.md" ]'
assert "app2 lists only its own note" '[ "$(/bin/bash "$script" /w/app2)" = "$pauses/app2-20261124-100000.md" ]'
rc=0; /bin/bash "$script" relative 2>/dev/null || rc=$?
assert "relative folder rejected" '[ "$rc" = 2 ]'

jobs="$HOME/.wstack/jobs"
mkdir -p "$jobs/my repo-20261129-100000" "$jobs/my repo-20261129-100000.continued-20261129-110000" "$jobs/other-20261129-100000"
printf -- '- folder: /tmp/x/my repo\n' >"$jobs/my repo-20261129-100000/job.md"
printf -- '- folder: /tmp/x/my repo\n' >"$pauses/my repo-20261128-100000.md"
printf -- '- folder: /tmp/x/my repo\n' >"$jobs/my repo-20261129-100000.continued-20261129-110000/job.md"
printf -- '- folder: /tmp/x/other\n' >"$jobs/other-20261129-100000/job.md"
out="$(/bin/bash "$script" "/tmp/x/my repo")"
assert "jobs and old notes of the folder list newest first" '[ "$out" = "$jobs/my repo-20261129-100000/job.md
$pauses/my repo-20261128-100000.md" ]'
assert "a continued job is skipped" '! grep -q continued <<<"$out"'
assert "a job of another folder is skipped" '! grep -q other <<<"$out"'
finish
