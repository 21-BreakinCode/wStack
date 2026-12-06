#!/usr/bin/env bash
# The guard rules table of the night mode spec: one case per row, at night and by day, for scope solo and team.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
source "$repo_root/tests/lib/guard_fixture.sh"

make_stack_fixture
make_subs_fixture
hooks_stack="worker-a-5e6f7a8b"; mkdir -p "$HOME/.wstack/stacks/$hooks_stack"
jq -n '{services: {"worker-a": {common_dir: "/w/worker-a/.git", chosen_tree: "/w/worker-a", trees: [{path: "/w/worker-a", branch: "feat/x", default_branch: "main"}]}}}' \
  > "$HOME/.wstack/stacks/$hooks_stack/plan.json"
jq -n --arg id "$hooks_stack" '{"/w/worker-a/.git": {file: "/w/worker-a/.git/hooks/pre-push", sha256: "x", stacks: [$id]}}' > "$HOME/.wstack/stacks/hooks.json"
tree_call="bash scripts/stack-confirm-tree.sh $stack_id \"$stack_tree\""
hooks_call="bash scripts/stack-hooks.sh install $hooks_stack"

all_reasons=""
rule() { run_guard "$@"; all_reasons+="$reason"$'\n'; }  # <tool> <command> [<file_path>] [<cwd>]
push_reason="a git push to the default branch, a force push, or a remote delete"
last_entry() { jq -r '.[-1] | [.source, .undo // "-", .reach // "-", .decision] | join(" ")' "$risk_contract"; }

# Each line: <row>|<command>|<reason the guard names>|<undo of a run step>
risky_steps="push to the default branch|git push origin main|$push_reason|yes
pull request merge|gh pr merge 1|a pull request merge|yes
force push|git push --force origin wstack/feature|$push_reason|yes
branch delete|git push origin --delete wstack/old|$push_reason|yes
branch delete through a close|gh pr close 1 -d|a pull request close with a remote branch delete|yes
repository delete|gh repo delete acme/x|a repository delete|no
R2 object delete|cf r2 objects delete k --bucket-name b|an R2 object delete|no
R2 bucket delete|cf r2 buckets delete b|an R2 bucket delete|no
deploy|kubectl apply -f k.yaml|a deploy or publish (kubectl apply)|yes
publish|npm publish|a deploy or publish (npm publish)|yes"
visible_steps="git push origin wstack/feature|a git push
gh pr create --title x --body y|a pull request write
curl -d '{\"text\":\"done\"}' https://hooks.chat.example.com/x|an HTTP write"
approvals="a tree approval|$tree_call
a substitution approval|$subs_call
a stack hook change|$hooks_call"
unplaced="git push --mirror origin"

