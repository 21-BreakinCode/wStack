#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
source "$repo_root/tests/lib/guard_fixture.sh"

make_stack_fixture
make_subs_fixture

# Rule 7 (design decision 5, rulings RF3a and RF3b): the mode files change only through wstack-mode.sh and risk-record.sh.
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

# Away mode (design "The guard in each mode", rulings RF3a-RF3d): the guard never asks. It allows or denies.
away_decisions=""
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
assert "away: 700 segments under /bin/bash: deny in under 2 s (took $elapsed_ms ms)" '[ "$decision" = deny ] && [ "$elapsed_ms" -lt "$(time_limit_ms 2000)" ]'
assert "away: no case gives ask (RF3d, $(echo $away_decisions | wc -w | tr -d " ") cases: $away_decisions)" '[[ " $away_decisions " != *" ask "* ]]'
rm "$HOME/.wstack/away"

no_jq_output="$(echo '{}' | PATH=/nonexistent "$BASH" "$guard")"
assert "missing jq asks" '[[ "$no_jq_output" == *"\"permissionDecision\":\"ask\""* && "$no_jq_output" == *"install jq"* ]]'

finish
