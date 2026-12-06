#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
source "$repo_root/scripts/lib/frontmatter.sh"
script="$repo_root/scripts/review-check.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"; mkdir -p "$HOME"
# The pid keeps the /tmp/wstack-evidence/<task_id> folder of this run apart from a suite running beside it.
task_id="2026-01-01-demo-$$"
task_dir="$work_dir/task"
review="$task_dir/review.md"

# make_review <findings> <evidence> <decisions>: writes a review.md from the template
make_review() {
  mkdir -p "$task_dir"
  {
    printf -- '---\ntask_id: %s\nresult:\nblocking_findings: 0\nnon_blocking_findings: 0\nevidence_location:\n---\n\n' "$task_id"
    printf '## Findings\n%s\n\n## Decisions\n%s\n\n## Evidence\n%s\n\n## Diagram\n' "$1" "$2" "$3"
  } > "$review"
}
make_page() { mkdir -p "$HOME/.wstack/pages/$task_id"; printf '<h2 id="design">Design</h2>\n<h2 id="develop-details">Develop details</h2>\n' > "$HOME/.wstack/pages/$task_id/task.html"; }
good_decisions='- Undo: git revert the commit.'
good_evidence=$'- check one → check-1.log → pass\n- check two → check-2.webp → pass → https://ev.example.com/evidence/x/check-2.webp'
no_findings='No findings.'
mixed_findings=$'### F1 correctness blocking:yes\n- Where: a.sh:1\n\n### F2 design blocking:no\n- Where: b.sh:2\n\n### F3 security blocking:yes\n- Where: c.sh:3'

# counts
make_review "$mixed_findings" "$good_decisions" "$good_evidence"
bash "$script" counts "$review" >/dev/null
assert "counts: blocking 2" '[ "$(fm_get "$review" blocking_findings)" = 2 ]'
assert "counts: non-blocking 1" '[ "$(fm_get "$review" non_blocking_findings)" = 1 ]'
make_review "$no_findings" "$good_decisions" "$good_evidence"
fm_set "$review" blocking_findings 5
bash "$script" counts "$review" >/dev/null
assert "counts: no findings resets to 0 and 0" '[ "$(fm_get "$review" blocking_findings)" = 0 ] && [ "$(fm_get "$review" non_blocking_findings)" = 0 ]'
make_review $'### F1 design blocking:yes\n- Where: a.sh:1' "$good_decisions" "$good_evidence"
status=0; err="$(bash "$script" counts "$review" 2>&1 >/dev/null)" || status=$?
assert "counts: design marked blocking:yes exits 1 and names F1" '[ "$status" = 1 ] && [[ "$err" == *F1* ]]'
assert "counts: a refused count sets nothing" '[ "$(fm_get "$review" blocking_findings)" = 0 ]'
make_review $'### F1 correctness blocking:no\n- Where: a.sh:1' "$good_decisions" "$good_evidence"
status=0; bash "$script" counts "$review" >/dev/null 2>&1 || status=$?
assert "counts: correctness marked blocking:no exits 1" '[ "$status" = 1 ]'
make_review $'### F1 style blocking:no\n- Where: a.sh:1' "$good_decisions" "$good_evidence"
status=0; bash "$script" counts "$review" >/dev/null 2>&1 || status=$?
assert "counts: unknown kind exits 1" '[ "$status" = 1 ]'
make_review $'### F1 ui-rubric blocking:yes\n- Where: check-3.webp\n\n### F2 design blocking:no\n- Where: b.sh:2' "$good_decisions" "$good_evidence"
bash "$script" counts "$review" >/dev/null
assert "counts: ui-rubric blocks and design stays non-blocking" '[ "$(fm_get "$review" blocking_findings)" = 1 ] && [ "$(fm_get "$review" non_blocking_findings)" = 1 ]'
make_review $'### F1 ui-rubric blocking:no\n- Where: check-3.webp' "$good_decisions" "$good_evidence"
status=0; err="$(bash "$script" counts "$review" 2>&1 >/dev/null)" || status=$?
assert "counts: ui-rubric marked blocking:no exits 1 and names F1" '[ "$status" = 1 ] && [[ "$err" == *F1*ui-rubric* ]]'
status=0; bash "$script" counts "$work_dir/none.md" >/dev/null 2>&1 || status=$?
assert "counts: missing file exits 2" '[ "$status" = 2 ]'
# RK7a: a heading that starts with ### F<n> but is not in the exact form counts as blocking
for heading in '### F1 correctness blocking: yes' '### F1 correctness  blocking:yes' '### F1: correctness blocking:yes' \
  '#### F1 correctness blocking:yes' '### F1 correctness blocking:yes (open)' '### F1 correctness'; do
  make_review "$heading"$'\n- Where: a.sh:1' "$good_decisions" "$good_evidence"; make_page
  err="$(bash "$script" counts "$review" 2>&1 >/dev/null)" || true
  status=0; bash "$script" gate "$task_dir" >/dev/null 2>&1 || status=$?
  assert "RK7a: '$heading' counts as blocking, names the heading, and fails the gate" \
    '[ "$(fm_get "$review" blocking_findings)" = 1 ] && [[ "$err" == *"cannot read the heading"*"$heading"* ]] && [ "$status" = 1 ] && [ "$(fm_get "$review" result)" != pass ]'
