#!/usr/bin/env bash
# Guard rule 4, ruling R154: a cd or pushd target that the shell expands asks, and builtin cd and command cd count.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"; mkdir -p "$HOME/.wstack/stacks"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
guard="$repo_root/scripts/guard.sh"

stack_repo="$work_dir/stackrepo"; other_repo="$work_dir/other"
for repo in "$stack_repo" "$other_repo"; do git init -q -b main "$repo"; done
stack_common="$(git -C "$stack_repo" rev-parse --path-format=absolute --git-common-dir)"
jq -n --arg dir "$stack_common" '{($dir): {"worker-a-5e6f7a8b": "wstack/feature"}}' > "$HOME/.wstack/stacks/index.json"

run_guard() {  # <command>: sets decision ("pass" for no output) and reason, with the hook cwd in the repository outside the stack
  local output
  output="$(jq -n --arg cmd "$1" --arg cwd "$other_repo" '{tool_name:"Bash", tool_input:{command:$cmd}, cwd:$cwd}' | "$BASH" "$guard")"
  decision="$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecision // empty')"; decision="${decision:-pass}"
  reason="$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' | sed '/^If you say yes: /d')"
}

unknown="wStack: a push that skips the stack pre-push check in a folder the guard cannot read, a stack repository"
in_stack="wStack: a push that skips the stack pre-push check in $stack_common, a stack repository"
# Each line: <expected decision>|<expected reason>|<command>. The reviewer probes of task-27B-rereview-2.md come first.
while IFS='|' read -r expected expected_reason cmd; do
  run_guard "$cmd"
  assert "rule 4: $cmd: $expected (R154)" '[ "$decision" = "$expected" ] && [ "$reason" = "$expected_reason" ]'
done <<EOF
ask|$unknown|cd $work_dir/stack* && git push --no-verify origin x
ask|$unknown|cd $work_dir/stackre{po,x} && git push --no-verify origin x
ask|$unknown|cd ~- && git push --no-verify origin x
ask|$unknown|cd ~nobody/x && git push --no-verify origin x
ask|$in_stack|builtin cd "$stack_repo" && git push --no-verify origin x
ask|$in_stack|command cd "$stack_repo" && git push --no-verify origin x
ask|$unknown|pushd $work_dir/stackre? && git push --no-verify origin x
ask|$in_stack|cd ~/../stackrepo && git push --no-verify origin x
pass||cd "$other_repo" && git push --no-verify origin x
pass||cd ~ && git push --no-verify origin x
EOF

# Rule 6 with a stack id that starts with an underscore: the id is not a stack id, so the hash does not match (ruling RK6a).
mkdir -p "$HOME/.wstack/stacks/_bad"; printf 'x\n' > "$HOME/.wstack/stacks/_bad/substitutions.md"
bad_sha="$(printf 'x\n' | shasum -a 256 | cut -c1-64)"
run_guard "scripts/stack-confirm-subs.sh _bad $bad_sha"
assert "rule 6: a leading underscore stack id gets the mismatch reason (RK6a)" \
  '[ "$reason" = "wStack: table file does not match the hash" ]'

finish
