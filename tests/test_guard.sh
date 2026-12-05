#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
guard="$repo_root/scripts/guard.sh"
export FAKE_LOG="$work_dir/fake.log"
export PATH="$repo_root/tests/fixtures/bin:$PATH"

main_repo="$work_dir/main-repo"; feature_repo="$work_dir/feature-repo"
for repo in "$main_repo" "$feature_repo"; do git init -q -b main "$repo"; done
git -C "$feature_repo" symbolic-ref HEAD refs/heads/wstack/feature

decide_in() {  # <cwd> <tool> <command> [<file_path>] -> decision or "pass"
  local payload output
  payload="$(jq -n --arg tool "$2" --arg cmd "$3" --arg cwd "$1" --arg file "${4-}" \
    '{tool_name:$tool, tool_input:{command:$cmd}, cwd:$cwd} | if $file == "" then . else .tool_input.file_path = $file end | .agent_type = (env.AGENT_TYPE // null)')"
  output="$(printf '%s' "$payload" | "$BASH" "$guard")"
  if [ -z "$output" ]; then echo pass; else printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecision'; fi
}
decide() { decide_in "$feature_repo" Bash "$1"; }

check() {  # <expected> <command>
  expected="$1"; actual="$(decide "$2")"
  assert "$1: $2" '[ "$actual" = "$expected" ]'
}

check ask  'gh pr merge 12 --merge'
check ask  'cd repo && gh pr merge 1'
check ask  "bash -c 'gh pr merge 1'"
check ask  'FOO=1 gh pr merge 1'
check ask  'gh api -X PUT repos/o/r/pulls/12/merge'
check ask  'git push origin main'
check ask  'git push origin HEAD:main'
check ask  'git push -f origin wstack/x'
check ask  'git push --force-with-lease origin wstack/x'
check ask  'git push origin --delete wstack/x'
check pass 'git push -u origin wstack/fix-login'
check pass 'git push'
check pass 'gh pr create --title x --body y'
check ask  'gh pr close 3 --delete-branch'
check ask  'gh repo delete o/r --yes'
check ask  'cf r2 objects bulk-delete --bucket b'
check ask  'cf r2 buckets delete b'
check ask  'cf r2 objects delete some/key --bucket-name b'
check ask  'cf r2 objects bulk-delete --bucket-name b --prefix evidence/'
check ask  'cf r2 buckets jobs create b --job-type prefixDelete --prefix evidence/'
check ask  'cf --profile work r2 buckets delete b'
check ask  'cf -q r2 objects delete k --bucket-name b'
check ask  'cf r2 --profile work objects bulk-delete --bucket-name b'
check pass 'cf r2 objects list --bucket-name b --prefix evidence/'
check pass 'cf r2 objects put k --bucket-name b --file f.webp'
check pass 'cf r2 buckets list'
check pass 'cf r2 buckets get b'
check ask  'npm publish'
check ask  'pnpm publish'
check ask  'yarn publish'
check ask  'cargo publish'
check ask  'git checkout main && git merge wstack/feature && git push'
check ask  '(git push origin main)'
check ask  'git push origin --all'
check ask  'docker push img:1 && echo done'
check pass 'npm test'

check ask  'git push origin refs/heads/main'
check ask  'git push origin +wstack/x:main'
check ask  'git push origin wstack/x && git push --force'
check ask  'git push origin wstack/x; git push origin main'
check ask  'git push origin wstack/x || git push origin main'
check ask  'echo x && git push origin wstack/x; git push origin main'
check ask  $'git push origin wstack/x\ngit push origin main'
check ask  'true && git push origin main'
check ask  'git -C /x push origin main'
check ask  'git -C /x push --force'
check ask  'git -c user.name=a push origin HEAD:main'
check pass 'git push origin wstack/x && git push origin wstack/y'
check pass 'git -C /x push -u origin wstack/x'
assert "git -C main repo bare push: ask" '[ "$(decide_in "$feature_repo" Bash "git -C $main_repo push")" = "ask" ]'
assert "git -C feature repo bare push from main cwd: pass" '[ "$(decide_in "$main_repo" Bash "git -C $feature_repo push")" = "pass" ]'
assert "bare git push on main: ask" '[ "$(decide_in "$main_repo" Bash "git push")" = "ask" ]'
assert "git push origin on main: ask" '[ "$(decide_in "$main_repo" Bash "git push origin")" = "ask" ]'
check ask  'bash /p/scripts/evidence-delete.sh --task-id 2000-01-02-x --bucket b'
check ask  '/p/scripts/evidence-delete.sh --task-id 2000-01-02-x --bucket b'
check ask  'bash "/Users/me/.claude/plugins/wstack/scripts/evidence-delete.sh" --task-id 2000-01-02-x --bucket b'
check ask  'cd x && bash scripts/evidence-delete.sh --task-id 2000-01-02-x --bucket b'
check pass 'bash /p/scripts/evidence-delete.sh --task-id 2000-01-02-x --bucket b --dry-run'
check pass 'bash /p/scripts/evidence-upload.sh --task-id 2000-01-02-x --dir d'
# named, not run: a command that only names a guarded command passes
check pass 'cat -n scripts/evidence-delete.sh'
check pass 'for f in scripts/evidence-delete.sh scripts/evidence-upload.sh; do cat -n "$f"; done'
check ask  'bash scripts/evidence-delete.sh x'
check ask  './scripts/evidence-delete.sh x'
check ask  'scripts/evidence-delete.sh x'
check pass 'grep -n "gh pr merge" notes.md'
check pass 'cat docs/terraform apply.md'
check ask  'npx wrangler deploy'
check ask  'echo done && sudo npm publish'
check ask  'echo npm publish'
check pass 'grep -rn "gh pr merge" .'
check pass 'git diff -- scripts/evidence-delete.sh'
check ask  'less scripts/evidence-delete.sh'
check ask  "less '+!gh pr merge 5' f"
check ask  "more scripts/evidence-delete.sh"
check ask  "rg --pre 'gh pr merge 5' x"
check ask  "rg --pre=scripts/evidence-delete.sh x f"
check ask  "/tmp/cat 'gh pr merge 5'"
check ask  "for c in 'gh pr merge 5'; do \$c; done"
check ask  'for f in scripts/evidence-delete.sh; do "$f" x; done'
check ask  "stat -f 'gh pr merge 5' f | ksh"
check ask  "stat -f 'gh pr merge 5' f | awk '{system(\$0)}'"
check ask  "stat -f 'gh pr merge 5' f | while read -r c; do \$c; done"
check ask  "git log -1 --format='tformat:gh pr merge 5' | ksh"
check ask  "git --namespace log -c alias.x='!gh pr merge 5' x"
check ask  "git --git-dir log -c alias.x='!gh pr merge 5' x"
check ask  "git --work-tree log -c alias.x='!gh pr merge 5' x"
check ask  "git --attr-source log -c alias.x='!gh pr merge 5' x"
check ask  "rg '--pre' scripts/evidence-delete.sh init f"
check ask  "rg --hostname-bin=scripts/evidence-delete.sh x f"
check ask  'git -c diff.external=scripts/evidence-delete.sh diff'
check ask  "git -p log 'gh pr merge 5'"
check pass 'grep -rn "gh pr merge" .'
check pass 'git -C /tmp log --oneline -- scripts/evidence-delete.sh'
check pass 'for f in scripts/evidence-delete.sh; do cat "$f"; done'
check pass 'cat scripts/evidence-delete.sh | head -5'
check ask  "git diff --output=scripts/evidence-delete.sh"
check ask  "git log -1 '--output=x' scripts/evidence-delete.sh"
check ask  "file -C -m scripts/evidence-delete.sh"
check ask  "file -bC scripts/evidence-delete.sh"
check pass "file scripts/evidence-delete.sh"
check ask  "for x in \$'f\\x28e:gh pr merge 5:\\x29'; do cat \${~x}; done"
check ask  "for x in \$'a[\\x24\\x28 gh pr merge 5\\x29]'; do cat \${!x}; done"
check ask  'cat $[x] gh pr merge 5'
check ask  "file --co -m scripts/evidence-delete.sh"
check ask  "grep 'gh pr merge' f > out"
check pass "git diff --stat -- scripts/evidence-delete.sh"
check ask  'rg "npm publish" docs'
check ask  "sed -n 'e gh pr merge 5' f"
check ask  "sed -n 's/.*/gh pr merge 5/e' f"
check ask  "git grep -O'gh pr merge 5' -e x"
check ask  "git grep --open-files-in-pager='npm publish' x"
check ask  "bat --paging=always --pager 'gh pr merge 5' f"
check ask  "git -c core.pager='gh pr merge 5' log"
check pass 'git log -p scripts/evidence-delete.sh'
check pass 'cat scripts/evidence-delete.sh'
# fail closed: wrappers, flags, keywords, and fan-out stay guarded
check ask  'echo 5 | xargs gh pr merge'
check ask  'nohup gh pr merge 5'
check ask  'timeout 60 npm publish'
check ask  'sudo -u me gh pr merge 5'
check ask  'env -i gh pr merge 5'
check ask  'if gh pr merge 5; then echo ok; fi'
check ask  'while gh pr merge 5; do break; done'
check ask  'find . -exec gh pr merge 5 \;'
check ask  'parallel cf r2 objects delete {} --bucket-name b ::: k1 k2'
check ask  'echo `gh pr merge 5`'
check ask  "bash -c 'sudo gh pr merge 5'"
check ask  "bash -c 'bash scripts/evidence-delete.sh x'"
check ask  '/bin/bash scripts/evidence-delete.sh x'
check ask  'bash -x scripts/evidence-delete.sh x'
check ask  'source scripts/evidence-delete.sh x'
check ask  'npx -y wrangler deploy'
check ask  'pnpm dlx wrangler deploy'
check ask  'yarn npm publish'
# I5: forms the first word walk missed
check ask  'PATH=~/.local/git/bin:$PATH git push -f origin x'
check ask  'GIT_SSH_COMMAND="ssh -i ~/.ssh/github" git push --force origin main'
check ask  'gh pr -R o/r merge 1'
check ask  'gh pr --repo o/r merge 1'
check ask  'git push --mirror'
check ask  'git push origin :wstack/x'
check ask  'gh pr close 1 -d'
check pass 'git push origin HEAD'
check pass 'gh pr -R o/r list'
check pass 'gh pr close 1'
assert "git push origin HEAD on main: ask" '[ "$(decide_in "$main_repo" Bash "git push origin HEAD")" = "ask" ]'
assert "git push origin @ on main: ask" '[ "$(decide_in "$main_repo" Bash "git push origin @")" = "ask" ]'