done
printf -- '---\ntask_id: %s\nresult:\n---\n\n## Findings\n### F1 correctness blocking: yes\r\n' "$task_id" > "$review"
bash "$script" counts "$review" >/dev/null 2>&1 || true
assert "RK7a: a CRLF heading not in the exact form counts as blocking" '[ "$(fm_get "$review" blocking_findings)" = 1 ]'

# gate: pass
make_review "$no_findings" "$good_decisions" "$good_evidence"; make_page
out="$(bash "$script" gate "$task_dir")"
assert "gate: all four hold, result pass" '[ "$(fm_get "$review" result)" = pass ]'
assert "gate: pass also sets the counts" '[ "$(fm_get "$review" blocking_findings)" = 0 ]'

# gate: each condition alone fails
gate_fails() {  # <label> : the gate exits 1, sets no result, and names <needle>
  local label="$1" needle="$2" status=0 err
  fm_set "$review" result ""
  err="$(bash "$script" gate "$task_dir" 2>&1 >/dev/null)" || status=$?
  assert "gate fails: $label" '[ "$status" = 1 ] && [ -z "$(fm_get "$review" result)" ] && [[ "$err" == *"$needle"* ]]'
}
make_review "$no_findings" "$good_decisions" $'- check one → check-1.log → pass\n- check two → check-2.log → fail'; make_page
gate_fails "an evidence line ends in fail" "check two"
make_review "$no_findings" "$good_decisions" ""; make_page
gate_fails "no evidence line" "evidence"
make_review "$mixed_findings" "$good_decisions" "$good_evidence"; make_page
gate_fails "blocking findings" "blocking"
make_review "$no_findings" "" "$good_evidence"; make_page
gate_fails "no undo steps" "Decisions"
make_review "$no_findings" "$good_decisions" "$good_evidence"; rm -f "$HOME/.wstack/pages/$task_id/task.html"
gate_fails "no task.html" "task.html"
make_review "$no_findings" "$good_decisions" "$good_evidence"; make_page
printf '<nav><a href="#design">Design</a><a href="#develop-details">Develop</a></nav>\n<h2 id="design">Design</h2>\n' > "$HOME/.wstack/pages/$task_id/task.html"
gate_fails "task.html from Confirmation only, with no develop-details section id" "no Develop details section"
make_review $'### F1 design blocking:yes\n- Where: a.sh:1' "$good_decisions" "$good_evidence"; make_page
gate_fails "a blocking value that disagrees with the kind" "F1"

# gate: a stale counts field is recounted, not trusted
make_review "$mixed_findings" "$good_decisions" "$good_evidence"; make_page
fm_set "$review" blocking_findings 0
gate_fails "stale blocking_findings: 0 with two blocking headings" "blocking"

# gate --check-only
make_review "$no_findings" "$good_decisions" "$good_evidence"; make_page
bash "$script" gate "$task_dir" --check-only >/dev/null
assert "check-only: exit 0 and result stays empty" '[ -z "$(fm_get "$review" result)" ]'
make_review "$mixed_findings" "$good_decisions" "$good_evidence"; make_page
status=0; bash "$script" gate "$task_dir" --check-only >/dev/null 2>&1 || status=$?
assert "check-only: a failing gate exits 1 and the counts stay 0" '[ "$status" = 1 ] && [ "$(fm_get "$review" blocking_findings)" = 0 ]'