for mode in away here; do
  for audience in solo team; do
    set_mode "$mode" "$audience"
    label="$mode, scope $audience"
    # Row: a local step runs.
    rule Bash 'npm test'; assert "$label: a local step runs" '[ "$decision" = pass ]'
    # Row: a step others see that can be undone, and a post to a channel through Bash.
    while IFS='|' read -r cmd category; do
      before="$(queue_entries)"; rule Bash "$cmd"
      if [ "$mode $audience" = "away team" ]; then
        assert "$label: $cmd: queued" '[ "$decision" = deny ] && [ "$reason" = "$(queue_reason "$category")" ] && [ "$(queue_entries)" = "$((before + 1))" ] && [ "$(last_entry)" = "queue - - hold" ]'
      else
        assert "$label: $cmd: runs" '[ "$decision" = pass ] && [ "$(queue_entries)" = "$before" ]'
      fi
    done <<< "$visible_steps"
    # Rows: a push to the default branch or a merge, and a step that cannot be undone.
    while IFS='|' read -r row cmd step_reason undo; do
      before="$(queue_entries)"; night_before="$(night_entries)"; rule Bash "$cmd"
      case "$mode $audience" in
        "away team")
          assert "$label: $row: queued" '[ "$decision" = deny ] && [ "$(queue_entries)" = "$((before + 1))" ] && [ "$(last_entry)" = "queue - - hold" ]' ;;
        *" solo")
          assert "$label: $row: runs, recorded with undo $undo" '[ "$decision" = allow ] && [ "$reason" = "wStack $mode: scope solo runs $step_reason" ] && [ "$(night_entries)" = "$((night_before + 1))" ] && [ "$(last_entry)" = "night $undo self proceed" ]' ;;
        "here team")
          assert "$label: $row: asks" '[ "$decision" = ask ] && [ "$reason" = "wStack guard: $step_reason. This step cannot be undone. Ask the user first." ] && [ "$(night_entries)" = "$night_before" ]' ;;
      esac
    done <<< "$risky_steps"
    # Row: a /stack approval runs at night and is listed; by day it asks.
    while IFS='|' read -r category cmd; do
      night_before="$(night_entries)"; rule Bash "$cmd"
      if [ "$mode" = away ]; then
        assert "$label: $category: runs and is recorded" '[ "$decision" = allow ] && [ "$reason" = "wStack away: $category runs and is listed in the report." ] && [ "$(night_entries)" = "$((night_before + 1))" ] && [ "$(jq -r ".[-1].category" "$risk_contract")" = "$category" ]'
      else
        assert "$label: $category: asks" '[ "$decision" = ask ] && [ "$(night_entries)" = "$night_before" ]'
      fi
    done <<< "$approvals"
    # Row: a risky step that no rule places goes to the judge with scope solo, is queued at night in a team
    # repository even with a proceed judgment (controller correction), and asks by day in a team repository.
    rm -f "$risk_contract"
    rule Bash "$unplaced"
    case "$mode $audience" in
      "away solo") assert "$label: no rule places it, no judgment: deny with the run-the-judge text" '[ "$decision" = deny ] && [ "$reason" = "wStack away: no risk judgment for this step in folder $feature_repo. Run the wstack:risk-judge agent on it with that folder, then run it again." ]' ;;
      "here solo") assert "$label: no rule places it, no judgment: asks" '[ "$decision" = ask ] && [ "$reason" = "wStack guard: $push_reason. This step cannot be undone. Ask the user first." ]' ;;
      "away team") assert "$label: no rule places it: queued" '[ "$decision" = deny ] && [ "$reason" = "$(queue_reason "a git push")" ] && [ "$(queue_entries)" = 1 ]' ;;
      "here team") assert "$label: no rule places it: asks" '[ "$decision" = ask ]' ;;
    esac
    record_judgment yes others "$unplaced"
    rule Bash "$unplaced"
    case "$mode $audience" in
      *" solo") assert "$label: no rule places it, a proceed judgment: allow" '[ "$decision" = allow ] && [ "$reason" = "wStack $mode: a proceed judgment covers $push_reason" ]' ;;
      "away team") assert "$label: no rule places it, a proceed judgment: still queued" '[ "$decision" = deny ] && [ "$(queue_entries)" = 2 ]' ;;
      "here team") assert "$label: no rule places it, a proceed judgment: still asks" '[ "$decision" = ask ]' ;;
    esac
    record_judgment no self "$unplaced"
    rule Bash "$unplaced"
    case "$mode $audience" in
      *" solo") assert "$label: no rule places it, a stop judgment: deny" '[ "$decision" = deny ] && [ "$reason" = "wStack $mode: stop (level 3): $push_reason" ]' ;;
    esac
    rm -f "$risk_contract"
  done
done

