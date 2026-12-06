#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
source "$repo_root/tests/lib/guard_fixture.sh"

make_stack_fixture
make_subs_fixture

# Rule 7: only the user changes the mode or the settings of a repository. The mode files change only through the two scripts.
mode_files_reason="wStack: mode files change only through wstack-mode.sh and risk-record.sh"
settings_call_reason="wStack: only the user changes the mode or the settings of a repository"
mode_call_reason="wStack: the guard cannot read this wstack-mode.sh call, so only the user runs it. To read the mode, run wstack-mode.sh status or report alone, as one command"
settings_calls=('bash /p/scripts/wstack-mode.sh away' 'wstack-mode.sh "here"' 'bash /p/scripts/wstack-mode.sh night' 'wstack-mode.sh "day"' 'bash -c "wstack-mode.sh auto"' \
  'bash /p/scripts/wstack-mode.sh set scope solo' 'wstack-mode.sh set away_window 21:00-07:00' 'bash /p/scripts/wstack-mode.sh set scope solo' 'bash scripts/wstack-mode.sh away on' \
  'bash /p/scripts/wstack-mode.sh allow add push-main "git revert HEAD" "git keeps it"' 'wstack-mode.sh allow remove deploy' \
  "bash -c 'bash scripts/wstack-mode.sh night' wstack-mode.sh status")
for cmd in "${settings_calls[@]}"; do
  run_guard Bash "$cmd"
  assert "rule 7: $cmd: asks by day" '[ "$decision" = ask ] && [ "$reason" = "$settings_call_reason" ]'
done
for cmd in 'wstack-mode.sh status' 'bash /p/scripts/wstack-mode.sh init' \
  'bash /p/scripts/wstack-mode.sh report --since 2026-11-29T00:00:00Z' 'bash /p/scripts/wstack-mode.sh report --cwd /w/example-service' \
  'cat ~/.wstack/risk-contract.json' 'bash /p/scripts/risk-record.sh lookup --cwd /w --command "npm test"' \
  'bash /p/scripts/risk-record.sh lookup --cwd /w --command "rm ~/.wstack/guard-off" 2>&1' 'ls ~/.wstack' 'cat ~/.wstack/guard-off'; do
  check pass "$cmd"
done
# The old flag files are gone since 0.27.0: nothing reads them, so the guard no longer protects them.
for cmd in 'touch ~/.wstack/away' 'rm -f "$HOME/.wstack/quiet"' 'rm ~/.wstack/personal-repos.txt'; do check pass "$cmd"; done
# Ruling RF3f: a call that the guard cannot read asks. The mode words gone since 0.27.0 are such calls.
mode_call_forms=('for m in night day; do bash scripts/wstack-mode.sh $m; done' 'bash scripts/wstack-mode.sh "$(printf night)"' \
  "bash scripts/wstack-mode.sh ni''ght" 'bash scripts/wstack-mode.sh quiet off' 'bash /p/scripts/wstack-mode.sh personal add /w/example-service')
for cmd in "${mode_call_forms[@]}"; do run_guard Bash "$cmd"; assert "rule 7: $cmd: asks (RF3f)" '[ "$decision" = ask ] && [ "$reason" = "$mode_call_reason" ]'; done
# Ruling RF3g: the text names .wstack and a mode file name as a word.
for cmd in 'echo "[]" > ~/.wstack/risk-contract.json' 'touch ~/.wstack/guard-off' 'cd ~/.wstack && touch guard-off' \
  'touch "$HOME/.wstack/"guard-off' 'rm -rf ~/.wstack' 'mv "$HOME/.wstack/" /tmp/wstack-old'; do
  run_guard Bash "$cmd"
  assert "rule 7: $cmd: asks with the mode files reason (RF3a)" '[ "$decision" = ask ] && [ "$reason" = "$mode_files_reason" ]'
