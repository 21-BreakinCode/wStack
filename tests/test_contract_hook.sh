#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
# Feed the hook with a here-string, never a pipe: the hook can exit before it reads, and a writer in a pipe then dies of SIGPIPE (exit 141).
source "$repo_root/tests/_assert.sh"
script="$repo_root/scripts/contract-hook.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset WSTACK_VAULT_PATH CLAUDE_PLUGIN_OPTION_VAULT_PATH
source "$(bash "$repo_root/tests/fixtures/contract/setup.sh" "$work_dir/world")"
export HOME="$work_dir/home"; mkdir -p "$HOME"  # the hook logs fail-open errors to ~/.wstack/errors.log

hook() {  # <event> <cwd> <command>
  bash "$script" <<<"$(jq -nc --arg e "$1" --arg c "$2" --arg m "${3:-}" '{hook_event_name:$e,cwd:$c,tool_input:{command:$m}}')"
}
export WSTACK_VAULT_PATH="$VAULT"

out="$(hook SessionStart "$REPO" "")"
assert "session start, fresh: no output" '[ -z "$out" ]'

mkdir -p "$REPO/api"; echo x > "$REPO/api/new.go"
git -C "$REPO" add -A; git -C "$REPO" commit -q -m "api change"; git -C "$REPO" push -q origin main 2>/dev/null

out="$(hook SessionStart "$REPO" "")"
context="$(printf '%s' "$out" | jq -r .hookSpecificOutput.additionalContext)"
assert "session start, stale: one line" '[ "$(printf "%s\n" "$out" | wc -l | tr -d " ")" = 1 ]'
assert "session start, stale: behind" '[[ "$context" == *"1 commits behind origin/main"* ]]'
assert "session start, stale: section" '[[ "$context" == *"Stale: interfaces"* ]]'
assert "session start, stale: app name from the YAML file name" '[[ "$context" == "wStack: svc contract is "* ]]'

out="$(hook PostToolUse "$REPO" "git pull --ff-only")"
assert "after git pull" '[ "$(printf "%s" "$out" | jq -r .hookSpecificOutput.hookEventName)" = PostToolUse ] && [ "$(printf "%s\n" "$out" | wc -l | tr -d " ")" = 1 ]'

for compound in "git pull;ls" "ls && git pull" "git -C $REPO pull" "git -c x=y rebase main|cat" "gh pr checkout 5" "/usr/bin/git pull" "/opt/homebrew/bin/git -C $REPO merge x"; do
  out="$(hook PostToolUse "$REPO" "$compound")"
  assert "A1-12 matches: $compound" '[[ "$out" == *"Stale: interfaces"* ]]'
done
out="$(hook PostToolUse "$REPO" "git pullx")"
assert "A1-12 git pullx does not match" '[ -z "$out" ]'
out="$(hook PostToolUse "$REPO" 'echo "git pull"')"
assert "an echoed git pull does not match" '[ -z "$out" ]'
out="$(hook PostToolUse "$REPO" 'echo "x/git pull"')"
assert "a quoted path before git pull does not match" '[ -z "$out" ]'

space_repo="$work_dir/with space"; cp -R "$REPO" "$space_repo"
out="$(hook SessionStart "$space_repo" "")"
assert "A1-13 cwd with spaces: no crash, no output (unmapped)" '[ -z "$out" ]'
out="$(bash "$script" <<<'{not json')"
assert "A1-13 malformed JSON: no output" '[ -z "$out" ]'
assert "malformed JSON: errors.log names it" 'grep -q "contract-hook.sh: hook input is not JSON: " "$HOME/.wstack/errors.log"'
rm -f "$HOME/.wstack/errors.log"
out="$(hook SessionStart "$work_dir/no-such-folder" "")"
assert "a cwd that does not exist: no output, and errors.log names contract-path.sh" '[ -z "$out" ] && grep -q "contract-hook.sh: contract-path.sh failed (exit 2) in .*no-such-folder: contract-path.sh: no folder" "$HOME/.wstack/errors.log"'
rm -f "$HOME/.wstack/errors.log"
cp "$CONTRACT" "$work_dir/contract-kept"; printf 'not: [yaml\n' > "$CONTRACT"
out="$(hook SessionStart "$REPO" "")"
assert "a contract that is not YAML: no output, and errors.log names contract-check.sh" '[ -z "$out" ] && grep -q "contract-hook.sh: contract-check.sh failed (exit 2) in .*: contract-check.sh: contract is not valid YAML" "$HOME/.wstack/errors.log"'
cp "$work_dir/contract-kept" "$CONTRACT"; rm -f "$HOME/.wstack/errors.log"
out="$(bash "$script" <<<'{"hook_event_name":"SessionStart"}')"
assert "A1-13 missing cwd: no output" '[ -z "$out" ]'
out="$(bash "$script" <<<"{\"cwd\":\"$REPO\"}")"
assert "A1-13 missing event name: no output" '[ -z "$out" ]'

