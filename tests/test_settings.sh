#!/usr/bin/env bash
# wStack.yaml: the settings reader, the modes, status, the guard, and the launch.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
source "$repo_root/scripts/lib/frontmatter.sh"
work_dir="$(cd "$(mktemp -d)" && pwd -P)"  # git prints /private/var for /var
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home dir"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export WSTACK_CLOCK="1 10"  # Monday 10:00 UTC+8

repo="$work_dir/my repo"
git init -q -b main "$repo"
git -C "$repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
setting() { (source "$repo_root/scripts/lib/settings.sh"; project_setting "$1" "${2:-$repo}"); }
mode_on() { (source "$repo_root/scripts/lib/modes.sh"; settings_dir="${2:-$repo}"; "$1"); }

assert "no file: nothing" '[ -z "$(setting dev_mode)" ] && [ -z "$(setting decision)" ]'
assert "no file: quiet off" '! mode_on quiet_on && ! mode_on away_on'

cp "$repo_root/templates/wStack.yaml" "$repo/wStack.yaml"
assert "template: Monday 10:00, and device is not a setting" '[ -z "$(setting device)" ] && [ "$(setting dev_mode)" = to_remote ] && [ "$(setting decision)" = interact ]'
assert "template: to_remote ends at 18:30" '[ "$(WSTACK_CLOCK="1 18 29" setting dev_mode)" = to_remote ] && [ "$(WSTACK_CLOCK="1 18 30" setting dev_mode)" = only_local ]'
assert "template: a clock without minutes reads :00" '[ "$(WSTACK_CLOCK="1 18" setting dev_mode)" = to_remote ] && [ "$(WSTACK_CLOCK="1 8" setting dev_mode)" = only_local ]'
assert "template: Saturday 10:00 is only_local" '[ "$(WSTACK_CLOCK="6 10" setting dev_mode)" = only_local ]'
assert "template: 23:00 is sleep" '[ "$(WSTACK_CLOCK="2 23" setting decision)" = sleep ]'
assert "template: 8:00 is sleep" '[ "$(WSTACK_CLOCK="2 8" setting decision)" = sleep ] && [ "$(WSTACK_CLOCK="2 9" setting decision)" = interact ]'
assert "default only_local turns quiet mode on" 'WSTACK_CLOCK="6 10" mode_on quiet_on'
assert "default sleep turns away mode on" 'WSTACK_CLOCK="3 2" mode_on away_on'

printf 'device: mobile\ndev_mode: "work"  # night shift\ndecision: sleep\n' >"$repo/wStack.yaml"
assert "set values: the old name work reads as to_remote" '[ "$(WSTACK_CLOCK="6 23" setting dev_mode)" = to_remote ] && [ "$(setting decision)" = sleep ]'
assert "set to_remote beats the night default" '! WSTACK_CLOCK="6 23" mode_on quiet_on'
mkdir -p "$HOME/.wstack"; touch "$HOME/.wstack/quiet"
assert "the quiet flag still wins" 'mode_on quiet_on'
rm "$HOME/.wstack/quiet"

printf 'device: tablet\ndev_mode: party\ndecision: maybe\n' >"$repo/wStack.yaml"
assert "invalid values count as the safe ones" '[ "$(setting dev_mode)" = only_local ] && [ "$(setting decision)" = interact ]'

clock_in() { (unset WSTACK_CLOCK; export WSTACK_TIMEZONE="$1"; source "$repo_root/scripts/lib/settings.sh"; settings_clock); }
date_in() { TZ="$1" date '+%u %H %M' | awk '{ print $1, $2 + 0, $3 + 0 }'; }
# clock_matches <WSTACK_TIMEZONE> <TZ>: a minute can turn between two reads, so a match with the read before or after passes
clock_matches() {
  local before clock after
  before="$(date_in "$2")"; clock="$(clock_in "$1" 2>/dev/null)"; after="$(date_in "$2")"  # expected: the unknown-zone warning has its own assert
  [ "$clock" = "$before" ] || [ "$clock" = "$after" ]
}
assert "no WSTACK_TIMEZONE: the clock is UTC+8" 'clock_matches "" UTC-8'
assert "WSTACK_TIMEZONE moves the clock" 'clock_matches Asia/Kolkata Asia/Kolkata && [ "$(clock_in Asia/Kolkata)" != "$(date_in UTC-8)" ]'
assert "an unknown zone warns and uses UTC+8" 'clock_matches Nowhere/Fake UTC-8 && clock_in Nowhere/Fake 2>&1 >/dev/null | grep_all "WSTACK_TIMEZONE=Nowhere/Fake"'
assert "a path is not a zone" 'clock_matches ../../../etc/passwd UTC-8'

