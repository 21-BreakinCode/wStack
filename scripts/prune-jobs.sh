#!/usr/bin/env bash
# Usage: prune-jobs.sh [--now <YYYYMMDD-HHMMSS>]
# Deletes continued job folders and resumed pause notes older than 14 days.
# Prints "stale <path>" for open jobs older than 30 days. Ages come from the time in the name.
# Keeps a job whose job.md links a handover note that exists and is not archived.
set -euo pipefail

time_pattern='[0-9]{8}-[0-9]{6}'
now_stamp="$(date +%Y%m%d-%H%M%S)"
if [ "$#" -eq 2 ] && [ "$1" = "--now" ]; then now_stamp="$2"
elif [ "$#" -ne 0 ]; then echo "usage: prune-jobs.sh [--now <YYYYMMDD-HHMMSS>]" >&2; exit 2; fi
[[ "$now_stamp" =~ ^$time_pattern$ ]] || { echo "bad --now: $now_stamp" >&2; exit 2; }

to_epoch() {  # BSD date first, GNU date as fallback
  date -j -f %Y%m%d-%H%M%S "$1" +%s 2>/dev/null || {  # expected: GNU date has no -j, so the fallback runs
    date -d "${1:0:8} ${1:9:2}:${1:11:2}:${1:13:2}" +%s
  }
}
now_epoch="$(to_epoch "$now_stamp")"
day_seconds=86400
age_days() { echo $(( (now_epoch - $(to_epoch "$1")) / day_seconds )); }

jobs_dir="$HOME/.wstack/jobs"
pauses_dir="$HOME/.wstack/pauses"
pause_link="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/handover/pause_link.py"

links_live_note() {  # <job folder>
  local note
  note="$(sed -n 's/^- handover: //p' "$1/job.md" 2>/dev/null | head -n 1)"  # expected: no job.md means no note
  [ -n "$note" ] && python3 "$pause_link" live "$note"
}

if [ -d "$jobs_dir" ]; then
  for job_path in "$jobs_dir"/*; do
    [ -L "$job_path" ] && continue
    [ -d "$job_path" ] || continue
    name="$(basename "$job_path")"
    links_live_note "$job_path" && continue
    if [[ "$name" =~ ^.+-$time_pattern\.continued-($time_pattern)$ ]]; then
      [ "$(age_days "${BASH_REMATCH[1]}")" -ge 14 ] || continue
      rm -rf -- "$jobs_dir/$name"
      echo "deleted $job_path"
    elif [[ "$name" =~ ^.+-($time_pattern)$ ]]; then
      if [ "$(age_days "${BASH_REMATCH[1]}")" -ge 30 ]; then echo "stale $job_path"; fi
    fi
  done
fi

if [ -d "$pauses_dir" ]; then
  for note_path in "$pauses_dir"/*.md; do
    [ -L "$note_path" ] && continue
    [ -f "$note_path" ] || continue
    name="$(basename "$note_path")"
    [[ "$name" =~ ^.+-$time_pattern\.resumed-($time_pattern)\.md$ ]] || continue
    [ "$(age_days "${BASH_REMATCH[1]}")" -ge 14 ] || continue
    rm -f -- "$pauses_dir/$name"
    echo "deleted $note_path"
  done
fi
exit 0