# A step that no rule places, in its own form: --all pushes every branch, so the judge sees it.
set_mode away solo
rule Bash 'git push --all origin'; assert "night, scope solo: git push --all goes to the judge" '[ "$decision" = deny ] && [[ "$reason" == "wStack away: no risk judgment"* ]]'
rule Bash 'git push origin main --force'; assert "night, scope solo: a force push to main is two kinds, so the judge sees it" '[ "$decision" = deny ] && [[ "$reason" == "wStack away: no risk judgment"* ]]'
# Two risky steps in one command: the record marks no undo when either step has none.
rule Bash 'gh pr merge 1 && gh repo delete acme/x'
assert "night, scope solo: a merge and a repository delete: runs, recorded with undo no" '[ "$decision" = allow ] && [ "$(last_entry)" = "night no self proceed" ]'
# A risky step that no rule places, next to one that a rule places: the judge decides the whole command.
rule Bash 'gh pr merge 1 && git push --mirror origin'
assert "night, scope solo: a merge and a mirror push: the judge decides" '[ "$decision" = deny ] && [[ "$reason" == "wStack away: no risk judgment"* ]]'
# Ruling 3: a night record that fails does not block the step. errors.log names it.
rm -f "$HOME/.wstack/errors.log"
PATH="$work_dir/failing-python:$PATH" rule Bash 'gh pr merge 1'
assert "night, scope solo: a failed night record still allows" '[ "$decision" = allow ]'
assert "night, scope solo: a failed night record: errors.log names it" 'grep_all "guard.sh: risk-record.sh night record in $feature_repo (exit 1)" "$HOME/.wstack/errors.log"'
rm -f "$HOME/.wstack/errors.log"
# An approval and a risky step at night, scope solo: both run, and both are recorded.
night_before="$(night_entries)"; rule Bash "$tree_call && gh pr merge 1"
assert "night, scope solo: an approval and a merge: allow, two night entries" '[ "$decision" = allow ] && [ "$(night_entries)" = "$((night_before + 2))" ]'
# At night the push that skips the stack check and an approval record change still need the user's own yes.
set_mode away team
before="$(consent_entries)"; rule Bash "echo ok > ~/.wstack/stacks/x/confirmed/subs-1"
assert "night: an approval record change: consent hold" '[ "$decision" = deny ] && [ "$reason" = "$(consent_reason "an approval record change")" ] && [ "$(consent_entries)" = "$((before + 1))" ]'
before="$(consent_entries)"; rule Write "" "$HOME/.wstack/stacks/x/confirmed/tree-1"
assert "night: a Write of an approval record: consent hold" '[ "$decision" = deny ] && [ "$reason" = "$(consent_reason "an approval record change")" ] && [ "$(consent_entries)" = "$((before + 1))" ]'
before="$(consent_entries)"; rule Bash "$tree_call && echo ok > ~/.wstack/stacks/x/confirmed/subs-1"
assert "night: an approval with a record change: the hold wins" '[ "$decision" = deny ] && [ "$(consent_entries)" = "$((before + 1))" ]'
# allow_risk_move at night does not lift the queue.
set_mode away team "$(printf 'allow_risk_move:\n  - move: push-main\n    undo: git revert HEAD && git push\n')"
rule Bash 'git push origin main'; assert "night, scope team: allow_risk_move does not lift the queue" '[ "$decision" = deny ] && [ "$reason" = "$(queue_reason "a git push")" ]'

# allow_risk_move by day in a team repository.
allow_block='allow_risk_move:
  - move: push-main
    undo: git revert <sha> && git push
    why: git keeps the history
  - move: deploy
    match: "kubectl apply --context dev"
    undo: kubectl rollout undo
'
set_mode here team "$allow_block"
rule Bash 'git push origin main'
assert "day, scope team: allow_risk_move push-main covers the push" '[ "$decision" = allow ] && [ "$reason" = "wStack here: allow_risk_move push-main covers $push_reason. Undo: git revert <sha> && git push" ]'
rule Bash 'kubectl apply --context dev -f k.yaml'
assert "day, scope team: a deploy that matches: allow" '[ "$decision" = allow ] && [ "$reason" = "wStack here: allow_risk_move deploy covers a deploy or publish (kubectl apply). Undo: kubectl rollout undo" ]'
rule Bash 'kubectl apply --context prod -f k.yaml'; assert "day, scope team: a deploy that does not match: asks" '[ "$decision" = ask ]'
rule Bash 'kubectl apply --context dev -f k.yaml && helm upgrade prod chart'; assert "day, scope team: a second deploy outside the match: asks" '[ "$decision" = ask ]'
rule Bash 'git push origin main && gh repo delete acme/x'; assert "day, scope team: an allowed push and a repository delete: asks" '[ "$decision" = ask ]'
for cmd in 'git push origin main --force' 'git push origin +main' 'git push origin :main' 'git push -f origin main'; do
  rule Bash "$cmd"; assert "day, scope team: push-main does not cover $cmd, in any word order" '[ "$decision" = ask ]'