printf 'dev_mode: only_local\n' >"$repo/wStack.yaml"
worktree="$work_dir/a worktree"
git -C "$repo" worktree add -q -b feature "$worktree"
mkdir -p "$worktree/sub dir"
assert "a worktree finds the main file" '[ "$(setting dev_mode "$worktree/sub dir")" = only_local ]'
printf 'dev_mode: to_remote\n' >"$worktree/wStack.yaml"
assert "the worktree file comes first" '[ "$(setting dev_mode "$worktree")" = to_remote ]'
rm "$worktree/wStack.yaml"

status_out="$(cd "$repo" && bash "$repo_root/scripts/wstack-mode.sh" status)"
assert "status: settings path" 'grep -qxF "settings: $repo/wStack.yaml" <<<"$status_out"'
assert "status: only_local from the file" 'grep -qx "quiet: on" <<<"$status_out" && grep -qx "dev_mode: only_local (wStack.yaml)" <<<"$status_out"'
printf 'dev_mode: quiet\n' >"$repo/wStack.yaml"
status_out="$(cd "$repo" && bash "$repo_root/scripts/wstack-mode.sh" status)"
assert "status: the old name quiet reads as only_local with a rename note" 'grep -qx "quiet: on" <<<"$status_out" && grep -qx "dev_mode: only_local (wStack.yaml, old name quiet: rename it)" <<<"$status_out"'
printf 'dev_mode: local_only\n' >"$repo/wStack.yaml"
status_out="$(cd "$repo" && bash "$repo_root/scripts/wstack-mode.sh" status)"
assert "status: the 0.16.0 name local_only reads as only_local with a rename note" 'grep -qx "quiet: on" <<<"$status_out" && grep -qx "dev_mode: only_local (wStack.yaml, old name local_only: rename it)" <<<"$status_out"'
printf 'dev_mode: work\n' >"$repo/wStack.yaml"
status_out="$(cd "$repo" && WSTACK_CLOCK="6 23" bash "$repo_root/scripts/wstack-mode.sh" status)"
assert "status: the old name work reads as to_remote with a rename note" 'grep -qx "quiet: off" <<<"$status_out" && grep -qx "dev_mode: to_remote (wStack.yaml, old name work: rename it)" <<<"$status_out"'
printf 'device: mobile\ndev_mode: only_local\n' >"$repo/wStack.yaml"
status_out="$(cd "$repo" && bash "$repo_root/scripts/wstack-mode.sh" status)"
assert "status: a device line gets the unused note and no row" 'grep -qx "note: device in wStack.yaml is unused since 0.26.3: delete that line" <<<"$status_out" && ! grep -q "^device:" <<<"$status_out"'
no_repo="$work_dir/plain"; mkdir -p "$no_repo"
status_out="$(cd "$no_repo" && bash "$repo_root/scripts/wstack-mode.sh" status)"
assert "status: no file" 'grep -qx "settings: none" <<<"$status_out" && grep -qx "dev_mode: not set" <<<"$status_out" && ! grep -q "device" <<<"$status_out"'

