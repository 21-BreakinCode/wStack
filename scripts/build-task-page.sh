#!/usr/bin/env bash
# Usage: build-task-page.sh --task-dir <work> --work-dir <tmp> --page <out> --active design|develop|review
# Builds the one task page at <page> from the files in <task-dir> (the work/ folder). Working files go in <work-dir>. Neither goes in the vault.
# Sections in order, each under a "## <label>" marker panel: Design (always), Develop details (review.md has a result
# or a finding), Review points (audit.md exists), Decisions (away-decisions.md, else the old night-decisions.md or sleep-decisions.md, has a row),
# Timeline (run-log.md has step lines), Queue (report.md names held targets, or the risk contract has entries for this task). The active section is
# always shown. The page holds no ask: inbox-post.sh asks each question in the Plannotator Inbox, with this page attached.
# With --active develop, Develop details ends with the ship table, unless the spec status is in-review or delivered.
# Exit 0 built and fits at 375 px, 1 broken diagram or page too wide, 2 infrastructure failure.
# A diagram that cannot render because of the network or the browser (render-excalidraw exit 2)
# becomes "Diagram not rendered: <reason>" in the page and a warning. The build still succeeds.
set -euo pipefail

script_dir="${BASH_SOURCE[0]:-$0}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]:-$0}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
plugin_root="$(dirname "$script_dir")"
source "$script_dir/lib/frontmatter.sh"
fail() { echo "build-task-page: $1" >&2; exit "${2:-2}"; }
usage="usage: build-task-page.sh --task-dir <work> --work-dir <tmp> --page <out> --active design|develop|review"

task_dir="" work_dir="" page_out="" active=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --task-dir|--work-dir|--page|--active) [ "$#" -ge 2 ] || fail "missing value for $1" ;;
  esac
  case "$1" in
    --task-dir) task_dir="$2"; shift 2 ;;
    --work-dir) work_dir="$2"; shift 2 ;;
    --page) page_out="$2"; shift 2 ;;
    --active) active="$2"; shift 2 ;;
    *) fail "unknown argument: $1" ;;
  esac
done
[ -f "$task_dir/spec.md" ] || fail "no spec.md in task dir: $task_dir"
[ -n "$work_dir" ] && [ -n "$page_out" ] || fail "$usage"
case "$active" in design|develop|review) ;; *) fail "$usage" ;; esac
mkdir -p "$work_dir" "$(dirname "$page_out")"
review_file="$task_dir/review.md" audit_file="$task_dir/audit.md" decisions_file="$task_dir/away-decisions.md"
[ -f "$decisions_file" ] || decisions_file="$task_dir/night-decisions.md"  # tasks before 0.29.0 keep the old name
[ -f "$decisions_file" ] || decisions_file="$task_dir/sleep-decisions.md"  # tasks before 0.27.0 keep the older name

body_of() {  # <file> [new name of its "## Decisions" heading]: the file without its frontmatter and its "# " title line
  awk -v decisions="${2:-}" '
    { sub(/\r$/, "") }
    NR == 1 && $0 == "---" { in_frontmatter = 1; next }
    in_frontmatter { if ($0 == "---") in_frontmatter = 0; next }
    /^## / { in_body = 1 }
    !in_body && /^# / { next }
    decisions != "" && $0 == "## Decisions" { $0 = "## " decisions }
    { print }
  ' "$1"
}
# Adds the weak checks of plan-review.md (written by Confirmation) at the end of the "## Verification plan" section.
with_plan_review() {
  local plan_review="$task_dir/plan-review.md"
  [ -f "$plan_review" ] || { cat; return; }
  local block="$work_dir/plan-review-block.md"
  { printf '\n### Plan review\n\nWeak checks: %s\n\n' "$(fm_get "$plan_review" weak_checks)"; body_of "$plan_review"; echo; } > "$block"
  awk -v block="$block" '
    function emit(   line) { while ((getline line < block) > 0) print line; close(block); done = 1 }
    inside && /^## / { emit(); inside = 0 }
    $0 == "## Verification plan" { inside = 1 }
    { print }
    END { if (inside && !done) emit() }
  '
}
without_ask() { awk '/^```ask/ { skip = 1 } !skip { print } skip && /^```$/ { skip = 0 }'; }
# <marker>: renames the first "## " heading of stdin to "## <marker>", so the marker heading carries content and is no empty card.
# Content with no "## " heading gets the marker line on top.
as_section() { awk -v marker="## $1" '!done && /^## / { $0 = marker; done = 1 } { lines[NR] = $0 } END { if (!done) print marker; for (i = 1; i <= NR; i++) print lines[i] }'; }

