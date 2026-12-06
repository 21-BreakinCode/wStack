#!/usr/bin/env bash
# UserPromptSubmit hook: in a repository mapped to a service contract, with no open task in this session, a ticket-shaped prompt
# (a ticket key such as CR-2949, or a work word such as deploy or pull request) gets one line of context: the work_mode,
# the scope, and how a task starts. Never blocks, prints nothing for any other prompt.
set -euo pipefail

case "${BASH_SOURCE[0]}" in */*) script_dir="${BASH_SOURCE[0]%/*}" ;; *) script_dir=. ;; esac  # no dirname start
source "$script_dir/lib/error_log.sh"
log_and_exit() {  # <message>: fail open, but the error lands in ~/.wstack/errors.log
  wstack_log_error "ticket-nudge.sh: $1" || echo "ticket-nudge.sh: $1" >&2  # logging must not block
  exit 0
}
ticket_key='(^|[^A-Za-z0-9_-])[A-Z][A-Z0-9]+-[0-9]+([^A-Za-z0-9_-]|$)'
work_words='(^|[^a-z])(implement|deploy|pull request|pr|push to)([^a-z]|$)'

command -v jq >/dev/null 2>&1 || log_and_exit "jq not found, so the ticket nudge did not run: install jq"  # fail open: never block
fields="$(jq -r '[.cwd // "", .session_id // "", .prompt // ""] | join("\u001f")' 2>&1)" \
  || log_and_exit "hook input is not JSON: $fields"  # fail open: the session goes on without the nudge
IFS=$'\037' read -r -d '' cwd session_id prompt <<<"$fields" || true  # expected: read -d '' returns 1 at the end of its input
prompt="${prompt%$'\n'}"
[ -n "$cwd" ] && [ -d "$cwd" ] || exit 0  # expected: no folder means no repository to check
case "$prompt" in /*) exit 0 ;; esac  # a slash command, such as /wstack:start-task itself, needs no nudge
lower_prompt="$(printf '%s' "$prompt" | tr '[:upper:]' '[:lower:]')"
[[ "$prompt" =~ $ticket_key || "$lower_prompt" =~ $work_words ]] || exit 0  # expected: a prompt without a ticket key or a work word gets no hint
vault="${WSTACK_VAULT_PATH:-${CLAUDE_PLUGIN_OPTION_VAULT_PATH:-}}"
[ -n "$vault" ] || exit 0  # expected: no vault configured means no contract, so no hint
path_rc=0
contract="$(bash "$script_dir/contract-path.sh" --vault "$vault" "$cwd" 2>&1)" || path_rc=$?
[ "$path_rc" -ne 1 ] || exit 0  # expected: exit 1 means the folder maps to no service contract, so no hint
[ "$path_rc" -eq 0 ] || log_and_exit "contract-path.sh failed (exit $path_rc) in $cwd: $contract"  # fail open: never block

status="$(cd "$cwd" && CLAUDE_CODE_SESSION_ID="$session_id" bash "$script_dir/wstack-mode.sh" status 2>&1)" \
  || log_and_exit "wstack-mode.sh status failed in $cwd: ${status##*$'\n'}"  # fail open: never block
field() { sed -n "s/^$1: //p" <<<"$status" | head -n 1; }
[ "$(field task)" = none ] || exit 0  # expected: an open task already runs the wStack flow
mode="$(field work_mode)"; audience="$(field scope)"
message="wStack: no task is open in this session (work_mode: $mode, scope: $audience). For ticket work, ask the user to type /wstack:start-task <ticket>: only the user can start it."
if [[ "$mode" == away* && "$audience" == team ]]; then
  message="$message In work_mode away in a team repository, the guard puts each step that others see (push, deploy, pull request) in the morning queue, with or without a task. Run the step and let the guard queue it; do not keep it only in chat."
fi
jq -nc --arg message "$message" '{hookSpecificOutput:{hookEventName:"UserPromptSubmit",additionalContext:$message}}'