done
run_guard Write "" "~/.wstack/risk-contract.json"
assert "rule 7: Write to the risk contract: ask" '[ "$decision" = ask ] && [ "$reason" = "$mode_files_reason" ]'
run_guard Edit "" "$HOME/.wstack/guard-off"
assert "rule 7: Edit of the kill switch: ask (RF3a)" '[ "$decision" = ask ] && [ "$reason" = "$mode_files_reason" ]'
run_guard Write "" "$feature_repo/wStack.yaml"
assert "rule 7: Write of the settings file: ask" '[ "$decision" = ask ] && [ "$reason" = "$mode_files_reason" ]'
assert "rule 7: Write elsewhere in ~/.wstack: pass" '[ "$(decide_in "$feature_repo" Write "" "$HOME/.wstack/notes.md")" = pass ]'
assert "rule 7: Write of an old flag file: pass" '[ "$(decide_in "$feature_repo" Write "" "$HOME/.wstack/away")" = pass ]'
# Ruling RF3h: rule 7 comes before the kill switch. At night it denies, and the queue still holds a visible step.
set_mode away team
touch "$HOME/.wstack/guard-off"
run_guard Bash 'bash scripts/wstack-mode.sh here'; assert "kill switch at night: wstack-mode.sh here: deny (RF3h)" '[ "$decision" = deny ] && [ "$reason" = "$settings_call_reason" ]'
for cmd in 'rm -f ~/.wstack/guard-off' 'rm -rf ~/.wstack'; do run_guard Bash "$cmd"; assert "kill switch at night: $cmd: deny (RF3h)" '[ "$decision" = deny ] && [ "$reason" = "$mode_files_reason" ]'; done
run_guard Write "" "$HOME/.wstack/guard-off"; assert "kill switch at night: a Write of the kill switch: deny (RF3h)" '[ "$decision" = deny ] && [ "$reason" = "$mode_files_reason" ]'
run_guard Bash 'gh pr comment 1 --body done'; assert "kill switch at night, scope team: gh pr comment stays queued (RF3h)" '[ "$decision" = deny ]'
rm "$HOME/.wstack/guard-off"
clear_mode
# The judge records its judgment with a plain risk-record.sh call. The step text quoted in it is not judged.
judge_call="bash /p/scripts/risk-record.sh --source judge --cwd /w --command \"gh pr merge 1 && git push origin main\" --category \"a pull request merge\" --undo yes --reach self --undo-steps \"gh pr reopen 1\" --reason \"scope solo\""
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
assert "rule 3: a list that hangs stops after 3 s and still asks (R128, took $elapsed_ms ms)" '[ "$decision" = ask ] && [[ "$reason" == *"$cannot_list (exit 124)" ]] && [ "$elapsed_ms" -lt "$(time_limit_ms 5000)" ]'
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

# Night (spec "Guard rules", rulings RF3a-RF3d): the guard never asks. It allows or denies.
# With scope solo, a risky step that no rule places goes to the judge: a git push --mirror is one.
night_decisions=""
set_mode away solo
unplaced="git push --mirror origin"
push_reason="a git push to the default branch, a force push, or a remote delete"
no_judgment="wStack away: no risk judgment for this step in folder $feature_repo. Run the wstack:risk-judge agent on it with that folder, then run it again."
at_night Bash "$unplaced"; assert "night: no judgment: deny with the run-the-judge text" '[ "$decision" = deny ] && [ "$reason" = "$no_judgment" ]'
judge_call="bash \"$repo_root/scripts/risk-record.sh\" --source judge --cwd \"$feature_repo\" --command \"$unplaced\" --category \"a mirror push\" --undo yes --reach self --undo-steps \"git push origin --mirror\" --reason \"scope solo\""
AGENT_TYPE=wstack:risk-judge at_night Bash "$judge_call"; assert "night: the judge's record call passes" '[ "$decision" = pass ]'
bash -c "$judge_call" >/dev/null
at_night Bash "$unplaced"; assert "night: a fresh proceed judgment: allow" '[ "$decision" = allow ] && [ "$reason" = "wStack away: a proceed judgment covers $push_reason" ]'
multi_line_step=$'git commit -m "docs: x\n\nbody" && git push --all origin'
multi_line_call="bash \"$repo_root/scripts/risk-record.sh\" --source judge --cwd \"$feature_repo\" --command '$multi_line_step' --category \"a push\" --undo yes --reach self --undo-steps \"git revert HEAD\" --reason \"scope solo\""
AGENT_TYPE=wstack:risk-judge at_night Bash "$multi_line_call"; assert "night: the judge's record call for a step with a quoted new line passes" '[ "$decision" = pass ]'
bash -c "$multi_line_call" >/dev/null
at_night Bash "$multi_line_step"; assert "night: the recorded step with a new line: allow" '[ "$decision" = allow ]'
AGENT_TYPE=wstack:risk-judge at_night Bash "$multi_line_call > \"$HOME/.wstack/notes.md\""
assert "night: the judge's record call with a redirect is not a plain record call: deny" '[ "$decision" = deny ]'
# With scope team, the judge's call joined to another command is queued.
set_mode away team
AGENT_TYPE=wstack:risk-judge at_night Bash "$judge_call"$'\ngh pr merge 3'
assert "night: the judge's record call and a second command on a new line: deny" '[ "$decision" = deny ]'
for joiner in ';' '&&' '|' '&'; do
  AGENT_TYPE=wstack:risk-judge at_night Bash "$judge_call $joiner gh pr merge 3"
  assert "night: the judge's record call and a second command after $joiner: deny" '[ "$decision" = deny ]'
