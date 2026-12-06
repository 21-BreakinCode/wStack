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
mode_on() { (source "$repo_root/scripts/lib/modes.sh"; settings_dir="${2:-$repo}"; "$1"); }
lib() { (source "$repo_root/scripts/lib/settings.sh"; "$@"); }
mode_at() { WSTACK_CLOCK="$1" WSTACK_NOW="${2:-6000000}" lib mode_with_source "${3:-$repo}"; }  # <clock> [now epoch] [dir]

assert "no file: day" '[ "$(lib mode_with_source "$repo")" = "day no wStack.yaml" ]'
assert "no file: night and queue off" '! mode_on night_on && ! mode_on queue_on'

cp "$repo_root/templates/wStack.yaml" "$repo/wStack.yaml"
assert "default window crosses midnight: night at 22:00" '[ "$(mode_at "1 22 0")" = "night window 22:00-08:00" ]'
assert "default window: night at 07:59" '[ "$(mode_at "1 7 59")" = "night window 22:00-08:00" ]'
assert "default window: day at 08:00" '[ "$(mode_at "1 8 0")" = "day window 22:00-08:00" ]'
assert "default window: day at 21:59" '[ "$(mode_at "1 21 59")" = "day window 22:00-08:00" ]'
assert "default window: a clock without minutes reads :00" '[ "$(mode_at "1 22")" = "night window 22:00-08:00" ]'
assert "night_on and queue_on follow the window and the team audience" 'WSTACK_CLOCK="1 23 0" mode_on night_on && WSTACK_CLOCK="1 23 0" mode_on queue_on && ! WSTACK_CLOCK="1 12 0" mode_on night_on'

printf 'away_window: "01:00-05:00"  # small hours\n' >"$repo/wStack.yaml"
assert "window inside one day: night at 01:00, day at 05:00 and 00:59" '[ "$(mode_at "1 1 0")" = "night window 01:00-05:00" ] && [ "$(mode_at "1 5 0")" = "day window 01:00-05:00" ] && [ "$(mode_at "1 0 59")" = "day window 01:00-05:00" ]'
printf 'away_window: 25:00-26:00\n' >"$repo/wStack.yaml"
bad_window_err="$(WSTACK_CLOCK="1 23" lib mode_with_source "$repo" 2>&1 >/dev/null)"
assert "bad window warns and uses the default" '[ "$bad_window_err" = "settings: away_window: 25:00-26:00 is not HH:MM-HH:MM: uses 22:00-08:00" ] && [ "$(mode_at "1 23" 6000000 2>/dev/null)" = "night window 22:00-08:00" ]'  # expected: the warning has its own check

printf 'scope: solo\n' >"$repo/wStack.yaml"
assert "scope solo: away without queue" 'WSTACK_CLOCK="1 23" mode_on night_on && ! WSTACK_CLOCK="1 23" mode_on queue_on && [ "$(lib settings_audience "$repo")" = solo ]'
printf 'scope: everyone\n' >"$repo/wStack.yaml"
assert "scope invalid is team" '[ "$(lib settings_audience "$repo")" = team ]'
printf '# empty\n' >"$repo/wStack.yaml"
assert "scope default is team" '[ "$(lib settings_audience "$repo")" = team ]'