done
rule Bash 'gh pr merge 1'; assert "day, scope team: a move the block does not name: asks" '[ "$decision" = ask ]'
rule Bash "$unplaced"; assert "day, scope team: a step no rule places: asks" '[ "$decision" = ask ]'
for bad_block in $'allow_risk_move:\n  - move: merge\n' $'allow_risk_move:\n  - move: everything\n    undo: x\n' \
  $'allow_risk_move:\n  - match: "gh pr merge"\n    undo: x\n' $'allow_risk_move:\n  - move: merge\n    match: "(("\n    undo: x\n'; do
  set_mode here team "$bad_block"
  rule Bash 'gh pr merge 1'; assert "day, scope team: a malformed allow entry asks: ${bad_block//$'\n'/ }" '[ "$decision" = ask ]'
done

# Review fix 3: the push class of a refspec, a lease force, and a branch whose name starts with main.
set_mode here team "$allow_block"
rule Bash 'git push origin HEAD:main'; assert "day, scope team: HEAD:main is push-main, so the entry covers it" '[ "$decision" = allow ] && [[ "$reason" == "wStack here: allow_risk_move push-main covers"* ]]'
rule Bash 'git push --force-with-lease origin main'; assert "day, scope team: a lease force push to main is not covered by push-main" '[ "$decision" = ask ]'
rule Bash 'git push origin main-fix'; assert "day, scope team: a push of main-fix is no push to the default branch" '[ "$decision" = pass ]'
# Review fix 4: a push whose option names a deploy word is two kinds, so no entry covers it.
set_mode here team "$(printf 'allow_risk_move:\n  - move: force-push\n    undo: x\n  - move: deploy\n    undo: y\n')"
rule Bash 'git push -f origin wstack/x -o "kubectl apply"'; assert "day, scope team: a force push with a deploy word: asks" '[ "$decision" = ask ]'
set_mode away solo
rule Bash 'git push -f origin wstack/x -o "kubectl apply"'; assert "night, scope solo: a force push with a deploy word goes to the judge" '[ "$decision" = deny ] && [[ "$reason" == "wStack away: no risk judgment"* ]]'
# Review fix 5: a merge that deletes the branch needs both the merge and the branch-delete entry.
set_mode here team "$(printf 'allow_risk_move:\n  - move: merge\n    undo: gh pr reopen\n')"
for cmd in 'gh pr merge 1 --delete-branch' 'gh pr merge 1 -d'; do
  rule Bash "$cmd"; assert "day, scope team: a merge entry alone does not cover $cmd" '[ "$decision" = ask ]'
done
rule Bash 'gh pr merge 1'; assert "day, scope team: the merge entry covers a plain merge" '[ "$decision" = allow ]'
set_mode here team "$(printf 'allow_risk_move:\n  - move: merge\n    undo: gh pr reopen\n  - move: branch-delete\n    undo: git push origin <sha>:refs/heads/<branch>\n')"
rule Bash 'gh pr merge 1 -d'; assert "day, scope team: merge and branch-delete entries cover a merge with -d" '[ "$decision" = allow ] && [[ "$reason" == "wStack here: allow_risk_move merge and branch-delete covers"* ]]'

