#!/usr/bin/env bash
# One-part trials (0.29.0): trial_off <part> and trial_tasks <n> in the project settings, part_on, and the status line.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
unset WSTACK_VAULT_PATH CLAUDE_PLUGIN_OPTION_VAULT_PATH WSTACK_SETTINGS_DIR WSTACK_SETTINGS_FILE
export WSTACK_CLOCK="1 12 0"
mode_script="$repo_root/scripts/wstack-mode.sh"
repo="$work_dir/repo"; git init -q -b main "$repo"
settings="$repo/wStack.yaml"
run_mode() { (cd "$repo" && bash "$mode_script" "$@"); }
set_value() { (source "$repo_root/scripts/lib/settings.sh"; settings_set "$settings" "$@"); }  # <key> <value>
exit_of() { local code=0; "$@" >/dev/null 2>&1 || code=$?; echo "$code"; }  # handled: the exit code is the output
part_on_exit() { (source "$repo_root/scripts/lib/settings.sh"; part_on "$1" "$repo"); }  # <part id>

printf 'scope: team\n' >"$settings"

# No trial: every part is on, and status says none.
assert "no trial: part_on orientation-smoke is on" '[ "$(exit_of part_on_exit orientation-smoke)" = 0 ]'
assert "no trial: part_on reviewer is on" '[ "$(exit_of part_on_exit reviewer)" = 0 ]'
assert "part_on with an unknown id exits 2 and names the ids" '[ "$(exit_of part_on_exit linter)" = 2 ] && [[ "$(part_on_exit linter 2>&1 || true)" == *"use one of orientation-smoke reviewer"* ]]'
assert "status: trial_off none" 'run_mode status 2>&1 | grep_all -x "trial_off: none"'

# A valid trial.
assert "set trial_off reviewer writes the key" 'set_value trial_off reviewer && grep_all -x "trial_off: reviewer" "$settings"'
assert "set trial_tasks 3 writes the key" 'set_value trial_tasks 3 && grep_all -x "trial_tasks: 3" "$settings"'
assert "trial on: part_on reviewer is off" '[ "$(exit_of part_on_exit reviewer)" = 1 ]'
assert "trial on: part_on orientation-smoke stays on" '[ "$(exit_of part_on_exit orientation-smoke)" = 0 ]'
status_out="$(run_mode status 2>&1)"
printf '%s\n' "$status_out" | sed 's/^/  status | /'
assert "status: trial_off names the part and the count" 'grep_all -x "trial_off: reviewer (trial_tasks 3)" <<<"$status_out"'
assert "status: no error line for a valid trial" '! grep_all "^error:" <<<"$status_out"'
assert "the mode script set prints the value" '[ "$(run_mode set trial_tasks 4)" = "trial_tasks: 4" ]'

# Refusals: an unknown part, a second part, a bad count. The file stays the same.
before="$(cat "$settings")"
assert "set trial_off with an unknown part exits 1" '[ "$(exit_of set_value trial_off linter)" = 1 ] && [[ "$(set_value trial_off linter 2>&1 || true)" == *"is not a part id"* ]]'
assert "set trial_off with a second part exits 1 and names none" '[ "$(exit_of set_value trial_off orientation-smoke)" = 1 ] && [[ "$(set_value trial_off orientation-smoke 2>&1 || true)" == *"Run set trial_off none first"* ]]'
assert "set trial_off with the same part again is fine" '[ "$(exit_of set_value trial_off reviewer)" = 0 ]'
for bad_count in 0 -1 two 1.5 ""; do
  assert "set trial_tasks '$bad_count' exits 1" '[ "$(exit_of set_value trial_tasks "$bad_count")" = 1 ]'
done
assert "the mode script exits 2 on a refused set" '[ "$(exit_of run_mode set trial_off orientation-smoke)" = 2 ]'
assert "refused sets leave the file as it was" '[ "$(cat "$settings")" = "$before" ]'

# none ends the trial, and then another part can start.
assert "set trial_off none ends the trial" 'set_value trial_off none && [ "$(exit_of part_on_exit reviewer)" = 0 ] && run_mode status 2>&1 | grep_all -x "trial_off: none"'
assert "after none, a new part is allowed" 'set_value trial_off orientation-smoke && [ "$(exit_of part_on_exit orientation-smoke)" = 1 ] && [ "$(grep -c "^trial_off:" "$settings")" = 1 ]'

# Bad values written by hand: status shows error lines, and every part stays on.
printf 'scope: team\ntrial_off: linter\ntrial_tasks: many\n' >"$settings"
status_out="$(run_mode status 2>&1)"
assert "a bad trial_off is an error line and reads as none" 'grep_all -x "error: trial_off: linter is not a part id (orientation-smoke reviewer): no part is off" <<<"$status_out" && grep_all -x "trial_off: none" <<<"$status_out"'
assert "a bad trial_tasks is an error line" 'grep_all -x "error: trial_tasks: many is not a positive whole number: uses 5" <<<"$status_out"'
assert "a bad trial_off keeps every part on" '[ "$(exit_of part_on_exit reviewer)" = 0 ] && [ "$(exit_of part_on_exit orientation-smoke)" = 0 ]'
assert "a bad trial_off can be replaced by a part" 'set_value trial_off reviewer && grep_all -x "trial_off: reviewer" "$settings"'
printf 'trial_off: reviewer\n' >"$settings"
assert "no trial_tasks: status shows the default 5" 'run_mode status 2>&1 | grep_all -x "trial_off: reviewer (trial_tasks 5)"'

# No settings file: every part is on.
rm -f "$settings"
assert "no settings file: part_on is on" '[ "$(exit_of part_on_exit reviewer)" = 0 ]'

finish
