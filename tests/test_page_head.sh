#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
head_script="$repo_root/scripts/page-head.sh"
render="$repo_root/scripts/render-page.sh"
export AM_HOME="$work_dir/am-home"

new_task() {  # <name>: a copy of the fixture task folder
  cp -R "$repo_root/tests/fixtures/page-head" "$work_dir/$1"
}
render_head() {  # <name> <draft body file>: render; set render_exit
  render_exit=0
  bash "$render" "$2" "$work_dir/$1.html" >/dev/null 2>&1 || render_exit=$?
}
can_render=0
if command -v playwright-cli >/dev/null 2>&1 && claude plugin list --json 2>/dev/null | grep -q answer-me-with-html; then can_render=1; fi
[ "$can_render" -eq 1 ] || echo "SKIP render cases: answer-me-with-html or playwright-cli missing"
render_ok() {  # <label> <name> <markdown file>: the page renders and fits at 375 px
  [ "$can_render" -eq 1 ] || return 0
  render_head "$2" "$3"
  assert "$1 renders and fits" '[ "$render_exit" -eq 0 ]'
}

new_task base
spec_head="$(bash "$head_script" spec "$work_dir/base")"
assert "spec head title" '[[ "$spec_head" == *"title: demo-task spec"* ]] && [[ "$spec_head" == *"lang: en"* ]]'
assert "spec head has the panel" '[[ "$spec_head" == *"## Approve the spec"* ]]'
assert "spec head has the first goal sentence only" '[[ "$spec_head" == *"Add a health endpoint to the worker."* ]] && [[ "$spec_head" != *"queue is up"* ]]'
assert "spec head counts non-undoable steps" '[[ "$spec_head" == *"non-undoable steps: 2"* ]]'
assert "spec head names the repo and branch" '[[ "$spec_head" == *"repo: acme-api"* ]] && [[ "$spec_head" == *"branch: feat/demo-task"* ]]'
assert "spec head has the exact ask" '[[ "$spec_head" == *"Approve this spec?"* ]]'
assert "spec head has exactly one Approve line" '[ "$(grep -cxF "* Approve | start the work" <<<"$spec_head")" -eq 1 ]'
printf '%s\n' "$spec_head" > "$work_dir/spec-head.md"
render_ok "spec head" spec-head "$work_dir/spec-head.md"

# empty goal
new_task nogoal
awk '/^## Goal/ { print; print ""; skip = 1; next } /^## / { skip = 0 } !skip' "$repo_root/tests/fixtures/page-head/spec.md" > "$work_dir/nogoal/spec.md"
nogoal_head="$(bash "$head_script" spec "$work_dir/nogoal")"
assert "empty goal says so" '[[ "$nogoal_head" == *"No goal written yet"* ]]'
printf '%s\n' "$nogoal_head" > "$work_dir/nogoal.md"
render_ok "spec head with empty goal" nogoal "$work_dir/nogoal.md"
if [ "$can_render" -eq 1 ]; then
  assert "rendered empty goal shows the text" 'grep -q "No goal written yet" "$work_dir/nogoal.html"'
fi

# review head
review_head="$(bash "$head_script" review "$work_dir/base")"
assert "review head title" '[[ "$review_head" == *"title: demo-task review"* ]]'
assert "review head ok callout for pass and 0 blocking" '[[ "$review_head" == *"callout ok Ready to deliver"* ]]'
assert "review head counts checks and findings" '[[ "$review_head" == *"checks passed: 2/3"* ]] && [[ "$review_head" == *"findings: 0 blocking, 2 other"* ]]'
printf '%s\n' "$review_head" > "$work_dir/review-head.md"
render_ok "review head" review-head "$work_dir/review-head.md"

new_task norun
sed 's/^result: pass/result:/' "$repo_root/tests/fixtures/page-head/review.md" > "$work_dir/norun/review.md"
norun_head="$(bash "$head_script" review "$work_dir/norun")"
assert "review head warn callout for empty result" '[[ "$norun_head" == *"callout warn Review gate not run yet"* ]]'
printf '%s\n' "$norun_head" > "$work_dir/norun.md"
render_ok "review head with empty result" norun "$work_dir/norun.md"