# a flip lasts until the next window edge: clock 23:30 flipped to here ends at 08:00, 510 minutes later
now_epoch=6000000  # a whole minute
assert "settings_now_epoch reads WSTACK_NOW" '[ "$(WSTACK_NOW=1234 lib settings_now_epoch)" = 1234 ]'
assert "next edge at 23:30 is 08:00" '[ "$(WSTACK_CLOCK="1 23 30" WSTACK_NOW=$now_epoch lib settings_next_edge_epoch "$repo")" = "$((now_epoch + 510 * 60))" ]'
assert "next edge at 10:00 is 22:00, 720 minutes" '[ "$(WSTACK_CLOCK="1 10 0" WSTACK_NOW=$now_epoch lib settings_next_edge_epoch "$repo")" = "$((now_epoch + 720 * 60))" ]'
assert "next edge at exactly 22:00 is 08:00, 600 minutes" '[ "$(WSTACK_CLOCK="1 22 0" WSTACK_NOW=$now_epoch lib settings_next_edge_epoch "$repo")" = "$((now_epoch + 600 * 60))" ]'
assert "next edge drops the seconds" '[ "$(WSTACK_CLOCK="1 23 30" WSTACK_NOW=$((now_epoch + 59)) lib settings_next_edge_epoch "$repo")" = "$((now_epoch + 510 * 60))" ]'
assert "last night start at 23:30 is 90 minutes ago" '[ "$(WSTACK_CLOCK="1 23 30" WSTACK_NOW=$now_epoch lib settings_last_night_start_epoch "$repo")" = "$((now_epoch - 90 * 60))" ]'
assert "last night start at 03:00 is 300 minutes ago" '[ "$(WSTACK_CLOCK="1 3 0" WSTACK_NOW=$now_epoch lib settings_last_night_start_epoch "$repo")" = "$((now_epoch - 300 * 60))" ]'
assert "last night start at exactly 22:00 is now" '[ "$(WSTACK_CLOCK="1 22 0" WSTACK_NOW=$now_epoch lib settings_last_night_start_epoch "$repo")" = "$now_epoch" ]'
flip_out="$(WSTACK_CLOCK="1 23 30" WSTACK_NOW=$now_epoch lib settings_flip "$repo/wStack.yaml" here)"
assert "flip here: prints nothing" '[ -z "$flip_out" ]'
assert "flip here: writes flip: here <epoch>" 'grep -qx "flip: here $((now_epoch + 510 * 60))" "$repo/wStack.yaml" && grep -qx "# empty" "$repo/wStack.yaml"'
assert "flip here: the mode is here (day inside) until the edge" '[ "$(mode_at "1 23 30" "$now_epoch")" = "day flip until 08:00" ]'
assert "flip away: replaces the flip line" 'WSTACK_CLOCK="1 23 30" WSTACK_NOW=$now_epoch lib settings_flip "$repo/wStack.yaml" away >/dev/null && [ "$(grep -c "^flip:" "$repo/wStack.yaml")" = 1 ] && [ "$(mode_at "1 23 30" "$now_epoch")" = "night flip until 08:00" ]'
assert "flip here at 10:00 runs until 22:00" 'WSTACK_CLOCK="1 10 0" WSTACK_NOW=$now_epoch lib settings_flip "$repo/wStack.yaml" here >/dev/null && [ "$(mode_at "1 10 0" "$now_epoch")" = "day flip until 22:00" ]'
assert "an expired flip is ignored" '[ "$(mode_at "1 23 30" "$((now_epoch + 720 * 60))")" = "night window 22:00-08:00" ]'
WSTACK_CLOCK="1 23 30" WSTACK_NOW=$now_epoch lib settings_flip "$repo/wStack.yaml" auto
assert "flip auto: removes the line, and the window counts again" '! grep -q "^flip:" "$repo/wStack.yaml" && grep -qx "# empty" "$repo/wStack.yaml" && [ "$(mode_at "1 23 30" "$now_epoch")" = "night window 22:00-08:00" ]'
assert "flip: a bad mode fails" '! lib settings_flip "$repo/wStack.yaml" sideways 2>/dev/null'  # expected: the failure is the check
printf 'flip: away soon\n' >"$repo/wStack.yaml"
assert "a bad flip line is ignored" '[ "$(mode_at "1 12 0" 6000000 2>/dev/null)" = "day window 22:00-08:00" ]'  # expected: the warning has its own check
assert "a bad flip line warns" '[[ "$(WSTACK_CLOCK="1 12" lib mode_with_source "$repo" 2>&1 >/dev/null)" == *"is not"* ]]'

# old keys never change the mode, and each prints its gone line
printf 'device: mobile\ndev_mode: only_local\ndecision: sleep\n' >"$repo/wStack.yaml"
assert "old keys: the mode follows the window only" '[ "$(mode_at "1 12 0")" = "day window 22:00-08:00" ] && ! WSTACK_CLOCK="1 12" mode_on night_on && ! WSTACK_CLOCK="1 12" mode_on queue_on'
assert "old keys: gone lines" '[ "$(lib settings_gone_keys "$repo")" = "$(printf "%s\n%s" "decision in wStack.yaml is gone since 0.27.0: delete the line, and use away_window: and /wstack:mode away|here|auto" "dev_mode in wStack.yaml is gone since 0.27.0: delete the line, and use scope:")" ]'
printf 'scope: solo\n' >"$repo/wStack.yaml"
assert "no old keys: no gone lines" '[ -z "$(lib settings_gone_keys "$repo")" ] && [ -z "$(lib settings_gone_keys "$work_dir")" ]'

