#!/usr/bin/env bash
# The review gate. The kind table is the one in agents/reviewer.md.
# usage: review-check.sh counts <review.md>
#          Counts the "### F<n> <kind> blocking:<yes|no>" headings and sets blocking_findings and non_blocking_findings.
#          Exit 1: a blocking value disagrees with the kind table, or a kind is unknown. Nothing is set.
#          A heading that starts with "### F<n>" in another form counts as blocking (RK7a).
#        review-check.sh gate <task_dir> [--check-only]
#          Needs: every "## Evidence" line has the result pass (the third field of "<check> → <file> → <result> → <link>",
#          or the last field), 0 blocking findings (recounted), undo steps under "## Decisions", and
#          $HOME/.wstack/pages/<task_id>/task.html with the develop-details section id (the Verify build, not only the
#          Confirmation one). If all hold, sets result: pass and the counts. --check-only sets nothing.
#          A non-empty "held" list in report.md is printed and is not a failure.
#          When spec.md has plan_sha, the lines under "## Verification plan" must still hash to it. An empty plan_sha
#          (a task approved before the lock) or a missing spec.md prints a warning and is not a failure.
#          The plan's top-level "- " and "1. " items, minus "- allowed skip:" lines, must not outnumber the
#          "## Evidence" lines. It is a count, not a match by name.
#          When <task_dir>/state.json exists, every checks[] item needs passes: true and one evidence line with
#          "[check:<id>] " in its first field. The gate names each failing id. With no state.json, this check is skipped.
#        review-check.sh lock <task_dir>
#          Sets plan_sha in spec.md: the sha256 of the non-blank, non-comment lines under "## Verification plan".
#          Confirmation runs it at the spec approval, before it sets approved_at, so the gate grades against the plan the user approved.
#          With <task_dir>/state.json, it also runs task-state.py checks-from-plan, which writes checks[] with ids c1, c2, ...
#          Exit 1: the section is empty. Nothing is set.
# Exit codes: 0 ok, 1 a check failed (each failure is on stderr), 2 bad call.
set -euo pipefail
lib_source_dir="${BASH_SOURCE[0]}"; lib_source_dir="${lib_source_dir%/*}"; [ "$lib_source_dir" != "${BASH_SOURCE[0]}" ] || lib_source_dir=.
source "$lib_source_dir/lib/frontmatter.sh"

usage() { echo "usage: review-check.sh counts <review.md> | gate <task_dir> [--check-only] | lock <task_dir>" >&2; exit 2; }

section_lines() {  # <file> <heading>: the non-blank lines under "## <heading>", up to the next "## " heading
  awk -v heading="## $2" '
    { sub(/\r$/, "") }
    $0 == heading { inside = 1; next }
    /^## / { inside = 0 }
    inside && $0 !~ /^[ \t]*$/ && $0 !~ /^<!--.*-->$/ { print }
  ' "$1"
}

plan_sha_of() {  # <spec.md>: the sha256 of the verification plan lines, or nothing for an empty section
  local plan_lines
  plan_lines="$(section_lines "$1" "Verification plan")"
  [ -n "$plan_lines" ] || return 0  # expected: an empty plan has no hash, and each caller names that case
  printf '%s\n' "$plan_lines" | { sha256sum 2>/dev/null || shasum -a 256; } | awk '{ print $1 }'  # expected: macOS has no sha256sum
}