# A3-7 full path, A3-16 checkout judged per segment
check ask  '/usr/bin/git push origin main'
check ask  '/usr/local/bin/gh pr merge 1'
check ask  '/usr/bin/git checkout main && /usr/bin/git push'
check pass 'git commit -m "run git checkout main" && git push'
check ask  'git checkout main && git push'
check ask  'FOO=1 git checkout main && git push'
check ask  'env X=1 git checkout main && git push'
check ask  'env git checkout main && git push'
check ask  'command git checkout main && git push'
check ask  'sudo git checkout main && git push'
check ask  'time git checkout main && git push'
check ask  'nice git checkout main && git push'
check ask  'bash -c '\''git checkout main && git push'\'''
check ask  'sh -c "git checkout main && git push"'
check ask  'zsh -c '\''git checkout main && git push'\'''
check ask  'eval "git checkout main && git push"'
check ask  'if true; then git checkout main; fi; git push'
check ask  '{ git checkout main; git push; }'
check ask  '! git checkout main || git push'
check ask  'for i in 1; do git checkout main; done; git push'
check ask  '"/usr/bin/git" checkout main && git push'
assert "tool Write: pass" '[ "$(decide_in "$feature_repo" Write "gh pr merge 1")" = "pass" ]'

# Rule 1: tree approval (spec section 5). The reason comes from plan.json and git.
g() { git -c user.name=t -c user.email=t@example.com "$@"; }
stack_main="$work_dir/ws/example-service"
stack_tree="$work_dir/trees/my tree"
g init -q --bare -b main "$work_dir/origin.git"
g clone -q "$work_dir/origin.git" "$stack_main" 2>/dev/null
echo a > "$stack_main/README"; g -C "$stack_main" add -A; g -C "$stack_main" commit -q -m init
g -C "$stack_main" push -q -u origin main 2>/dev/null; g -C "$stack_main" remote set-head origin main
g -C "$stack_main" worktree add -q -b feat/x "$stack_tree" main
echo b >> "$stack_tree/README"; g -C "$stack_tree" commit -q -am one
stack_id="example-service-1a2b3c4d"
mkdir -p "$HOME/.wstack/stacks/$stack_id"
jq -n --arg id "$stack_id" --arg tree "$stack_tree" --arg main "$stack_main" '{stack_id: $id,
  services: {"example-service": {trees: [{path: $main}, {path: $tree}], chosen_tree: $tree, needs_approval: true}},
  env_repo: {app: "env-repo", trees: [{path: $main}], chosen_tree: $main, needs_approval: true}}' \
  > "$HOME/.wstack/stacks/$stack_id/plan.json"
guard_reason() {  # <command> -> the reason of the guard's answer
  jq -n --arg cmd "$1" --arg cwd "$feature_repo" '{tool_name:"Bash", tool_input:{command:$cmd}, cwd:$cwd}' \
    | "$BASH" "$guard" | jq -r '.hookSpecificOutput.permissionDecisionReason' | sed '/^If you say yes: /d'
}
short_sha="$(git -C "$stack_tree" rev-parse --short HEAD)"
tree_reason="wStack stack $stack_id: approve tree $stack_tree of example-service: branch feat/x, sha $short_sha, 1 ahead / 0 behind origin/main, clean"
task_reason="$tree_reason"$'\n'"task-scoped for task 2026-11-28-x: covers later fast-forward commits on feat/x until the task ends"

check ask 'bash scripts/stack-confirm-tree.sh example-service-1a2b3c4d "/w/t"'
cmd='bash scripts/stack-confirm-tree.sh example-service-1a2b3c4d "/w/t"'
assert "tree approval: a tree not in the plan: unknown tree" '[ "$(guard_reason "$cmd")" = "unknown tree" ]'
cmd="bash scripts/stack-confirm-tree.sh no-such-stack \"$stack_tree\""
assert "tree approval: an unknown stack: unknown tree" '[ "$(guard_reason "$cmd")" = "unknown tree" ]'
cmd="bash scripts/stack-confirm-tree.sh ../$stack_id/../$stack_id \"$stack_tree\""
assert "tree approval: a stack id with a path part: unknown tree" '[ "$(guard_reason "$cmd")" = "unknown tree" ]'
mkdir -p "$HOME/.wstack/stacks/corrupt-plan-1"; printf 'not json' > "$HOME/.wstack/stacks/corrupt-plan-1/plan.json"
rm -f "$HOME/.wstack/errors.log"
cmd="bash scripts/stack-confirm-tree.sh corrupt-plan-1 \"$stack_tree\""
assert "tree approval: a corrupt plan.json: unknown tree, and errors.log names it" '[ "$(guard_reason "$cmd")" = "unknown tree" ] && grep -q "guard.sh: cannot read .*corrupt-plan-1/plan.json for a tree approval: .*" "$HOME/.wstack/errors.log"'
rm -rf "$HOME/.wstack/stacks/corrupt-plan-1" "$HOME/.wstack/errors.log"
assert "hook input that is not a JSON object: pass, and errors.log names it" '[ -z "$(printf "{not json" | "$BASH" "$guard")" ] && grep -q "guard.sh: hook input is not a JSON object" "$HOME/.wstack/errors.log"'
rm -f "$HOME/.wstack/errors.log"
cmd="bash scripts/stack-confirm-tree.sh $stack_id \"$stack_tree\""
assert "tree approval: ask" '[ "$(decide "$cmd")" = "ask" ]'
assert "tree approval: reason names app, branch, sha, ahead, behind, clean" '[ "$(guard_reason "$cmd")" = "$tree_reason" ]'
assert "tree approval: reason contains the branch and ahead" '[[ "$(guard_reason "$cmd")" == *"branch feat/x"*"ahead"* ]]'
cmd="/p/scripts/stack-confirm-tree.sh $stack_id '$stack_tree'"
assert "tree approval: a full path without bash, single quotes" '[ "$(guard_reason "$cmd")" = "$tree_reason" ]'
cmd="bash scripts/stack-confirm-tree.sh $stack_id \"$stack_tree\" --task 2026-11-28-x --task-dir \"/v/Tasks/2026-11-28-x\""
assert "tree approval: --task adds the task scope line" '[ "$(guard_reason "$cmd")" = "$task_reason" ]'
cmd="bash scripts/stack-confirm-tree.sh $stack_id \"$stack_main\""
assert "tree approval: the env repo tree" '[[ "$(guard_reason "$cmd")" == *"approve tree $stack_main of env-repo: branch main, sha "*", 0 ahead / 0 behind origin/main, clean" ]]'
echo c > "$stack_tree/untracked"
cmd="bash scripts/stack-confirm-tree.sh $stack_id \"$stack_tree\""
assert "tree approval: a dirty tree" '[[ "$(guard_reason "$cmd")" == *", dirty" ]]'
rm "$stack_tree/untracked"
cmd="bash scripts/stack-confirm-tree.sh $stack_id \"$stack_tree\" && gh pr merge 1"
assert "tree approval with a merge: the reason names both" '[[ "$(guard_reason "$cmd")" == "$tree_reason"*"a pull request merge"* ]]'
check pass 'cat -n scripts/stack-confirm-tree.sh'
# R14: the guard's git calls start no program from the repo config.
fsmonitor_marker="$work_dir/fsmonitor-ran"
printf '#!/bin/sh\ntouch "%s"\n' "$fsmonitor_marker" > "$work_dir/fsmonitor.sh"; chmod +x "$work_dir/fsmonitor.sh"
git -C "$stack_tree" config core.fsmonitor "$work_dir/fsmonitor.sh"
git -C "$stack_tree" status --porcelain >/dev/null 2>&1 || true
assert "control: a plain git status runs the core.fsmonitor program" '[ -e "$fsmonitor_marker" ]'
rm -f "$fsmonitor_marker"
guard_reason "bash scripts/stack-confirm-tree.sh $stack_id \"$stack_tree\"" >/dev/null
assert "tree approval: the guard runs no core.fsmonitor program" '[ ! -e "$fsmonitor_marker" ]'
git -C "$stack_tree" config --unset core.fsmonitor

# Rule 5: approval records change only through the approval scripts.
records_reason="wStack: approval records change only through the approval scripts"
record="$HOME/.wstack/stacks/x/confirmed/tree-1"
assert "rule 5: Write into confirmed/: ask" '[ "$(decide_in "$feature_repo" Write "" "$record")" = "ask" ]'
assert "rule 5: Write elsewhere: pass" '[ "$(decide_in "$feature_repo" Write "" "$HOME/.wstack/stacks/x/notes.md")" = "pass" ]'
assert "rule 5: Write to a ~ path: ask" '[ "$(decide_in "$feature_repo" Write "" "~/.wstack/stacks/x/confirmed/tree-1")" = "ask" ]'
assert "rule 5: Write with .. into confirmed/: ask" '[ "$(decide_in "$HOME/.wstack/stacks/x/runs" Write "" "../confirmed/tree-1")" = "ask" ]'
assert "rule 5: Edit into confirmed/: ask" '[ "$(decide_in "$feature_repo" Edit "" "$record")" = "ask" ]'
assert "rule 5: Read of confirmed/: pass" '[ "$(decide_in "$feature_repo" Read "" "$record")" = "pass" ]'
write_reason="$(jq -n --arg file "$record" '{tool_name:"Write", tool_input:{file_path:$file, content:"x"}, cwd:"/"}' \
  | "$BASH" "$guard" | jq -r '.hookSpecificOutput.permissionDecisionReason' | sed '/^If you say yes: /d')"