# status names the open task of the session: its session id in any folder, else the worktree that wStack made for it.
vault="$work_dir/vault"
write_spec() {  # <spec folder> <task_id> <status> <work_type> <workspace_cwd> <task_branch> <session id>
  mkdir -p "$1"
  printf -- '---\ntask_id: %s\nwork_type: %s\nstatus: %s\nworkspace_cwd: %s\ntask_branch: %s\nsession_ids: ["%s"]\n---\n' \
    "$2" "$4" "$3" "$5" "$6" "$7" >"$1/spec.md"
}
alpha_session=11111111-1111-4111-8111-111111111111 beta_session=22222222-2222-4222-8222-222222222222
gamma_session=33333333-3333-4333-8333-333333333333 delta_session=44444444-4444-4444-8444-444444444444
other_session=55555555-5555-4555-8555-555555555555
write_spec "$vault/Tasks/2026-12-01-alpha/work" 2026-12-01-alpha executing code "$worktree" feature "$alpha_session"
write_spec "$vault/Tasks/2026-12-02-beta/work" 2026-12-02-beta executing contract "$repo" "" "$beta_session"
write_spec "$vault/Tasks/2026-11-30-gamma/work" 2026-11-30-gamma delivered code "$worktree" feature "$gamma_session"
write_spec "$vault/Tasks/2026-11-29-delta" 2026-11-29-delta verifying thinking "$no_repo" "" "$delta_session"
mkdir -p "$worktree-2"
task_line() {  # <folder> <session id>: the task line of status, with the test vault
  (cd "$1" && WSTACK_VAULT_PATH="$vault" WSTACK_TASKS_DIR=Tasks CLAUDE_CODE_SESSION_ID="$2" bash "$repo_root/scripts/wstack-mode.sh" status | grep '^task: ')
}
assert "status task: a session id finds its task in a folder with no git" '[ "$(task_line "$no_repo" "$beta_session")" = "task: 2026-12-02-beta" ]'
assert "status task: the session id wins over the worktree folder" '[ "$(task_line "$worktree" "$beta_session")" = "task: 2026-12-02-beta" ]'
assert "status task: a new session in the wStack worktree finds its task" '[ "$(task_line "$worktree" "$other_session")" = "task: 2026-12-01-alpha" ]'
assert "status task: no session id, the worktree still counts" '[ "$(task_line "$worktree" "")" = "task: 2026-12-01-alpha" ]'
assert "status task: a subfolder of the worktree counts" '[ "$(task_line "$worktree/sub dir" "$other_session")" = "task: 2026-12-01-alpha" ]'
assert "status task: a sibling folder with a longer name does not count" '[ "$(task_line "$worktree-2" "$other_session")" = "task: none" ]'
assert "status task: a task with no task_branch does not claim its folder" '[ "$(task_line "$repo" "$other_session")" = "task: none" ]'
assert "status task: a delivered task does not show" '[ "$(task_line "$no_repo" "$gamma_session")" = "task: none" ]'
assert "status task: an old task folder with no work/ counts" '[ "$(task_line "$repo" "$delta_session")" = "task: 2026-11-29-delta" ]'
plugin_option_line="$(cd "$worktree" && CLAUDE_PLUGIN_OPTION_VAULT_PATH="$vault" CLAUDE_PLUGIN_OPTION_TASKS_DIR=Tasks CLAUDE_CODE_SESSION_ID="$beta_session" bash "$repo_root/scripts/wstack-mode.sh" status | grep '^task: ' || true)"
assert "status task: the plugin option names find the vault" '[ "$plugin_option_line" = "task: 2026-12-02-beta" ]'
env_wins_line="$(cd "$worktree" && WSTACK_VAULT_PATH="$vault" WSTACK_TASKS_DIR=Tasks CLAUDE_PLUGIN_OPTION_VAULT_PATH="$work_dir/no vault" bash "$repo_root/scripts/wstack-mode.sh" status | grep '^task: ' || true)"
assert "status task: WSTACK_VAULT_PATH wins over the plugin option" '[ "$env_wins_line" = "task: 2026-12-01-alpha" ]'
no_vault_line="$(cd "$worktree" && env -u WSTACK_VAULT_PATH -u CLAUDE_PLUGIN_OPTION_VAULT_PATH CLAUDE_CODE_SESSION_ID="$alpha_session" bash "$repo_root/scripts/wstack-mode.sh" status | grep '^task: ' || true)"
assert "status task: no vault prints none" '[ "$no_vault_line" = "task: none" ]'
write_spec "$vault/Tasks/2026-12-03-epsilon/work" 2026-12-03-epsilon executing code "" half-launched "$alpha_session-x"
assert "status task: a task_branch with an empty workspace_cwd claims no folder" '[ "$(task_line "$no_repo" "$other_session")" = "task: none" ]'

