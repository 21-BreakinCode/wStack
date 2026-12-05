#!/usr/bin/env bash
# Sleep enforcement: the guard denies AskUserQuestion, and the Stop hook blocks a reply that ends with a question,
# only in a session with an open wStack task and decision sleep.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home dir"; mkdir -p "$HOME/.wstack"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export WSTACK_VAULT_PATH="$work_dir/vault" WSTACK_TASKS_DIR=Tasks
unset CLAUDE_CODE_SESSION_ID CLAUDE_PLUGIN_OPTION_VAULT_PATH

repo="$work_dir/my repo"
git init -q -b main "$repo"
printf 'decision: sleep\n' >"$repo/wStack.yaml"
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

assert "AskUserQuestion in a sleep task session is denied" '[ "$(ask_decision s-task)" = deny ]'
assert "the deny reason names sleep-decisions.md and the task" '[[ "$(ask_reason s-task)" == *sleep-decisions.md* && "$(ask_reason s-task)" == *2026-12-05-alpha* ]]'
assert "AskUserQuestion in another session passes" '[ "$(ask_decision s-other)" = pass ]'
touch "$HOME/.wstack/guard-off"
assert "AskUserQuestion with the kill switch passes" '[ "$(ask_decision s-task)" = pass ]'
rm -f "$HOME/.wstack/guard-off"
printf 'decision: interact\n' >"$repo/wStack.yaml"
assert "AskUserQuestion with decision interact passes" '[ "$(ask_decision s-task)" = pass ]'
printf 'decision: sleep\n' >"$repo/wStack.yaml"
assert "hooks.json routes AskUserQuestion to the guard" \
  '[ "$(jq -r '"'"'.hooks.PreToolUse[] | select(.matcher == "AskUserQuestion") | .hooks[0].command'"'"' "$repo_root/hooks/hooks.json")" = "bash \"\${CLAUDE_PLUGIN_ROOT}/scripts/guard.sh\"" ]'

finish