# The marker headings must be unique in the page, so body_of renames a "## Decisions" heading of spec.md, review.md, and audit.md.
sections=(Design)
develop_shown=false
if [ "$active" = develop ]; then
  develop_shown=true
elif [ -f "$review_file" ]; then
  first_finding="$(awk '{ sub(/\r$/, "") } $0 == "## Findings" { inside = 1; next } /^## / { inside = 0 } inside && !/^[ \t]*$/ && !/^<!--/ { print; exit }' "$review_file")"
  [ -z "$(fm_get "$review_file" result)$first_finding" ] || develop_shown=true
fi
if $develop_shown; then sections+=("Develop details"); fi
review_shown=false
if [ "$active" = review ] || [ -f "$audit_file" ]; then review_shown=true; sections+=("Review points"); fi
# shortcut: a "\|" inside a cell shifts the Impact scope column. Upgrade if a night table needs a pipe in a cell.
decision_rows=""
[ ! -f "$decisions_file" ] || decision_rows="$(awk -F'|' '
  { sub(/\r$/, ""); sub(/[ \t]+$/, "") }
  $0 == "| Topic | Decision | Options with pros and cons | Impact scope |" { in_table = 1; next }
  in_table && !/^\|/ { exit }
  in_table && /^\|[-:| ]*$/ { next }
  in_table {
    level = tolower($5); sub(/^[ \t]+/, "", level); sub(/[^a-z].*/, "", level)
    rank = (level == "high") ? 1 : (level == "medium") ? 2 : (level == "low") ? 3 : 4
    rows[rank] = rows[rank] $0 "\n"
  }
  END { for (rank = 1; rank <= 4; rank++) printf "%s", rows[rank] }
 ' "$decisions_file")"
[ -z "$decision_rows" ] || sections+=(Decisions)

# Timeline: one row for each "- <time> <kind> <text>" line under "## Steps" of run-log.md.
timeline_rows=""
[ ! -f "$task_dir/run-log.md" ] || timeline_rows="$(awk '
  { sub(/\r$/, "") }
  $0 == "## Steps" { inside = 1; next }
  /^## / { inside = 0 }
  inside && /^- [0-9]/ {
    time = $2; kind = $3; text = $0
    sub(/^- [^ ]+ [^ ]+ ?/, "", text)
    gsub(/\|/, "/", text)
    printf "| %s | %s | %s |\n", time, kind, text
  }
' "$task_dir/run-log.md")"
[ -z "$timeline_rows" ] || sections+=(Timeline)

# Queue: held targets of report.md that have no item in its targets list yet, then the risk contract entries of this
# workspace since the task started.
queue_rows="" queue_note=""
if [ -f "$task_dir/report.md" ]; then
  held_json="$(fm_get "$task_dir/report.md" held)"; shipped_json="$(fm_get "$task_dir/report.md" targets)"
  if held_names="$(jq -rn --argjson held "${held_json:-[]}" --argjson shipped "${shipped_json:-[]}" \
      '[$shipped[]? | if type == "object" then .target else . end] as $done | $held[]? | select(. as $name | $done | index([$name]) | not)' 2>&1)"; then
    while IFS= read -r held_name; do
      [ -z "$held_name" ] || queue_rows="$queue_rows| Waiting for your Ship | ${held_name//|//} | |"$'\n'
    done <<< "$held_names"
  else
    echo "build-task-page: warning: queue: held or targets in report.md is not a JSON array: $held_names" >&2
    queue_note="queue: held or targets in report.md is not a JSON array"
  fi