# Review fix 1: the rules of the repository a step acts on count, not those of the hook cwd. The hook cwd is
# feature_repo. main_repo is the target, through git -C, cd, or neither (gh -R names a repository the guard cannot map).
write_settings() {  # <repo> <scope> [<allow block>]
  printf 'away_window: 22:00-08:00\nscope: %s\n%s' "$2" "${3-}" > "$1/wStack.yaml"
}
c_push="git -C $main_repo push --force origin wstack/x"
cd_merge="cd $main_repo && gh pr merge 1"
other_merge='gh pr merge 1 -R acme/other'
for clock in "$night_clock" "$day_clock"; do
  export WSTACK_CLOCK="$clock"; when=day; [ "$clock" = "$night_clock" ] && when=night
  # From an scope solo repository into a team repository: the team rules apply.
  write_settings "$feature_repo" solo; write_settings "$main_repo" team
  for cmd in "$c_push" "$cd_merge"; do
    before="$(queue_entries)"; rule Bash "$cmd"
    if [ "$when" = night ]; then
      assert "$when: from a me repository into a team repository: $cmd: queued" '[ "$decision" = deny ] && [ "$(queue_entries)" = "$((before + 1))" ]'
    else
      assert "$when: from a me repository into a team repository: $cmd: asks" '[ "$decision" = ask ]'
    fi
  done
  rule Bash "$other_merge"
  if [ "$when" = night ]; then
    assert "$when: from a me repository, gh -R: no scope solo, the judge decides" '[ "$decision" = deny ] && [[ "$reason" == "wStack away: no risk judgment"* ]]'
  else
    assert "$when: from a me repository, gh -R: asks" '[ "$decision" = ask ]'
  fi
  # From a team repository into an scope solo repository: no grant (review fix 2), and the cwd's team rule queues at night.
  write_settings "$feature_repo" team; write_settings "$main_repo" solo
  for cmd in "$c_push" "$cd_merge"; do
    rule Bash "$cmd"
    if [ "$when" = night ]; then
      assert "$when: from a team repository into a me repository: $cmd: queued by the cwd's rule" '[ "$decision" = deny ] && [[ "$reason" == *"for $feature_repo (scope team)." ]]'
    else
      assert "$when: from a team repository into a me repository: $cmd: no grant, asks" '[ "$decision" = ask ]'
    fi
  done
  rule Bash "$other_merge"
  if [ "$when" = night ]; then
    assert "$when: from a team repository, gh -R: queued" '[ "$decision" = deny ] && [ "$reason" = "$(queue_reason "a pull request write")" ]'
  else
    assert "$when: from a team repository, gh -R: asks" '[ "$decision" = ask ]'
  fi
done
# The allow entries of the hook cwd do not reach another repository.
export WSTACK_CLOCK="$day_clock"
write_settings "$feature_repo" team "$(printf 'allow_risk_move:\n  - move: push-main\n    undo: git revert HEAD\n')"; write_settings "$main_repo" team
rule Bash "git -C $main_repo push origin main"; assert "day: the cwd's push-main entry does not cover a push in another repository" '[ "$decision" = ask ]'
rule Bash "cd $main_repo && git push origin main"; assert "day: nor after a cd" '[ "$decision" = ask ]'
rule Bash "git push origin main"; assert "day: the cwd's push-main entry covers its own push" '[ "$decision" = allow ]'
# A subshell can leave the cd behind, so every folder the command visits counts, and the strictest wins.
write_settings "$feature_repo" team; write_settings "$main_repo" solo
rule Bash "(cd $main_repo && ls) && gh pr merge 1"; assert "day: after a subshell cd, the cwd's team rules still count" '[ "$decision" = ask ]'
rule Bash "cd \$X && gh pr merge 1"; assert "day: a cd to a folder the guard cannot read: asks" '[ "$decision" = ask ]'
write_settings "$feature_repo" solo
rule Bash "cd \$X && gh pr merge 1"; assert "day, from a me repository: a cd to a folder the guard cannot read: no scope solo, asks" '[ "$decision" = ask ]'
# A cd into a repository on its default branch makes a bare push a push to the default branch.
write_settings "$feature_repo" solo; write_settings "$main_repo" team
rule Bash "cd $main_repo && git push"; assert "day: a bare push after a cd into a repository on main: asks as push-main" '[ "$decision" = ask ]'

