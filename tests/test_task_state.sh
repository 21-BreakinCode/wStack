#!/usr/bin/env bash
# task-state.py: the only writer of work/state.json and job.json. Each command, the schema refusals, and the plan parse.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
script="$repo_root/scripts/task-state.py"
work_dir="$(cd "$(mktemp -d)" && pwd -P)"
task_id="2026-01-01-task-state-test-$$"
evidence_dir="/tmp/wstack-evidence/$task_id"
trap 'rm -rf "$work_dir" "$evidence_dir"' EXIT
export HOME="$work_dir/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
task_dir="$work_dir/task"; mkdir -p "$task_dir"
state="$task_dir/state.json"
jq_state() { jq -r "$1" "$state"; }
run() { rc=0; err="$(python3 "$script" "$@" 2>&1 >/dev/null)" || rc=$?; }

repo="$work_dir/repo"; git init -q -b main "$repo"
git -c user.name=t -c user.email=t@t -C "$repo" commit -q --allow-empty -m base
base_sha="$(git -C "$repo" rev-parse HEAD)"

# The plan mixes the new "`name`:" form, an old form, a numbered item, a skip line, a sub-item, and a comment.
cat >"$task_dir/spec.md" <<EOF
---
task_id: $task_id
status: executing
workspace_cwd: $repo
task_branch: main
---

## Verification plan