assert "rule 5: the Write reason" '[ "$write_reason" = "$records_reason" ]'
check ask 'echo ok > ~/.wstack/stacks/x/confirmed/subs-1'
assert "rule 5: the Bash reason" '[ "$(guard_reason "echo ok > ~/.wstack/stacks/x/confirmed/subs-1")" = "$records_reason" ]'
# The approval script passes rule 5. Rule 1 asks on it with its own reason.
assert "rule 5: the approval script is left to rule 1" '[ "$(guard_reason "bash scripts/stack-confirm-tree.sh x /w")" = "unknown tree" ]'
assert "rule 5: the approval script may name the folder" '[ "$(guard_reason "bash scripts/stack-confirm-tree.sh x ~/.wstack/stacks/x/confirmed")" = "unknown tree" ]'
# The script name in a comment or an argument is not an approval script call.
check ask  'echo x > ~/.wstack/stacks/a/confirmed/tree-1 # stack-confirm-subs.sh'
check ask  'tee ~/.wstack/stacks/a/confirmed/t stack-confirm-subs.sh'
# A command substitution inside an approval script call is judged like any other text.
check ask  'stack-confirm-subs.sh x `cp /etc/hosts ~/.wstack/stacks/a/confirmed/z`'
check ask  'stack-confirm-subs.sh x $(cp a ~/.wstack/stacks/a/confirmed/z)'

# Rule 2: substitution approval (spec section 8, rulings R32-R34). The prompt shows 9 lines (spike S-h).
subs_file="$HOME/.wstack/stacks/$stack_id/substitutions.md"
write_subs_table() {  # <data rows> [<cell text>]: a made-up table, then subs_sha is its sha256
  local n
  { printf 'Table hash: %064d\n\n' 0
    printf '| service | remote resource | status | local substitute | known gaps |\n|---|---|---|---|---|\n'
    for n in $(seq -w 1 "$1"); do printf '| worker-a | key.%s | replaced | stub | gap %s%s |\n' "$n" "$n" "${2-}"; done
  } > "$subs_file"
  subs_sha="$(shasum -a 256 "$subs_file")"; subs_sha="${subs_sha%% *}"
}
mismatch_reason="wStack: table file does not match the hash"
write_subs_table 12
subs_reason="wStack stack $stack_id: approve these substitutions ($subs_sha), full table: $subs_file"
for n in 01 02 03 04 05 06 07 08 09; do subs_reason+=$'\n'"| worker-a | key.$n | replaced | stub | gap $n |"; done
subs_reason+=$'\n'"(+3 more rows in the file)"
subs_call="bash scripts/stack-confirm-subs.sh $stack_id $subs_sha"
assert "rule 2: ask" '[ "$(decide "$subs_call")" = "ask" ]'
assert "rule 2: the approve line, the first 9 data rows, and the more line" '[ "$(guard_reason "$subs_call")" = "$subs_reason" ]'
assert "rule 2: 12 data rows give 11 reason lines" '[ "$(guard_reason "$subs_call" | wc -l | tr -d " ")" = 11 ]'
mkdir -p "$work_dir/failing-shasum"; printf '#!/bin/sh\necho "shasum broke" >&2\nexit 1\n' > "$work_dir/failing-shasum/shasum"
chmod +x "$work_dir/failing-shasum/shasum"; rm -f "$HOME/.wstack/errors.log"
assert "rule 2: a failed shasum: the mismatch reason, and errors.log names it" '[ "$(PATH="$work_dir/failing-shasum:$PATH" guard_reason "$subs_call")" = "$mismatch_reason" ] && grep -q "guard.sh: shasum failed on .*: shasum broke" "$HOME/.wstack/errors.log"'
rm -f "$HOME/.wstack/errors.log"
# R32: each spelling that rule 5 exempts asks with rule 2: one per command_prefix word, and quoted paths.
for spelling in "X=1 stack-confirm-subs.sh" "env stack-confirm-subs.sh" "command stack-confirm-subs.sh" \
  "sudo stack-confirm-subs.sh" "nice stack-confirm-subs.sh" "time stack-confirm-subs.sh" "exec stack-confirm-subs.sh" \
  "eval stack-confirm-subs.sh" "{ stack-confirm-subs.sh" "! stack-confirm-subs.sh" "bash ./scripts/stack-confirm-subs.sh" \
  "sh scripts/stack-confirm-subs.sh" "zsh /p/scripts/stack-confirm-subs.sh" "bash \"/p/scripts/stack-confirm-subs.sh\"" \
  "'/p/scripts/stack-confirm-subs.sh'" "env X=1 command \"./stack-confirm-subs.sh\"" "if true; then stack-confirm-subs.sh" \
  "for i in 1; do stack-confirm-subs.sh" "if false; then :; else stack-confirm-subs.sh"; do
  cmd="$spelling $stack_id $subs_sha"
  assert "rule 2: $cmd: the table reason" '[ "$(guard_reason "$cmd")" = "$subs_reason" ]'
  cmd="$spelling x ~/.wstack/stacks/x/confirmed/subs-1"
  assert "rule 2: $cmd: exempt from rule 5, asked by rule 2" '[ "$(guard_reason "$cmd")" = "$mismatch_reason" ]'
done
# R58: a plain call with a failed precondition asks with the mismatch reason.
for cmd in "bash scripts/stack-confirm-subs.sh $stack_id $(printf '%064d' 0)" \
  "bash scripts/stack-confirm-subs.sh $stack_id $(printf '%s' "$subs_sha" | tr a-f A-F)" \
  "bash scripts/stack-confirm-subs.sh no-such-stack $subs_sha" \
  "bash scripts/stack-confirm-subs.sh $stack_id/. $subs_sha" \
  "bash scripts/stack-confirm-subs.sh $stack_id" "bash scripts/stack-confirm-subs.sh"; do
  assert "rule 2: $cmd: asks with the mismatch reason" '[ "$(decide "$cmd")" = "ask" ] && [ "$(guard_reason "$cmd")" = "$mismatch_reason" ]'
done
# R58: a call that the guard cannot read as the plain form asks with the cannot-read reason, even when the hash matches.
cannot_read_reason="wStack: a substitution approval in a form the guard cannot read. Run stack-confirm-subs.sh <id> <sha> as a plain command"
for cmd in "$subs_call 2>&1" "$subs_call 2>/dev/null" "$subs_call # note" "nice -n 5 $subs_call" \
  "echo $stack_id $subs_sha | xargs bash scripts/stack-confirm-subs.sh" \
  "bash -c 'stack-confirm-subs.sh $stack_id $subs_sha'" "sh -c \"stack-confirm-subs.sh $stack_id $subs_sha\"" \
  "bash -c 'stack-confirm-subs.sh x ~/.wstack/stacks/x/confirmed/subs-1'" \
  "X=/p/stack-confirm-subs.sh cp f ~/.wstack/stacks/x/confirmed/subs-1" \
  "$subs_call extra" \
  "bash -c 'stack-confirm-subs.sh x y' /p/stack-confirm-subs.sh $stack_id $subs_sha" \
  "bash -c '\"\$0\" \"\$X\" \"\$Y\"' /p/stack-confirm-subs.sh $stack_id $subs_sha" \
  "bash scripts/stack-confirm-subs.sh \$ID $subs_sha" "bash scripts/stack-confirm-subs.sh $stack_id \`cat\`" \
  "bash 'scripts/stack-confirm-subs.sh $stack_id $subs_sha"; do
  assert "rule 2: $cmd: asks with the cannot-read reason" '[ "$(decide "$cmd")" = "ask" ] && [ "$(guard_reason "$cmd")" = "$cannot_read_reason" ]'
done
# R57: two or more calls in one command show no table rows.
cmd="$subs_call; bash scripts/stack-confirm-subs.sh worker-a-1a2b3c4d $(printf '%064d' 0)"
assert "rule 2: two calls in one command" '[ "$(guard_reason "$cmd")" = "wStack: one substitution approval per command (this command has 2)" ]'
cmd="$subs_call && $subs_call 2>&1 | xargs bash scripts/stack-confirm-subs.sh"
assert "rule 2: plain and other calls all count" '[ "$(guard_reason "$cmd")" = "wStack: one substitution approval per command (this command has 3)" ]'
old_subs_call="$subs_call"
write_subs_table 12 ", changed"
assert "rule 2: a changed file gives the mismatch reason" '[ "$(guard_reason "$old_subs_call")" = "$mismatch_reason" ]'
# Other reasons come first, so the 9 visible lines never hide them.
write_subs_table 12
assert "rule 2 with a merge: the merge text comes first" '[ "$(guard_reason "$subs_call && gh pr merge 1")" = "wStack guard: a pull request merge. This step cannot be undone."$'"'"'\n'"'"'"$subs_reason" ]'
cmd="$subs_call; echo x > ~/.wstack/stacks/a/confirmed/subs-1"
assert "rule 2 with a record write: the rule 5 reason comes first" '[ "$(guard_reason "$cmd")" = "$records_reason"$'"'"'\n'"'"'"$subs_reason" ]'
cmd="bash scripts/stack-confirm-tree.sh $stack_id \"$stack_tree\" && $subs_call"
assert "rule 2 with rule 1: both reasons" '[ "$(guard_reason "$cmd")" = "$tree_reason"$'"'"'\n'"'"'"$subs_reason" ]'
write_subs_table 9
cmd="bash scripts/stack-confirm-subs.sh $stack_id $subs_sha"
assert "rule 2: 9 data rows give 10 lines and no more line" '[ "$(guard_reason "$cmd" | wc -l | tr -d " ")" = 10 ] && [[ "$(guard_reason "$cmd")" != *"more rows"* ]]'
write_subs_table 1 $'\033[1A\033[2K'
cmd="bash scripts/stack-confirm-subs.sh $stack_id $subs_sha"
assert "rule 2: a control character in a row shows as a space" '[[ "$(guard_reason "$cmd")" == *"| gap 1 [1A [2K |" ]]'
check pass 'cat -n scripts/stack-confirm-subs.sh'

