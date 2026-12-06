#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
# Feed the hook with a here-string, never a pipe: the hook can exit before it reads, and a writer in a pipe then dies of SIGPIPE (exit 141).
source "$repo_root/tests/_assert.sh"
script="$repo_root/scripts/ticket-nudge.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset WSTACK_VAULT_PATH CLAUDE_PLUGIN_OPTION_VAULT_PATH WSTACK_TIMEZONE
source "$(bash "$repo_root/tests/fixtures/contract/setup.sh" "$work_dir/world")"
export HOME="$work_dir/home"; mkdir -p "$HOME"  # the hook logs fail-open errors to ~/.wstack/errors.log
export WSTACK_VAULT_PATH="$VAULT"

nudge() {  # <cwd> <prompt>: prints the additionalContext, or nothing
  local out
  out="$(bash "$script" <<<"$(jq -nc --arg c "$1" --arg p "$2" '{hook_event_name:"UserPromptSubmit",cwd:$c,session_id:"s1",prompt:$p}')")"
  [ -z "$out" ] || printf '%s' "$out" | jq -r .hookSpecificOutput.additionalContext
}

printf 'away_window: 22:00-08:00\nscope: team\nflip: here %s\n' "$(( $(date +%s) + 3600 ))" >"$REPO/wStack.yaml"
context="$(nudge "$REPO" "pick CR-2949, build it, open a PR")"
assert "here, ticket key: names start-task and the work_mode" '[[ "$context" == *"/wstack:start-task <ticket>"* && "$context" == *"work_mode: here"* && "$context" == *"scope: team"* ]]'
assert "here: no queue sentence" '[[ "$context" != *"morning queue"* ]]'
assert "work word alone: hint" '[ -n "$(nudge "$REPO" "deploy this to development")" ]'
assert "plain question: no hint" '[ -z "$(nudge "$REPO" "how does the parser work?")" ]'
assert "slash command: no hint" '[ -z "$(nudge "$REPO" "/wstack:start-task CR-2949")" ]'
assert "a word with pr inside: no hint" '[ -z "$(nudge "$REPO" "improve the prompt text")" ]'

printf 'away_window: 22:00-08:00\nscope: team\nflip: away %s\n' "$(( $(date +%s) + 3600 ))" >"$REPO/wStack.yaml"
context="$(nudge "$REPO" "start CR-2949, deploy to development")"
assert "away team: says the guard queues the step" '[[ "$context" == *"work_mode: away"* && "$context" == *"morning queue, with or without a task"* ]]'

plain_repo="$work_dir/plain"; mkdir -p "$plain_repo"; git -C "$plain_repo" init -q
cp "$REPO/wStack.yaml" "$plain_repo/wStack.yaml"
assert "repository without a contract: no hint" '[ -z "$(nudge "$plain_repo" "start CR-2949, deploy")" ]'
assert "no vault: no hint" '[ -z "$(WSTACK_VAULT_PATH= nudge "$REPO" "start CR-2949")" ]'

out="$(bash "$script" <<<'{not json')"
assert "malformed JSON: no output" '[ -z "$out" ]'
assert "malformed JSON: errors.log names it" 'grep_all "ticket-nudge.sh: hook input is not JSON" "$HOME/.wstack/errors.log"'
finish
