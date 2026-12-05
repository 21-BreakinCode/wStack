#!/usr/bin/env bash
# Usage: frontmatter-set.sh <file> <key> <value>
#        frontmatter-set.sh --append <file> <key> <json-object>
set -euo pipefail
lib_source_dir="${BASH_SOURCE[0]:-$0}"; lib_source_dir="${lib_source_dir%/*}"; [ "$lib_source_dir" != "${BASH_SOURCE[0]:-$0}" ] || lib_source_dir=.
source "$lib_source_dir/lib/frontmatter.sh"
lib_source_dir="${BASH_SOURCE[0]:-$0}"; lib_source_dir="${lib_source_dir%/*}"; [ "$lib_source_dir" != "${BASH_SOURCE[0]:-$0}" ] || lib_source_dir=.
source "$lib_source_dir/lib/task-dir.sh"

mode=set
if [ "${1:-}" = "--append" ]; then mode=append; shift; fi
if [ "$#" -ne 3 ]; then echo "usage: frontmatter-set.sh [--append] <file> <key> <value>" >&2; exit 2; fi
file="$1"; key="$2"; value="$3"
[ -f "$file" ] || { echo "no such file: $file" >&2; exit 1; }

if [ "$mode" = append ]; then
  jq -e 'type == "object"' <<<"$value" >/dev/null || { echo "not a JSON object: $value" >&2; exit 1; }
  fm_append "$file" "$key" "$value"
  exit 0
fi

if [ "$key" = status ]; then
  case "$value" in
    drafting|awaiting-approval|executing|waiting-user|verifying|awaiting-deliver-approval|awaiting-ship|in-review|delivered|cancelled|paused) ;;
    *) echo "invalid status: $value" >&2; exit 1 ;;
  esac
fi
fm_set "$file" "$key" "$value"
if [ "$key" = status ] && [ "$(basename "$file")" = spec.md ]; then
  task_md="$(task_root_of "$(dirname "$file")")/task.md"  # an old task holds task.md next to spec.md, once Deliver writes it
  [ ! -f "$task_md" ] || fm_set "$task_md" status "$value"
fi
