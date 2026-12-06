#!/usr/bin/env bash
# plannotator-theme.sh against the real plannotator binary, in a temp HOME and data dir.
# The theme file takes every color from themes/night-shift.json, so the Plannotator pages match the task page.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
theme_script="$repo_root/scripts/plannotator-theme.sh"
theme_file="$repo_root/themes/plannotator-night-shift.json"
page_theme="$repo_root/themes/night-shift.json"

real_plannotator="$(command -v plannotator)" || { echo "test_plannotator_theme: plannotator is not installed. Install it: curl -fsSL https://plannotator.ai/install.sh | bash" >&2; exit 1; }  # handled: names the fix and fails

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home" PLANNOTATOR_DATA_DIR="$work_dir/plannotator" WSTACK_PLANNOTATOR="$real_plannotator"
mkdir -p "$HOME" "$PLANNOTATOR_DATA_DIR"

run() {  # sets out and rc
  rc=0
  out="$(bash "$@" 2>&1)" || rc=$?
}

for half in light dark; do
  off_colors="$(jq -r --arg half "$half" --slurpfile page "$page_theme" \
    '($page[0].tokens[$half] | [.[]]) as $page_colors | .[$half] | to_entries[] | select(.value as $c | $page_colors | index($c) | not) | .key' "$theme_file")"
  assert "every $half color comes from night-shift.json" '[ -z "$off_colors" ]'
done

run "$theme_script" status
assert "status before install exits 4" '[ "$rc" -eq 4 ]'
assert "status before install prints the install line" 'printf "%s" "$out" | grep_all "plannotator-theme.sh\" install"'

run "$theme_script" install
assert "install exits 0" '[ "$rc" -eq 0 ]'
assert "install prints the undo" 'printf "%s" "$out" | grep_all "Undo: plannotator theme remove wstack-night-shift"'
assert "theme list shows the custom theme" '"$real_plannotator" theme list --json | jq -e ".custom | map(.id? // .) | index(\"wstack-night-shift\")" >/dev/null'

run "$theme_script" status
assert "status after install exits 0" '[ "$rc" -eq 0 ]'

run "$theme_script" bogus
assert "unknown subcommand exits 2" '[ "$rc" -eq 2 ]'

finish
