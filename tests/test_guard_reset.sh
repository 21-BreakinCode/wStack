#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
source "$repo_root/tests/lib/guard_fixture.sh"

# Change 3: the reset to last_good_commit runs on the task branch with no guard prompt. No guard rule names reset, so
# the guard gives it no risk reason, and the risk judge never sees it, by day or at night, with either audience.
reset_command="git reset --hard 0123456789abcdef0123456789abcdef01234567"
for mode in day night; do
  for audience in me team; do
    set_mode "$mode" "$audience"
    contract_lines_before="$(jq length "$risk_contract" 2>/dev/null || echo 0)"  # expected: no contract yet counts 0
    run_guard Bash "$reset_command"
    contract_lines_after="$(jq length "$risk_contract" 2>/dev/null || echo 0)"  # expected: no contract yet counts 0
    assert "$mode, audience $audience: the reset gets no risk reason (pass)" '[ "$decision" = pass ] && [ -z "$reason" ]'
    assert "$mode, audience $audience: the reset adds no queue, night, or judge entry" \
      '[ "$contract_lines_after" = "$contract_lines_before" ]'
    # Control: the same setup does judge a step that a rule names, so the pass above is not a dead mode.
    run_guard Bash "git push --force origin wstack/feature"
    assert "$mode, audience $audience: control, a force push gets a risk reason" '[ "$decision" != pass ]'
  done
done
clear_mode
run_guard Bash "$reset_command"
assert "no settings file: the reset passes" '[ "$decision" = pass ]'

finish
