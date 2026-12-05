#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
source "$repo_root/scripts/lib/task-dir.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
vault="$work_dir/My Vault"
mkdir -p "$vault/Tasks/2026-11-20-top" "$vault/Tasks/_archive/2026-W45/2026-11-01-old" \
  "$vault/Tasks/2026-11-02-both" "$vault/Tasks/_archive/2026-W45/2026-11-02-both"

assert "top-level task is found" '[ "$(task_dir_of "$vault" Tasks 2026-11-20-top)" = "$vault/Tasks/2026-11-20-top" ]'
assert "archived task is found" '[ "$(task_dir_of "$vault" Tasks 2026-11-01-old)" = "$vault/Tasks/_archive/2026-W45/2026-11-01-old" ]'
assert "top level wins over the archive" '[ "$(task_dir_of "$vault" Tasks 2026-11-02-both)" = "$vault/Tasks/2026-11-02-both" ]'
assert "a missing task returns 1 and prints nothing" '! task_dir_of "$vault" Tasks 2026-11-03-none && [ -z "$(task_dir_of "$vault" Tasks 2026-11-03-none || true)" ]'

longest_slug="a$(printf '%031d' 0)"
for good_id in 2026-11-20-top 2026-01-02-a 2026-11-24-svc-contract "2026-11-20-$longest_slug"; do
  assert "task_id_ok accepts $good_id" 'task_id_ok "$good_id"'
done
for bad_id in . .. a..b 2026-11-20-Top 2026-11-20-a/b 2026-11-20- 2026-1-20-top "2026-11-20-${longest_slug}x"; do
  assert "task_id_ok refuses $bad_id" '! task_id_ok "$bad_id"'
done
for good_slug in top a svc-contract "$longest_slug"; do
  assert "slug_ok accepts $good_slug" 'slug_ok "$good_slug"'
done
for bad_slug in "" .. 1abc Top a/b "${longest_slug}x"; do
  assert "slug_ok refuses '$bad_slug'" '! slug_ok "$bad_slug"'
done
assert "task_root_of gives the parent of a work folder" '[ "$(task_root_of "$vault/Tasks/2026-11-20-top/work")" = "$vault/Tasks/2026-11-20-top" ]'
assert "task_root_of gives an old task folder itself" '[ "$(task_root_of "$vault/Tasks/2026-11-20-top")" = "$vault/Tasks/2026-11-20-top" ]'
assert "work_dir_of then task_root_of gives back an old task folder" '[ "$(task_root_of "$(work_dir_of "$vault/Tasks/2026-11-20-top")")" = "$vault/Tasks/2026-11-20-top" ]'
assert "slug_of prints the part after the date" '[ "$(slug_of 2026-11-20-top)" = top ] && [ "$(slug_of 2026-11-24-svc-contract)" = svc-contract ] &&
  [ "$(slug_of 2026-01-02-a)" = a ] && [ "$(slug_of "2026-11-20-$longest_slug")" = "$longest_slug" ]'

# Skill blocks run in the user's shell. In zsh a glob with no match is an error, so test the helper there too.
if command -v zsh >/dev/null 2>&1; then
  in_zsh() {  # <task id>: the output of task_dir_of in zsh, then "rc=<return code>"
    zsh -c 'source "$1"; rc=0; task_dir_of "$2" Tasks "$3" || rc=$?; echo "rc=$rc"' zsh "$repo_root/scripts/lib/task-dir.sh" "$vault" "$1" 2>&1
  }
  assert "zsh: top-level task is found" '[ "$(in_zsh 2026-11-20-top)" = "$vault/Tasks/2026-11-20-top
rc=0" ]'
  assert "zsh: archived task is found" '[ "$(in_zsh 2026-11-01-old)" = "$vault/Tasks/_archive/2026-W45/2026-11-01-old
rc=0" ]'
  assert "zsh: a missing task returns 1, prints nothing, and the shell goes on" '[ "$(in_zsh 2026-11-03-none)" = "rc=1" ]'
  assert "zsh: task_id_ok, slug_ok, and slug_of give the bash results" '[ "$(zsh -c '"'"'source "$1"; task_id_ok 2026-11-20-top && ! task_id_ok .. && slug_ok top && ! slug_ok Top && slug_of 2026-11-20-top'"'"' zsh "$repo_root/scripts/lib/task-dir.sh" 2>&1)" = top ]'
else
  echo "  info: zsh not found, zsh cases not run"
fi
finish
