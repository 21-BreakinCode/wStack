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
    '{tool_name:$tool, tool_input:{command:$cmd}, cwd:$cwd} | if $file == "" then . else .tool_input.file_path = $file end')"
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
    | "$BASH" "$guard" | jq -r '.hookSpecificOutput.permissionDecisionReason'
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
  | "$BASH" "$guard" | jq -r '.hookSpecificOutput.permissionDecisionReason')"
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

no_jq_output="$(echo '{}' | PATH=/nonexistent "$BASH" "$guard")"
assert "missing jq asks" '[[ "$no_jq_output" == *"\"permissionDecision\":\"ask\""* && "$no_jq_output" == *"install jq"* ]]'

finish
