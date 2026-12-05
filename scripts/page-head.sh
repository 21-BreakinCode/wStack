#!/usr/bin/env bash
# Usage: page-head.sh task|goal|spec|review|ship <task_dir> | page-head.sh question spec|ship <task_dir> | page-head.sh retro <retro_md>
# Prints a part of the task page as page draft Markdown: task prints the draft frontmatter (title <task_id>) and a status callout.
# goal prints the first sentence of "## Goal" in spec.md (the callout of the spec panel), or nothing.
# spec, review, and ship print one panel each, without a frontmatter, for build-task-page.sh.
# The approval and ship questions are the strings that inbox-read.sh pick compares (the retro ask: reply-pick.sh). Do not reword them.
# The approval and ship questions end with a version tag "(v<6 hex>)" from the files that the ask approves (see version_tag).
# The page restores a pick by page path and question text, so a new tag keeps a rebuilt page from showing the last round's pick.
# question prints the current question for inbox-read.sh pick. An answer to an older version of the page then gives none.
# retro prints the "## Apply proposals" panel for the "### P<n> <title>" headings of the retro note, and nothing for 0 proposals.
# Exit 0 with the Markdown on stdout. Exit 2 on a bad call, a missing spec.md or review.md, or a failed hash.
set -euo pipefail

script_dir="${BASH_SOURCE[0]:-$0}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]:-$0}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
source "$script_dir/lib/frontmatter.sh"
target_table="$script_dir/../skills/deliver-task/SKILL.md"
fail() { echo "page-head: $1" >&2; exit 2; }

usage="usage: page-head.sh task|goal|spec|review|ship <task_dir>, page-head.sh question spec|ship <task_dir>, or page-head.sh retro <retro_md>"
if [ "$#" -eq 3 ] && [ "$1" = question ]; then
  subcommand="question $2" task_dir="$3"
elif [ "$#" -eq 2 ]; then
  subcommand="$1" task_dir="$2"
else
  fail "$usage"
fi
retro_file="$task_dir"
spec_file="$task_dir/spec.md" review_file="$task_dir/review.md"

section_lines() {  # <file> <heading>: the lines of a "## <heading>" section without blanks, comments, or list markers
  awk -v heading="## $2" '
    { sub(/\r$/, "") }
    $0 == heading { inside = 1; next }
    /^## / { inside = 0 }
    inside && !/^[ \t]*$/ && !/^<!--/ { sub(/^[-*] /, ""); print }
  ' "$1"
}

real_lines() {  # <file> <heading>: section_lines without a lone "None"
  section_lines "$1" "$2" | awk 'tolower($0) != "none"'
}

body_of() {  # <file>: the file without its frontmatter
  awk '
    { sub(/\r$/, "") }
    NR == 1 && $0 == "---" { inside = 1; next }
    inside { if ($0 == "---") inside = 0; next }
    { print }
  ' "$1"
}

# spec hashes the spec frontmatter without the keys that the flow writes while the page is open (status, approved_at,
# session_ids at each session start, paused_from at a pause), the spec body, and contract.gate-patch.yaml.
# ship hashes the review body, the spec body, and the HEAD commit of the repository in workspace_cwd.
version_tag() {  # spec|ship: "v" and the first 6 hex characters of the SHA-256 of what the ask approves
  local digest workspace
  digest="$(
    if [ "$1" = spec ]; then
      awk '{ sub(/\r$/, "") } NR == 1 { if ($0 != "---") exit; next } $0 == "---" { exit } !/^(status|approved_at|session_ids|paused_from):/' "$spec_file"
      body_of "$spec_file"
      [ ! -f "$task_dir/contract.gate-patch.yaml" ] || cat "$task_dir/contract.gate-patch.yaml"
    else
      body_of "$review_file"
      body_of "$spec_file"
      workspace=""  # only a code task owns its worktree, so a commit there means new work
      [ "$(fm_get "$spec_file" work_type)" != code ] || workspace="$(fm_get "$spec_file" workspace_cwd)"
      [ -z "$workspace" ] || git -C "$workspace" rev-parse HEAD 2>/dev/null || true  # expected: a removed worktree adds no commit to the hash
    fi | { sha256sum 2>/dev/null || shasum -a 256; }  # expected: macOS has no sha256sum
  )" || fail "cannot hash the $1 files: sha256sum or shasum is needed"
  echo "v${digest:0:6}"
}

approve_question() {
  [ -f "$spec_file" ] || fail "no spec.md in task dir: $task_dir"
  local tag
  tag="$(version_tag spec)"
  [ -n "$tag" ] || fail "empty version tag for $spec_file"
  echo "Approve this spec? ($tag)"
}