done
AGENT_TYPE=wstack:risk-judge at_night Bash "$judge_call --task ''"
assert "night: the judge's record call with an empty --task value passes" '[ "$decision" = pass ]'
held_before="$(jq length "$risk_contract")"
AGENT_TYPE=wstack:risk-judge at_night Bash "bash \"$repo_root/scripts/risk-record.sh\" --source judge --cwd \"$feature_repo\" --command \"cf r2 buckets delete b\" --category \"an R2 bucket delete\" --undo no --reach local --undo-steps \"git push origin abc:main\" --reason \"names git push\""
assert "RF6c (2): night, scope team: the judge's plain record call that names git push passes and queues nothing" \
  '[ "$decision" = pass ] && [ "$(jq length "$risk_contract")" = "$held_before" ]'
set_mode away solo
record_judgment no self 'git push --mirror backup'
at_night Bash 'git push --mirror backup'; assert "night: a stop judgment: deny with its level and category" '[ "$decision" = deny ] && [ "$reason" = "wStack away: stop (level 3): $push_reason" ]'
record_judgment yes others 'git push --all backup'
at_night Bash 'git push --all backup'; assert "night, scope solo: a level 2 judgment: allow" '[ "$decision" = allow ]'
for stamp_step in "Write|$HOME/.wstack/stacks/s1/stamp.json" "Bash|echo '{}' > $HOME/.wstack/stacks/s1/stamp.json"; do
  if [ "${stamp_step%%|*}" = Write ]; then at_night Write "" "${stamp_step#*|}"; else at_night Bash "${stamp_step#*|}"; fi
  assert "RF6c (5): night: a ${stamp_step%%|*} of a stack stamp.json is denied" '[ "$decision" = deny ]'
done
for mode_step in "Bash|touch $HOME/.WSTACK/guard-off" "Bash|touch $HOME/.Wstack/guard-off" "Write|$HOME/.wstack/RISK-CONTRACT.JSON" "Write|$feature_repo/WSTACK.yaml"; do
  if [ "${mode_step%%|*}" = Write ]; then at_night Write "" "${mode_step#*|}"; else at_night Bash "${mode_step#*|}"; fi
  assert "RF6c (6): night: ${mode_step#*|} is a mode file step: deny" '[ "$decision" = deny ]'