# status prints guard and enforce: enforce is on only for an open task with away or sleep on and the guard on.
mode_status() {  # <folder> <session id>: all of status, with the test vault
  (cd "$1" && WSTACK_VAULT_PATH="$vault" WSTACK_TASKS_DIR=Tasks CLAUDE_CODE_SESSION_ID="$2" bash "$repo_root/scripts/wstack-mode.sh" status)
}
enforce_line() { mode_status "$1" "$2" | grep '^enforce: ' || true; }
assert "status guard: on by default" 'grep -qx "guard: on" <<<"$(mode_status "$worktree" "$beta_session")"'
assert "status errors: 0 with no error log" 'grep -qx "errors: 0" <<<"$(mode_status "$worktree" "$beta_session")"'
( source "$repo_root/scripts/lib/error_log.sh"; wstack_log_error "same error"; wstack_log_error "same error"; wstack_log_error "other error" )
assert "error log: a repeat of the last line is written once" '[ "$(wc -l < "$HOME/.wstack/errors.log" | tr -d " ")" = 2 ]'
rm -f "$HOME/.wstack/errors.log"
mkdir -p "$HOME/.wstack"; printf 'a\nb\n' > "$HOME/.wstack/errors.log"
assert "status errors: counts the lines of the error log" 'grep -qx "errors: 2" <<<"$(mode_status "$worktree" "$beta_session")"'
rm -f "$HOME/.wstack/errors.log"
assert "status enforce: off without away or sleep" '[ "$(enforce_line "$worktree" "$beta_session")" = "enforce: off" ]'
assert "status task: stays the last line" '[[ "$(mode_status "$worktree" "$beta_session" | tail -1)" == "task: "* ]]'
mkdir -p "$HOME/.wstack"; touch "$HOME/.wstack/away"
assert "status enforce: on with the away flag and a task" '[ "$(enforce_line "$worktree" "$beta_session")" = "enforce: on" ]'
assert "status enforce: off with no task" '[ "$(enforce_line "$worktree-2" "$other_session")" = "enforce: off" ]'
touch "$HOME/.wstack/guard-off"
assert "status enforce: off with the kill switch" '[ "$(enforce_line "$worktree" "$beta_session")" = "enforce: off" ] && grep -qx "guard: off" <<<"$(mode_status "$worktree" "$beta_session")"'
rm -f "$HOME/.wstack/away" "$HOME/.wstack/guard-off"
assert "status task: an empty field prints nothing on stderr" '[ -z "$(cd "$no_repo" && WSTACK_VAULT_PATH="$vault" WSTACK_TASKS_DIR=Tasks bash "$repo_root/scripts/wstack-mode.sh" status 2>&1 >/dev/null)" ]'
zeta_session=66666666-6666-4666-8666-666666666666
write_spec "$vault/Workflow/Tasks/2026-12-03-zeta/work" 2026-12-03-zeta executing thinking "$no_repo" "" "$zeta_session"
default_dir_line="$(cd "$no_repo" && env -u WSTACK_TASKS_DIR -u CLAUDE_PLUGIN_OPTION_TASKS_DIR WSTACK_VAULT_PATH="$vault" CLAUDE_CODE_SESSION_ID="$zeta_session" bash "$repo_root/scripts/wstack-mode.sh" status | grep '^task: ' || true)"
assert "status task: the tasks folder defaults to Workflow/Tasks" '[ "$default_dir_line" = "task: 2026-12-03-zeta" ]'
missing_vault_line="$(cd "$no_repo" && WSTACK_VAULT_PATH="$work_dir/missing vault" CLAUDE_CODE_SESSION_ID="$zeta_session" bash "$repo_root/scripts/wstack-mode.sh" status | grep '^task: ' || true)"
assert "status task: a vault path that does not exist prints none" '[ "$missing_vault_line" = "task: none" ]'

