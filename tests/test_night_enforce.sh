#!/usr/bin/env bash
# Night enforcement: the guard denies AskUserQuestion, and the Stop hook blocks a reply that ends with a question,
# only in a session with an open wStack task at night in its repository.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home dir"; mkdir -p "$HOME/.wstack"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export WSTACK_VAULT_PATH="$work_dir/vault" WSTACK_TASKS_DIR=Tasks
unset CLAUDE_CODE_SESSION_ID CLAUDE_PLUGIN_OPTION_VAULT_PATH

repo="$work_dir/my repo"
git init -q -b main "$repo"
printf 'away_window: 22:00-08:00\n' >"$repo/wStack.yaml"
night_clock="1 23 30" day_clock="1 12 0"
export WSTACK_CLOCK="$night_clock"
spec="$WSTACK_VAULT_PATH/Tasks/2026-12-05-alpha/work/spec.md"
mkdir -p "$(dirname "$spec")"
write_spec() {  # <status>
  printf -- '---\ntask_id: 2026-12-05-alpha\nwork_type: code\nstatus: %s\nworkspace_cwd: %s\ntask_branch:\nsession_ids: ["s-task"]\n---\n' \
    "$1" "$repo" >"$spec"
}
write_spec executing

ask_decision() {  # <session id>: the guard decision for an AskUserQuestion call in the repo, or "pass"
  local output
  output="$(jq -n --arg cwd "$repo" --arg sid "$1" \
    '{tool_name:"AskUserQuestion", tool_input:{questions:[]}, cwd:$cwd, session_id:$sid}' | bash "$repo_root/scripts/guard.sh")"
  if [ -z "$output" ]; then echo pass; else printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecision'; fi
}
ask_reason() {
  jq -n --arg cwd "$repo" --arg sid "$1" '{tool_name:"AskUserQuestion", tool_input:{}, cwd:$cwd, session_id:$sid}' \
    | bash "$repo_root/scripts/guard.sh" | jq -r '.hookSpecificOutput.permissionDecisionReason'
}

night_ask_text="wStack work_mode away is on for task 2026-12-05-alpha: do not ask the user. Pick the option by \"away\" in skills/start-task/references/decisions.md, and append a row to away-decisions.md. To lift this for this repository, the user presses the work_mode in the band, or types: ! bash \"$repo_root/scripts/wstack-mode.sh\" here"
assert "AskUserQuestion in a task session at night is denied" '[ "$(ask_decision s-task)" = deny ]'
assert "the deny reason is the away text" '[ "$(ask_reason s-task)" = "$night_ask_text" ]'
assert "AskUserQuestion in another session passes" '[ "$(ask_decision s-other)" = pass ]'
touch "$HOME/.wstack/guard-off"
assert "AskUserQuestion with the kill switch passes" '[ "$(ask_decision s-task)" = pass ]'
rm -f "$HOME/.wstack/guard-off"
assert "AskUserQuestion by day passes" '[ "$(WSTACK_CLOCK="$day_clock" ask_decision s-task)" = pass ]'
assert "hooks.json routes AskUserQuestion to the guard" \
  '[ "$(jq -r '"'"'.hooks.PreToolUse[] | select(.matcher == "AskUserQuestion") | .hooks[0].command'"'"' "$repo_root/hooks/hooks.json")" = "bash \"\${CLAUDE_PLUGIN_ROOT}/scripts/guard.sh\"" ]'

# The Stop hook: ends_with_ask finds a reply that waits for the user.
asks() {  # <message>: "yes" or "no"
  python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); from sleep_stop import ends_with_ask; print("yes" if ends_with_ask(sys.argv[2]) else "no")' \
    "$repo_root/scripts" "$1"
}
assert "ends_with_ask: a plain question" '[ "$(asks "Done with the tests. Which one do you want?")" = yes ]'
assert "ends_with_ask: a bold question" '[ "$(asks "**Which path do we take?**")" = yes ]'
assert "ends_with_ask: an offer to merge" '[ "$(asks "Shall I go ahead and merge the branch")" = yes ]'
assert "ends_with_ask: let me know" '[ "$(asks "Let me know if you want the diff.")" = yes ]'
assert "ends_with_ask: a Chinese question mark" '[ "$(asks "要不要我先跑測試？")" = yes ]'
assert "ends_with_ask: a Chinese question word" '[ "$(asks "這樣可以嗎")" = yes ]'
assert "ends_with_ask: a report is not a question" '[ "$(asks "Done. Tests pass.")" = no ]'
assert "ends_with_ask: an early question with 4 result lines after it" \
  '[ "$(asks "$(printf "Why did it fail?\nThe lock was busy.\nI waited.\nThe retry passed.\nThe suite is green.")")" = no ]'