# Rule 6: raw Docker output while a stack is up. The rule 1 plan above has no status.
check pass 'docker logs abc'
up_plan="$HOME/.wstack/stacks/up-stack/plan.json"
mkdir -p "$(dirname "$up_plan")"; echo '{"status": "up"}' > "$up_plan"
check ask  'docker logs abc'
check ask  'docker compose -p p logs'
check ask  'docker --context x logs abc'
check ask  'docker "logs" abc'
check ask  "docker 'exec' c sh"
check ask  'docker attach abc'
check ask  'docker container attach abc'
check ask  'docker compose attach w'
check ask  'docker compose run w env'
check pass 'docker ps'
check pass 'docker compose up -d'
check pass 'docker compose down'
assert "rule 6: the reason" '[ "$(guard_reason "docker logs abc")" = "wStack: a stack is up; use scripts/stack-logs.sh for redacted logs" ]'
rm -rf "$HOME/.wstack/stacks/up-stack"
mkdir -p "$HOME/.wstack/stacks/corrupt-up"; printf 'not json' > "$HOME/.wstack/stacks/corrupt-up/plan.json"; rm -f "$HOME/.wstack/errors.log"
check pass 'docker logs abc'
assert "rule 6: a plan.json that jq cannot read: errors.log names it" 'grep -q "guard.sh: cannot read .*corrupt-up/plan.json (jq exit 5)" "$HOME/.wstack/errors.log"'
rm -rf "$HOME/.wstack/stacks/corrupt-up" "$HOME/.wstack/errors.log"

# Review Focus 4: a separator inside quotes does not split the read-only check. Text that runs as code keeps today's split.
check pass 'grep -nE "a|gh pr merge|b" file'
check pass "grep -E 'a|b' f | head -1"
check pass "grep \"it's|gh pr merge\" f"
check pass 'grep -E "a\"|gh pr merge" f'
check ask  'cat "a\"b"; gh pr merge 5; cat "x"'
check ask  'bash -c "gh pr merge 1"'
check ask  "grep 'a|b' f; gh pr merge 5"
check ask  'cat \"; gh pr merge 5; cat \"'
check ask  "cat \\'; gh pr merge 5; cat \\'"
check ask  $'cat "a\ncat "; gh pr merge 5; cat "\ncat"'
check ask  $'cat x # it\'s\ncat y; gh pr merge 5; cat \'\ncat\''
# Ruling RF2e: quiet_check.py makes the exemption copy. If that call fails, the exemption does not apply.
mkdir -p "$work_dir/failing-python"; printf '#!/bin/sh\nexit 1\n' > "$work_dir/failing-python/python3"
chmod +x "$work_dir/failing-python/python3"
assert "a failed exemption copy: no exemption" '[ "$(PATH="$work_dir/failing-python:$PATH" decide "grep -n \"gh pr merge\" notes.md")" = ask ]'

# The kill switch: ~/.wstack/guard-off lets every step through, except a visible step in quiet mode.
touch "$HOME/.wstack/guard-off"
check pass 'gh pr merge 1'
check pass 'git push origin main'
assert "kill switch: Write into confirmed/: pass" '[ "$(decide_in "$feature_repo" Write "" "$HOME/.wstack/stacks/x/confirmed/tree-1")" = "pass" ]'
rm "$HOME/.wstack/guard-off"

# Quiet mode: a step that other people can see is denied and recorded as held.
risk_contract="$HOME/.wstack/risk-contract.json"
quiet_entries() { jq '[.[] | select(.source == "quiet")] | length' "$risk_contract" 2>/dev/null || echo 0; }
touch "$HOME/.wstack/quiet"
for cmd in 'git push' 'git push origin wstack/x' 'git -C /x push -u origin wstack/x' 'echo ok && git push' \
  'gh pr create --title x --body y' 'gh pr comment 1 --body x' 'gh pr review 1 --approve' 'gh pr edit 1 --title x' \
  'gh pr merge 1' 'gh pr close 1' 'gh pr ready 1' 'gh pr reopen 1' 'gh pr -R acme/x comment 1 --body x' \
  'gh issue create --title x' 'gh issue comment 1 --body x' 'gh issue close 1' \
  'gh release create v1' 'gh release upload v1 f.zip' 'gh release delete v1' \
  'gh repo create acme/x' 'gh repo delete acme/x' 'gh repo edit acme/x' 'gh repo rename y' 'gh repo archive acme/x' \
  'gh api -X POST repos/acme/x/issues' 'gh api --method DELETE repos/acme/x' 'gh api repos/acme/x/issues -f title=x' \
  'gh api repos/acme/x/labels -F name=x' 'gh api repos/acme/x/issues --input body.json' \
  'npm publish' 'docker push img:1' 'terraform apply' 'npx wrangler deploy' \
  'cf r2 objects put k --bucket-name b --file f.webp' 'cf r2 objects delete k --bucket-name b' \
  'cf r2 objects bulk-delete --bucket-name b' \
  'python3 /p/jira.py comment ACME-1 "done"' 'python3 /p/jira.py comment-edit ACME-1 10 "x"' \
  'python3 /p/jira.py update ACME-1 --summary x' 'jira.py create --project ACME --summary x --type Task' \
  'python3 /p/jira.py link ACME-1 --blocks ACME-2' 'python3 /p/jira.py unlink ACME-1 --blocks ACME-2' \
  'curl -X POST https://api.example.com/x' 'curl -sd x https://api.example.com/x' \
  "curl --json '{}' https://api.example.com/x" 'curl -F f=@a.png https://api.example.com/x' \
  'curl -T a.txt https://files.example.com/' 'curl -d x http://localhost.example.com/x' \
  'curl -d x http://localhost:3000/a https://api.example.com/b' 'wget --post-data=x https://api.example.com/x' \
  'wget --method=DELETE https://api.example.com/x' 'bash -c "gh pr merge 1"'; do
  before="$(quiet_entries)"; actual="$(decide "$cmd")"
  assert "quiet: deny and one held entry: $cmd" '[ "$actual" = deny ] && [ "$(quiet_entries)" = "$((before + 1))" ]'
done
quiet_reason="wStack quiet mode: held a pull request write. It waits in the held list: run wstack-mode.sh report. Quiet comes from ~/.wstack/quiet. To let the step through, the user approves wstack-mode.sh quiet off."
assert "quiet: the deny reason" '[ "$(guard_reason "gh pr merge 7")" = "$quiet_reason" ]'
assert "quiet: the held entry" '[ "$(jq -c ".[-1] | [.source, .category, .decision, .command, .cwd]" "$risk_contract")" = "$(jq -cn --arg cwd "$feature_repo" "[\"quiet\", \"a pull request write\", \"hold\", \"gh pr merge 7\", \$cwd]")" ]'
before="$(quiet_entries)"
for cmd in 'git commit -m x' 'git push --dry-run' 'gh pr list' 'gh pr view 1' 'gh api repos/acme/x/pulls' \
  'gh issue list' 'gh release list' 'gh repo view acme/x' 'cf r2 objects list --bucket-name b' \
  'python3 /p/jira.py get ACME-1' 'python3 /p/jira.py search "project = ACME"' \
  'curl https://api.example.com/x' 'curl -X POST http://localhost:3000/x' 'curl -d x localhost:8080/api' \
  'curl -sd x http://127.0.0.1:9/a' 'wget https://example.com/f.zip' 'grep -n "git push" notes.md'; do
  check pass "$cmd"
done
assert "quiet: a step nobody else sees adds no held entry" '[ "$(quiet_entries)" = "$before" ]'
check ask  'cf r2 buckets delete b'
# A failed record still denies: a cwd that is not absolute makes risk-record.sh exit 2.
rm -f "$HOME/.wstack/errors.log"
assert "quiet: a failed record still denies" '[ "$(decide_in "not/absolute" Bash "git push")" = deny ]'
assert "quiet: a failed record: errors.log names it" 'grep -q "guard.sh: risk-record.sh quiet record in not/absolute (exit 2): " "$HOME/.wstack/errors.log"'
rm -f "$HOME/.wstack/errors.log"
# Ruling RF2: quiet mode reads shell words, so quotes and comments hide no visible step. Each line is <command>|<category>.
while IFS='|' read -r cmd category; do
  before="$(quiet_entries)"; actual="$(decide "$cmd")"
  assert "quiet: $category: $cmd" '[ "$actual" = deny ] && [ "$(quiet_entries)" = "$((before + 1))" ] && [ "$(jq -r ".[-1].category" "$risk_contract")" = "$category" ]'