new_task blocked
sed 's/^blocking_findings: 0/blocking_findings: 1/' "$repo_root/tests/fixtures/page-head/review.md" > "$work_dir/blocked/review.md"
blocked_head="$(bash "$head_script" review "$work_dir/blocked")"
assert "review head err callout for 1 blocking" '[[ "$blocked_head" == *"callout err"* ]] && [[ "$blocked_head" == *"1 blocking"* ]]'
printf '%s\n' "$blocked_head" > "$work_dir/blocked.md"
render_ok "review head with a blocking finding" blocked "$work_dir/blocked.md"

# ship panel
ship="$(bash "$head_script" ship "$work_dir/base")"
assert "ship panel header" '[[ "$ship" == *"## Ship"* ]] && [[ "$ship" == *"| Step | Who sees it | Undo |"* ]]'
assert "ship row for the pull request" '[[ "$ship" == *"| open a pull request | your team | yes |"* ]]'
assert "ship row for merge" '[[ "$ship" == *"| merge | your team and the default branch | no |"* ]]'
assert "ship panel lists the non-undoable step that matched no target" '[[ "$ship" == *"- send the announcement mail"* ]] && [[ "$ship" != *"- Deploy to the demo environment"* ]]'
assert "ship panel has the exact ask" '[[ "$ship" == *"Ship this task?"* ]] && [ "$(grep -cxF "* Deliver | run every target in the table" <<<"$ship")" -eq 1 ]'
printf -- '---\ntitle: demo-task review\nlang: en\n---\n\n%s\n' "$ship" > "$work_dir/ship-page.md"
render_ok "ship panel" ship-page "$work_dir/ship-page.md"

# a target with a pipe and a long path
new_task longpath
long_path='/Users/someone/work/acme-api/services/worker/deep/nested/folder/with/a/very/long/name/report.md'
awk -v t="- copy a|b to $long_path" '/^## Deliver targets/ { print; print ""; print t; skip = 1; next } /^## / { skip = 0 } !skip' "$repo_root/tests/fixtures/page-head/spec.md" > "$work_dir/longpath/spec.md"
long_ship="$(bash "$head_script" ship "$work_dir/longpath")"
assert "pipe in a cell is escaped" '[[ "$long_ship" == *"\\|"* ]]'
assert "path in a cell is repo-relative" '[[ "$long_ship" != *"/Users/someone/work/acme-api/"* ]] && [[ "$long_ship" == *"services/worker/deep"* ]]'
assert "no table cell is longer than 63 characters" '! grep "^| " <<<"$long_ship" | awk -F" [|] " "{ for (i = 1; i <= NF; i++) if (length(\$i) > 63) bad = 1 } END { exit !bad }"'
printf -- '---\ntitle: demo-task review\nlang: en\n---\n\n## Ship\n\n%s\n' "$long_ship" > "$work_dir/long-page.md"
render_ok "ship panel with a pipe and a long path" long-page "$work_dir/long-page.md"

# None under Deliver targets
new_task none
awk '/^## Deliver targets/ { print; print ""; print "None"; skip = 1; next } /^## / { skip = 0 } !skip' "$repo_root/tests/fixtures/page-head/spec.md" > "$work_dir/none/spec.md"
none_ship="$(bash "$head_script" ship "$work_dir/none")"
assert "None gives the none row" '[[ "$none_ship" == *"| none | - | - |"* ]]'
printf -- '---\ntitle: demo-task review\nlang: en\n---\n\n%s\n' "$none_ship" > "$work_dir/none-page.md"
render_ok "ship panel with no targets" none-page "$work_dir/none-page.md"