ship_question() {
  [ -f "$review_file" ] || fail "no review.md in task dir: $task_dir"
  [ -f "$spec_file" ] || fail "no spec.md in task dir: $task_dir"
  local tag
  tag="$(version_tag ship)"
  [ -n "$tag" ] || fail "empty version tag for $review_file"
  echo "Ship this task? ($tag)"
}

task_head() {
  [ -f "$spec_file" ] || fail "no spec.md in task dir: $task_dir"
  local task_id
  task_id="$(fm_get "$spec_file" task_id)"
  cat <<EOF
---
title: $task_id
template: doc
lang: en
---

\`\`\`callout info Status: $(fm_get "$spec_file" status)
This page holds every step of the task. The Plannotator Inbox asks each question, with this page attached.
\`\`\`
EOF
}

goal_sentence() {  # the first sentence of "## Goal" in spec.md, or nothing
  [ -f "$spec_file" ] || fail "no spec.md in task dir: $task_dir"
  # shortcut: the first sentence ends at the first ". " that is not after "e.g.", "i.e.", or "vs.", so another
  # abbreviation, such as "Dr. Smith", cuts early. Upgrade if a real spec shows it.
  section_lines "$spec_file" Goal | head -n 1 | awk '{
    for (start = 1; match(substr($0, start), /\. /); start += RSTART + 1) {
      sentence = substr($0, 1, start + RSTART - 1)
      if (sentence !~ /(e\.g|i\.e|vs)\.$/) { print sentence; exit }
    }
    print
  }'
}

spec_head() {
  [ -f "$spec_file" ] || fail "no spec.md in task dir: $task_dir"
  local task_id goal branch question
  task_id="$(fm_get "$spec_file" task_id)"
  branch="$(fm_get "$spec_file" task_branch)"
  question="$(approve_question)"
  goal="$(goal_sentence)"
  [ -n "$goal" ] || goal="No goal written yet"
  cat <<EOF
## Approve the spec

\`\`\`callout warn
$goal
\`\`\`

\`\`\`kv
task: $task_id
repo: $(fm_get "$spec_file" repo)
work type: $(fm_get "$spec_file" work_type)
branch: ${branch:-not started yet}
non-undoable steps: $(real_lines "$spec_file" "Non-undoable steps" | wc -l | tr -d ' ')
\`\`\`

\`\`\`ask
$question
* Approve | start the work
- Change | say what in a panel comment
- Stop | cancel the task
\`\`\`
EOF
}

review_head() {
  [ -f "$review_file" ] || fail "no review.md in task dir: $task_dir"
  local task_id result blocking other checks_all checks_pass callout branch=""
  task_id="$(fm_get "$review_file" task_id)"
  result="$(fm_get "$review_file" result)"
  blocking="$(fm_get "$review_file" blocking_findings)"
  other="$(fm_get "$review_file" non_blocking_findings)"
  [ ! -f "$spec_file" ] || branch="$(fm_get "$spec_file" task_branch)"
  checks_all="$(section_lines "$review_file" Evidence | grep -c ' → ' || true)"  # expected: no match is zero checks
  checks_pass="$(section_lines "$review_file" Evidence | awk -F' → ' '$3 == "pass"' | wc -l | tr -d ' ')"
  if [ -z "$result" ]; then
    callout=$'callout warn Review gate not run yet\nThe review gate has no result for this task.'
  elif [ "$result" = "pass" ] && [ "${blocking:-0}" = "0" ]; then
    callout=$'callout ok Ready to deliver\nThe review gate passed with no blocking finding.'
  else
    callout="callout err Not ready to deliver"$'\n'"Result: $result. ${blocking:-0} blocking findings."
  fi
  cat <<EOF
## Result

\`\`\`$callout
\`\`\`

\`\`\`kv
task: $task_id
branch: ${branch:-not started yet}
checks passed: $checks_pass/$checks_all
findings: ${blocking:-0} blocking, ${other:-0} other
\`\`\`
EOF
}

ship_panel() {
  [ -f "$spec_file" ] || fail "no spec.md in task dir: $task_dir"
  local work_type repo targets question
  question="$(ship_question)"
  work_type="$(fm_get "$spec_file" work_type)"
  repo="$(basename "$(fm_get "$spec_file" repo)")"
  # One line per target of the work type: name<TAB>who sees it<TAB>undo, read by header name from the deliver-task table.
  targets="$(awk -F'|' -v work_type="$work_type" '
    function trim(s) { gsub(/^ +| +$/, "", s); return s }
    /^\| Work type \| Target \|/ { for (i = 2; i < NF; i++) col[trim($i)] = i; table = 1; next }
    table && !/^\|/ { exit }
    table && /^\|-/ { next }
    table {
      n = split(trim($(col["Work type"])), types, /, */)
      for (i = 1; i <= n; i++) if (types[i] == work_type) {
        undo = trim($(col["Undo"])); if (undo != "yes") undo = "no"
        print trim($(col["Target"])) "\t" trim($(col["Who sees it"])) "\t" undo
      }
    }
  ' "$target_table")"
  [ -n "$targets" ] || fail "no targets for work type '$work_type' in $target_table"

  local rows full_text unmatched_steps
  # Per deliver line: the target name, who sees it, undo. A line that matches no target keeps its own text.
  rows="$(real_lines "$spec_file" "Deliver targets" | TARGETS="$targets" REPO="$repo" awk '
    BEGIN { n = split(ENVIRON["TARGETS"], target_lines, "\n"); repo = ENVIRON["REPO"] }
    function cell(s) { gsub(/\|/, "\\|", s); return s }
    {
      line = $0
      lowered = tolower(line)
      for (i = 1; i <= n; i++) {
        split(target_lines[i], f, "\t")
        if (index(lowered, tolower(f[1]))) { print cell(f[1]) "\t" f[2] "\t" f[3] "\t"; next }
      }
      m = split(line, words, " "); text = ""
      for (w = 1; w <= m; w++) {
        word = words[w]
        if (repo != "" && substr(word, 1, 1) == "/" && (at = index(word, "/" repo "/"))) word = substr(word, at + length(repo) + 2)
        text = text (w > 1 ? " " : "") word
      }
      shown = length(text) > 60 ? substr(text, 1, 57) "..." : text
      print cell(shown) "\tunknown\tno\t" (shown == text ? "" : text)
    }
  ')"
  [ -n "$rows" ] || rows="none	-	-	"
  full_text="$(awk -F'\t' '$4 != "" { print "- " $4 }' <<<"$rows")"
  unmatched_steps="$(real_lines "$spec_file" "Non-undoable steps" | TARGETS="$targets" awk '
    BEGIN { n = split(ENVIRON["TARGETS"], target_lines, "\n") }
    {
      for (i = 1; i <= n; i++) { split(target_lines[i], f, "\t"); if (index(tolower($0), tolower(f[1]))) next }
      print "- " $0
    }
  ')"

  echo "## Ship"
  echo
  echo "| Step | Who sees it | Undo |"
  echo "|---|---|---|"
  awk -F'\t' '{ print "| " $1 " | " $2 " | " $3 " |" }' <<<"$rows"
  [ -z "$full_text" ] || printf '\nFull text of a cut step:\n\n%s\n' "$full_text"
  [ -z "$unmatched_steps" ] || printf '\nNon-undoable steps that are not a target:\n\n%s\n' "$unmatched_steps"
  cat <<EOF

\`\`\`ask
$question
* Deliver | run every target in the table
- Fix first | back to Execute with your comments
- Hold | the task waits for you
\`\`\`
EOF
}

retro_panel() {
  [ -f "$retro_file" ] || fail "no retro note: $retro_file"
  local proposals count group_count group_size base extra group start end
  # One line per proposal: "P<n> <title>". A " | " in a title would split the option label.
  proposals="$(sed -n 's/^### \(P[0-9][0-9]*\) /\1 /p' "$retro_file" | sed 's/ | / - /g')"
  count="$(grep -c . <<<"$proposals" || true)"  # expected: no proposal is zero
  [ "$count" -gt 0 ] || return 0  # expected: nothing to report when the count is 0
  echo "## Apply proposals"
  if [ "$count" -eq 1 ]; then
    printf '\n```ask\nApply %s?\n* Apply | make the change of this proposal\n- Skip | leave it for a later retro\n```\n' "${proposals%% *}"
    return 0
  fi
  # Even groups (the first "extra" groups get one more) keep every ask at 2 to 6 options. The range in the question keeps each question unique for reply-pick.sh.
  group_count=$(( (count + 5) / 6 ))
  base=$(( count / group_count )) extra=$(( count % group_count ))
  start=1
  for ((group = 0; group < group_count; group++)); do
    group_size=$(( base + (group < extra ? 1 : 0) ))
    end=$(( start + group_size - 1 ))
    printf '\n```ask multi\nWhich proposals do I apply?'
    [ "$group_count" -eq 1 ] || printf ' (%s to %s)' "$(sed -n "${start}p" <<<"$proposals" | cut -d' ' -f1)" "$(sed -n "${end}p" <<<"$proposals" | cut -d' ' -f1)"
    printf '\n'
    sed -n "${start},${end}p" <<<"$proposals" | sed 's/^/- /'
    printf '```\n'
    start=$(( end + 1 ))
  done
}

case "$subcommand" in
  task) task_head ;;
  goal) goal_sentence ;;
  spec) spec_head ;;
  review) review_head ;;
  ship) ship_panel ;;
  retro) retro_panel ;;
  "question spec") approve_question ;;
  "question ship") ship_question ;;
  *) fail "unknown subcommand: $subcommand. $usage" ;;
esac