# The guard reads the step's project and guards the file like a mode file.
guard_decision() {  # <cwd> <tool> <command> [<file_path>]
  local payload output
  payload="$(jq -n --arg tool "$2" --arg cmd "$3" --arg cwd "$1" --arg file "${4-}" \
    '{tool_name:$tool, tool_input:{command:$cmd}, cwd:$cwd} | if $file == "" then . else .tool_input.file_path = $file end')"
  output="$(printf '%s' "$payload" | bash "$repo_root/scripts/guard.sh")"
  if [ -z "$output" ]; then echo pass; else jq -r '.hookSpecificOutput.permissionDecision' <<<"$output"; fi
}
assert "guard: quiet project holds a push" '[ "$(guard_decision "$repo" Bash "git push origin feature")" = deny ]'
assert "guard: the held push is in the list" '[ "$(cd "$repo" && bash "$repo_root/scripts/wstack-mode.sh" status | sed -n "s/^held: //p")" = 1 ]'
plain_repo="$work_dir/plain repo"; git init -q -b main "$plain_repo"
assert "guard: a project without the file is not held" '[ "$(guard_decision "$plain_repo" Bash "git push origin main")" = ask ]'
assert "guard: Write of wStack.yaml asks" '[ "$(guard_decision "$no_repo" Write "" "$repo/wStack.yaml")" = ask ]'
assert "guard: Edit of WSTACK.YAML asks" '[ "$(guard_decision "$no_repo" Edit "" "$repo/WSTACK.YAML")" = ask ]'
assert "guard: a Bash write asks" '[ "$(guard_decision "$no_repo" Bash "echo dev_mode: to_remote > wStack.yaml")" = ask ]'
assert "guard: sed -i asks" '[ "$(guard_decision "$no_repo" Bash "sed -i s/quiet/work/ wStack.yaml")" = ask ]'
assert "guard: cp onto it asks" '[ "$(guard_decision "$no_repo" Bash "cp /tmp/x wStack.yaml")" = ask ]'
assert "guard: cat reads it" '[ "$(guard_decision "$no_repo" Bash "cat wStack.yaml 2>/dev/null")" = pass ]'
assert "guard: grep reads it" '[ "$(guard_decision "$no_repo" Bash "grep -n dev_mode wStack.yaml 2>&1 | head -3")" = pass ]'
assert "guard: ls finds it" '[ "$(guard_decision "$no_repo" Bash "ls /r/wStack.yaml && echo found >&2")" = pass ]'
record_judge() { bash "$repo_root/scripts/risk-record.sh" --source judge --cwd "$repo" --command "gh pr create" \
  --category "a pull request" --undo yes --reach others --undo-steps "gh pr close" --reason test; }
assert "judge: level 2 in a quiet project holds" '[ "$(record_judge)" = "hold level 2" ]'
assert "judge: lookup in a quiet project holds" '[ "$(bash "$repo_root/scripts/risk-record.sh" lookup --cwd "$repo" --command "gh pr create")" = hold ]'
printf 'decision: sleep\n' >"$repo/wStack.yaml"
assert "guard: sleep denies a Write of the file" '[ "$(guard_decision "$repo" Write "" "$repo/wStack.yaml")" = deny ]'

# wstack-mode.sh init writes the file once, and the guard lets it run.
init_repo="$work_dir/init repo"; git init -q -b main "$init_repo"
init_out="$(cd "$init_repo" && bash "$repo_root/scripts/wstack-mode.sh" init)"
assert "init: writes the template" '[ "$init_out" = "settings: $init_repo/wStack.yaml" ] && cmp -s "$repo_root/templates/wStack.yaml" "$init_repo/wStack.yaml"'
assert "init: git ignores it" 'git -C "$init_repo" check-ignore -q wStack.yaml'
printf 'dev_mode: to_remote\n' >"$init_repo/wStack.yaml"
(cd "$init_repo" && bash "$repo_root/scripts/wstack-mode.sh" init >/dev/null)
assert "init: keeps a user file" 'grep -qx "dev_mode: to_remote" "$init_repo/wStack.yaml"'
assert "init: outside a repository fails" '! (cd "$no_repo" && bash "$repo_root/scripts/wstack-mode.sh" init 2>/dev/null)'
assert "guard: init runs unasked" '[ "$(guard_decision "$plain_repo" Bash "bash /p/scripts/wstack-mode.sh init")" = pass ]'