out="$(hook PostToolUse "$REPO" "ls -la")"
assert "other command: no output" '[ -z "$out" ]'

other="$work_dir/other"; git init -q "$other"
out="$(hook SessionStart "$other" "")"
assert "unmapped: no output, and nothing in errors.log" '[ -z "$out" ] && [ ! -e "$HOME/.wstack/errors.log" ]'

unset WSTACK_VAULT_PATH
out="$(hook SessionStart "$REPO" "")"
assert "no vault: no output" '[ -z "$out" ]'

out="$(CLAUDE_PLUGIN_OPTION_VAULT_PATH="$VAULT" hook SessionStart "$REPO" "")"
assert "plugin option: one line" '[[ "$out" == *"Stale: interfaces"* ]]'

source "$(bash "$repo_root/tests/fixtures/contract/setup.sh" "$work_dir/world2")"
echo x > "$REPO/README.md"
git -C "$REPO" add -A; git -C "$REPO" commit -q -m "readme"; git -C "$REPO" push -q origin main 2>/dev/null
out="$(WSTACK_VAULT_PATH="$VAULT" hook SessionStart "$REPO" "")"
context="$(printf '%s' "$out" | jq -r .hookSpecificOutput.additionalContext)"
assert "A1-14 unclaimed only: says so" '[[ "$context" == *"1 unclaimed file changed."* ]] && [[ "$context" != *"Stale:"* ]]'
# Fail open, but loud: a missing jq and a stale_sections line that is not JSON land in errors.log.
no_jq_bin="$work_dir/no-jq-bin"; mkdir -p "$no_jq_bin"
for tool in bash dirname mkdir date; do ln -s "$(command -v "$tool")" "$no_jq_bin/$tool"; done
rm -f "$HOME/.wstack/errors.log"
out="$(WSTACK_VAULT_PATH="$VAULT" PATH="$no_jq_bin" "$BASH" "$script" <<<'{}')"; status=$?
assert "no jq: exit 0, no output, and errors.log names it" \
  '[ "$status" = 0 ] && [ -z "$out" ] && grep -q "contract-hook.sh: jq not found" "$HOME/.wstack/errors.log"'
stub_dir="$work_dir/stub-scripts"; mkdir -p "$stub_dir/lib"
cp "$script" "$stub_dir/contract-hook.sh"; cp "$repo_root/scripts/lib/error_log.sh" "$stub_dir/lib/"
printf '#!/usr/bin/env bash\necho /v/svc.contract.yaml\n' > "$stub_dir/contract-path.sh"
printf '#!/usr/bin/env bash\necho "stale_sections: not json"\nexit 1\n' > "$stub_dir/contract-check.sh"
rm -f "$HOME/.wstack/errors.log"
out="$(WSTACK_VAULT_PATH="$VAULT" bash "$stub_dir/contract-hook.sh" <<<"$(jq -nc --arg c "$REPO" '{hook_event_name:"SessionStart",cwd:$c}')")"; status=$?
assert "stale_sections that is not JSON: exit 0, no output, and errors.log names it" \
  '[ "$status" = 0 ] && [ -z "$out" ] && grep -q "contract-hook.sh: contract-check.sh printed stale_sections that is not a JSON array" "$HOME/.wstack/errors.log"'
# Retro P9: grep -q on a pipe can exit before the writer ends, and pipefail then reports exit 141. Use grep_all there.
assert "P9: this file has no pipe into a quiet grep" '! grep -nE "[|][[:space:]]*grep[[:space:]]+(-[a-zA-Z]*q|--quiet)" "$repo_root/tests/test_contract_hook.sh"'
finish
