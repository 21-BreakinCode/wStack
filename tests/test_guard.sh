#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
source "$repo_root/tests/lib/guard_fixture.sh"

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

# Retro P6: the name rules read command words only. Text that no shell runs passes; a real call still asks.
p6() {  # <expected> <label> <command>
  p6_expected="$1"; p6_actual="$(decide "$3")"
  assert "P6: $2: $1" '[ "$p6_actual" = "$p6_expected" ]'
}
p6 pass "a heredoc that names wStack.yaml" $'cat > notes.md <<\'EOF\'\nset scope in wStack.yaml\nEOF'
p6 ask  "a real write to wStack.yaml through >" "printf 'scope: solo\n' > wStack.yaml"
p6 ask  "a real write to wStack.yaml through sed -i" "sed -i '' 's/a/b/' wStack.yaml"
p6 ask  "a sed script that writes wStack.yaml" "sed 's/x/y/w wStack.yaml' f"
p6 pass "a sed argument that names evidence-delete.sh" "sed -i '' 's/evidence-delete.sh x/gone/' docs/notes.md"
p6 ask  "a real call to evidence-delete.sh" 'bash scripts/evidence-delete.sh x'
p6 ask  "a sed script that runs evidence-delete.sh" "sed -n '1e bash scripts/evidence-delete.sh x' f"
p6 pass "a commit message that names gh pr merge" "git commit -m 'docs: run gh pr merge 5 after review'"
p6 pass "a heredoc commit message that names gh pr merge" $'git commit -m "$(cat <<\'EOF\'\ndocs: gh pr merge 5 and wstack-mode.sh away\nEOF\n)"'
p6 ask  "a real call to gh pr merge" 'gh pr merge 5'
p6 ask  "gh pr merge after a commit" "git commit -m 'x' && gh pr merge 5"
p6 ask  "a commit message that runs gh pr merge" 'git commit -m "$(gh pr merge 5)"'
p6 pass "a commit message that names wstack-mode.sh" "git commit -m 'note: wstack-mode.sh here turns away off'"
p6 pass "printf text that names wstack-mode.sh" "printf '%s\n' 'run wstack-mode.sh here'"
p6 ask  "a real call to wstack-mode.sh" 'bash scripts/wstack-mode.sh here'
p6 ask  "bash -c runs evidence-delete.sh" 'bash -c "bash scripts/evidence-delete.sh x"'
p6 ask  "\$( ) runs evidence-delete.sh" 'echo "$(bash scripts/evidence-delete.sh x)"'
p6 ask  "backticks run gh pr merge" 'echo `gh pr merge 5`'
p6 ask  "eval runs gh pr merge" 'eval "printf x; gh pr merge 5"'
p6 ask  "xargs runs gh pr merge" 'echo 5 | xargs gh pr merge'
p6 ask  "printf text piped into bash" "printf 'gh pr merge 5' | bash"
p6 ask  "printf text piped into sh names wstack-mode.sh" "printf 'wstack-mode.sh here' | sh"
p6 ask  "printf text read by bash through <( )" "bash <(printf 'gh pr merge 5')"
p6 ask  "a heredoc fed to bash" $'bash <<\'EOF\'\nbash scripts/evidence-delete.sh x\nEOF'
p6 ask  "a heredoc fed to sh" $'sh <<\'EOF\'\ngh pr merge 5\nEOF'
# A heredoc that writes a script, then runs it in the same command, keeps its body judged (review F1).
p6 ask  "a heredoc script run with bash" $'cat <<\'EOF\' > run.sh\ngh pr merge 5\nEOF\nbash run.sh'
p6 ask  "a heredoc script run with chmod and ./" $'cat > run.sh <<\'EOF\'\ngh pr merge 5\nEOF\nchmod +x run.sh && ./run.sh'
p6 ask  "a heredoc script run with ." $'cat <<\'EOF\' > run.sh\nbash scripts/evidence-delete.sh x\nEOF\n. run.sh'
p6 ask  "a heredoc script run with source" $'tee run.sh <<\'EOF\'\nwstack-mode.sh here\nEOF\nsource run.sh'
p6 ask  "a heredoc script run by its path" $'cat <<\'EOF\' > /tmp/run.sh\ngh pr merge 5\nEOF\n/tmp/run.sh'
p6 ask  "a heredoc script run with python3" $'cat <<\'EOF\' > w.py\nopen("wStack.yaml", "w").write("x")\nEOF\npython3 w.py'
p6 pass "a heredoc to a notes file next to mkdir and ls" $'mkdir -p notes && cat > notes/a.md <<\'EOF\'\nset scope in wStack.yaml\nEOF\nls notes'
p6 pass "a git commit -F heredoc after git add" $'git add a.md && git commit -F - <<\'EOF\'\ndocs: gh pr merge 5 after review\nEOF'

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
make_stack_fixture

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
# One jq call reads every field of the hook input. The values stay data, and an odd field shape reads as before.
assert "hook input: a JSON value that is not an object: pass, and errors.log names it" '[ -z "$(printf "[1]" | "$BASH" "$guard")" ] && grep -q "guard.sh: hook input is not a JSON object, so the step went through unchecked: \[1\]" "$HOME/.wstack/errors.log"'
rm -f "$HOME/.wstack/errors.log"
# The payloads sit in variables: bash 3.2 misreads \" inside $( ) inside double quotes.
string_input='{"tool_name":"Bash","tool_input":"x"}'
assert "hook input: a tool_input that is a string: pass, no error" '[ -z "$(printf "%s" "$string_input" | "$BASH" "$guard")" ] && [ ! -e "$HOME/.wstack/errors.log" ]'
assert "hook input: shell text in the command stays data" 'decide "echo \$(touch $work_dir/ran-1)\`touch $work_dir/ran-2\`'"'"'; touch $work_dir/ran-3" >/dev/null; [ ! -e "$work_dir/ran-1" ] && [ ! -e "$work_dir/ran-2" ] && [ ! -e "$work_dir/ran-3" ]'
check ask $'gh pr merge 5\n\n'
# A NUL drops, as bash drops it from $( ): gh pr me<NUL>rge reads as gh pr merge.
nul_input="$(printf '{"tool_name":"Bash","tool_input":{"command":"gh pr me\\u0000rge 5"},"cwd":"%s"}' "$feature_repo")"
assert "hook input: a NUL in the command drops" '[ "$(printf "%s" "$nul_input" | "$BASH" "$guard" | jq -r .hookSpecificOutput.permissionDecision)" = ask ]'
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
make_subs_fixture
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
assert "a failed exemption copy: no exemption" '[ "$(PATH="$work_dir/failing-python:$PATH" decide "grep -n \"gh pr merge\" notes.md")" = ask ]'
# A read-only command without a quote or a backslash, or with a new line, starts no python3 and no git.
# A large Write payload reads fast: the hook has a 10 s timeout, and bash read -d '' takes a pipe one byte at a time.
big_payload="$work_dir/big-write.json"
{ printf '{"tool_name":"Write","cwd":"%s","tool_input":{"file_path":"%s/notes.txt","content":"' "$feature_repo" "$feature_repo"
  head -c 2000000 /dev/zero | tr '\0' 'a'; printf '"}}'; } > "$big_payload"