# Review fix 2: the reviewer's probes. The hook cwd is feature_repo (scope solo), and main_repo is a team repository.
# A command that is not plain gets no grant: by day it asks; at night a night + team target queues it, else the judge.
write_settings "$feature_repo" solo; write_settings "$main_repo" team; mkdir -p "$main_repo/sub"
team_name="${main_repo##*/}"
while IFS='|' read -r label cmd night_expect; do
  [ -n "$label" ] || continue
  rm -f "$risk_contract"
  export WSTACK_CLOCK="$day_clock"; rule Bash "$cmd"
  assert "day, from a me repository: $label: asks" '[ "$decision" = ask ]'
  export WSTACK_CLOCK="$night_clock"; rule Bash "$cmd"
  case "$night_expect" in
    queue) assert "night, from a me repository: $label: queued for the team repository" '[ "$decision" = deny ] && [[ "$reason" == *"waits in the morning queue for "*"$team_name"*" (scope team)." ]]' ;;
    judge) assert "night, from a me repository: $label: the judge decides" '[ "$decision" = deny ] && [[ "$reason" == "wStack away: no risk judgment"* ]]' ;;
  esac
done <<EOF
two cds|cd /tmp && cd $main_repo && git push --force origin wstack/x|queue
pushd and popd|pushd $main_repo; git push -f origin wstack/x; popd|queue
two -C, force|git -C $feature_repo -C $main_repo push -f origin wstack/x|queue
relative -C into the team repository|git -C ../$team_name push -f origin wstack/x|queue
env GH_REPO|env GH_REPO=x gh pr merge 1|judge
if cd team; then merge|if cd $main_repo; then gh pr merge 1; fi|queue
VAR=value cd team and merge|FOO=1 cd $main_repo && gh pr merge 1|queue
bash -c cd team and merge|bash -c 'cd $main_repo && gh pr merge 1'|queue
git --git-dir of the team repository|git --git-dir=$main_repo/.git push -f origin wstack/x|queue
gh pr merge with another repository's URL|gh pr merge https://github.com/acme/other/pull/1|judge
gh api merge in another repository|gh api -X PUT repos/acme/other/pulls/1/merge|judge
EOF
# A plain push to a task branch through two -C folders: it runs by day, and the team target queues it at night.
export WSTACK_CLOCK="$day_clock"; rule Bash "git -C $feature_repo -C $main_repo push origin wstack/x"
assert "day, from a me repository: two -C, a task branch push: runs" '[ "$decision" = pass ]'
export WSTACK_CLOCK="$night_clock"; rule Bash "git -C $feature_repo -C $main_repo push origin wstack/x"
assert "night, from a me repository: two -C, a task branch push: queued for the team repository" '[ "$decision" = deny ] && [ "$reason" = "$(queue_reason "a git push" "$main_repo")" ]'
# A failed cd never hides a visible step from the queue of a night + team cwd.
write_settings "$feature_repo" team
for cmd in 'cd /nonexistent-dir 2>/dev/null; git push origin wstack/x' 'cd /nonexistent-dir || true; gh pr comment 1 --body x'; do
  rule Bash "$cmd"; assert "night, team cwd: $cmd: queued" '[ "$decision" = deny ] && [[ "$reason" == *"for $feature_repo (scope team)." ]]'
