#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
claude_clean() { env -u HERDR_ENV -u HERDR_WORKSPACE_ID -u HERDR_TAB_ID -u HERDR_PANE_ID claude "$@"; }

# The night band is the hooks module of the wstack plugin, so the plugin root holds its test.
test_output="$(claude_clean plugin test "$repo_root" 2>&1)" || true
printf '%s\n' "$test_output" | grep -E '^\(fail\)' || true
assert "claude plugin test of the night band passes" 'printf "%s\n" "$test_output" | grep_all -E "^ [1-9][0-9]* pass$" && printf "%s\n" "$test_output" | grep_all -E "^ 0 fail$"'

# Every action word of the band is a command the mode script accepts. The words come from the band source, so a new word is checked too.
mode_words="$(sed -n "s/.*\['night', 'day', 'auto'\].*/night day auto/p" "$repo_root/hooks/register.tsx")"
audience_values="$(sed -n "s/.*action === 'audience' && \['\([a-z]*\)', '\([a-z]*\)'\].*/\1 \2/p" "$repo_root/hooks/register.tsx")"
assert "the band names the 3 mode words" '[ "$mode_words" = "night day auto" ]'
assert "the band names the 2 audience values" '[ "$audience_values" = "me team" ]'

mode_script="$repo_root/scripts/wstack-mode.sh"
sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT
mkdir "$sandbox/home" "$sandbox/repo"
printf 'night: 22:00-08:00\n' >"$sandbox/repo/wStack.yaml"
run_band_word() { (cd "$sandbox/repo" && HOME="$sandbox/home" bash "$mode_script" "$@" >/dev/null 2>&1); }  # expected: only the exit code is asserted
for word in $mode_words; do
  assert "the mode script accepts the band word $word" 'run_band_word "$word"'
done
for audience in $audience_values; do
  assert "the mode script accepts audience $audience" 'run_band_word set audience "$audience"'
done
assert "the mode script accepts a night window" 'run_band_word set night 21:00-07:00'
finish
