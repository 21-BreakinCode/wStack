#!/usr/bin/env bash
# Usage: collect-week.sh --vault <abs> --tasks-dir <rel> [--today YYYY-MM-DD] [--repo <owner/repo>] [--summary]
# Prints a JSON array, one object per dated task folder whose spec has no retro_read mark. _archive/ is never read.
# Each object holds frontmatter, state (finished or open), age_days, facts_file, retro-note flag, and transcript stats.
# Transcript stats count only the task window: run-log started_at to its last step line time (else ended_at).
# --repo keeps only the tasks whose spec repo is that owner/repo.
# --summary prints one object per repo instead, {repo, finished, open, oldest}, most finished first. No repo counts as "none".
set -euo pipefail

script_dir="${BASH_SOURCE[0]:-$0}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]:-$0}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
source "$script_dir/lib/frontmatter.sh"
source "$script_dir/lib/transcripts.sh"
source "$script_dir/lib/task-dir.sh"
fail() { echo "collect-week: $1" >&2; exit 1; }

vault="" tasks_dir="" today="$(date +%Y-%m-%d)" repo_filter="" summary=false
while [ "$#" -gt 0 ]; do
  if [ "$1" = --summary ]; then summary=true; shift; continue; fi
  [ "$#" -ge 2 ] || fail "missing value for $1"
  case "$1" in
    --repo) repo_filter="$2" ;;
    --vault) vault="$2" ;;
    --tasks-dir) tasks_dir="$2" ;;
    --today) today="$2" ;;
    *) fail "unknown argument: $1" ;;
  esac
  shift 2
done

[[ "$vault" = /* ]] && [ -d "$vault/$tasks_dir" ] || fail "tasks folder not found: $vault/$tasks_dir"
[[ "$today" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || fail "bad today: $today"
[ -z "$repo_filter" ] || [[ "$repo_filter" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || fail "bad repo, expected owner/repo: $repo_filter"
# Midnight is explicit: date -j fills a missing time of day from the clock, which can tick between two calls.
day_epoch() { TZ=UTC date -j -f '%Y-%m-%d %H:%M:%S' "$1 00:00:00" +%s; }
today_epoch="$(day_epoch "$today")"

frontmatter_or_empty() {  # <file>
  if [ -f "$1" ]; then fm_to_json "$1"; else echo '{}'; fi
}

for folder in "$vault/$tasks_dir"/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-*/; do
  [ -d "$folder" ] || continue
  folder="${folder%/}"
  task_id="$(basename "$folder")"
  work_dir="$(work_dir_of "$folder")"
  task_date="${task_id:0:10}"
  [ -z "$(fm_get "$work_dir/spec.md" retro_read 2>/dev/null)" ] || continue  # expected: a task with no spec.md has no retro_read
  state=open
  case "$(fm_get "$work_dir/spec.md" status 2>/dev/null)" in delivered|cancelled) state=finished ;; esac  # expected: no spec.md or status means open
  task_repo="$(fm_get "$work_dir/spec.md" repo 2>/dev/null || true)"  # expected: a thinking task or no spec.md has no repo
  [ -z "$repo_filter" ] || [ "$task_repo" = "$repo_filter" ] || continue
  if [ "$summary" = true ]; then
    jq -n --arg repo "${task_repo:-none}" --arg state "$state" --arg task_id "$task_id" '{repo: $repo, state: $state, task_id: $task_id}'
    continue
  fi
  age_days="$(( (today_epoch - $(day_epoch "$task_date")) / 86400 ))"
  facts_file=null
  contract_file="$(fm_get "$work_dir/contract-brief.md" contract_file 2>/dev/null || true)"  # expected: no brief means no contract
  contract_stem="${contract_file%.contract.yaml}"
  contract_stem="${contract_stem%.md}"  # task folders from before the YAML contract name <app>.md
  [ -z "$contract_file" ] || facts_file="$(jq -n --arg file "$contract_stem.facts.md" '$file')"
  has_retro_note=false
  [ -f "$work_dir/retro-note.md" ] && has_retro_note=true
  transcript_stats=null
  session_ids=()
  while IFS= read -r session_id; do
    session_id_ok "$session_id" && session_ids+=("$session_id")
  done < <(frontmatter_or_empty "$work_dir/spec.md" | jq -r '.session_ids[]? // empty')
  # The task window, as Deliver counts tokens: started_at to the time of the last run-log line (else ended_at).
  window_args=()
  task_started="$(fm_get "$work_dir/run-log.md" started_at 2>/dev/null || true)"  # expected: an old task has no run-log.md
  task_last_line="$(grep -oE '^- [0-9]{4}-[0-9]{2}-[0-9]{2}T[^ ]+' "$work_dir/run-log.md" 2>/dev/null | tail -n 1 | cut -c3- || true)"  # expected: no run-log.md or no step line
  [ -n "$task_last_line" ] || task_last_line="$(fm_get "$work_dir/run-log.md" ended_at 2>/dev/null || true)"  # expected: no run-log.md
  [ -z "$task_started" ] || [ -z "$task_last_line" ] || window_args=(--since "$task_started" --until "$task_last_line")
  if [ "${#session_ids[@]}" -gt 0 ]; then
    transcript_stats="$(bash "$script_dir/transcript-stats.sh" ${window_args[@]+"${window_args[@]}"} "${session_ids[@]}")" || {
      echo "collect-week: transcript stats failed for $task_id" >&2
      transcript_stats=null
    }
  fi
  jq -n --arg task_id "$task_id" --arg folder "$work_dir" --arg state "$state" --argjson age_days "$age_days" --argjson facts_file "$facts_file" \
    --argjson spec "$(frontmatter_or_empty "$work_dir/spec.md")" \
    --argjson run_log "$(frontmatter_or_empty "$work_dir/run-log.md")" \
    --argjson review "$(frontmatter_or_empty "$work_dir/review.md")" \
    --argjson report "$(frontmatter_or_empty "$work_dir/report.md")" \
    --argjson has_retro_note "$has_retro_note" \
    --argjson transcript_stats "$transcript_stats" \
    '{task_id: $task_id, folder: $folder, spec: $spec, run_log: $run_log, review: $review, report: $report,
      state: $state, age_days: $age_days, facts_file: $facts_file,
      has_retro_note: $has_retro_note, transcript_stats: $transcript_stats}'
done | if [ "$summary" = true ]; then
  jq -s 'group_by(.repo) | map({repo: .[0].repo, finished: (map(select(.state == "finished")) | length),
    open: (map(select(.state == "open")) | length), oldest: (map(.task_id[0:10]) | min)}) | sort_by(-.finished, .repo)'
else
  jq -s '.'
fi