done
record_judgment yes self 'git push --mirror old' 61
at_night Bash 'git push --mirror old'; assert "night: a judgment 61 minutes old: deny with the run-the-judge text (Review Focus 1)" '[ "$decision" = deny ] && [ "$reason" = "$no_judgment" ]'
at_night Bash "$unplaced" "" "$feature_repo/."; assert "night: the judgment of a folder spelled another way: allow" '[ "$decision" = allow ]'
cp "$risk_contract" "$work_dir/contract-kept"; printf 'not json' > "$risk_contract"
at_night Bash "$unplaced"; assert "night: a corrupt contract: deny with the run-the-judge text, and the file stays (Review Focus 5)" '[ "$decision" = deny ] && [ "$reason" = "$no_judgment" ] && [ "$(cat "$risk_contract")" = "not json" ]'
assert "night: a corrupt contract: errors.log names the lookup error" 'grep -q "guard.sh: risk-record.sh lookup in .*corrupt risk contract" "$HOME/.wstack/errors.log"'
rm -f "$HOME/.wstack/errors.log"
at_night Write "" "$HOME/.wstack/stacks/s1/stamp.json"
assert "night: a consent record that moves a corrupt contract aside: deny, and errors.log names the move" \
  '[ "$decision" = deny ] && grep -q "guard.sh: risk-record.sh consent record in .* (exit 0): risk-record: corrupt risk contract .*Moved it to" "$HOME/.wstack/errors.log"'
rm -f "$HOME/.wstack/errors.log" "$risk_contract".corrupt-*
cp "$work_dir/contract-kept" "$risk_contract"
at_night Bash 'npm test'; assert "night: a step with no risk passes" '[ "$decision" = pass ]'
# The push that skips the stack check and an approval record change are the user's own yes: deny, one consent entry.
tree_call="bash scripts/stack-confirm-tree.sh $stack_id \"$stack_tree\""
while IFS='|' read -r tool cmd file category; do
  before="$(consent_entries)"; at_night "$tool" "$cmd" "$file"
  assert "night: $category: deny and one consent entry: $tool $cmd$file" '[ "$decision" = deny ] && [ "$reason" = "$(consent_reason "$category")" ] && [ "$(consent_entries)" = "$((before + 1))" ] && [ "$(jq -r ".[-1] | .category + \"|\" + .decision" "$risk_contract")" = "$category|stop" ]'
done <<EOF
Bash|echo ok > ~/.wstack/stacks/x/confirmed/subs-1||an approval record change
Bash|WSTACK_STACK_CHECK=skip git push origin wstack/feature||a push that skips the stack check
Write||$HOME/.wstack/stacks/x/confirmed/tree-1|an approval record change
EOF
assert "night: the consent entry keeps the command" '[ "$(jq -r ".[-1].command" "$risk_contract")" = "Write $HOME/.wstack/stacks/x/confirmed/tree-1" ]'
# The /stack approvals run at night, and each gets one night entry for the report.
while IFS='|' read -r cmd category; do
  before="$(night_entries)"; at_night Bash "$cmd"
  assert "night: $category: allow and one night entry" '[ "$decision" = allow ] && [ "$reason" = "wStack away: $category runs and is listed in the report." ] && [ "$(night_entries)" = "$((before + 1))" ]'
done <<EOF
$tree_call|a tree approval
$subs_call|a substitution approval
bash scripts/stack-hooks.sh install $hooks_stack|a stack hook change
EOF
PATH="$work_dir/failing-python:$PATH" at_night Write "" "$HOME/.wstack/stacks/x/confirmed/tree-2"
assert "night: a failed consent record still denies" '[ "$decision" = deny ] && [ "$reason" = "wStack away: an approval record change needs the user'"'"'s own yes. The record in the morning queue failed, so note this step yourself." ]'
mkdir -p "$(dirname "$up_plan")"; echo '{"status": "up"}' > "$up_plan"
before="$(consent_entries)"; at_night Bash 'docker logs abc'
assert "night: rule 6 denies with its reason, and no consent entry" '[ "$decision" = deny ] && [ "$reason" = "wStack: a stack is up; use scripts/stack-logs.sh for redacted logs" ] && [ "$(consent_entries)" = "$before" ]'
rm -rf "$HOME/.wstack/stacks/up-stack"
# Rule 7 at night: deny.
for cmd in 'touch ~/.wstack/guard-off' 'rm ~/.wstack/guard-off' 'echo "[]" > ~/.wstack/risk-contract.json' 'cd ~/.wstack && touch guard-off' \
  'rm -rf ~/.wstack'; do
  at_night Bash "$cmd"; assert "night: rule 7: $cmd: deny" '[ "$decision" = deny ] && [ "$reason" = "$mode_files_reason" ]'