done
# P1: 20 cd steps keep the folder list short, and past 16 folders the guard decides without reading them all.
many_cds="$(for n in $(seq 1 10); do printf 'cd sub && cd .. && '; done)git push origin main"
timed_decision "$many_cds"
assert "night, team cwd: 20 cd steps: denied in under 2 s (took $elapsed_ms ms)" '[ "$decision" = deny ] && [ "$elapsed_ms" -lt "$(time_limit_ms 2000)" ]'
export WSTACK_CLOCK="$day_clock"
timed_decision "$many_cds"
assert "day: 20 cd steps: asks in under 2 s (took $elapsed_ms ms)" '[ "$decision" = ask ] && [ "$elapsed_ms" -lt "$(time_limit_ms 2000)" ]'
rule Bash "$(for n in $(seq 1 20); do printf 'cd d%s; ' "$n"; done)git push origin wstack/x"
assert "day: cd steps into 20 folders: past 16 folders the guard asks" '[ "$decision" = ask ] && [[ "$reason" == *"more than 16 folders"* ]]'
# A relative -C is joined once: a bare push in a subfolder of a repository on main asks by day.
export WSTACK_CLOCK="$day_clock"
rule Bash 'git -C sub push' "" "$main_repo"; assert "day: git -C sub push in a repository on main: asks" '[ "$decision" = ask ]'
rule Bash "git -C $team_name push" "" "${main_repo%/*}"; assert "day: git -C <repo> push from its parent folder: asks" '[ "$decision" = ask ]'
# The positive case: a plain force push in an scope solo cwd still runs, at night and by day.
write_settings "$feature_repo" solo
for clock in "$night_clock" "$day_clock"; do
  export WSTACK_CLOCK="$clock"; rule Bash 'git push --force origin wstack/x'
  assert "clock $clock: a plain force push in a me cwd runs" '[ "$decision" = allow ] && [[ "$reason" == *"scope solo runs"* ]]'
done
# Review fix 2 (D): every spelling of a merge that deletes the branch needs the branch-delete entry too.
set_mode here team "$(printf 'allow_risk_move:\n  - move: merge\n    undo: gh pr reopen\n')"
for cmd in 'gh pr merge 1 -sd' 'gh pr merge 1 -ds' 'gh pr merge 1 --delete-branch=true'; do
  rule Bash "$cmd"; assert "day, scope team: a merge entry alone does not cover $cmd" '[ "$decision" = ask ]'
done
# Review fix 3: a gh repository flag in any spelling drops the grant of a me cwd.
write_settings "$feature_repo" solo; write_settings "$main_repo" team
for cmd in 'gh pr merge 1 -Racme/other' 'gh pr merge 1 -sR acme/other' 'gh -Racme/other pr merge 1' 'gh pr merge 1 --repo=acme/other'; do
  export WSTACK_CLOCK="$day_clock"; rule Bash "$cmd"; assert "day, from a me repository: $cmd: asks" '[ "$decision" = ask ]'
  export WSTACK_CLOCK="$night_clock"; rule Bash "$cmd"; assert "night, from a me repository: $cmd: not allowed" '[ "$decision" = deny ]'
done
# The narrow grant of a git push holds only for a configured remote of the cwd repository (an allowlist), or no
# positional word. Every other remote word drops the grant of a me cwd: by day it asks, at night the judge denies.
while IFS= read -r cmd; do
  [ -n "$cmd" ] || continue
  export WSTACK_CLOCK="$day_clock"; rule Bash "$cmd"; assert "day, from a me repository: $cmd: asks" '[ "$decision" = ask ]'
  export WSTACK_CLOCK="$night_clock"; rule Bash "$cmd"; assert "night, from a me repository: $cmd: not allowed" '[ "$decision" = deny ]'
