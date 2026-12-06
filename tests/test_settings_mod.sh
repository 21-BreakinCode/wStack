#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
claude_clean() { env -u HERDR_ENV -u HERDR_WORKSPACE_ID -u HERDR_TAB_ID -u HERDR_PANE_ID claude "$@"; }

# The settings band is the hooks module of the wstack plugin, so the plugin root holds its test.
test_output="$(claude_clean plugin test "$repo_root" 2>&1)" || true
printf '%s\n' "$test_output" | grep -E '^\(fail\)' || true
assert "claude plugin test of the settings band passes" 'printf "%s\n" "$test_output" | grep_all -E "^ [1-9][0-9]* pass$" && printf "%s\n" "$test_output" | grep_all -E "^ 0 fail$"'

# A click sends one of the band's CHOICES to settings_set, so every choice must be a value settings_set accepts.
choice_pairs="$(sed -n "s/^  \([a-z_]*\): \['\([a-z_]*\)', '\([a-z_]*\)'\],$/\1:\2 \1:\3/p" "$repo_root/hooks/register.tsx")"
accepted_values="$(sed -n '/^settings_set()/,/^}/p' "$repo_root/scripts/lib/settings.sh" | grep -m1 'dev_mode:to_remote|')"
assert "the band has 4 choices" '[ "$(printf "%s\n" $choice_pairs | wc -l | tr -d " ")" = 4 ]'
for choice_pair in $choice_pairs; do
  assert "settings_set accepts the band choice $choice_pair" '[[ "$accepted_values" == *"$choice_pair|"* || "$accepted_values" == *"$choice_pair)"* ]]'
done
finish