done <<'EOF'
git push|a git push
git -C "/a b" push origin wstack/x|a git push
git -C '/a b' push|a git push
git push origin fix--dry-run-flag|a git push
git push origin wstack/x # --dry-run|a git push
bash -c "git -C '/a b' push"|a git push
git -C "/a;b" push|a git push
"gh" pr merge 1|a pull request write
gh pr "merge" 1|a pull request write
gh pr comment 1 --body "a;b"|a pull request write
gh issue "comment" 1 -b x|an issue write
gh issue close 1|an issue write
gh release upload v1 f.zip|a release write
gh repo delete acme/x|a repository write
gh repo fork acme/x|a repository write
"gh" api -X POST repos/acme/x/issues|a GitHub API write
cf r2 objects "put" k --bucket-name b|an R2 object write
python3 /p/jira.py comment ACME-1 x|a Jira write
curl "-d" x https://api.example.com/x|an HTTP write
wget --post-data=x https://api.example.com/x|an HTTP write
npm publish|a deploy or publish (npm publish)
docker push img:1|a deploy or publish (docker push)
docker image push img:1|an image push
docker compose push|an image push
docker compose -f c.yml push worker-a|an image push
docker-compose push|an image push
docker build --push -t img:1 .|an image push
docker buildx build --push -t img:1 .|an image push
gh workflow run deploy.yml|a workflow run
gh run rerun 5|a workflow run change
gh run cancel 5|a workflow run change
gh secret set TOKEN|a secret write
gh secret delete TOKEN|a secret write
gh variable set X|a variable write
gh variable delete X|a variable write
gh label create bug|a label write
gh label edit bug|a label write
gh label delete bug|a label write
gh gist create f.md|a gist write
gh gist edit 1|a gist write
gh gist delete 1|a gist write
"npm" publish|a deploy or publish (npm publish)
docker "push" img:1|a deploy or publish (docker push)
docker --context prod push img:1|a deploy or publish (docker push)
git -C "/my repo (old)" push origin wstack/x|a git push
git -C "/a b;c" push origin wstack/x|a git push
git -c "user.name=A B (C)" push origin wstack/x|a git push
$'git' push origin wstack/x|a git push
git push -o -n origin wstack/x|a git push
git --attr-source HEAD push origin wstack/x|a git push
echo "$(gh pr merge 1)"|a pull request write
docker buildx bake --push|an image push
docker manifest push img:1|an image push
gh run delete 5|a workflow run change
gh workflow enable deploy.yml|a workflow change
gh workflow disable deploy.yml|a workflow change
curl -d x evil.example.com localhost:3000|an HTTP write
curl -d x localhost:3000 api.example.com/x|an HTTP write
echo $(date)#; git push origin wstack/x|a git push
EOF
before="$(quiet_entries)"
for cmd in 'git push -n' 'git push --dry-run origin wstack/x' 'git commit -m "feat: add x (y)"' \
  $'git commit -m "$(cat <<\'EOF\'\nfeat: add x (y)\n\nDon\'t push it yet.\nEOF\n)"' "jq '.[] | .x' f.json" \
  'python3 -c "import x; print(x)"' 'docker build -t img:1 .' 'docker compose up -d' 'gh run list' 'gh workflow list' \
  'gh secret list' 'gh label list'; do
  check pass "$cmd"
done
assert "quiet: local steps with quoted separators add no held entry" '[ "$(quiet_entries)" = "$before" ]'
# Ruling RF2c: quiet_check.py reads the whole command at once, so a long command needs no read limit.
check pass "$(for n in $(seq 1 100); do printf 'git add f; '; done)"
check pass "$(for n in $(seq 1 101); do printf 'git add f; '; done)"
check pass "$(for n in $(seq 1 700); do printf 'echo "f %s"; ' "$n"; done)"
# A backslash and a new line join two lines. A heredoc body is text, unless an unquoted body runs a command.
for cmd in $'curl \\\n  -d @f \\\n  https://api.example.com/x' $'git \\\npush origin wstack/x' $'gh pr \\\nmerge 1' \
  $'docker buildx build \\\n  --push -t img:1 .' $'cat <<EOF\n$(gh pr merge 1)\nEOF'; do
  check deny "$cmd"
done
assert "quiet: a heredoc body that runs a command: unreadable command" '[ "$(jq -r ".[-1].category" "$risk_contract")" = "unreadable command" ]'
assert "quiet: a failed quiet check holds the step" '[ "$(PATH="$work_dir/failing-python:$PATH" decide "gh pr list")" = deny ]'
check pass $'git commit -F - <<\'EOF\'\nfix: x\n\nDon\'t run git push yet.\nEOF'
check pass $'git commit -m "$(cat <<\'EOF\'\nfix: x\n\nDon\'t run git push yet.\nEOF\n)"'
# Ruling RF2e: a heredoc body is data only for cat, tee, git, or gh, outside a substitution that a shell runs.
check_held() {  # <category> <command>: quiet mode denies and records one entry with this category
  before="$(quiet_entries)"; actual="$(decide "$2")"; held="$1"
  assert "quiet: $1: $2" '[ "$actual" = deny ] && [ "$(quiet_entries)" = "$((before + 1))" ] && [ "$(jq -r ".[-1].category" "$risk_contract")" = "$held" ]'
}
check_held "a git push" $'bash <<\'EOF\'\ngit push origin wstack/x\nEOF'
check_held "an HTTP write" $'bash -s <<EOF\ncurl -d @body.json https://api.example.com/x\nEOF'
check_held "a git push" $'eval "$(cat <<\'EOF\'\ngit push origin wstack/x\nEOF\n)"'
check_held "a git push" $'python3 <<\'EOF\'\ngit push origin wstack/x\nEOF'
check_held "a pull request write" $'cat <<\'EOF\' | sh\ngh pr merge 1\nEOF'
# Re-review 3: a backtick substitution is read as $( ) is, and every word after a pipe is a shell word.
for cmd in $'eval `cat <<\'EOF\'\ngit push origin wstack/x\nEOF\n`' $'`cat <<\'EOF\'\ngit push origin wstack/x\nEOF\n`' \
  $'eval "`cat <<\'EOF\'\ngit push origin wstack/x\nEOF\n`"' $'cat <<\'EOF\' | bash; echo done\ngit push origin wstack/x\nEOF' \
  $'(cat <<\'EOF\' | bash)\ngit push origin wstack/x\nEOF' $'cat <<\'EOF\' | sh>run.log\ngit push origin wstack/x\nEOF' \
  $'cat <<\'EOF\' | tee >(bash)\ngit push origin wstack/x\nEOF' $'cat <<\'EOF\' | "bash"\ngit push origin wstack/x\nEOF' \
  $'cat <<\'EOF\' |\ngit push origin wstack/x\nEOF\nbash'; do
  check_held "a git push" "$cmd"
done
# Ruling RF2h: a body is dropped only when its line is plain: no pipe, no process substitution, a file after each redirect.
for cmd in $'cat <<\'EOF\' > >(bash)\ngit push origin wstack/x\nEOF' $'tee <<\'EOF\' >(bash)\ngit push origin wstack/x\nEOF' \
  $'cat <<\'EOF\' >(sh) > f\ngit push origin wstack/x\nEOF' \
  $'while read -r line; do eval "$line"; done < <(cat <<\'EOF\'\ngit push origin wstack/x\nEOF\n)'; do
  check_held "a git push" "$cmd"
done
check pass $'cat <<\'EOF\' > f\ngit push origin wstack/x\nEOF'
check pass $'cat <<\'EOF\' >> f\ngit push origin wstack/x\nEOF'
check pass $'cat > f <<\'EOF\'\nRun git push later.\nEOF'
check pass $'tee notes.md <<\'EOF\'\ngit push origin wstack/x\nEOF'
check pass 'curl -X POST localhost:3000/x -o out.json'
# Ruling RF2c: under /bin/bash, quiet mode decides a long command well inside the 10 s hook timeout.
now_ms() { python3 -c 'import time; print(int(time.time() * 1000))'; }
timed_decision() {  # <command>: sets decision and elapsed_ms for the guard under /bin/bash
  local start_ms; start_ms="$(now_ms)"
  decision="$(jq -n --arg cmd "$1" --arg cwd "$feature_repo" '{tool_name:"Bash", tool_input:{command:$cmd}, cwd:$cwd}' \
    | /bin/bash "$guard" | jq -r '.hookSpecificOutput.permissionDecision')"
  elapsed_ms=$(( $(now_ms) - start_ms ))
}
long_text="$(for n in $(seq 1 700); do printf 'word%04d ' "$n"; done)"
long_curl="curl -X POST https://api.example.com/x -H 'Content-Type: application/json' -d '{\"text\": \"$long_text\"}'"
timed_decision "$long_curl"
assert "quiet: a ${#long_curl}-character command under /bin/bash: deny in under 1 s (took $elapsed_ms ms)" '[ "${#long_curl}" -ge 6000 ] && [ "$decision" = deny ] && [ "$elapsed_ms" -lt 1000 ]'
timed_decision "$(for n in $(seq 1 700); do printf 'cat f%s; ' "$n"; done)grep 'a|b' f; gh pr merge 1"
assert "quiet: 700 segments under /bin/bash: deny in under 1 s (took $elapsed_ms ms)" '[ "$decision" = deny ] && [ "$elapsed_ms" -lt 1000 ]'
# Ruling RF2e: the read-only check no longer scans a long line in bash.
prose="$(for n in $(seq 1 120); do printf 'The deploy step %s finished in time and the cache stayed warm, so no retry ran. ' "$n"; done)"
long_comment="gh pr comment 1 --body \"$prose (a; b) (c|d) (e; f)\""
timed_decision "$long_comment"
assert "quiet: a ${#long_comment}-character gh pr comment under /bin/bash: deny in under 1 s (took $elapsed_ms ms)" '[ "${#long_comment}" -ge 9600 ] && [ "$decision" = deny ] && [ "$elapsed_ms" -lt 1000 ]'
# Review Focus 3: quiet mode and the kill switch together still deny a visible step.
touch "$HOME/.wstack/guard-off"
check deny 'git push'
check deny 'gh pr merge 1'
check pass 'cf r2 buckets delete b'
rm "$HOME/.wstack/guard-off" "$HOME/.wstack/quiet"