# gate: a held step is not a failure, and the gate names it
make_review "$no_findings" "$good_decisions" "$good_evidence"; make_page
printf -- '---\ntask_id: %s\nheld: ["merge","deploy"]\n---\n' "$task_id" > "$task_dir/report.md"
out="$(bash "$script" gate "$task_dir")"
assert "held: gate passes and names each held step" '[ "$(fm_get "$review" result)" = pass ] && [[ "$out" == *"held: merge, deploy"* ]]'
printf -- '---\ntask_id: %s\nheld: []\n---\n' "$task_id" > "$task_dir/report.md"
out="$(bash "$script" gate "$task_dir")"
assert "held: an empty list prints no held line" '[[ "$out" != *held* ]]'

printf -- '---\ntask_id: %s\nheld: [oops\n---\n' "$task_id" > "$task_dir/report.md"
status=0; err="$(bash "$script" gate "$task_dir" 2>&1 >/dev/null)" || status=$?
assert "held: bad JSON fails the gate and names report.md" '[ "$status" = 1 ] && [[ "$err" == *"held in "*"report.md is not a JSON array"* ]]'

# plan lock: the gate grades against the verification plan that the user approved
rm -f "$task_dir/report.md"
spec="$task_dir/spec.md"
make_spec() {  # <verification plan lines>
  printf -- '---\ntask_id: %s\nplan_sha:\napproved_at:\n---\n\n## Goal\n\nDo it.\n\n## Verification plan\n\n<!-- skip note -->\n%s\n\n## Non-undoable steps\n\nNone\n' "$task_id" "$1" > "$spec"
}
approved_plan=$'- unit tests: bash t.sh. Pass: exit 0.\n- page check: open it. Pass: no error.'
make_review "$no_findings" "$good_decisions" "$good_evidence"; make_page; make_spec "$approved_plan"
out="$(bash "$script" lock "$task_dir")"
locked_sha="$(fm_get "$spec" plan_sha)"
assert "lock: writes a 64-hex plan_sha and prints it" '[[ "$locked_sha" =~ ^[0-9a-f]{64}$ ]] && [[ "$out" == *"$locked_sha"* ]]'
err="$(bash "$script" gate "$task_dir" 2>&1 >/dev/null)"
assert "lock: an unchanged plan passes the gate with no warning" '[ "$(fm_get "$review" result)" = pass ] && [ -z "$err" ]'
fm_set "$spec" approved_at 2026-01-01T00:00:00Z
sed -i.bak 's/^## Goal$/## Goal changed/' "$spec"; rm -f "$spec.bak"
bash "$script" gate "$task_dir" >/dev/null
assert "lock: a change outside the plan keeps the gate passing" '[ "$(fm_get "$review" result)" = pass ]'
make_spec "$approved_plan"$'\n- allowed skip: page check: no browser'; fm_set "$spec" plan_sha "$locked_sha"
gate_fails "the plan gained a line after approval" "verification plan changed after approval"
make_spec $'- unit tests: bash t.sh. Pass: exit 0.'; fm_set "$spec" plan_sha "$locked_sha"
gate_fails "the plan lost a check after approval" "verification plan changed after approval"
make_spec "$approved_plan"; fm_set "$spec" plan_sha "$locked_sha"
printf '\n' >> "$spec"; sed -i.bak 's/^<!-- skip note -->$/<!-- another note -->/' "$spec"; rm -f "$spec.bak"
bash "$script" gate "$task_dir" >/dev/null
assert "lock: blank lines and comment lines do not count as a change" '[ "$(fm_get "$review" result)" = pass ]'
make_spec "$approved_plan"
fm_set "$review" result ""
status=0; err="$(bash "$script" gate "$task_dir" 2>&1 >/dev/null)" || status=$?
assert "lock: an empty plan_sha (a task approved before the lock) passes and warns" '[ "$status" = 0 ] && [ "$(fm_get "$review" result)" = pass ] && [[ "$err" == *"warning"*"plan_sha"* ]]'
make_spec ""
status=0; err="$(bash "$script" lock "$task_dir" 2>&1 >/dev/null)" || status=$?
assert "lock: an empty verification plan exits 1 and names the section" '[ "$status" = 1 ] && [[ "$err" == *"Verification plan"* ]] && [ -z "$(fm_get "$spec" plan_sha)" ]'
rm -f "$spec"
status=0; bash "$script" lock "$task_dir" >/dev/null 2>&1 || status=$?
assert "lock: a missing spec.md exits 2" '[ "$status" = 2 ]'

