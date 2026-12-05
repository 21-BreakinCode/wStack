#!/usr/bin/env bash
# Usage: list-open-tasks.sh --vault <abs> --tasks-dir <rel>
# Prints task_id<TAB>status<TAB>workspace_cwd<TAB>folder for tasks not delivered or cancelled.
set -euo pipefail

vault="" tasks_dir=""
while [ "$#" -gt 0 ]; do
  [ "$#" -ge 2 ] || { echo "list-open-tasks: missing value for $1" >&2; exit 1; }
  case "$1" in
    --vault) vault="$2" ;;
    --tasks-dir) tasks_dir="$2" ;;
    *) echo "list-open-tasks: unknown argument: $1" >&2; exit 1 ;;
  esac
  shift 2
done
[ -d "$vault/$tasks_dir" ] || exit 0  # expected: no tasks folder means no open tasks

# One awk reads every spec.md. A program start per task folder cost about 8 ms each.
specs=() empty_lines=""
for folder in "$vault/$tasks_dir"/*/; do
  folder="${folder%/}"
  if [ -d "$folder/work" ]; then spec="$folder/work/spec.md"; else spec="$folder/spec.md"; fi  # as work_dir_of in lib/task-dir.sh
  [ -f "$spec" ] || continue
  if [ -s "$spec" ]; then specs+=("$spec"); else empty_lines+=$'\t\t\t'"$folder"$'\n'; fi  # awk never reads an empty file
done
[ "${#specs[@]}" -gt 0 ] || { printf '%s' "$empty_lines" | sort; exit 0; }

# Each key reads as fm_get in lib/frontmatter.sh reads it: the first "<key>:" line between the two "---" lines.
{
  printf '%s' "$empty_lines"
  awk '
    function emit() { if (seen && status != "delivered" && status != "cancelled") print id "\t" status "\t" cwd "\t" folder }
    function value(key,   v) { v = substr($0, length(key) + 2); sub(/^ /, "", v); return v }
    FNR == 1 {
      emit()
      seen = 1; id = status = cwd = ""; has_id = has_status = has_cwd = 0; ended = 0
      folder = FILENAME; sub(/\/spec\.md$/, "", folder); sub(/\/work$/, "", folder)
    }
    { sub(/\r$/, "") }
    ended { next }
    FNR == 1 { if ($0 != "---") ended = 1; next }
    $0 == "---" { ended = 1; next }
    !has_id && index($0, "task_id:") == 1 { id = value("task_id"); has_id = 1 }
    !has_status && index($0, "status:") == 1 { status = value("status"); has_status = 1 }
    !has_cwd && index($0, "workspace_cwd:") == 1 { cwd = value("workspace_cwd"); has_cwd = 1 }
    END { emit() }
  ' "${specs[@]}"
} | sort
