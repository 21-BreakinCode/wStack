#!/usr/bin/env bash
# The 0.29.0 rename: night|day is work_mode away|here, the night key is away_window, and audience me|team is scope solo|team.
# The old keys, values, and mode words work for one release, and each one prints a rename warning.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
unset WSTACK_VAULT_PATH CLAUDE_PLUGIN_OPTION_VAULT_PATH WSTACK_SETTINGS_DIR WSTACK_SETTINGS_FILE
mode_script="$repo_root/scripts/wstack-mode.sh"
repo="$work_dir/repo"; git init -q -b main "$repo"
settings="$repo/wStack.yaml"
export WSTACK_CLOCK="1 23 30"  # inside the default window 22:00-08:00
run_mode() { (cd "$repo" && bash "$mode_script" "$@"); }  # <args>: stdout and stderr of the mode script in the repository
set_value() { (source "$repo_root/scripts/lib/settings.sh"; settings_set "$settings" "$@"); }  # <key> <value>

# An old project file: the old keys and the old value me.
printf 'audience: me\nnight: 22:00-08:00\n' >"$settings"
status_out="$(run_mode status 2>&1)"
printf '%s\n' "$status_out" | sed 's/^/  status | /'
assert "old file: work_mode line in the new words" 'grep -qx "work_mode: away (window 22:00-08:00)" <<<"$status_out"'
assert "old file: scope line reads me as solo" 'grep -qx "scope: solo" <<<"$status_out"'
assert "old file: no old status lines" '! grep -q "^mode:" <<<"$status_out" && ! grep -q "^audience:" <<<"$status_out"'
assert "old file: audience rename warning" 'grep -qxF "note: wstack: audience is renamed to scope (solo|team)" <<<"$status_out"'
assert "old file: night rename warning" 'grep -qxF "note: wstack: night is renamed to away_window (HH:MM-HH:MM)" <<<"$status_out"'
assert "old file: me rename warning" 'grep -qxF "note: wstack: me is renamed to solo (scope: solo)" <<<"$status_out"'
assert "old file: away with no task does not enforce" 'grep -qx "enforce: off" <<<"$status_out"'

# A new project file: no rename warning.
printf 'scope: team\naway_window: 21:00-07:00\n' >"$settings"
status_out="$(run_mode status 2>&1)"
assert "new file: new lines and no rename warning" 'grep -qx "work_mode: away (window 21:00-07:00)" <<<"$status_out" && grep -qx "scope: team" <<<"$status_out" && ! grep -q "renamed" <<<"$status_out"'
printf 'scope: me\n' >"$settings"
status_out="$(run_mode status 2>&1)"
assert "new key, old value me: reads solo and warns once" 'grep -qx "scope: solo" <<<"$status_out" && [ "$(grep -c renamed <<<"$status_out")" = 1 ]'
printf 'scope: everyone\n' >"$settings"
status_out="$(run_mode status 2>&1)"
assert "a bad scope value is an error line and uses team" 'grep -qx "scope: team" <<<"$status_out" && grep -qxF "error: scope: everyone is not solo or team: uses team" <<<"$status_out"'

# The old mode words flip the mode with a rename warning. The flip line uses the new word.
printf 'scope: team\n' >"$settings"
flip_status=0; WSTACK_CLOCK="1 12 0" run_mode night >"$work_dir/out" 2>"$work_dir/err" || flip_status=$?  # handled: the exit code is asserted below
cat "$work_dir/out" "$work_dir/err" | sed 's/^/  night | /'
assert "old word night: exits 0 and warns" '[ "$flip_status" = 0 ] && grep -qxF "wstack: night is renamed to away (/wstack:mode away|here|auto)" "$work_dir/err"'
assert "old word night: flips to away until 22:00" 'grep -qx "work_mode: away (flip until 22:00)" "$work_dir/out" && grep -q "^flip: away [0-9]*$" "$settings"'
run_mode day >"$work_dir/out" 2>"$work_dir/err"
assert "old word day: warns and flips to here" 'grep -qxF "wstack: day is renamed to here (/wstack:mode away|here|auto)" "$work_dir/err" && grep -qx "work_mode: here (flip until 08:00)" "$work_dir/out" && grep -q "^flip: here [0-9]*$" "$settings"'
run_mode away >"$work_dir/out" 2>"$work_dir/err"
assert "new word away: no warning" '[ ! -s "$work_dir/err" ] && grep -qx "work_mode: away (flip until 08:00)" "$work_dir/out"'
printf 'flip: night %s\n' "$(( $(date +%s) + 3600 ))" >"$settings"
assert "an old flip line reads as away" 'WSTACK_CLOCK="1 12 0" run_mode status 2>&1 | grep_all -x "work_mode: away (flip until 13:00)"'
assert "quiet stays gone" '! run_mode quiet 2>/dev/null'  # expected: the refusal is the check

# settings_set writes only the new keys: a new key over an old key replaces that line, and drops every later line of either name.
printf '# head\naudience: me\nnight: 22:00-08:00\naudience: team\n' >"$settings"
set_value scope team
set_value away_window 20:00-06:00
assert "set over old keys: only the new keys remain, in place" '[ "$(cat "$settings")" = "$(printf "# head\nscope: team\naway_window: 20:00-06:00")" ]'
printf 'scope: solo\naudience: team\n' >"$settings"
set_value scope team
assert "set with both names: one scope line" '[ "$(cat "$settings")" = "scope: team" ]'
printf 'audience: team\n' >"$settings"
set_err="$(set_value audience me 2>&1)"
assert "set with the old key and value: writes scope solo and warns" '[ "$(cat "$settings")" = "scope: solo" ] && grep -qF "audience is renamed to scope" <<<"$set_err" && grep -qF "me is renamed to solo" <<<"$set_err"'
set_err="$(set_value night 21:00-07:00 2>&1)"
assert "set with the old night key: writes away_window" 'grep -qx "away_window: 21:00-07:00" "$settings" && ! grep -q "^night:" "$settings" && grep -qF "night is renamed to away_window" <<<"$set_err"'
assert "set refuses a bad scope value" '! set_value scope me-too 2>/dev/null && ! set_value away_window 8-9 2>/dev/null'  # expected: the refusals are the check
set_out="$(run_mode set scope solo 2>&1)"
assert "the mode script set prints the written line" '[ "$set_out" = "scope: solo" ]'

finish