# every check of the plan needs an evidence line
three_checks=$'- unit tests: bash t.sh. Pass: exit 0.\n- page check: open it. Pass: no error.\n- doc check: grep. Pass: no hit.'
make_review "$no_findings" "$good_decisions" "$good_evidence"; make_page; make_spec "$three_checks"; bash "$script" lock "$task_dir" >/dev/null
gate_fails "three plan checks, two evidence lines" "3 checks"
make_spec $'1. unit tests: bash t.sh.\n2. page check: open it.\n3. doc check: grep.'; bash "$script" lock "$task_dir" >/dev/null
gate_fails "a numbered plan counts its items too" "3 checks"
make_spec "$approved_plan"$'\n- allowed skip: page check: no browser\n  - a sub-item under a check'; bash "$script" lock "$task_dir" >/dev/null
fm_set "$review" result ""
bash "$script" gate "$task_dir" >/dev/null
assert "count: allowed skip lines and indented sub-items are not checks" '[ "$(fm_get "$review" result)" = pass ]'
make_spec $'Run the suite and open the page.'; bash "$script" lock "$task_dir" >/dev/null
fm_set "$review" result ""
bash "$script" gate "$task_dir" >/dev/null
assert "count: a plan in prose has no list items, so the count does not apply" '[ "$(fm_get "$review" result)" = pass ]'
rm -f "$spec"

# state.json: lock writes checks[], and the gate matches each check id to a pass and an evidence line
state_script="$repo_root/scripts/task-state.py"
evidence_dir="/tmp/wstack-evidence/$task_id"
trap 'rm -rf "$work_dir" "$evidence_dir"' EXIT
id_plan=$'1. `unit tests`: bash t.sh. Pass: exit 0. Evidence: `check-1.log`.\n2. `page check`: open it. Pass: no error. Evidence: `check-2.webp`.'
tagged_evidence=$'- [check:c1] unit tests → check-1.log → pass\n- [check:c2] page check → check-2.webp → pass'
make_review "$no_findings" "$good_decisions" "$tagged_evidence"; make_page; make_spec "$id_plan"
python3 "$state_script" init "$task_dir"
bash "$script" lock "$task_dir" >/dev/null
assert "lock: with state.json it also writes checks[] from the plan" '[ "$(jq -r "[.checks[].id] | join(\",\")" "$task_dir/state.json")" = c1,c2 ]'
gate_fails "a check with passes false is named by id" "check c1 has passes: false"
mkdir -p "$evidence_dir"; : >"$evidence_dir/check-1.log"; : >"$evidence_dir/check-2.webp"
python3 "$state_script" pass "$task_dir" c1; python3 "$state_script" pass "$task_dir" c2
fm_set "$review" result ""
bash "$script" gate "$task_dir" >/dev/null
assert "gate: every check passes with a tagged evidence line" '[ "$(fm_get "$review" result)" = pass ]'
make_review "$no_findings" "$good_decisions" $'- [check:c1] unit tests → check-1.log → pass\n- page check [check:c2] → check-2.webp → pass'
gate_fails "a tag after the check name does not count, and the gate names the id" "check c2 has no evidence line"
make_review "$no_findings" "$good_decisions" "$good_evidence"
gate_fails "untagged evidence lines name each id" "check c1 has no evidence line"
make_review "$no_findings" "$good_decisions" "$tagged_evidence"
jq '.checks[0].passes = "yes"' "$task_dir/state.json" >"$work_dir/bad.json"; mv "$work_dir/bad.json" "$task_dir/state.json"
gate_fails "a hand-edited state.json fails the schema check" "state.json does not match the schema"
rm -f "$task_dir/state.json"
make_review "$no_findings" "$good_decisions" "$good_evidence"
bash "$script" lock "$task_dir" >/dev/null
fm_set "$review" result ""
bash "$script" gate "$task_dir" >/dev/null
assert "old task: with no state.json, lock and gate run as before on untagged lines" '[ "$(fm_get "$review" result)" = pass ] && [ ! -f "$task_dir/state.json" ]'
rm -f "$spec"

# usage
status=0; bash "$script" >/dev/null 2>&1 || status=$?
assert "no arguments exits 2" '[ "$status" = 2 ]'
status=0; bash "$script" gate "$work_dir/missing" >/dev/null 2>&1 || status=$?
assert "gate with a missing task folder exits 2" '[ "$status" = 2 ]'

finish