# allow_risk_move: two valid, then a missing move:, an unknown move, a missing undo:
cat >"$repo/wStack.yaml" <<'YAML'
scope: team
allow_risk_move:
  - move: push-main
    undo: git revert <sha> && git push
    why: git keeps the history
  - move: deploy
    match: "argocd app sync|kubectl apply"
    undo: argocd app rollback <app>
    why: ArgoCD keeps every version
  - undo: nothing
  - move: format-disk
    undo: never
  - move: merge
    why: no undo given
away_window: 21:00-07:00
YAML
allow_err="$(lib allow_risk_moves "$repo" 2>&1 >/dev/null)"
assert "allow list: two valid entries, match unquoted" '[ "$(lib allow_risk_moves "$repo" 2>/dev/null)" = "$(printf "push-main\t\ndeploy\targocd app sync|kubectl apply")" ]'  # expected: the warnings have their own check
assert "allow list: invalid entries warn with their number" '[ "$allow_err" = "$(printf "settings: allow_risk_move entry 3: needs move:\nsettings: allow_risk_move entry 4: unknown move format-disk\nsettings: allow_risk_move entry 5: needs undo:")" ]'
assert "allow list: undo text by move" '[ "$(lib allow_risk_move_undo push-main "$repo")" = "git revert <sha> && git push" ] && [ "$(lib allow_risk_move_undo deploy "$repo")" = "argocd app rollback <app>" ] && [ -z "$(lib allow_risk_move_undo merge "$repo")" ]'
assert "allow list: a key after the block still reads" '[ "$(lib settings_window "$repo")" = 21:00-07:00 ]'
cat >"$repo/wStack.yaml" <<'YAML'
allow_risk_move:
  - move: push-main force-push
    undo: two names in one
  - move: deploy  # rollback with argocd
    match: "argocd app sync"
    undo: argocd app rollback <app>
YAML
whole_name_err="$(lib allow_risk_moves "$repo" 2>&1 >/dev/null)"
assert "allow list: two names in one move are rejected with the entry number" '[ "$whole_name_err" = "settings: allow_risk_move entry 1: unknown move push-main force-push" ]'
assert "allow list: an inline comment after move: is dropped" '[ "$(lib allow_risk_moves "$repo" 2>/dev/null)" = "$(printf "deploy\targocd app sync")" ]'  # expected: the warning has its own check
undo_err="$(lib allow_risk_move_undo deploy "$repo" 2>&1 >/dev/null)"
assert "allow list: the undo reader still warns on an invalid entry and prints the undo" '[ "$undo_err" = "$whole_name_err" ] && [ "$(lib allow_risk_move_undo deploy "$repo" 2>/dev/null)" = "argocd app rollback <app>" ]'  # expected: the warning is checked on the line above
cat >"$repo/wStack.yaml" <<'YAML'
allow_risk_move:
  - move: "deploy"
    match: "a #b"
    undo: rollback #123
  - move: merge  # comment
    match: x#y
    undo: "git revert" # note
YAML
assert "allow list: a quoted move reads, and # stays inside quoted and unquoted match" '[ "$(lib allow_risk_moves "$repo")" = "$(printf "deploy\ta #b\nmerge\tx#y")" ]'
assert "allow list: undo keeps # in an unquoted value, a quoted undo ends at its quote" '[ "$(lib allow_risk_move_undo deploy "$repo")" = "rollback #123" ] && [ "$(lib allow_risk_move_undo merge "$repo")" = "git revert" ]'
assert "allow list: no file, no entries" '[ -z "$(lib allow_risk_moves "$work_dir")" ]'

# settings_set takes scope and away_window only (and the old audience and night, written as the new keys)
printf '# scope: team\n' >"$work_dir/set.yaml"
(source "$repo_root/scripts/lib/settings.sh"; settings_set "$work_dir/set.yaml" scope solo; settings_set "$work_dir/set.yaml" away_window 20:00-06:30)
assert "set: scope uncomments the template line, away_window appends" '[ "$(cat "$work_dir/set.yaml")" = "$(printf "scope: solo\naway_window: 20:00-06:30")" ]'
for gone_key in decision dev_mode; do
  rc=0; gone_err="$(source "$repo_root/scripts/lib/settings.sh"; settings_set "$work_dir/set.yaml" "$gone_key" sleep 2>&1)" || rc=$?
  assert "set: $gone_key is refused with the gone wording" '[ "$rc" = 1 ] && [[ "$gone_err" == "settings: $gone_key in wStack.yaml is gone since 0.27.0"* ]]'
