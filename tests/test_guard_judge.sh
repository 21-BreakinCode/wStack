#!/usr/bin/env bash
# Ruling RF3i: only the wstack:risk-judge agent records a judgment. The hook input names a subagent in agent_type.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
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
  reason="$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' | sed '/^If you say yes: /d')"
}

judge_call='bash /p/scripts/risk-record.sh --source judge --cwd /w --command "gh pr merge 1" --category "a pull request merge" --undo yes --reach self --undo-steps "gh pr reopen 1" --reason "a personal repository"'
judge_quoted_call='bash /p/scripts/risk-record.sh --source="judge" --cwd /w --command "gh pr merge 1" --category x --undo no --reach local --undo-steps x --reason x'
consent_call='bash /p/scripts/risk-record.sh --source consent --cwd /w --command "gh pr merge 1" --category "a tree approval" --reason x'
# Ruling RF3j: the guard reads the words as the shell gives them to the script. Each held form records source judge.
record_args='--cwd /w --command "gh pr merge 1" --category x --undo yes --reach self --undo-steps x --reason x'
split_quote_call="bash /p/scripts/risk-record.sh --source ju''dge $record_args"
backslash_call="bash /p/scripts/risk-record.sh --source \\judge $record_args"
joined_call="bash /p/scripts/risk-record.sh --source=j''udge $record_args"
abbreviated_call="bash /p/scripts/risk-record.sh --source consent --sou judge $record_args"
variable_call="bash /p/scripts/risk-record.sh --source \"\$src\" $record_args"
unparsable_call='bash /p/scripts/risk-record.sh --source consent --cwd /w --command "gh pr merge 1'
split_name_call="bash /p/scripts/risk-rec''ord.sh --source judge $record_args"
contract_py_call="python3 /p/scripts/lib/risk_contract.py record --source judge $record_args"
fan_out_call="printf '%s\\n' --source ju''dge | xargs bash /p/scripts/risk-record.sh --source consent $record_args"
consent_extra_call="bash /p/scripts/risk-record.sh --source consent $record_args \$extra"
two_sources_call="bash /p/scripts/risk-record.sh --source consent --source judge $record_args"
nested_call="bash -c 'bash /p/scripts/risk-record.sh --source jud\"\"ge $record_args'"
quiet_call='bash /p/scripts/risk-record.sh --source quiet --cwd /w --command "gh pr comment 1" --category x --reason x'
lookup_call='bash /p/scripts/risk-record.sh lookup --cwd /w --command "gh pr merge 1"'
report_call='python3 /p/scripts/lib/risk_contract.py report --since 2026-11-29T00:00:00Z'
git_add_call='git add scripts/risk-record.sh'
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
away|risk-judge|judge_call|deny|$deny_reason
away|my-risk-judge|judge_call|deny|$deny_reason
none||consent_call|pass|
away||consent_call|pass|
none||split_quote_call|ask|$ask_reason
away||split_quote_call|deny|$deny_reason
away||backslash_call|deny|$deny_reason
away||joined_call|deny|$deny_reason
away||abbreviated_call|deny|$deny_reason
away||variable_call|deny|$deny_reason
away||unparsable_call|deny|$deny_reason
away||split_name_call|deny|$deny_reason
away||contract_py_call|deny|$deny_reason
away||fan_out_call|deny|$deny_reason
away||consent_extra_call|deny|$deny_reason
away||two_sources_call|deny|$deny_reason
away||nested_call|deny|$deny_reason
away|wstack:risk-judge|split_quote_call|pass|
none||quiet_call|pass|
away||quiet_call|pass|
none||lookup_call|pass|
away||lookup_call|pass|
away||report_call|pass|
away||git_add_call|pass|
EOF

finish
