#!/usr/bin/env bash
# Print the total token count of the newest Claude Code session for a directory (decision S8).
# usage: session-tokens.sh <cwd>
#        session-tokens.sh --session <id> [--session <id>]... [--since <ISO time>] [--until <ISO time>]
# --since and --until count only the transcript lines whose timestamp lies in that window (a time with Z or an offset).
# Reads ~/.claude/projects/<cwd with every non-alphanumeric character as "-">/*.jsonl, newest file by mtime.
# The transcript repeats each assistant message, so usage is grouped by message.id (last line wins).
# The --session form prints two lines: the main-transcript total, then the subagent total (0 if none).
# The --session form warns on stderr for each id without a main transcript.
# Exit 2 with no output when the folder or transcript is missing or holds no usage.
set -euo pipefail
lib_source_dir="${BASH_SOURCE[0]:-$0}"; lib_source_dir="${lib_source_dir%/*}"; [ "$lib_source_dir" != "${BASH_SOURCE[0]:-$0}" ] || lib_source_dir=.
source "$lib_source_dir/lib/transcripts.sh"

# <file>...: sum the usage of all files, each message.id once (last line wins). Lines that are not JSON are skipped. Prints nothing when no usage.
sum_usage() {
  local file
  for file in "$@"; do jq -R 'fromjson? // empty' "$file"; done | jq -s --argjson since "$since_epoch" --argjson until "$until_epoch" "$transcript_window_jq"'[.[]|select(in_window)|select(.message.usage!=null)]|group_by(.message.id)|map(.[-1].message.usage)|map((.input_tokens//0)+(.cache_creation_input_tokens//0)+(.cache_read_input_tokens//0)+(.output_tokens//0))|add // empty'
}

since_epoch=null until_epoch=null
case "${1:-}" in --session|--since|--until)
  session_usage() { echo "usage: session-tokens.sh --session <id> [--session <id>]... [--since <ISO time>] [--until <ISO time>]" >&2; exit 2; }
  session_ids=()
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || session_usage
    case "$1" in
      --session) session_id_ok "$2" || session_usage; session_ids+=("$2") ;;
      --since) since_epoch="$(iso_epoch "$2")" || session_usage ;;
      --until) until_epoch="$(iso_epoch "$2")" || session_usage ;;
      *) session_usage ;;
    esac
    shift 2
  done
  [ ${#session_ids[@]} -gt 0 ] || session_usage
  main_files=(); while IFS= read -r f; do main_files+=("$f"); done < <(transcript_main_files "${session_ids[@]}")
  [ ${#main_files[@]} -gt 0 ] || exit 2
  for id in "${session_ids[@]}"; do
    [ -n "$(transcript_main_files "$id")" ] || echo "session-tokens: no transcript for $id" >&2
  done
  subagent_files=(); while IFS= read -r f; do subagent_files+=("$f"); done < <(transcript_subagent_files "${session_ids[@]}")
  main_total="$(sum_usage "${main_files[@]}")"
  [ -n "$main_total" ] || exit 2
  subagent_total=0
  [ ${#subagent_files[@]} -eq 0 ] || subagent_total="$(sum_usage "${subagent_files[@]}")"
  echo "$main_total"; echo "${subagent_total:-0}"
  exit 0
esac

[ $# -eq 1 ] || { echo "usage: session-tokens.sh <cwd>" >&2; exit 2; }
real_cwd="$(cd "$1" 2>/dev/null && pwd -P)" || exit 2  # expected: the header documents exit 2 with no output for a missing folder
project_dir="$HOME/.claude/projects/$(printf '%s' "$real_cwd" | sed 's/[^A-Za-z0-9]/-/g')"
[ -d "$project_dir" ] || exit 2
transcript="$(ls -t "$project_dir"/*.jsonl 2>/dev/null | head -n 1 || true)"  # expected: no transcript yet, the next line exits 2
[ -n "$transcript" ] || exit 2

total="$(sum_usage "$transcript")"
[ -n "$total" ] || exit 2
echo "$total"