# Ruling RF2: under bash 3.2, a long command gets its decision well inside the 10 s hook timeout.
timed_decision "$(for n in $(seq 1 700); do printf 'cat f%s; ' "$n"; done)grep 'a|b' f; gh pr merge 1"
assert "700 segments under /bin/bash: ask in under 2 s (took $elapsed_ms ms)" '[ "$decision" = ask ] && [ "$elapsed_ms" -lt 2000 ]'
timed_decision "$long_curl"
assert "a ${#long_curl}-character command under /bin/bash: pass in under 1 s (took $elapsed_ms ms)" '[ -z "$decision" ] && [ "$elapsed_ms" -lt 1000 ]'
timed_decision "$long_comment"
assert "a ${#long_comment}-character gh pr comment under /bin/bash: pass in under 1 s (took $elapsed_ms ms)" '[ -z "$decision" ] && [ "$elapsed_ms" -lt 1000 ]'

# Rule 7 (design decision 5, rulings RF3a and RF3b): the mode files change only through wstack-mode.sh and risk-record.sh.
guard_output() {  # <tool> <command> [<file_path>] [<cwd>] -> the guard's JSON, or nothing
  jq -n --arg tool "$1" --arg cmd "$2" --arg file "${3-}" --arg cwd "${4:-$feature_repo}" \
    '{tool_name:$tool, tool_input:{command:$cmd}, cwd:$cwd} | if $file == "" then . else .tool_input.file_path = $file end | .agent_type = (env.AGENT_TYPE // null)' \
    | "$BASH" "$guard"
}
run_guard() {  # <tool> <command> [<file_path>] [<cwd>]: sets decision ("pass" for no output) and reason
  local output; output="$(guard_output "$@")"
  decision="$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecision // empty')"; decision="${decision:-pass}"
  reason="$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' | sed '/^If you say yes: /d')"
}
mode_files_reason="wStack: mode files change only through wstack-mode.sh and risk-record.sh"
away_on_reason="wStack: only the user turns away mode on"
personal_reason="wStack: only the user adds a personal repository"
for cmd in 'bash /p/scripts/wstack-mode.sh away on' 'wstack-mode.sh away "on"' 'bash -c "wstack-mode.sh away on"'; do
  run_guard Bash "$cmd"
  assert "rule 7: $cmd: asks" '[ "$decision" = ask ] && [ "$reason" = "$away_on_reason" ]'
done
for cmd in 'bash /p/scripts/wstack-mode.sh away off' 'wstack-mode.sh quiet on' 'wstack-mode.sh status' \
  'bash /p/scripts/wstack-mode.sh report --since 2026-11-29T00:00:00Z' 'cat ~/.wstack/risk-contract.json' \
  'bash /p/scripts/risk-record.sh lookup --cwd /w --command "npm test"' \
  'bash /p/scripts/risk-record.sh lookup --cwd /w --command "rm ~/.wstack/quiet" 2>&1' 'ls ~/.wstack' 'cat ~/.wstack/away'; do
  check pass "$cmd"
done
# Rulings RF3e and RF3f: quiet off asks. Any call but away off, quiet on, status, and report asks (review issue 2).
quiet_off_reason="wStack: only the user turns quiet mode off" mode_call_reason="wStack: the guard cannot read this wstack-mode.sh call, so only the user runs it"
mode_call_forms=('for m in away quiet; do bash scripts/wstack-mode.sh $m on; done' 'bash scripts/wstack-mode.sh "$(printf away)" on' \
  "bash scripts/wstack-mode.sh a''way on" "bash -c 'bash scripts/wstack-mode.sh away on' wstack-mode.sh away off")
for cmd in "${mode_call_forms[@]}"; do run_guard Bash "$cmd"; assert "rule 7: $cmd: asks (RF3f)" '[ "$decision" = ask ] && [ "$reason" = "$mode_call_reason" ]'; done
run_guard Bash 'bash scripts/wstack-mode.sh quiet off'
assert "rule 7: quiet off asks (RF3e)" '[ "$decision" = ask ] && [ "$reason" = "$quiet_off_reason" ]'
# Ruling RF3g adds the last two: the text names .wstack and a mode file name as a word.
for cmd in 'touch ~/.wstack/away' 'rm -f "$HOME/.wstack/quiet"' 'echo "[]" > ~/.wstack/risk-contract.json' \
  'touch ~/.wstack/guard-off' 'echo /w/example-service >> ~/.wstack/personal-repos.txt' 'cd ~/.wstack && touch away' 'touch "$HOME/.wstack/"away' \
  'rm -rf ~/.wstack' 'mv "$HOME/.wstack/" /tmp/wstack-old'; do
  run_guard Bash "$cmd"
  assert "rule 7: $cmd: asks with the mode files reason (RF3a)" '[ "$decision" = ask ] && [ "$reason" = "$mode_files_reason" ]'
done
# Ruling RF3h: rule 7 comes before the kill switch. So quiet mode stays on, and the visible step after it stays held.
touch "$HOME/.wstack/guard-off" "$HOME/.wstack/quiet"
run_guard Bash 'bash scripts/wstack-mode.sh quiet off'; assert "kill switch and quiet: quiet off asks (RF3h)" '[ "$decision" = ask ] && [ "$reason" = "$quiet_off_reason" ]'
for cmd in 'rm -f ~/.wstack/quiet' 'rm -rf ~/.wstack'; do run_guard Bash "$cmd"; assert "kill switch and quiet: $cmd asks (RF3h)" '[ "$decision" = ask ] && [ "$reason" = "$mode_files_reason" ]'; done
run_guard Write "" "$HOME/.wstack/quiet"; assert "kill switch and quiet: a Write of the quiet flag asks (RF3h)" '[ "$decision" = ask ] && [ "$reason" = "$mode_files_reason" ]'
run_guard Bash 'gh pr comment 1 --body done'; assert "kill switch and quiet: gh pr comment stays held (RF3h)" '[ "$decision" = deny ]'
rm "$HOME/.wstack/guard-off" "$HOME/.wstack/quiet"
run_guard Write "" "~/.wstack/risk-contract.json"
assert "rule 7: Write to the risk contract: ask" '[ "$decision" = ask ] && [ "$reason" = "$mode_files_reason" ]'
run_guard Edit "" "$HOME/.wstack/personal-repos.txt"
assert "rule 7: Edit of the personal list: ask (RF3a)" '[ "$decision" = ask ] && [ "$reason" = "$mode_files_reason" ]'
assert "rule 7: Write elsewhere in ~/.wstack: pass" '[ "$(decide_in "$feature_repo" Write "" "$HOME/.wstack/notes.md")" = pass ]'
run_guard Bash 'bash /p/scripts/wstack-mode.sh personal add /w/example-service'
assert "rule 7: personal add asks (RF3b)" '[ "$decision" = ask ] && [ "$reason" = "$personal_reason" ]'
# The judge records its judgment with a plain risk-record.sh call. The step text quoted in it is not judged.
judge_call="bash /p/scripts/risk-record.sh --source judge --cwd /w --command \"gh pr merge 1 && git push origin main\" --category \"a pull request merge\" --undo yes --reach self --undo-steps \"gh pr reopen 1\" --reason \"a personal repository\""
AGENT_TYPE=wstack:risk-judge check pass "$judge_call"  # ruling RF3i
check ask  'bash /p/scripts/risk-record.sh --source judge --cwd /w --command x; gh pr merge 1'
check ask  'bash /p/scripts/risk-record.sh --source judge --cwd /w --command "$(gh pr merge 1)"'
check ask  'bash /p/scripts/risk-record.sh --source judge --cwd /w --command "`gh pr merge 1`"'
check ask  $'bash /p/scripts/risk-record.sh --source judge --cwd /w --command x\ngh pr merge 1'

# Rule 3 (spec sections 14 and 15, ruling R128): a stack hook install or uninstall asks and names each repository.
hooks_stack="worker-a-5e6f7a8b"; mkdir -p "$HOME/.wstack/stacks/$hooks_stack"
jq -n '{services: {"worker-a": {common_dir: "/w/worker-a/.git", chosen_tree: "/w/worker-a", trees: [{path: "/w/worker-a", branch: "feat/x", default_branch: "main"}]},
  "worker-b": {common_dir: "/w/worker-b/.git", chosen_tree: "/w/worker-b", trees: [{path: "/w/worker-b", branch: "main", default_branch: "main"}]}}}' \
  > "$HOME/.wstack/stacks/$hooks_stack/plan.json"
jq -n --arg id "$hooks_stack" '{"/w/worker-a/.git": {file: "/w/worker-a/.git/hooks/pre-push", sha256: "x", stacks: [$id]},
  "/w/client-c/.git": {file: "/w/client-c/.git/hooks/pre-push", sha256: "x", stacks: ["client-c-1"]}}' > "$HOME/.wstack/stacks/hooks.json"
cannot_list="the repositories could not be listed"
while IFS='|' read -r cmd expected; do
  run_guard Bash "$cmd"
  assert "rule 3: $cmd: asks and names each repository" '[ "$decision" = ask ] && [ "$reason" = "$expected" ]'