big_start_ms="$(now_ms)"; big_output="$("$BASH" "$guard" < <(cat "$big_payload"))"; big_elapsed_ms=$(( $(now_ms) - big_start_ms ))
assert "a 2 MB Write payload is judged in under 0.3 s (took $big_elapsed_ms ms)" '[ -z "$big_output" ] && [ "$big_elapsed_ms" -lt "$(time_limit_ms 300)" ]'
counting="$work_dir/counting"; starts="$work_dir/starts.log"; mkdir -p "$counting"
for tool in python3 git; do
  printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$tool" "$starts" "$(command -v "$tool")" > "$counting/$tool"; chmod +x "$counting/$tool"
done
starts_for() { rm -f "$starts"; PATH="$counting:$PATH" decide "$1" >/dev/null; sort -u "$starts" 2>/dev/null | tr '\n' ' '; }
assert "no quotes: a read-only command starts no python3 and no git" '[ -z "$(starts_for "ls -la; grep -n merge notes.md | head")" ]'
assert "a new line: a read-only command starts no python3" '[ -z "$(starts_for $'"'"'ls\ngrep "x" f'"'"')" ]'
assert "a quote on one line: python3 makes the exemption copy" '[ "$(starts_for "grep -n \"a|b\" f")" = "python3 " ]'
assert "no quotes: a merge after a read is still judged" '[ "$(PATH="$work_dir/failing-python:$PATH" decide "ls; gh pr merge 5")" = ask ]'

# emit escapes every decision: a deny or allow reason with a quote or a backslash stays valid JSON, so it still blocks.
emit_functions="$(sed -n '/^emit() {/,/^}/p; /^ask_impact() {/,/^}/p; /^emit_json() {/,/^}/p' "$guard")"
for decision in deny allow; do
  emit_output="$(eval "$emit_functions"; emit "$decision" 'folder /tmp/a"b\c')"
  assert "emit $decision: a quote and a backslash in the reason give valid JSON" '[ "$(printf "%s" "$emit_output" | jq -r .hookSpecificOutput.permissionDecision)" = "$decision" ] && [ "$(printf "%s" "$emit_output" | jq -r .hookSpecificOutput.permissionDecisionReason)" = "folder /tmp/a\"b\\c" ]'
done


finish