# wstack-mode.sh set changes one key of the project file, and only the user runs it unasked.
set_repo="$work_dir/set repo"; git init -q -b main "$set_repo"
(cd "$set_repo" && bash "$repo_root/scripts/wstack-mode.sh" init >/dev/null)
set_out="$(cd "$set_repo" && bash "$repo_root/scripts/wstack-mode.sh" set dev_mode only_local)"
assert "set: prints the new value" '[ "$set_out" = "dev_mode: only_local (wStack.yaml)" ]'
assert "set: uncomments the template line" 'grep -qx "dev_mode: only_local" "$set_repo/wStack.yaml" && [ "$(grep -c "dev_mode:" "$set_repo/wStack.yaml")" -ge 1 ] && ! grep -q "^# dev_mode: [a-z_]*$" "$set_repo/wStack.yaml"'
(cd "$set_repo" && bash "$repo_root/scripts/wstack-mode.sh" set dev_mode to_remote >/dev/null)
assert "set: replaces a set value" 'grep -qx "dev_mode: to_remote" "$set_repo/wStack.yaml" && ! grep -qx "dev_mode: only_local" "$set_repo/wStack.yaml"'
set_out="$(cd "$set_repo" && bash "$repo_root/scripts/wstack-mode.sh" set dev_mode default)"
assert "set default: comments it out" '[ "$set_out" = "dev_mode: to_remote (default)" ] && ! grep -q "^dev_mode:" "$set_repo/wStack.yaml"'
rc=0; (cd "$set_repo" && bash "$repo_root/scripts/wstack-mode.sh" set dev_mode party 2>/dev/null) || rc=$?
assert "set: a bad value exits 2 and changes nothing" '[ "$rc" = 2 ] && ! grep -q "party" "$set_repo/wStack.yaml"'
rc=0; old_name_err="$(cd "$set_repo" && bash "$repo_root/scripts/wstack-mode.sh" set dev_mode work 2>&1 >/dev/null)" || rc=$?
assert "set: the old name work is refused and names to_remote" '[ "$rc" = 2 ] && [ "$old_name_err" = "settings: dev_mode work is now to_remote: set dev_mode to_remote" ] && ! grep -q "^dev_mode: work" "$set_repo/wStack.yaml"'
rc=0; old_name_err="$(cd "$set_repo" && bash "$repo_root/scripts/wstack-mode.sh" set dev_mode quiet 2>&1 >/dev/null)" || rc=$?
assert "set: the old name quiet is refused and names only_local" '[ "$rc" = 2 ] && [[ "$old_name_err" == *"set dev_mode only_local"* ]] && ! grep -q "^dev_mode: quiet" "$set_repo/wStack.yaml"'
rc=0; old_name_err="$(cd "$set_repo" && bash "$repo_root/scripts/wstack-mode.sh" set dev_mode local_only 2>&1 >/dev/null)" || rc=$?
assert "set: the 0.16.0 name local_only is refused and names only_local" '[ "$rc" = 2 ] && [ "$old_name_err" = "settings: dev_mode local_only is now only_local: set dev_mode only_local" ] && ! grep -q "^dev_mode: local_only" "$set_repo/wStack.yaml"'
printf 'decision: sleep\n' >"$work_dir/one-line.yaml"
(source "$repo_root/scripts/lib/settings.sh"; settings_set "$work_dir/one-line.yaml" dev_mode only_local)
assert "set: appends a missing key" '[ "$(cat "$work_dir/one-line.yaml")" = "$(printf "decision: sleep\ndev_mode: only_local")" ]'
rc=0; device_err="$(source "$repo_root/scripts/lib/settings.sh"; settings_set "$work_dir/one-line.yaml" device mobile 2>&1)" || rc=$?
assert "set: device is refused and says to delete the line" '[ "$rc" = 1 ] && [[ "$device_err" == *"delete the device line"* ]] && ! grep -q "^device:" "$work_dir/one-line.yaml"'
# set replaces the line that the reader reads, so a press on the settings band sticks on a hand-written line.
for hand_line in 'dev_mode: only_local  # my note' 'dev_mode: "only_local"' 'dev_mode:only_local' 'dev_mode:  only_local' 'dev_mode: remote-first'; do
  printf '# dev_mode: only_local\n%s\n' "$hand_line" >"$work_dir/hand.yaml"
  (source "$repo_root/scripts/lib/settings.sh"; settings_set "$work_dir/hand.yaml" dev_mode to_remote)
  assert "set: replaces the hand line '$hand_line'" '[ "$(source "$repo_root/scripts/lib/settings.sh"; settings_raw_value "$work_dir/hand.yaml" dev_mode)" = to_remote ] && [ "$(grep -c "^dev_mode:" "$work_dir/hand.yaml")" = 1 ] && grep -qx "# dev_mode: only_local" "$work_dir/hand.yaml"'
done
# Before 0.18.0, set could append a second key line. set drops the later ones, so default still brings the time default back.
printf 'dev_mode: only_local  # my note\ndev_mode: to_remote\n' >"$work_dir/twice.yaml"
(source "$repo_root/scripts/lib/settings.sh"; settings_set "$work_dir/twice.yaml" dev_mode default)
assert "set default: drops a second key line" '[ -z "$(source "$repo_root/scripts/lib/settings.sh"; settings_raw_value "$work_dir/twice.yaml" dev_mode)" ] && [ "$(grep -c "^dev_mode:" "$work_dir/twice.yaml")" = 0 ]'
rc=0; (cd "$no_repo" && bash "$repo_root/scripts/wstack-mode.sh" set dev_mode to_remote 2>/dev/null) || rc=$?
assert "set: no file exits 1" '[ "$rc" = 1 ]'
assert "guard: set from Claude asks" '[ "$(guard_decision "$plain_repo" Bash "bash /p/scripts/wstack-mode.sh set dev_mode to_remote")" = ask ]'