done <<EOF
bash scripts/stack-hooks.sh install $hooks_stack|wStack stack $hooks_stack: install the pre-push hook in these repositories: /w/worker-a/.git
bash scripts/stack-hooks.sh uninstall $hooks_stack|wStack stack $hooks_stack: uninstall the pre-push hook in these repositories: /w/worker-a/.git
/p/stack-hooks.sh uninstall|wStack every stack: uninstall the pre-push hook in these repositories: /w/client-c/.git, /w/worker-a/.git
bash scripts/stack-hooks.sh install no-such-stack|wStack stack no-such-stack: install the pre-push hook: $cannot_list (exit 2: unknown stack id: no-such-stack)
bash -c "stack-hooks.sh install $hooks_stack"|wStack: a stack-hooks.sh call that the guard cannot read: $cannot_list
EOF
check pass "bash scripts/stack-hooks.sh list install $hooks_stack"
check pass 'bash -n scripts/stack-hooks.sh'
PATH="$work_dir/failing-python:$PATH" run_guard Bash "bash scripts/stack-hooks.sh install $hooks_stack"
assert "rule 3: a failed list still asks and names the exit (R128)" '[ "$decision" = ask ] && [[ "$reason" == "wStack stack $hooks_stack: install the pre-push hook: $cannot_list (exit "* ]]'
mkdir -p "$work_dir/slow-python"; printf '#!/bin/sh\nsleep 20\n' > "$work_dir/slow-python/python3"; chmod +x "$work_dir/slow-python/python3"
start_ms="$(now_ms)"; PATH="$work_dir/slow-python:$PATH" run_guard Bash "bash scripts/stack-hooks.sh install $hooks_stack"
elapsed_ms=$(( $(now_ms) - start_ms ))
assert "rule 3: a list that hangs stops after 3 s and still asks (R128, took $elapsed_ms ms)" '[ "$decision" = ask ] && [[ "$reason" == *"$cannot_list (exit 124)" ]] && [ "$elapsed_ms" -lt 5000 ]'
# Rule 4 (spec sections 14 and 15, ruling R129): a push that skips the stack check, in a stack repository, asks.
feature_common="$(git -C "$feature_repo" rev-parse --path-format=absolute --git-common-dir)"
jq -n --arg dir "$feature_common" '{($dir): {"worker-a-5e6f7a8b": "wstack/feature"}}' > "$HOME/.wstack/stacks/index.json"
git -C "$feature_repo" worktree add -q --orphan -b wstack/tree "$HOME/feature tree"  # a folder with a space (R131)
for cmd in 'WSTACK_STACK_CHECK=skip git push origin wstack/feature' 'git push --no-verify origin wstack/feature' \
  'export WSTACK_STACK_CHECK=skip; git push -u origin wstack/feature' "WSTACK_STACK_CHECK=skip git -C \"$feature_repo\" push" \
  "git -C '$HOME/feature tree' push --no-verify origin x" "cd \"$feature_repo\" && git push --no-verify origin wstack/feature" \
  "cd ~/'feature tree' && git push --no-verify origin x" 'cd ../feature-repo && git push --no-verify origin wstack/feature' \
  "(cd \"$main_repo\" && ls) && git push --no-verify origin x" "x=\$(cd \"$main_repo\"; pwd); git push --no-verify origin x" \
  "pushd \"$feature_repo\" && git push --no-verify origin wstack/feature"; do  # R153: every folder the command visits counts
  run_cwd="$feature_repo"; [[ "$cmd" != *" -C "* && "$cmd" != cd* && "$cmd" != pushd* ]] || run_cwd="$main_repo"  # the -C or cd folder counts
  run_guard Bash "$cmd" "" "$run_cwd"
  assert "rule 4: $cmd: asks (R129)" '[ "$decision" = ask ] && [ "$reason" = "wStack: a push that skips the stack pre-push check in $feature_common, a stack repository" ]'
done
check pass 'git push origin wstack/feature'
check pass 'git commit --no-verify -m x && git push origin wstack/feature'
assert "rule 4: an unindexed repository: pass" '[ "$(decide_in "$main_repo" Bash "WSTACK_STACK_CHECK=skip git push origin wstack/x")" = pass ]'
assert "rule 4: a cd from a stack repository into an unindexed one: ask, the cwd counts too (R153)" '[ "$(decide_in "$feature_repo" Bash "cd \"$main_repo\" && git push --no-verify origin wstack/x")" = ask ]'
assert "rule 4: a cd from an unindexed repository into another one: pass (R153)" '[ "$(decide_in "$main_repo" Bash "cd \"$stack_main\" && git push --no-verify origin wstack/x")" = pass ]'
run_guard Bash 'cd "$X" && git push --no-verify origin x' "" "$main_repo"
assert "rule 4: a cd to a folder that is not literal: ask (R132)" '[ "$decision" = ask ] && [[ "$reason" == *"a folder the guard cannot read"* ]]'
cp "$HOME/.wstack/stacks/index.json" "$work_dir/index-kept"; printf 'not json' > "$HOME/.wstack/stacks/index.json"
rm -f "$HOME/.wstack/errors.log"
assert "rule 4: an index that jq cannot read: ask" '[ "$(decide_in "$main_repo" Bash "WSTACK_STACK_CHECK=skip git push origin wstack/x")" = ask ]'
assert "rule 4: an index that jq cannot read: errors.log names it" 'grep -q "guard.sh: cannot read .*index.json (jq exit 5)" "$HOME/.wstack/errors.log"'
rm -f "$HOME/.wstack/errors.log"
cp "$work_dir/index-kept" "$HOME/.wstack/stacks/index.json"

# Away mode (design "The guard in each mode", rulings RF3a-RF3d): the guard never asks. It allows or denies.
consent_entries() { jq '[.[] | select(.source == "consent")] | length' "$risk_contract" 2>/dev/null || echo 0; }
away_decisions=""
away() { run_guard "$@"; away_decisions+=" $decision"; }  # <tool> <command> [<file_path>] [<cwd>]: keeps each decision for RF3d
record_judgment() {  # <undo> <reach> <command> [<minutes ago>]: a judge entry for the command in $feature_repo
  python3 - "$repo_root/scripts/lib" "$feature_repo" "$@" <<'EOF'
import sys; sys.path.insert(0, sys.argv[1])
from datetime import datetime, timedelta, timezone; import risk_contract as rc
cwd, undo, reach, command = sys.argv[2:6]; level = rc.level_for(undo, reach)
when = datetime.now(timezone.utc) - timedelta(minutes=int(sys.argv[6]) if len(sys.argv) > 6 else 0)
rc.append({"time": when.strftime("%Y-%m-%dT%H:%M:%SZ"), "source": "judge", "cwd": cwd, "command": command,
           "category": "unknown", "undo": undo, "undo_steps": "x", "reach": reach, "level": level,
           "decision": rc.decision_for("judge", level, False), "reason": "test", "task_id": None})
EOF
}
no_judgment="wStack away mode: no risk judgment for this step in folder $feature_repo. Run the wstack:risk-judge agent on it with that folder, then run it again."
touch "$HOME/.wstack/away"
away Bash 'gh pr merge 1'; assert "away: no judgment: deny with the run-the-judge text" '[ "$decision" = deny ] && [ "$reason" = "$no_judgment" ]'
judge_call="bash \"$repo_root/scripts/risk-record.sh\" --source judge --cwd \"$feature_repo\" --command \"gh pr merge 1\" --category \"a pull request merge\" --undo yes --reach self --undo-steps \"gh pr reopen 1\" --reason \"a personal repository\""
AGENT_TYPE=wstack:risk-judge away Bash "$judge_call"; assert "away: the judge's record call passes" '[ "$decision" = pass ]'
bash -c "$judge_call" >/dev/null
away Bash 'gh pr merge 1'; assert "away: a fresh proceed judgment: allow" '[ "$decision" = allow ]'
multi_line_step=$'git commit -m "docs: x\n\nbody" && git push origin main'
multi_line_call="bash \"$repo_root/scripts/risk-record.sh\" --source judge --cwd \"$feature_repo\" --command '$multi_line_step' --category \"a push\" --undo yes --reach self --undo-steps \"git revert HEAD\" --reason \"a personal repository\""
AGENT_TYPE=wstack:risk-judge away Bash "$multi_line_call"; assert "away: the judge's record call for a step with a quoted new line passes" '[ "$decision" = pass ]'
bash -c "$multi_line_call" >/dev/null
away Bash "$multi_line_step"; assert "away: the recorded step with a new line: allow" '[ "$decision" = allow ]'
AGENT_TYPE=wstack:risk-judge away Bash "$multi_line_call > \"$HOME/.wstack/notes.md\""
assert "away: the judge's record call with a redirect is not a plain record call: deny" '[ "$decision" = deny ]'
AGENT_TYPE=wstack:risk-judge away Bash "$judge_call"$'\ngh pr merge 3'
assert "away: the judge's record call and a second command on a new line: deny" '[ "$decision" = deny ]'
for joiner in ';' '&&' '|' '&'; do
  AGENT_TYPE=wstack:risk-judge away Bash "$judge_call $joiner gh pr merge 3"
  assert "away: the judge's record call and a second command after $joiner: deny" '[ "$decision" = deny ]'
done
AGENT_TYPE=wstack:risk-judge away Bash "$judge_call --task ''"
assert "away: the judge's record call with an empty --task value passes" '[ "$decision" = pass ]'
record_judgment no self 'gh pr merge 2'
away Bash 'gh pr merge 2'; assert "away: a stop judgment: deny with its level and category" '[ "$decision" = deny ] && [ "$reason" = "wStack away mode: stop (level 3): a pull request merge" ]'
record_judgment yes others 'cf r2 buckets delete b'
away Bash 'cf r2 buckets delete b'; assert "away: a level 2 judgment: allow" '[ "$decision" = allow ]'
touch "$HOME/.wstack/quiet"
away Bash 'cf r2 buckets delete b'; assert "away and quiet: the level 2 judgment holds: deny" '[ "$decision" = deny ] && [ "$reason" = "wStack away mode: hold (level 2): an R2 bucket delete" ]'
held_before="$(jq length "$risk_contract")"
AGENT_TYPE=wstack:risk-judge away Bash "bash \"$repo_root/scripts/risk-record.sh\" --source judge --cwd \"$feature_repo\" --command \"cf r2 buckets delete b\" --category \"an R2 bucket delete\" --undo no --reach local --undo-steps \"git push origin abc:main\" --reason \"names git push\""
assert "RF6c (2): away and quiet: the judge's plain record call that names git push passes and holds nothing" \
  '[ "$decision" = pass ] && [ "$(jq length "$risk_contract")" = "$held_before" ]'