fi
workspace_cwd="$(fm_get "$task_dir/spec.md" workspace_cwd)"
started_at=""
[ ! -f "$task_dir/run-log.md" ] || started_at="$(fm_get "$task_dir/run-log.md" started_at)"
if [ -n "$workspace_cwd" ] && [ -n "$started_at" ]; then
  contract_error_file="$work_dir/queue-contract.err"
  contract_exit=0
  contract_report="$(python3 "$script_dir/lib/risk_contract.py" report --cwd "$workspace_cwd" --since "$started_at" 2>"$contract_error_file")" || contract_exit=$?
  if [ "$contract_exit" -ne 0 ]; then
    contract_error_line="$(head -n 1 "$contract_error_file")"
    echo "build-task-page: warning: queue: could not read the risk contract: $contract_error_line" >&2
    # shortcut: the page note keeps 80 characters, because a long path in it widens the page past 375 px. The warning above keeps the whole line.
    queue_note="queue: could not read the risk contract: ${contract_error_line:0:80}"
  else
    # Held and Stopped rows come first, "Ran while away" rows last. A command may span lines, so lines that are no "- " entry and no "  - " detail join the entry.
    queue_rows="$queue_rows$(awk '
      function flush(   level, command, last, rest) {
        if (entry == "") return
        level = entry; sub(/^- [^ ]+ level /, "", level); sub(/ .*/, "", level)
        command = entry; sub(/^[^`]*`/, "", command)
        rest = command; last = 0
        while ((at = index(rest, "` in ")) > 0) { last += at; rest = substr(rest, at + 1) }
        command = last > 0 ? substr(command, 1, last - 1) : command
        gsub(/\|/, "/", command); gsub(/`/, "\047", command)
        line = sprintf("| %s | `%s` | level %s |\n", group, command, level)
        if (group == "Ran while away") night_rows = night_rows line; else waiting_rows = waiting_rows line
        entry = ""
      }
      /^## / { flush(); group = ""; if ($0 ~ /^## Went on/) group = "Ran while away"; else if ($0 ~ /^## Held/) group = "Held"; else if ($0 ~ /^## Stopped/) group = "Stopped"; next }
      group == "" { next }
      /^- / { flush(); if (group != "Ran while away" || $0 ~ /\(night[,)]/) entry = $0; next }
      /^  - / { flush(); next }
      /^[ \t]*$/ { next }
      entry != "" { entry = entry " " $0 }
      END { flush(); printf "%s%s", waiting_rows, night_rows }
    ' <<<"$contract_report")"
  fi
fi
[ -z "$queue_rows$queue_note" ] || sections+=(Queue)

# The fifth review section depends on the work type (spec 10.3).
fifth_heading="Guided diff"
case "$(fm_get "$task_dir/spec.md" work_type)" in blog|video) fifth_heading="Before and after" ;; esac
draft="$work_dir/task-draft.md"
# page-head.sh writes the title, the status callout, and the spec, Result, and ship panels. It exits 2 on a missing file.
{
  bash "$script_dir/page-head.sh" task "$task_dir"
  echo
  bash "$script_dir/page-head.sh" spec "$task_dir" | without_ask | as_section Design
  echo
  body_of "$task_dir/spec.md" "Spec choices" | with_plan_review
  if $develop_shown; then
    echo
    bash "$script_dir/page-head.sh" review "$task_dir" | as_section "Develop details"
    echo
    body_of "$review_file" "Choices and undo" | sed "s/^## Guided diff\$/## $fifth_heading/"
    if [ "$active" = develop ]; then
      case "$(fm_get "$task_dir/spec.md" status)" in
        in-review|delivered) ;;
        *) echo; bash "$script_dir/page-head.sh" ship "$task_dir" | without_ask ;;
      esac
    fi
  fi
  if $review_shown; then
    echo
    { [ ! -f "$audit_file" ] || body_of "$audit_file" "Audit decisions"; } | as_section "Review points"
  fi
  [ -z "$decision_rows" ] || printf '\n## Decisions\n\n| Topic | Decision | Options with pros and cons | Impact scope |\n|---|---|---|---|\n%s\n' "$decision_rows"
  [ -z "$timeline_rows" ] || printf '\n## Timeline\n\n| Time | Kind | Step |\n|---|---|---|\n%s\n' "$timeline_rows"
  if [ -n "$queue_rows$queue_note" ]; then
    printf '\n## Queue\n\n'
    [ -z "$queue_note" ] || printf '%s\n\n' "$queue_note"
    [ -z "$queue_rows" ] || printf '| Group | Step | Level |\n|---|---|---|\n%s\n' "$queue_rows"
  fi
} > "$draft"

# Diagram: render, then replace the marker in the draft with a fenced svg block (the tested path of S7).
if $develop_shown && [ -f "$task_dir/diagram.excalidraw" ]; then
  diagram_block="$work_dir/diagram-block.md"
  render_exit=0
  render_error="$(bash "$script_dir/render-excalidraw.sh" "$task_dir/diagram.excalidraw" "$work_dir/diagram.svg" 2>&1 >/dev/null)" || render_exit=$?
  case "$render_exit" in
    0)
      { echo '```svg'; sed 's/^<svg /<svg style="width:100%;height:auto" /' "$work_dir/diagram.svg"; echo '```'; } > "$diagram_block" ;;
    1) fail "diagram.excalidraw is broken, fix it: $render_error" 1 ;;
    *)
      reason="$(head -n 1 <<<"$render_error")"
      echo "build-task-page: warning: diagram not rendered. $reason" >&2
      echo "Diagram not rendered: ${reason#render-excalidraw: }" > "$diagram_block" ;;
  esac
  marked_draft="$work_dir/task-draft-diagram.md"
  awk -v block="$diagram_block" '
    index($0, "<!-- wstack:diagram -->") == 1 { while ((getline line < block) > 0) print line; next }
    { print }
  ' "$draft" > "$marked_draft"
  draft="$marked_draft"
fi

page="$work_dir/task-page.html"
render_exit=0
bash "$script_dir/render-page.sh" "$draft" "$page" || render_exit=$?
# 1 means too wide before the navbar. The navbar CSS can still change that, so only a render failure stops here.
[ "$render_exit" -ne 2 ] || exit 2

# The page renderer has no sticky top navbar (decision S7). Add ids to the marker headings, a nav, and the CSS.
# No script: the pages carry a hash-based Content-Security-Policy that blocks an injected script.
nav_file="$work_dir/nav.html"
sed_ids=()
{
  printf '<nav class="wstack-nav" aria-label="Sections">'
  for heading in "${sections[@]}"; do
    anchor="$(tr '[:upper:] ' '[:lower:]-' <<<"$heading")"
    sed_ids+=(-e "s|<h2>$heading<|<h2 id=\"$anchor\">$heading<|")
    printf '<a href="#%s">%s</a>' "$anchor" "${heading%% *}"
  done
  printf '</nav>\n'
} > "$nav_file"
{ echo '<style>'; cat "$plugin_root/templates/mobile.css"; echo '</style>'; } > "$work_dir/mobile-style.html"
sed "${sed_ids[@]}" "$page" | awk -v css="$work_dir/mobile-style.html" -v nav="$nav_file" '
  function emit(file,   line) { while ((getline line < file) > 0) print line; close(file) }
  !css_done && (at = index($0, "</head>")) { printf "%s", substr($0, 1, at - 1); emit(css); print substr($0, at); css_done = 1; next }
  !nav_done && (at = index($0, "<body>")) { printf "%s", substr($0, 1, at + 5); print ""; emit(nav); print substr($0, at + 6); nav_done = 1; next }
  { print }
' > "$page_out"
grep -q 'wstack-nav' "$page_out" || fail "could not inject the navbar into the page"

width_exit=0
bash "$script_dir/check-page-width.sh" "$page_out" 375 || width_exit=$?
exit "$width_exit"
