#!/usr/bin/env bash
# Ruling RF3i: only the wstack:risk-judge agent records a judgment. The hook input names a subagent in agent_type.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"; mkdir -p "$HOME/.wstack"
guard="$repo_root/scripts/guard.sh"

run_guard() {  # <agent_type or empty> <command>: sets decision ("pass" for no output) and reason
  local output
  output="$(jq -n --arg agent "$1" --arg cmd "$2" --arg cwd "$work_dir" \
    '{tool_name:"Bash", tool_input:{command:$cmd}, cwd:$cwd} | if $agent == "" then . else .agent_type = $agent end' \
    | "$BASH" "$guard")"
  decision="$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecision // empty')"; decision="${decision:-pass}"
  reason="$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty')"
}

judge_call='bash /p/scripts/risk-record.sh --source judge --cwd /w --command "gh pr merge 1" --category "a pull request merge" --undo yes --reach self --undo-steps "gh pr reopen 1" --reason "a personal repository"'
judge_quoted_call='bash /p/scripts/risk-record.sh --source="judge" --cwd /w --command "gh pr merge 1" --category x --undo no --reach local --undo-steps x --reason x'
consent_call='bash /p/scripts/risk-record.sh --source consent --cwd /w --command "gh pr merge 1" --category "a tree approval" --reason x'
ask_reason="wStack: only the wstack:risk-judge agent records a judgment"
deny_reason="wStack away mode: only the wstack:risk-judge agent records a judgment"
# Each line: <flag file or none>|<agent_type>|<command variable>|<decision>|<reason>
while IFS='|' read -r flag agent call expected expected_reason; do
  rm -f "$HOME/.wstack/away" "$HOME/.wstack/guard-off"
  [ "$flag" = none ] || touch "$HOME/.wstack/$flag"
  run_guard "$agent" "${!call}"
  assert "$flag, agent ${agent:-none}, $call: $expected" '[ "$decision" = "$expected" ] && [ "$reason" = "$expected_reason" ]'
done <<EOF
none||judge_call|ask|$ask_reason
away||judge_call|deny|$deny_reason
away|general-purpose|judge_call|deny|$deny_reason
away||judge_quoted_call|deny|$deny_reason
guard-off||judge_call|ask|$ask_reason
none|wstack:risk-judge|judge_call|pass|
away|wstack:risk-judge|judge_call|pass|
away|risk-judge|judge_call|pass|
none||consent_call|pass|
away||consent_call|pass|
EOF

finish