done
assert "set: a bad away_window value or scope is refused and changes nothing" '! lib settings_set "$work_dir/set.yaml" away_window 8-9 2>/dev/null && ! lib settings_set "$work_dir/set.yaml" scope all 2>/dev/null && [ "$(wc -l <"$work_dir/set.yaml" | tr -d " ")" = 2 ]'  # expected: the refusals are the check

# Retro P9: no real clock. A stub date logs the zone it gets, so a busy machine or a turning minute cannot fail these.
mkdir -p "$work_dir/stub-date"
printf '#!/bin/sh\nprintf "%%s\\n" "$TZ" >> "%s"\necho "0 1 09 05"\n' "$work_dir/date-zone.log" > "$work_dir/stub-date/date"
chmod +x "$work_dir/stub-date/date"
zone_of() {  # <WSTACK_TIMEZONE>: prints the zone that date got, after the clock line "1 9 5"
  : > "$work_dir/date-zone.log"
  clock="$(unset WSTACK_CLOCK; export WSTACK_TIMEZONE="$1" PATH="$work_dir/stub-date:$PATH"; source "$repo_root/scripts/lib/settings.sh"; settings_clock 2>/dev/null)"  # expected: the unknown-zone warning has its own assert
  [ "$clock" = "1 9 5" ] && cat "$work_dir/date-zone.log"
}
assert "P9: no WSTACK_TIMEZONE: the clock is UTC+8, with no real clock" '[ "$(zone_of "")" = UTC-8 ]'
assert "P9: WSTACK_TIMEZONE moves the clock, with no real clock" '[ "$(zone_of Asia/Kolkata)" = Asia/Kolkata ]'
assert "P9: an unknown zone warns and uses UTC+8, with no real clock" '[ "$(zone_of Nowhere/Fake)" = UTC-8 ] && (unset WSTACK_CLOCK; export WSTACK_TIMEZONE=Nowhere/Fake PATH="$work_dir/stub-date:$PATH"; source "$repo_root/scripts/lib/settings.sh"; settings_clock 2>&1 >/dev/null) | grep_all "WSTACK_TIMEZONE=Nowhere/Fake"'
assert "P9: a path is not a zone, with no real clock" '[ "$(zone_of ../../../etc/passwd)" = UTC-8 ]'
assert "P9: test_stack_report.sh and test_settings.sh hold no wall-clock or real-clock assert" \
  '! grep -nE "SECOND[S]|clock_matche[s]|date_i[n]" "$repo_root/tests/test_stack_report.sh" "$repo_root/tests/test_settings.sh"'

printf 'scope: solo\n' >"$repo/wStack.yaml"
worktree="$work_dir/a worktree"
git -C "$repo" worktree add -q -b feature "$worktree"
mkdir -p "$worktree/sub dir"
assert "a worktree finds the main file" '[ "$(lib settings_audience "$worktree/sub dir")" = solo ]'
printf 'scope: team\n' >"$worktree/wStack.yaml"
assert "the worktree file comes first" '[ "$(lib settings_audience "$worktree")" = team ]'
rm "$worktree/wStack.yaml"
printf 'away_window: 20:00-06:00\n' >"$repo/wStack.yaml"
assert "a worktree reads the window of the main file" '[ "$(lib settings_window "$worktree/sub dir")" = 20:00-06:00 ]'

status_out="$(cd "$repo" && bash "$repo_root/scripts/wstack-mode.sh" status)"
assert "status: settings path" 'grep -qxF "settings: $repo/wStack.yaml" <<<"$status_out"'
printf 'device: mobile\ndev_mode: only_local\n' >"$repo/wStack.yaml"
status_out="$(cd "$repo" && bash "$repo_root/scripts/wstack-mode.sh" status)"
assert "status: a device line gets the unused note and no row" 'grep -qx "note: device in wStack.yaml is unused since 0.26.3: delete that line" <<<"$status_out" && ! grep -q "^device:" <<<"$status_out"'
no_repo="$work_dir/plain"; mkdir -p "$no_repo"
status_out="$(cd "$no_repo" && bash "$repo_root/scripts/wstack-mode.sh" status)"
assert "status: no file" 'grep -qx "settings: none" <<<"$status_out" && grep -qx "work_mode: here (no wStack.yaml)" <<<"$status_out" && grep -qx "scope: team" <<<"$status_out" && ! grep -q "device" <<<"$status_out"'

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