done
for cmd in "${mode_call_forms[@]}"; do at_night Bash "$cmd"; assert "night: rule 7: $cmd: deny (RF3f)" '[ "$decision" = deny ] && [ "$reason" = "$mode_call_reason" ]'; done
for cmd in "${settings_calls[@]}"; do at_night Bash "$cmd"; assert "night: rule 7: $cmd: deny" '[ "$decision" = deny ] && [ "$reason" = "$settings_call_reason" ]'; done
at_night Write "" "$HOME/.wstack/risk-contract.json"; assert "night: rule 7: Write to the risk contract: deny" '[ "$decision" = deny ] && [ "$reason" = "$mode_files_reason" ]'
at_night Edit "" "$feature_repo/wStack.yaml"; assert "night: rule 7: Edit of the settings file: deny" '[ "$decision" = deny ] && [ "$reason" = "$mode_files_reason" ]'
at_night Bash 'bash /p/scripts/wstack-mode.sh status'; assert "night: rule 7: status passes" '[ "$decision" = pass ]'
at_night Bash 'bash /p/scripts/risk-record.sh --source judge --cwd /w --command x --category x --undo yes --reach self --undo-steps x --reason x'
assert "night: a judgment from another agent: deny" '[ "$decision" = deny ] && [ "$reason" = "wStack away: only the wstack:risk-judge agent records a judgment" ]'
# Ruling RF3h: the kill switch comes after rule 7 and before the night rules.
touch "$HOME/.wstack/guard-off"
for cmd in "$unplaced" 'git push --mirror elsewhere' "$tree_call"; do
  at_night Bash "$cmd"; assert "night with the kill switch: pass: $cmd" '[ "$decision" = pass ]'
done
at_night Bash 'bash scripts/wstack-mode.sh day'; assert "night with the kill switch: wstack-mode.sh day: deny (RF3h)" '[ "$decision" = deny ] && [ "$reason" = "$settings_call_reason" ]'
at_night Bash 'rm -f ~/.wstack/guard-off'; assert "night with the kill switch: rm -f ~/.wstack/guard-off: deny (RF3h)" '[ "$decision" = deny ] && [ "$reason" = "$mode_files_reason" ]'
set_mode away team
at_night Bash 'gh pr comment 1 --body done'; assert "night, scope team, with the kill switch: gh pr comment stays queued (RF3h)" '[ "$decision" = deny ]'
rm "$HOME/.wstack/guard-off"
no_jq_night="$(cd "$feature_repo" && echo '{}' | PATH=/nonexistent "$BASH" "$guard" 2>/dev/null)"  # expected: the missing tools print command-not-found lines
assert "night: missing jq denies" '[[ "$no_jq_night" == *"\"permissionDecision\":\"deny\""* && "$no_jq_night" == *"install jq"* ]]'
[[ "$no_jq_night" != *'"ask"'* ]] || night_decisions+=" ask"
timed_decision "$(for n in $(seq 1 700); do printf 'cat f%s; ' "$n"; done)grep 'a|b' f; gh pr merge 1"
night_decisions+=" ${decision:-pass}"
assert "night: 700 segments under /bin/bash: deny in under 2 s (took $elapsed_ms ms)" '[ "$decision" = deny ] && [ "$elapsed_ms" -lt "$(time_limit_ms 2000)" ]'
assert "night: no case gives ask (RF3d, $(echo $night_decisions | wc -w | tr -d " ") cases: $night_decisions)" '[[ " $night_decisions " != *" ask "* ]]'
clear_mode

no_jq_output="$(cd "$feature_repo" && echo '{}' | PATH=/nonexistent "$BASH" "$guard" 2>/dev/null)"  # expected: the missing tools print command-not-found lines
assert "missing jq asks by day" '[[ "$no_jq_output" == *"\"permissionDecision\":\"ask\""* && "$no_jq_output" == *"install jq"* ]]'

finish