# Prints "<blocking> <non-blocking>" for review.md. A bad heading goes to stderr and the function returns 1.
# Ruling RK7a: every heading that starts with "### F<n>" counts. One not in the exact form counts as blocking.
count_findings() {  # <review.md>
  local blocking=0 non_blocking=0 id kind flag expected heading_failed=0
  while read -r id kind flag; do
    if [ "$id" = unreadable ]; then
      echo "review-check: cannot read the heading, so it counts as blocking: $kind $flag" >&2
      blocking=$((blocking + 1)); continue
    fi
    case "$kind" in
      spec-mismatch|correctness|security|contract-mismatch|ui-rubric) expected="blocking:yes" ;;
      design|tests) expected="blocking:no" ;;
      *) echo "review-check: $id has an unknown kind '$kind'" >&2; heading_failed=1; continue ;;
    esac
    if [ "$flag" != "$expected" ]; then
      echo "review-check: $id is kind $kind, which needs $expected, not $flag" >&2; heading_failed=1; continue
    fi
    if [ "$expected" = "blocking:yes" ]; then blocking=$((blocking + 1)); else non_blocking=$((non_blocking + 1)); fi
  done < <(sed -n 's/\r$//
    t strip
    :strip
    s/^### \(F[0-9][0-9]*\) \([^ ]*\) \(blocking:[^ ]*\)[ ]*$/\1 \2 \3/p
    t
    s/^\(###[#]* *F[0-9].*\)$/unreadable \1/p' "$1")
  [ "$heading_failed" -eq 0 ] || return 1
  echo "$blocking $non_blocking"
}

[ $# -ge 2 ] || usage
command_name="$1"
case "$command_name" in
  counts)
    [ $# -eq 2 ] || usage
    [ -f "$2" ] || { echo "review-check: no such file: $2" >&2; exit 2; }
    counts="$(count_findings "$2")" || exit 1
    fm_set "$2" blocking_findings "${counts% *}"
    fm_set "$2" non_blocking_findings "${counts#* }"
    echo "blocking_findings: ${counts% *}"
    echo "non_blocking_findings: ${counts#* }"
    ;;
  gate)
    check_only=0
    if [ $# -eq 3 ] && [ "$3" = "--check-only" ]; then check_only=1; elif [ $# -ne 2 ]; then usage; fi
    task_dir="$2"
    review="$task_dir/review.md"
    [ -f "$review" ] || { echo "review-check: no such file: $review" >&2; exit 2; }

    failures=0
    fail() { echo "review-check: $1" >&2; failures=$((failures + 1)); }

    counts="$(count_findings "$review")" || { counts="0 0"; failures=$((failures + 1)); }
    blocking="${counts% *}"
    [ "$blocking" -eq 0 ] || fail "$blocking blocking findings are open"

    evidence_lines="$(section_lines "$review" Evidence)"
    [ -n "$evidence_lines" ] || fail "evidence: no line under ## Evidence"
    while IFS= read -r evidence_line; do
      [ -n "$evidence_line" ] || continue
      result_field="$(awk -F ' → ' '{ r = (NF >= 3) ? $3 : $NF; sub(/^[ \t]+/, "", r); sub(/[ \t]+$/, "", r); print r }' <<<"$evidence_line")"
      [ "$result_field" = pass ] || fail "evidence is not pass: $evidence_line"
    done <<<"$evidence_lines"

    [ -n "$(section_lines "$review" Decisions)" ] || fail "## Decisions has no undo steps"

    task_id="$(fm_get "$review" task_id)"
    task_page="$HOME/.wstack/pages/$task_id/task.html"
    if [ -z "$task_id" ] || [ ! -f "$task_page" ]; then
      fail "task.html is missing: $task_page"
    elif ! grep -qF 'id="develop-details"' "$task_page"; then
      fail "task.html has no Develop details section, build it with --active develop: $task_page"
    fi

    held="$(fm_get "$task_dir/report.md" held 2>/dev/null || true)"  # expected: no report.md means nothing held
    held_names="$(jq -r 'if type == "array" then join(", ") else empty end' <<<"${held:-[]}")" \
      || fail "held in $task_dir/report.md is not a JSON array: $held"
    [ -z "$held_names" ] || echo "held: $held_names"

    spec="$task_dir/spec.md"
    if [ ! -f "$spec" ]; then
      echo "review-check: warning: no spec.md, so the gate cannot prove the verification plan is the approved one: $spec" >&2
    elif [ -z "$(fm_get "$spec" plan_sha)" ]; then
      echo "review-check: warning: spec.md has no plan_sha, so the gate cannot prove the verification plan is the approved one. Confirmation runs review-check.sh lock at approval from 0.25.1 on." >&2
    elif [ "$(plan_sha_of "$spec")" != "$(fm_get "$spec" plan_sha)" ]; then
      fail "the verification plan changed after approval: restore the approved plan, or send the spec back to Confirmation for a new approval"
    fi
    if [ -f "$spec" ]; then
      # A check is a top-level "- " or "1. " item. An allowed skip line and an indented sub-item are not checks.
      plan_checks="$(section_lines "$spec" "Verification plan" | grep -cE '^(- |[0-9]+\. )' | tr -d ' ')" || true  # expected: grep -c exits 1 when it counts 0
      allowed_skips="$(section_lines "$spec" "Verification plan" | grep -c '^- allowed skip:' | tr -d ' ')" || true  # expected: grep -c exits 1 when it counts 0
      plan_checks=$((plan_checks - allowed_skips))
      evidence_count="$(printf '%s\n' "$evidence_lines" | grep -c . | tr -d ' ')" || true  # expected: grep -c exits 1 when it counts 0
      [ "$evidence_count" -ge "$plan_checks" ] \
        || fail "the verification plan has $plan_checks checks, but ## Evidence has $evidence_count lines: run each check and write its line (verify.md step 1)"
    fi

    state="$task_dir/state.json"
    if [ -f "$state" ]; then  # an old task has no state.json and keeps the count above only
      if python3 "$lib_source_dir/task-state.py" check "$state" >/dev/null; then  # handled: a bad file prints its field on stderr
        while read -r check_id check_passes; do
          [ "$check_passes" = true ] || fail "check $check_id has passes: false in state.json: run it and capture-evidence, which calls task-state.py pass"
          awk -F ' → ' -v tag="[check:$check_id] " 'index($1, "- " tag) == 1 { found = 1 } END { exit !found }' <<<"$evidence_lines" \
            || fail "check $check_id has no evidence line with [check:$check_id] before the check name"
        done < <(jq -r '.checks[] | "\(.id) \(.passes)"' "$state")
      else
        fail "state.json does not match the schema: $state"
      fi
    fi

    [ "$failures" -eq 0 ] || exit 1
    if [ "$check_only" -eq 0 ]; then
      fm_set "$review" blocking_findings "$blocking"
      fm_set "$review" non_blocking_findings "${counts#* }"
      fm_set "$review" result pass
    fi
    echo "gate: pass"
    ;;
  lock)
    [ $# -eq 2 ] || usage
    spec="$2/spec.md"
    [ -f "$spec" ] || { echo "review-check: no such file: $spec" >&2; exit 2; }
    sha="$(plan_sha_of "$spec")"
    [ -n "$sha" ] || { echo "review-check: ## Verification plan in $spec is empty: write the checks before approval" >&2; exit 1; }
    fm_set "$spec" plan_sha "$sha"
    echo "plan_sha: $sha"
    [ ! -f "$2/state.json" ] || python3 "$lib_source_dir/task-state.py" checks-from-plan "$2"  # an old task has no state.json
    ;;
  *) usage ;;
esac