assert "ends_with_ask: 需要我們 is a report" '[ "$(asks "這次不需要我們改 API。")" = no ]'
assert "ends_with_ask: 主要我 is a report" '[ "$(asks "主要我改了 guard.sh。")" = no ]'
assert "ends_with_ask: an offer phrase above the last line" '[ "$(asks "$(printf "The old text said let me know.\nAll tests pass.")")" = no ]'
assert "ends_with_ask: a heading that ends with ?" '[ "$(asks "$(printf "Fixed it.\n## What changed?")")" = no ]'
assert "ends_with_ask: a question in full-width brackets" '[ "$(asks "完成（要繼續嗎？）")" = yes ]'
assert "ends_with_ask: 要我 at the start of a clause" '[ "$(asks "測試都過了，要我直接合併")" = yes ]'
assert "ends_with_ask: a question inside a closing code block" '[ "$(asks "$(printf "Ran it:\n\`\`\`\nok?\n\`\`\`")")" = no ]'

stop_output() {  # <session id> [<stop_hook_active>] [<message>]: what the Stop hook prints
  jq -n --arg cwd "$repo" --arg sid "$1" --argjson active "${2:-false}" --arg msg "${3:-Which option do you want?}" \
    '{hook_event_name:"Stop", session_id:$sid, cwd:$cwd, stop_hook_active:$active, last_assistant_message:$msg}' \
    | python3 "$repo_root/scripts/sleep_stop.py"
}
assert "Stop: a question in a task session at night is blocked" '[ "$(stop_output s-task | jq -r .decision)" = block ]'
assert "Stop: the block reason names the task" '[[ "$(stop_output s-task | jq -r .reason)" == *2026-12-05-alpha* ]]'
assert "Stop: a report in a task session at night passes" '[ -z "$(stop_output s-task false "All tests pass.")" ]'
assert "Stop: stop_hook_active passes" '[ -z "$(stop_output s-task true)" ]'
assert "Stop: another session passes" '[ -z "$(stop_output s-other)" ]'
for running_status in drafting verifying; do
  write_spec "$running_status"
  assert "Stop: status $running_status is blocked" '[ "$(stop_output s-task | jq -r .decision)" = block ]'
done
for waiting_status in awaiting-approval waiting-user awaiting-ship awaiting-deliver-approval in-review; do
  write_spec "$waiting_status"
  assert "Stop: status $waiting_status passes" '[ -z "$(stop_output s-task)" ]'
done
write_spec executing
assert "Stop: by day passes" '[ -z "$(WSTACK_CLOCK="$day_clock" stop_output s-task)" ]'
assert "Stop: the block reason says away, and names away-decisions.md" '[[ "$(stop_output s-task | jq -r .reason)" == "wStack work_mode away is on for task "*away-decisions.md* ]] && ! stop_output s-task | grep_all -i -E "sleep|night|interact"'
bad_output="$(printf 'not json' | python3 "$repo_root/scripts/sleep_stop.py")" && bad_exit=0 || bad_exit=$?
assert "Stop: bad input passes with exit 0" '[ -z "$bad_output" ] && [ "$bad_exit" = 0 ]'
assert "Stop: bad input is logged in errors.log, so it is not swallowed" 'grep -q "sleep_stop.py: .*not json\|sleep_stop.py: .*Expecting value" "$HOME/.wstack/errors.log"'
rm -f "$HOME/.wstack/errors.log"
ghost_output="$(jq -n --arg cwd "$work_dir/no such folder" '{tool_name:"AskUserQuestion", tool_input:{}, cwd:$cwd, session_id:"s-task"}' | bash "$repo_root/scripts/guard.sh")"
assert "guard: a status that cannot run lets the ask through and logs why" '[ -z "$ghost_output" ] && grep -q "guard.sh: away check failed" "$HOME/.wstack/errors.log"'
assert "guard: the log line names the reason, not an empty colon" '! grep -q ": $" "$HOME/.wstack/errors.log" && grep -qi "no such file\|not a directory\|cannot" "$HOME/.wstack/errors.log"'
rm -f "$HOME/.wstack/errors.log"
read_only_home="$work_dir/ro home"; mkdir -p "$read_only_home"; chmod 500 "$read_only_home"
ro_rc=0; ro_err="$(printf 'not json' | HOME="$read_only_home" python3 "$repo_root/scripts/sleep_stop.py" 2>&1 >/dev/null)" || ro_rc=$?
assert "Stop: an unwritable error log gives exit 0 and no traceback" '[ "$ro_rc" = 0 ] && [[ "$ro_err" != *Traceback* && "$ro_err" == *"cannot write"* ]]'
ro_out="$(jq -n --arg cwd "$work_dir/no such folder" '{tool_name:"AskUserQuestion", tool_input:{}, cwd:$cwd, session_id:"s-task"}' | HOME="$read_only_home" bash "$repo_root/scripts/guard.sh" 2>/dev/null)"; ro_rc=$?
assert "guard: an unwritable error log still lets the ask through with exit 0" '[ "$ro_rc" = 0 ] && [ -z "$ro_out" ]'
chmod 700 "$read_only_home"
rm -f "$HOME/.wstack/errors.log"
assert "hooks.json runs the Stop hook" \
  '[ "$(jq -r '"'"'.hooks.Stop[0].hooks[0].command'"'"' "$repo_root/hooks/hooks.json")" = "python3 \"\${CLAUDE_PLUGIN_ROOT}/scripts/sleep_stop.py\"" ]'

finish