done <<EOF
git push ../${main_repo##*/} main
git push $main_repo main
git push ~/x main
git push ./x main
git push . main
git push .. main
git push ssh://host/x main
git push file://$main_repo main
git push user@host:x main
git push host:other.git main
git push sub/repo main
git push -o ci.skip /abs/repo main
git push --push-option x ../r main
git push -o ci.skip origin main
git push "\$HOME/r" main
git push \$R main
git push \${R} main
git push "origin" main
git push upstream main
git push --repo=/abs main
git push --repo /abs main
EOF
for clock in "$day_clock" "$night_clock"; do
  export WSTACK_CLOCK="$clock"
  for cmd in 'git push origin main' 'git push origin HEAD:main' 'git push -u origin main'; do
    rule Bash "$cmd"; assert "clock $clock, from a me repository: $cmd: the remote origin keeps the grant" '[ "$decision" = allow ]'
  done
  rule Bash 'git push -u origin feat'; assert "clock $clock, from a me repository: git push -u origin feat: runs" '[ "$decision" = pass ]'
done
# A cwd whose remotes git cannot read gets no grant, and errors.log names the failure.
export WSTACK_CLOCK="$day_clock"; mv "$feature_repo/.git/config" "$feature_repo/.git/config.saved"; printf '[core\n' > "$feature_repo/.git/config"
rule Bash 'git push origin main'; assert "day, from a me repository whose git remote fails: asks, and errors.log names it" '[ "$decision" = ask ] && grep_all "git remote failed in $feature_repo" "$HOME/.wstack/errors.log"'
mv "$feature_repo/.git/config.saved" "$feature_repo/.git/config"
# Review fix 3: a GIT_DIR= or GIT_WORK_TREE= prefix names a target folder for the queue and for the branch check.
export WSTACK_CLOCK="$night_clock"
rule Bash "GIT_DIR=$main_repo/.git git push origin wstack/x"; assert "night, from a me repository: a GIT_DIR prefix into a team repository: queued" '[ "$decision" = deny ] && [[ "$reason" == *"waits in the morning queue for $main_repo"* ]]'
rule Bash "env GIT_WORK_TREE=$main_repo git push origin wstack/x"; assert "night, from a me repository: env GIT_WORK_TREE into a team repository: queued" '[ "$decision" = deny ] && [[ "$reason" == *"waits in the morning queue for $main_repo"* ]]'
export WSTACK_CLOCK="$day_clock"
rule Bash "GIT_DIR=$main_repo/.git git push"; assert "day: a bare push with GIT_DIR of a repository on main asks as push-main" '[ "$decision" = ask ] && [[ "$reason" == *"a git push to the default branch"* ]]'
# Review fix 4: a prefix never weakens the branch check. GIT_WORK_TREE alone does not pick the repository (git finds it
# from the cwd), and a GIT_DIR the guard cannot read fails closed. The cwd is a team repository on main.
for cmd in "GIT_WORK_TREE=/tmp git push" "GIT_WORK_TREE=$feature_repo git push" 'GIT_DIR=$G git push' 'GIT_DIR=~/x git push' "GIT_DIR=$work_dir/no-repo git push"; do
  rule Bash "$cmd" "" "$main_repo"; assert "day, team cwd on main: $cmd: asks as push-main" '[ "$decision" = ask ] && [[ "$reason" == *"a git push to the default branch"* ]]'
done
rule Bash "GIT_DIR=$feature_repo/.git git push" "" "$main_repo"; assert "day, team cwd on main: GIT_DIR of a repository on wstack/feature: a bare push runs" '[ "$decision" = pass ]'

# Ruling 2: a repository with no settings file is always day, scope team, even at 23:30.
clear_mode; rm -f "$risk_contract"
rule Bash 'git push origin main'; assert "no settings file: a push to main asks" '[ "$decision" = ask ]'
rule Bash 'git push origin wstack/feature'; assert "no settings file: a task branch push runs" '[ "$decision" = pass ]'
rule Bash "$tree_call"; assert "no settings file: a tree approval asks" '[ "$decision" = ask ]'
rule Bash "$unplaced"; assert "no settings file: a step no rule places asks" '[ "$decision" = ask ]'
assert "no settings file: nothing recorded" '[ ! -e "$risk_contract" ] || [ "$(jq length "$risk_contract")" = 0 ]'

# Every user-facing reason uses the work_mode words (away, here) and the scope words (solo, team) only.
assert "no reason names an old mode word" '! grep_all -i -E "wStack (night|day)|audience|quiet|sleep|interact|to_remote|only_local|held" <<<"$all_reasons"'

finish