<!-- skip note -->
1. \`unit tests\`: run bash t.sh. Pass: exit 0. Evidence: \`check-unit.txt\`.
2. \`change tests\`: each change. Pass: each exits 0. Evidence: one file for each change, \`check-change-<n>.txt\`.
- page check: open the page. Pass: no error. Evidence: check-page.webp
  - a sub-item is not a check
- allowed skip: page check: no browser
- Run the whole suite once
3. \`claim review\`: the reviewer judges it. Pass: no blocking finding. Evidence: \`## Findings\` in \`review.md\`.

## Non-undoable steps

None
EOF
printf -- '---\ntask_id: %s\nevidence_location:\n---\n\n## Findings\n\n## Evidence\n' "$task_id" >"$task_dir/review.md"

# init
run init "$task_dir"
assert "init: exit 0 and the file matches the schema" '[ "$rc" = 0 ] && python3 "$script" check "$state" >/dev/null'
assert "init: size normal, no checks, stage from spec.md status" '[ "$(jq_state .size)" = normal ] && [ "$(jq_state ".checks | length")" = 0 ] && [ "$(jq_state .handoff.stage)" = executing ]'
assert "init: handoff starts empty" '[ "$(jq_state .handoff.base_commit)" = null ] && [ "$(jq_state ".handoff.done | length")" = 0 ]'
run init "$task_dir"
assert "init: refuses an existing file" '[ "$rc" = 1 ] && [[ "$err" == *"already exists"* ]]'

# size
run size "$task_dir" small
assert "size: sets small" '[ "$rc" = 0 ] && [ "$(jq_state .size)" = small ]'
run size "$task_dir" normal
assert "size: sets normal" '[ "$rc" = 0 ] && [ "$(jq_state .size)" = normal ]'
run size "$task_dir" huge
assert "size: a value that is not small or normal is a bad call and changes nothing" '[ "$rc" = 2 ] && [ "$(jq_state .size)" = normal ]'
run size "$work_dir/none" small
assert "size: no state.json exits 1 and names init" '[ "$rc" = 1 ] && [[ "$err" == *init* ]]'

# checks-from-plan
run checks-from-plan "$task_dir"
assert "checks-from-plan: 5 checks, the skip line and the sub-item are not checks" '[ "$rc" = 0 ] && [ "$(jq_state ".checks | length")" = 5 ]'
assert "checks-from-plan: ids c1..c5 in plan order" '[ "$(jq_state "[.checks[].id] | join(\",\")")" = c1,c2,c3,c4,c5 ]'
assert "checks-from-plan: new form takes the backtick name, the pass rule, and the evidence" \
  '[ "$(jq_state ".checks[0].name")" = "unit tests" ] && [ "$(jq_state ".checks[0].pass_rule")" = "exit 0." ] && [ "$(jq_state ".checks[0].evidence[0]")" = check-unit.txt ]'
assert "checks-from-plan: old form takes the text before the first colon and bare evidence words" \
  '[ "$(jq_state ".checks[2].name")" = "page check" ] && [ "$(jq_state ".checks[2].evidence[0]")" = check-page.webp ]'
assert "checks-from-plan: old form with no colon takes the whole line and no evidence" \
  '[ "$(jq_state ".checks[3].name")" = "Run the whole suite once" ] && [ "$(jq_state ".checks[3].evidence | length")" = 0 ]'
assert "checks-from-plan: \`## Findings\` is no file, review.md is" '[ "$(jq_state ".checks[4].evidence | join(\",\")")" = review.md ]'
assert "checks-from-plan: every check starts with passes false" '[ "$(jq_state "[.checks[].passes] | any")" = false ]'

# pass
run pass "$task_dir" c1
assert "pass: refuses a missing evidence file and names it" '[ "$rc" = 1 ] && [[ "$err" == *c1*check-unit.txt* ]] && [ "$(jq_state ".checks[0].passes")" = false ]'
mkdir -p "$evidence_dir"; : >"$evidence_dir/check-unit.txt"
run pass "$task_dir" c1
assert "pass: an evidence file in /tmp/wstack-evidence/<task_id>/ passes" '[ "$rc" = 0 ] && [ "$(jq_state ".checks[0].passes")" = true ]'
other_folder="$work_dir/evidence"; mkdir -p "$other_folder"; : >"$other_folder/check-change-4.txt"
run pass "$task_dir" c2
assert "pass: a <n> file name needs a match" '[ "$rc" = 1 ]'
sed -i.bak "s|^evidence_location:.*|evidence_location: $other_folder|" "$task_dir/review.md"; rm -f "$task_dir/review.md.bak"
run pass "$task_dir" c2
assert "pass: evidence_location is read first, and <n> matches any text" '[ "$rc" = 0 ] && [ "$(jq_state ".checks[1].passes")" = true ]'
run pass "$task_dir" c5
assert "pass: review.md with an empty ## Findings is missing evidence" '[ "$rc" = 1 ] && [[ "$err" == *review.md* ]]'
printf -- '---\ntask_id: %s\nevidence_location:\n---\n\n## Findings\nNo findings.\n\n## Evidence\n' "$task_id" >"$task_dir/review.md"
run pass "$task_dir" c5
assert "pass: review.md counts when ## Findings holds text" '[ "$rc" = 0 ] && [ "$(jq_state ".checks[4].passes")" = true ]'
run pass "$task_dir" c4
assert "pass: a check with no evidence file passes with a warning" '[ "$rc" = 0 ] && [[ "$err" == *warning*c4* ]]'
run pass "$task_dir" c9
assert "pass: an unknown id exits 1 and names it" '[ "$rc" = 1 ] && [[ "$err" == *c9* ]]'
assert "pass: handoff.done lists each passed id once" '[ "$(jq_state "(.handoff.done | index(\"c4\") != null) and (.handoff.done | index(\"c5\") != null) and (.handoff.done | length == (unique | length))")" = true ]'

# reset-passes
run reset-passes "$task_dir"
assert "reset-passes: every check is false again" '[ "$rc" = 0 ] && [ "$(jq_state "[.checks[].passes] | any")" = false ]'
assert "reset-passes: handoff.done is empty again" '[ "$(jq_state ".handoff.done | length")" = 0 ]'

# handoff
printf 'a\n' >"$repo/a file.txt"; git -C "$repo" add .; git -c user.name=t -c user.email=t@t -C "$repo" commit -q -m one
run handoff "$task_dir" --base-commit "$base_sha"
assert "handoff: base_commit is set and files_touched comes from git diff" '[ "$rc" = 0 ] && [ "$(jq_state .handoff.base_commit)" = "$base_sha" ] && [ "$(jq_state ".handoff.files_touched | join(\",\")")" = "a file.txt" ]'
run handoff "$task_dir" --stage verifying --next "run the checks" --blocker "no browser" --done c1 --done c2 --smoke-check c1
assert "handoff: given fields change, base_commit stays" \
  '[ "$rc" = 0 ] && [ "$(jq_state .handoff.stage)" = verifying ] && [ "$(jq_state .handoff.next)" = "run the checks" ] && [ "$(jq_state ".handoff.done | join(\",\")")" = c1,c2 ] && [ "$(jq_state .handoff.blockers[0])" = "no browser" ] && [ "$(jq_state .handoff.smoke_check)" = c1 ] && [ "$(jq_state .handoff.base_commit)" = "$base_sha" ]'
run handoff "$task_dir" --clear-blockers
assert "handoff: --clear-blockers empties the list and keeps the rest" '[ "$rc" = 0 ] && [ "$(jq_state ".handoff.blockers | length")" = 0 ] && [ "$(jq_state .handoff.next)" = "run the checks" ]'
run handoff "$task_dir" --clear-blockers --blocker "no browser"
assert "handoff: --clear-blockers with --blocker is a bad call" '[ "$rc" = 2 ]'
run handoff "$task_dir" --smoke-check c9
assert "handoff: a smoke check id that is not in checks[] is refused and named" '[ "$rc" = 1 ] && [[ "$err" == *c9* ]] && [ "$(jq_state .handoff.smoke_check)" = c1 ]'
run handoff "$task_dir" --stage coding
assert "handoff: a stage that is no spec.md status is refused and named" '[ "$rc" = 1 ] && [[ "$err" == *"handoff.stage"*coding* ]] && [ "$(jq_state .handoff.stage)" = verifying ]'
run handoff "$task_dir"
assert "handoff: no flag exits 1" '[ "$rc" = 1 ]'

# good
run good "$task_dir"
assert "good: last_good_commit is HEAD of workspace_cwd" '[ "$rc" = 0 ] && [ "$(jq_state .handoff.last_good_commit)" = "$(git -C "$repo" rev-parse HEAD)" ]'
good_sha="$(jq_state .handoff.last_good_commit)"
git -C "$repo" switch -q -c other-branch
git -c user.name=t -c user.email=t@t -C "$repo" commit -q --allow-empty -m other
run good "$task_dir"
assert "good: a branch that is not task_branch is refused, named, and changes nothing" \
  '[ "$rc" = 1 ] && [[ "$err" == *other-branch*main* ]] && [[ "$err" == *"git switch main"* ]] && [ "$(jq_state .handoff.last_good_commit)" = "$good_sha" ]'
git -C "$repo" switch -q main

# job
job_dir="$work_dir/job"; mkdir -p "$job_dir"
run job "$job_dir" --next "resume the pause" --agent builder --shell "npm run dev"
job="$job_dir/job.json"
assert "job: a session job sets the task fields to null" \
  '[ "$rc" = 0 ] && [ "$(jq -r ".task_id, .task_dir, .handoff.stage, .handoff.base_commit" "$job" | sort -u)" = null ] && [ "$(jq -r .agents[0] "$job")" = builder ]'
assert "job: check reads job.json against the job schema" 'python3 "$script" check "$job" >/dev/null'
rm -f "$job"
run job "$job_dir" --next "go on" --task-dir "$task_dir"
assert "job: a task job copies the task fields" '[ "$rc" = 0 ] && [ "$(jq -r .task_id "$job")" = "$task_id" ] && [ "$(jq -r .handoff.base_commit "$job")" = "$base_sha" ] && [ "$(jq -r .handoff.next "$job")" = "go on" ]'
assert "job: a task job keeps the done list of the task when no --done is given" '[ "$(jq -r ".handoff.done | join(\",\")" "$job")" = c1,c2 ]'
rm -f "$job"
run job "$job_dir" --next "go on" --task-dir "$task_dir" --done c3 --blocker "port busy"
assert "job: --done and --blocker replace the lists of the task" '[ "$rc" = 0 ] && [ "$(jq -r ".handoff.done | join(\",\")" "$job")" = c3 ] && [ "$(jq -r ".handoff.blockers[0]" "$job")" = "port busy" ]'
jq '.agents = "builder"' "$job" >"$job_dir/bad.json"; mv "$job_dir/bad.json" "$job"
run check "$job"
assert "job: check names a broken job.json field" '[ "$rc" = 1 ] && [[ "$err" == *'"'"'$.agents'"'"'* ]]'
assert "job: the fix hint for a broken job.json names the job command" '[[ "$err" == *"run task-state.py job again"* ]]'

# check and the schema refusals: a hand edit fails out loud, and no command writes over it
cp "$state" "$work_dir/good.json"
jq '.extra = 1' "$work_dir/good.json" >"$state"
run check "$state"
assert "schema: an extra key exits 1 and names it" '[ "$rc" = 1 ] && [[ "$err" == *'"'"'$.extra: extra field'"'"'* ]]'
run reset-passes "$task_dir"
assert "schema: a command refuses a bad file before it writes" '[ "$rc" = 1 ] && [ "$(jq -r .extra "$state")" = 1 ]'
jq '.size = "huge"' "$work_dir/good.json" >"$state"
run check "$state"
assert "schema: a bad enum exits 1 and names the field" '[ "$rc" = 1 ] && [[ "$err" == *'"'"'$.size'"'"'*huge* ]]'
jq 'del(.checks[0].passes)' "$work_dir/good.json" >"$state"
run check "$state"
assert "schema: a missing field exits 1 and names it" '[ "$rc" = 1 ] && [[ "$err" == *'"'"'$.checks[0].passes: missing field'"'"'* ]]'
jq '.checks[0].passes = "yes"' "$work_dir/good.json" >"$state"
run check "$state"
assert "schema: a wrong type exits 1 and names the field" '[ "$rc" = 1 ] && [[ "$err" == *'"'"'$.checks[0].passes'"'"'* ]]'
printf '{not json' >"$state"
run check "$state"
assert "schema: broken JSON exits 1" '[ "$rc" = 1 ] && [[ "$err" == *"not valid JSON"* ]]'
run check "$work_dir/none.json"
assert "check: a missing file exits 1 and names init" '[ "$rc" = 1 ] && [[ "$err" == *init* ]]'
rc=0; python3 "$script" >/dev/null 2>&1 || rc=$?
assert "no command exits 2" '[ "$rc" = 2 ]'
leftover="$(find "$task_dir" "$job_dir" -name '.state.*')"
assert "writes leave no temp file" '[ -z "$leftover" ]'

finish