# retro proposal ask
make_retro() {  # <name> <proposal count>: a retro note with that many "### P<n>" proposals
  local retro_file="$work_dir/$1.retro.md" number
  printf '# Retro 2026-W49\n\nTasks read: 3 finished, 0 open, on 2026-12-01.\n\n## Proposals\n\n' > "$retro_file"
  if [ "$2" -eq 0 ]; then echo "No proposals." >> "$retro_file"; fi
  for ((number = 1; number <= $2; number++)); do printf '### P%s Fix thing %s\n- Evidence: task a\n- Change: edit x\n\n' "$number" "$number" >> "$retro_file"; done
  printf '## Applied\n\nNone yet.\n' >> "$retro_file"
}
retro_draft() {  # <name>: the retro note, then the ask panel; render when possible
  cat "$work_dir/$1.retro.md" > "$work_dir/$1.draft.md"
  printf '\n%s\n' "$(bash "$head_script" retro "$work_dir/$1.retro.md")" >> "$work_dir/$1.draft.md"
}
for count in 0 1 3 8 31 37; do
  make_retro "retro$count" "$count"
  retro_out="$(bash "$head_script" retro "$work_dir/retro$count.retro.md")"
  asks="$(grep -c '^```ask' <<<"$retro_out" || true)"
  case "$count" in 0) want=0 ;; 1) want=1 ;; 3) want=1 ;; 8) want=2 ;; 31) want=6 ;; 37) want=7 ;; esac
  assert "retro with $count proposals gives $want asks" '[ "$asks" -eq "$want" ]'
  if [ "$count" -ge 1 ]; then
    assert "retro $count has the panel heading" '[[ "$retro_out" == *"## Apply proposals"* ]]'
    retro_draft "retro$count"
    render_ok "retro page with $count proposals" "retro$count" "$work_dir/retro$count.draft.md"
  else
    assert "retro 0 prints nothing" '[ -z "$retro_out" ]'
  fi
done
retro_one="$(bash "$head_script" retro "$work_dir/retro1.retro.md")"
assert "one proposal asks Apply P1? with Apply and Skip" '[[ "$retro_one" == *"Apply P1?"* ]] && grep -q "^\* Apply" <<<"$retro_one" && grep -q "^- Skip" <<<"$retro_one"'
retro_three="$(bash "$head_script" retro "$work_dir/retro3.retro.md")"
assert "three proposals give one ask multi with the exact question" '[[ "$retro_three" == *"ask multi"* ]] && [ "$(grep -cxF "Which proposals do I apply?" <<<"$retro_three")" -eq 1 ] && [[ "$retro_three" == *"- P3 Fix thing 3"* ]]'
retro_eight="$(bash "$head_script" retro "$work_dir/retro8.retro.md")"
assert "eight proposals split into 4 and 4" '[ "$(grep -c "^- P" <<<"$retro_eight")" -eq 8 ] && [ "$(grep -cxF "Which proposals do I apply? (P1 to P4)" <<<"$retro_eight")" -eq 1 ] && [ "$(grep -cxF "Which proposals do I apply? (P5 to P8)" <<<"$retro_eight")" -eq 1 ]'
for count in 31 37; do
  retro_many="$(bash "$head_script" retro "$work_dir/retro$count.retro.md")"
  assert "retro $count lists every proposal once" '[ "$(grep -c "^- P" <<<"$retro_many")" -eq "$count" ]'
  assert "retro $count asks hold 2 to 6 options each" 'awk "/^\`\`\`ask/ { if (n) { if (n < 2 || n > 6) bad = 1 } n = 0; next } /^- P/ { n++ } END { if (n < 2 || n > 6) bad = 1; exit bad }" <<<"$retro_many"'
done
bad_exit=0; bash "$head_script" retro "$work_dir/missing.md" >/dev/null 2>&1 || bad_exit=$?
assert "missing retro note exits 2" '[ "$bad_exit" -eq 2 ]'

# bad calls
bad_exit=0; bash "$head_script" >/dev/null 2>&1 || bad_exit=$?
assert "no argument exits 2" '[ "$bad_exit" -eq 2 ]'
bad_exit=0; bash "$head_script" spec "$work_dir/missing" >/dev/null 2>&1 || bad_exit=$?
assert "missing spec.md exits 2" '[ "$bad_exit" -eq 2 ]'
bad_exit=0; bash "$head_script" review "$work_dir/missing" >/dev/null 2>&1 || bad_exit=$?
assert "missing review.md exits 2" '[ "$bad_exit" -eq 2 ]'
bad_exit=0; bash "$head_script" nope "$work_dir/base" >/dev/null 2>&1 || bad_exit=$?
assert "unknown subcommand exits 2" '[ "$bad_exit" -eq 2 ]'

finish