# status prints guard and enforce: enforce is on only for an open task at night and the guard on.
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
assert "status enforce: off by day" '[ "$(enforce_line "$worktree" "$beta_session")" = "enforce: off" ]'
assert "status task: stays the last line" '[[ "$(mode_status "$worktree" "$beta_session" | tail -1)" == "task: "* ]]'
printf 'flip: away %s\n' "$(( $(date +%s) + 3600 ))" >"$repo/wStack.yaml"
assert "status enforce: on at night with a task" '[ "$(enforce_line "$worktree" "$beta_session")" = "enforce: on" ]'
assert "status enforce: off with no task" '[ "$(enforce_line "$worktree-2" "$other_session")" = "enforce: off" ]'
touch "$HOME/.wstack/guard-off"
assert "status enforce: off with the kill switch" '[ "$(enforce_line "$worktree" "$beta_session")" = "enforce: off" ] && grep -qx "guard: off" <<<"$(mode_status "$worktree" "$beta_session")"'
rm -f "$HOME/.wstack/guard-off"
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
assert "guard: away, scope team, queues a push" '[ "$(guard_decision "$repo" Bash "git push origin feature")" = deny ]'
assert "guard: the queued push is in the queue count" '[ "$(cd "$repo" && bash "$repo_root/scripts/wstack-mode.sh" status | sed -n "s/^queue: //p")" = 1 ]'
plain_repo="$work_dir/plain repo"; git init -q -b main "$plain_repo"
assert "guard: a project without the file is here: a push to main asks" '[ "$(guard_decision "$plain_repo" Bash "git push origin main")" = ask ]'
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
assert "judge: level 2 at night in a team project holds" '[ "$(record_judge)" = "hold level 2" ]'
assert "judge: lookup at night in a team project holds" '[ "$(bash "$repo_root/scripts/risk-record.sh" lookup --cwd "$repo" --command "gh pr create")" = hold ]'
printf 'flip: away %s\n' "$(( $(date +%s) + 3600 ))" >"$repo/wStack.yaml"
assert "guard: night denies a Write of the file" '[ "$(guard_decision "$repo" Write "" "$repo/wStack.yaml")" = deny ]'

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

# guard_reason prints the reason of a guard answer.
guard_reason() {  # <cwd> <command>
  jq -n --arg cmd "$2" --arg cwd "$1" '{tool_name:"Bash", tool_input:{command:$cmd}, cwd:$cwd}' \
    | bash "$repo_root/scripts/guard.sh" | jq -r '.hookSpecificOutput.permissionDecisionReason'
}

# Every guard question ends with what a yes does.
impact_of() {  # <cwd> <command>: the last line of the ask reason
  jq -n --arg cmd "$2" --arg cwd "$1" '{tool_name:"Bash", tool_input:{command:$cmd}, cwd:$cwd}' \
    | bash "$repo_root/scripts/guard.sh" | jq -r '.hookSpecificOutput.permissionDecisionReason' | tail -1
}
assert "impact: a merge cannot be undone" '[[ "$(impact_of "$plain_repo" "gh pr merge 7 --merge")" == "If you say yes: the step runs now and cannot be undone."* ]]'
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
printf 'scope: solo\n' >"$repo/wStack.yaml"
cached_read() { (source "$repo_root/scripts/lib/settings.sh"; settings_cache_init "$repo/sub" || exit 1; PATH="$work_dir/no-git:$PATH"; settings_file "$repo/sub"; settings_audience "$repo/sub"); }
assert "cache: a cached folder reads with no git" '[ "$(cached_read)" = "$(printf "%s\nsolo" "$repo/wStack.yaml")" ]'
assert "cache: another folder still asks git" '(source "$repo_root/scripts/lib/settings.sh"; settings_cache_init "$repo"; PATH="$work_dir/no-git:$PATH"; ! settings_file "$work_dir/no-git")'
cache_repo="$work_dir/cache repo"; git init -q -b main "$cache_repo"
assert "cache: no file is cached as none, and settings_init clears it" '(source "$repo_root/scripts/lib/settings.sh"; settings_cache_init "$cache_repo"; ! settings_file "$cache_repo" && settings_init "$cache_repo" >/dev/null && [ "$(settings_file "$cache_repo")" = "$cache_repo/wStack.yaml" ])'
finish
