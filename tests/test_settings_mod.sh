#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$repo_root/tests/_assert.sh"
mod_dir="$repo_root/mods/wstack-settings"
claude_clean() { env -u HERDR_ENV -u HERDR_WORKSPACE_ID -u HERDR_TAB_ID -u HERDR_PANE_ID claude "$@"; }

test_output="$(claude_clean plugin test "$mod_dir" 2>&1)" || true
printf '%s\n' "$test_output" | grep -E '^\(fail\)' || true
assert "claude plugin test of the settings mod passes" 'printf "%s\n" "$test_output" | grep -qE "^ [1-9][0-9]* pass$" && printf "%s\n" "$test_output" | grep -qE "^ 0 fail$"'
assert "claude plugin validate of the settings mod" 'claude_clean plugin validate "$mod_dir" >/dev/null 2>&1'

# A click sends one of the mod's CHOICES to settings_set, so every choice must be a value settings_set accepts.
choice_pairs="$(sed -n "s/^  \([a-z_]*\): \['\([a-z_]*\)', '\([a-z_]*\)'\],$/\1:\2 \1:\3/p" "$mod_dir/hooks/register.tsx")"
accepted_values="$(sed -n '/^settings_set()/,/^}/p' "$repo_root/scripts/lib/settings.sh" | grep -m1 'device:laptop|')"
assert "the mod has 6 choices" '[ "$(printf "%s\n" $choice_pairs | wc -l | tr -d " ")" = 6 ]'
for choice_pair in $choice_pairs; do
  assert "settings_set accepts the mod choice $choice_pair" '[[ "$accepted_values" == *"$choice_pair|"* || "$accepted_values" == *"$choice_pair)"* ]]'
done
finish