# A quiet hold names the override, and quiet off says when the schedule keeps quiet on.
guard_reason() {  # <cwd> <command>
  jq -n --arg cmd "$2" --arg cwd "$1" '{tool_name:"Bash", tool_input:{command:$cmd}, cwd:$cwd}' \
    | bash "$repo_root/scripts/guard.sh" | jq -r '.hookSpecificOutput.permissionDecisionReason'
}
override_repo="$work_dir/override repo"; git init -q -b main "$override_repo"
(cd "$override_repo" && bash "$repo_root/scripts/wstack-mode.sh" init >/dev/null)
hold_text="$(WSTACK_CLOCK="1 20" guard_reason "$override_repo" "git push origin main")"
assert "hold names the schedule source" '[[ "$hold_text" == *"dev_mode in wStack.yaml (default)"* ]]'
assert "hold names the override" '[[ "$hold_text" == *"/wstack-set dev_mode to_remote"* && "$hold_text" == *"approves wstack-mode.sh set dev_mode to_remote"* ]]'
quiet_off_text="$(cd "$override_repo" && WSTACK_CLOCK="1 20" bash "$repo_root/scripts/wstack-mode.sh" quiet off)"
assert "quiet off says the schedule keeps quiet on" '[[ "$quiet_off_text" == *"quiet is still on: dev_mode only_local (default)"* ]]'
(cd "$override_repo" && bash "$repo_root/scripts/wstack-mode.sh" set dev_mode to_remote >/dev/null)
assert "set dev_mode to_remote lets the push reach the normal ask" '[ "$(WSTACK_CLOCK="1 20" guard_decision "$override_repo" Bash "git push origin main")" = ask ]'
mkdir -p "$HOME/.wstack"; touch "$HOME/.wstack/quiet"
hold_text="$(guard_reason "$override_repo" "git push origin main")"
assert "a flag hold names quiet off" '[[ "$hold_text" == *"approves wstack-mode.sh quiet off"* ]]'
rm -f "$HOME/.wstack/quiet"

# Every guard question ends with what a yes does.
impact_of() {  # <cwd> <command>: the last line of the ask reason
  jq -n --arg cmd "$2" --arg cwd "$1" '{tool_name:"Bash", tool_input:{command:$cmd}, cwd:$cwd}' \
    | bash "$repo_root/scripts/guard.sh" | jq -r '.hookSpecificOutput.permissionDecisionReason' | tail -1
}
assert "impact: a merge cannot be undone" '[[ "$(impact_of "$plain_repo" "gh pr merge 7 --merge")" == "If you say yes: the step runs now and cannot be undone."* ]]'
assert "impact: a mode change stays local" '[[ "$(impact_of "$plain_repo" "bash /p/scripts/wstack-mode.sh set dev_mode to_remote")" == "If you say yes: wStack'"'"'s own settings or records on this computer change."* ]]'
assert "impact: one line per prompt" '[ "$(guard_reason "$plain_repo" "gh pr merge 7" | grep -c "^If you say yes:")" = 1 ]'

# ensure-exclude takes a pattern.
exclude_repo="$work_dir/exclude repo"; git init -q "$exclude_repo"
assert "exclude: added" '[ "$(bash "$repo_root/scripts/handover/ensure-exclude.sh" "$exclude_repo" /wStack.yaml)" = added ]'
assert "exclude: second run" '[ "$(bash "$repo_root/scripts/handover/ensure-exclude.sh" "$exclude_repo" /wStack.yaml)" = "already present" ]'
assert "exclude: git ignores it" 'touch "$exclude_repo/wStack.yaml" && git -C "$exclude_repo" check-ignore -q wStack.yaml'

