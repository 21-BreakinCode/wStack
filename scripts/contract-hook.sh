#!/usr/bin/env bash
# SessionStart and PostToolUse hook: tells the agent when the service contract is stale.
# Never blocks, no network, prints nothing unless the contract check exits 1.
set -euo pipefail

case "${BASH_SOURCE[0]}" in */*) script_dir="${BASH_SOURCE[0]%/*}" ;; *) script_dir=. ;; esac  # no dirname start
# git [-C dir | -c key=val]... <verb>, anywhere in a compound command; the verb ends at a space or ; & |
git_pattern='(^|[;&|[:space:]])((/?[^[:space:]"'"'"'/]+/)*git([[:space:]]+(-C|-c)[[:space:]]+[^[:space:]]+)*[[:space:]]+(pull|merge|rebase|switch|checkout|reset)|gh pr checkout)([[:space:];&|]|$)'

source "$script_dir/lib/error_log.sh"
log_and_exit() {  # <message>: fail open, but the error lands in ~/.wstack/errors.log
  wstack_log_error "contract-hook.sh: $1" || echo "contract-hook.sh: $1" >&2  # logging must not block
  exit 0
}

vault="${WSTACK_VAULT_PATH:-${CLAUDE_PLUGIN_OPTION_VAULT_PATH:-}}"
[ -n "$vault" ] || exit 0  # expected: no vault configured means no contract to check
command -v jq >/dev/null 2>&1 || log_and_exit "jq not found, so the contract check did not run: install jq"  # fail open: never block

# One jq call; fields are joined with the unit separator so empty fields stay empty.
fields="$(jq -r '[.hook_event_name // "", .cwd // "", .tool_input.command // ""] | join("\u001f")' 2>&1)" \
  || log_and_exit "hook input is not JSON: $fields"  # fail open: the session goes on without the contract check
IFS=$'\037' read -r -d '' event cwd command_text <<<"$fields" || true  # expected: read -d '' returns 1 at the end of its input
[ -n "$event" ] && [ -n "$cwd" ] || exit 0  # expected: an input without an event or cwd is not one this hook checks (test A1-13)
if [ "$event" = PostToolUse ] && ! [[ "$command_text" =~ $git_pattern ]]; then exit 0; fi

path_rc=0
contract="$(bash "$script_dir/contract-path.sh" --vault "$vault" "$cwd" 2>&1)" || path_rc=$?
[ "$path_rc" -ne 1 ] || exit 0  # expected: exit 1 means the folder maps to no service
[ "$path_rc" -eq 0 ] || log_and_exit "contract-path.sh failed (exit $path_rc) in $cwd: $contract"  # fail open: never block
check_error_file="$(mktemp "${TMPDIR:-/tmp}/wstack-contract-hook.XXXXXX")" || log_and_exit "mktemp failed in ${TMPDIR:-/tmp}"
trap 'rm -f "$check_error_file"' EXIT
set +e
report="$(bash "$script_dir/contract-check.sh" "$cwd" "$contract" 2>"$check_error_file")"
check_rc=$?
set -e
[ "$check_rc" -ne 0 ] && [ "$check_rc" -ne 3 ] || exit 0  # expected: 0 is fresh, 3 is a contract file not written yet
[ "$check_rc" -eq 1 ] || log_and_exit "contract-check.sh failed (exit $check_rc) in $cwd: $(tail -n 1 "$check_error_file")"  # fail open: never block

field() { printf '%s\n' "$report" | sed -n "s/^$1: //p"; }
app_name="$(basename "$contract" .contract.yaml)"
sections="$(field stale_sections | jq -r 'join(", ")' 2>&1)" \
  || log_and_exit "contract-check.sh printed stale_sections that is not a JSON array in $cwd: $sections"  # fail open: never block
unclaimed_count="$(field unclaimed_count)"
detail=""
[ -z "$sections" ] || detail=" Stale: $sections."
if [ "$unclaimed_count" = 1 ]; then detail="$detail 1 unclaimed file changed."; elif [ "$unclaimed_count" != 0 ]; then detail="$detail $unclaimed_count unclaimed files changed."; fi
message="wStack: $app_name contract is $(field behind) commits behind $(field base).$detail A new spec runs the contract gate first."
jq -nc --arg event "$event" --arg message "$message" \
  '{hookSpecificOutput:{hookEventName:$event,additionalContext:$message}}'
