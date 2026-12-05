#!/usr/bin/env bash
# Usage: task-goal-set.sh <task_dir>
# Writes the first sentence of "## Goal" in <task_dir>/spec.md into the "Goal: " line of task.md in the task root.
# Confirmation runs it after the approval, so task.md shows the approved goal, not the rough idea from the launch.
# An old task with no task.md has nothing to update: exit 0.
# Exit 0 done, 1 spec.md has no Goal sentence or task.md cannot be rewritten (task.md stays as it is, no temp file
# stays), 2 bad call.
set -euo pipefail

script_dir="${BASH_SOURCE[0]:-$0}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]:-$0}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
source "$script_dir/lib/frontmatter.sh"
source "$script_dir/lib/task-dir.sh"
fail() { echo "task-goal-set: $1" >&2; exit "${2:-1}"; }

[ "$#" -eq 1 ] || fail "usage: task-goal-set.sh <task_dir>" 2
task_dir="$1"
[ -f "$task_dir/spec.md" ] || fail "no spec.md in task dir: $task_dir" 2
task_md="$(task_root_of "$task_dir")/task.md"
[ -f "$task_md" ] || exit 0  # expected: an old task with no task.md has nothing to update (see header)
goal="$(bash "$script_dir/page-head.sh" goal "$task_dir")"
[ -n "$goal" ] || fail "spec.md has no Goal sentence: $task_dir/spec.md"
updated="$(mktemp "$task_md.XXXXXX")"
# ENVIRON keeps backslashes and & literal, unlike sed replacement or awk -v
GOAL="$goal" awk '!done && /^Goal: / { $0 = "Goal: " ENVIRON["GOAL"]; done = 1 } { print }' "$task_md" >"$updated" \
  || { rm -f "$updated"; fail "could not write the goal line of $task_md"; }
fm_replace "$updated" "$task_md"