# launch-task needs the file. A device line in it is left as it is and read by nothing.
export HERDR_CONFIG_PATH="$work_dir/herdr config.toml"
printf '[worktrees]\ndirectory = "%s/wt"\n' "$work_dir" >"$HERDR_CONFIG_PATH"
vault="$work_dir/my vault"; mkdir -p "$vault"
new_task() { bash "$repo_root/scripts/new-task-folder.sh" --vault "$vault" --tasks-dir T --slug "$1" --date 2026-11-30 --work-type code | tail -n 1; }
launch_repo="$work_dir/launch repo"
git init -q -b main "$launch_repo"
git -C "$launch_repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init

task_dir="$(new_task no-file)"
rc=0; launch_err="$(bash "$repo_root/scripts/launch-task.sh" --task-dir "$task_dir" --repo-path "$launch_repo" 2>&1 >/dev/null)" || rc=$?
assert "launch: no file stops with exit 7" '[ "$rc" = 7 ] && [[ "$launch_err" == *"run /wstack:align-contract"* ]]'
assert "launch: no file cancels the task" '[ "$(fm_get "$task_dir/spec.md" status)" = cancelled ] && [ -z "$(fm_get "$task_dir/spec.md" workspace_cwd)" ]'
assert "launch: no file writes no file" '[ ! -e "$launch_repo/wStack.yaml" ]'

(cd "$launch_repo" && bash "$repo_root/scripts/wstack-mode.sh" init >/dev/null)
task_dir="$(new_task first-run)"
bash "$repo_root/scripts/launch-task.sh" --task-dir "$task_dir" --repo-path "$launch_repo" >/dev/null
assert "launch: laptop writes no mobile key" '! grep -q "^mobile:" "$task_dir/spec.md"'

printf 'device: mobile\n' >"$launch_repo/wStack.yaml"
task_dir="$(new_task phone-run)"
bash "$repo_root/scripts/launch-task.sh" --task-dir "$task_dir" --repo-path "$launch_repo" >/dev/null
assert "launch: keeps a user file" 'grep -qx "device: mobile" "$launch_repo/wStack.yaml"'
assert "launch: device mobile writes no mobile key either" '! grep -q "^mobile:" "$task_dir/spec.md"'

# The value reader: quotes, a comment, spaces, and a CRLF line end drop. The first key line counts.
raw_file="$work_dir/raw.yaml"
printf 'device: "mobile" # phone\r\ndev_mode:  '"'"'only_local'"'"'\ndev_mode: to_remote\ndecision:' > "$raw_file"
raw() { (source "$repo_root/scripts/lib/settings.sh"; settings_raw_value "$raw_file" "$1"); }
assert "raw value: quotes, comment, and CRLF drop" '[ "$(raw device)" = mobile ]'
assert "raw value: the first key line counts" '[ "$(raw dev_mode)" = only_local ]'
assert "raw value: a last line with no new line reads" '[ -z "$(raw decision)" ] && [ "$(raw decision | wc -l | tr -d " ")" = 1 ]'
assert "raw value: an unset key prints nothing" '[ -z "$(raw nothing | od -c | head -c 1)" ]'
# settings_cache_init finds wStack.yaml once; later reads of the same folder start no git. settings_init clears it.
mkdir -p "$work_dir/no-git"; printf '#!/bin/sh\nexit 1\n' > "$work_dir/no-git/git"; chmod +x "$work_dir/no-git/git"
mkdir -p "$repo/sub"  # a subfolder: finding its wStack.yaml needs git, unless the cache holds it
printf 'dev_mode: only_local\n' >"$repo/wStack.yaml"
cached_read() { (source "$repo_root/scripts/lib/settings.sh"; settings_cache_init "$repo/sub" || exit 1; PATH="$work_dir/no-git:$PATH"; settings_file "$repo/sub"; project_setting dev_mode "$repo/sub"); }
assert "cache: a cached folder reads with no git" '[ "$(cached_read)" = "$(printf "%s\nonly_local" "$repo/wStack.yaml")" ]'
assert "cache: another folder still asks git" '(source "$repo_root/scripts/lib/settings.sh"; settings_cache_init "$repo"; PATH="$work_dir/no-git:$PATH"; ! settings_file "$work_dir/no-git")'
cache_repo="$work_dir/cache repo"; git init -q -b main "$cache_repo"
assert "cache: no file is cached as none, and settings_init clears it" '(source "$repo_root/scripts/lib/settings.sh"; settings_cache_init "$cache_repo"; ! settings_file "$cache_repo" && settings_init "$cache_repo" >/dev/null && [ "$(settings_file "$cache_repo")" = "$cache_repo/wStack.yaml" ])'
finish
