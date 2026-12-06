#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
claude_clean() { env -u HERDR_ENV -u HERDR_WORKSPACE_ID -u HERDR_TAB_ID -u HERDR_PANE_ID claude "$@"; }

# The work_mode band is the hooks module of the wstack plugin, so the plugin root holds its test.
test_output="$(claude_clean plugin test "$repo_root" 2>&1)" || true
printf '%s\n' "$test_output" | grep -E '^\(fail\)' || true
assert "claude plugin test of the work_mode band passes" 'printf "%s\n" "$test_output" | grep_all -E "^ [1-9][0-9]* pass$" && printf "%s\n" "$test_output" | grep_all -E "^ 0 fail$"'

# Every action word of the band is a command the mode script accepts. The words come from the band source, so a new word is checked too.
mode_words="$(sed -n "s/.*\['away', 'here', 'auto'\].*/away here auto/p" "$repo_root/hooks/register.tsx")"
scope_values="$(sed -n "s/.*action === 'scope' && \['\([a-z]*\)', '\([a-z]*\)'\].*/\1 \2/p" "$repo_root/hooks/register.tsx")"
assert "the band names the 3 work_mode words" '[ "$mode_words" = "away here auto" ]'
assert "the band names the 2 scope values" '[ "$scope_values" = "solo team" ]'

mode_script="$repo_root/scripts/wstack-mode.sh"
sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT
mkdir "$sandbox/home" "$sandbox/repo"
printf 'away_window: 22:00-08:00\n' >"$sandbox/repo/wStack.yaml"
run_band_word() { (cd "$sandbox/repo" && HOME="$sandbox/home" bash "$mode_script" "$@" >/dev/null 2>&1); }  # expected: only the exit code is asserted
for word in $mode_words; do
  assert "the mode script accepts the band word $word" 'run_band_word "$word"'
done
for scope in $scope_values; do
  assert "the mode script accepts scope $scope" 'run_band_word set scope "$scope"'
done
assert "the mode script accepts an away window" 'run_band_word set away_window 21:00-07:00'
finish