rm "$HOME/.wstack/quiet"
for stamp_step in "Write|$HOME/.wstack/stacks/s1/stamp.json" "Bash|echo '{}' > $HOME/.wstack/stacks/s1/stamp.json"; do
  if [ "${stamp_step%%|*}" = Write ]; then away Write "" "${stamp_step#*|}"; else away Bash "${stamp_step#*|}"; fi
  assert "RF6c (5): away: a ${stamp_step%%|*} of a stack stamp.json is denied" '[ "$decision" = deny ]'
done
for mode_step in "Bash|touch $HOME/.WSTACK/guard-off" "Bash|touch $HOME/.Wstack/guard-off" "Write|$HOME/.wstack/AWAY"; do
  if [ "${mode_step%%|*}" = Write ]; then away Write "" "${mode_step#*|}"; else away Bash "${mode_step#*|}"; fi
  assert "RF6c (6): away: ${mode_step#*|} is a mode file step: deny" '[ "$decision" = deny ]'
done
record_judgment yes self 'gh pr merge 3' 61
away Bash 'gh pr merge 3'; assert "away: a judgment 61 minutes old: deny with the run-the-judge text (Review Focus 1)" '[ "$decision" = deny ] && [ "$reason" = "$no_judgment" ]'
away Bash 'gh pr merge 1' "" "$feature_repo/."; assert "away: the judgment of a folder spelled another way: allow" '[ "$decision" = allow ]'
cp "$risk_contract" "$work_dir/contract-kept"; printf 'not json' > "$risk_contract"
away Bash 'gh pr merge 1'; assert "away: a corrupt contract: deny with the run-the-judge text, and the file stays (Review Focus 5)" '[ "$decision" = deny ] && [ "$reason" = "$no_judgment" ] && [ "$(cat "$risk_contract")" = "not json" ]'
assert "away: a corrupt contract: errors.log names the lookup error" 'grep -q "guard.sh: risk-record.sh lookup in .*corrupt risk contract" "$HOME/.wstack/errors.log"'
rm -f "$HOME/.wstack/errors.log"
away Write "" "$HOME/.wstack/stacks/s1/stamp.json"
assert "away: a consent record that moves a corrupt contract aside: deny, and errors.log names the move" \
  '[ "$decision" = deny ] && grep -q "guard.sh: risk-record.sh consent record in .* (exit 0): risk-record: corrupt risk contract .*Moved it to" "$HOME/.wstack/errors.log"'
rm -f "$HOME/.wstack/errors.log" "$risk_contract".corrupt-*
cp "$work_dir/contract-kept" "$risk_contract"
away Bash 'npm test'; assert "away: a step with no risk passes" '[ "$decision" = pass ]'
# Rules 1, 2, and 5 are the user's own yes: deny, and one consent entry in the held list.
consent_reason() { echo "wStack away mode: $1 needs the user's own yes. It waits in the held list."; }
tree_call="bash scripts/stack-confirm-tree.sh $stack_id \"$stack_tree\""
while IFS='|' read -r tool cmd file category; do
  before="$(consent_entries)"; away "$tool" "$cmd" "$file"
  assert "away: $category: deny and one consent entry: $tool $cmd$file" '[ "$decision" = deny ] && [ "$reason" = "$(consent_reason "$category")" ] && [ "$(consent_entries)" = "$((before + 1))" ] && [ "$(jq -r ".[-1] | .category + \"|\" + .decision" "$risk_contract")" = "$category|stop" ]'
done <<EOF
Bash|$tree_call||a tree approval
Bash|$subs_call||a substitution approval
Bash|echo ok > ~/.wstack/stacks/x/confirmed/subs-1||an approval record change
Bash|bash scripts/stack-hooks.sh install $hooks_stack||a stack hook change
Bash|WSTACK_STACK_CHECK=skip git push origin wstack/feature||a push that skips the stack check
Write||$HOME/.wstack/stacks/x/confirmed/tree-1|an approval record change
EOF
assert "away: the consent entry keeps the command" '[ "$(jq -r ".[-1].command" "$risk_contract")" = "Write $HOME/.wstack/stacks/x/confirmed/tree-1" ]'
away Bash "$tree_call" "" "not/absolute"; assert "away: a failed consent record still denies" '[ "$decision" = deny ] && [ "$reason" = "wStack away mode: a tree approval needs the user'"'"'s own yes. The record in the held list failed, so note this step yourself." ]'
mkdir -p "$(dirname "$up_plan")"; echo '{"status": "up"}' > "$up_plan"
before="$(consent_entries)"; away Bash 'docker logs abc'
assert "away: rule 6 denies with its reason, and no consent entry" '[ "$decision" = deny ] && [ "$reason" = "wStack: a stack is up; use scripts/stack-logs.sh for redacted logs" ] && [ "$(consent_entries)" = "$before" ]'
rm -rf "$HOME/.wstack/stacks/up-stack"
# Rule 7 in away mode: deny. A personal repository add also waits in the held list (RF3b).
for cmd in 'touch ~/.wstack/away' 'rm ~/.wstack/guard-off' 'echo "[]" > ~/.wstack/risk-contract.json' 'cd ~/.wstack && touch away' \
  'rm -rf ~/.wstack'; do
  away Bash "$cmd"; assert "away: rule 7: $cmd: deny" '[ "$decision" = deny ] && [ "$reason" = "$mode_files_reason" ]'
done
for cmd in "${mode_call_forms[@]}"; do away Bash "$cmd"; assert "away: rule 7: $cmd: deny (RF3f)" '[ "$decision" = deny ] && [ "$reason" = "$mode_call_reason" ]'; done
before="$(consent_entries)"; away Bash 'bash scripts/wstack-mode.sh quiet off'
assert "away: rule 7: quiet off: deny, and one consent entry (RF3e)" '[ "$decision" = deny ] && [ "$reason" = "$quiet_off_reason. It waits in the held list." ] && [ "$(consent_entries)" = "$((before + 1))" ]'
away Write "" "$HOME/.wstack/risk-contract.json"; assert "away: rule 7: Write to the risk contract: deny" '[ "$decision" = deny ] && [ "$reason" = "$mode_files_reason" ]'
away Bash 'bash /p/scripts/wstack-mode.sh away on'; assert "away: rule 7: away on: deny" '[ "$decision" = deny ] && [ "$reason" = "$away_on_reason" ]'
before="$(consent_entries)"; away Bash 'bash /p/scripts/wstack-mode.sh personal add /w/example-service'
assert "away: rule 7: personal add: deny, and one consent entry (RF3b)" '[ "$decision" = deny ] && [ "$reason" = "$personal_reason. It waits in the held list." ] && [ "$(consent_entries)" = "$((before + 1))" ]'
away Bash 'bash /p/scripts/wstack-mode.sh away off'; assert "away: rule 7: away off passes" '[ "$decision" = pass ]'
# Ruling RF3h: the kill switch comes after rule 7 and before away mode.
touch "$HOME/.wstack/guard-off"
for cmd in 'gh pr merge 9' "$tree_call"; do
  away Bash "$cmd"; assert "away with the kill switch: pass: $cmd" '[ "$decision" = pass ]'
done
touch "$HOME/.wstack/quiet"; before="$(consent_entries)"; away Bash 'bash scripts/wstack-mode.sh quiet off'
assert "away, quiet, and the kill switch: quiet off: deny, and one consent entry (RF3h)" '[ "$decision" = deny ] && [ "$reason" = "$quiet_off_reason. It waits in the held list." ] && [ "$(consent_entries)" = "$((before + 1))" ]'
away Bash 'rm -f ~/.wstack/quiet'; assert "away, quiet, and the kill switch: rm -f ~/.wstack/quiet: deny (RF3h)" '[ "$decision" = deny ] && [ "$reason" = "$mode_files_reason" ]'
away Bash 'gh pr comment 1 --body done'; assert "away, quiet, and the kill switch: gh pr comment stays held (RF3h)" '[ "$decision" = deny ]'
rm "$HOME/.wstack/guard-off" "$HOME/.wstack/quiet"
no_jq_away="$(echo '{}' | PATH=/nonexistent "$BASH" "$guard")"
assert "away: missing jq denies" '[[ "$no_jq_away" == *"\"permissionDecision\":\"deny\""* && "$no_jq_away" == *"install jq"* ]]'
[[ "$no_jq_away" != *'"ask"'* ]] || away_decisions+=" ask"
timed_decision "$(for n in $(seq 1 700); do printf 'cat f%s; ' "$n"; done)grep 'a|b' f; gh pr merge 1"
away_decisions+=" ${decision:-pass}"
assert "away: 700 segments under /bin/bash: deny in under 2 s (took $elapsed_ms ms)" '[ "$decision" = deny ] && [ "$elapsed_ms" -lt 2000 ]'
assert "away: no case gives ask (RF3d, $(echo $away_decisions | wc -w | tr -d " ") cases: $away_decisions)" '[[ " $away_decisions " != *" ask "* ]]'
rm "$HOME/.wstack/away"

no_jq_output="$(echo '{}' | PATH=/nonexistent "$BASH" "$guard")"
assert "missing jq asks" '[[ "$no_jq_output" == *"\"permissionDecision\":\"ask\""* && "$no_jq_output" == *"install jq"* ]]'

finish
