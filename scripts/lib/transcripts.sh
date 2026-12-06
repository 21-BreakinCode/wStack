#!/usr/bin/env bash
# Transcript lookup by session id. Source this file.
# Transcripts live in $HOME/.claude/projects/<encoded cwd>/<id>.jsonl, subagents in <id>/subagents/*.jsonl.
set -euo pipefail

session_id_ok() {  # <id>: succeed when the id is a lowercase UUID
  [[ "$1" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]
}

transcript_main_files() {  # <id>...: print each existing main transcript, one per line
  local id file
  for id in "$@"; do
    for file in "$HOME"/.claude/projects/*/"$id".jsonl; do
      [ -f "$file" ] && printf '%s\n' "$file"
    done
  done
  return 0
}

transcript_subagent_files() {  # <id>...: print each existing subagent transcript, one per line
  local id file
  for id in "$@"; do
    for file in "$HOME"/.claude/projects/*/"$id"/subagents/*.jsonl; do
      [ -f "$file" ] && printf '%s\n' "$file"
    done
  done
  return 0
}

transcript_subagent_dirs() {  # <id>...: print each existing subagents folder, one per line
  local id dir
  for id in "$@"; do
    for dir in "$HOME"/.claude/projects/*/"$id"/subagents; do
      [ -d "$dir" ] && printf '%s\n' "$dir"
    done
  done
  return 0
}

iso_epoch() {  # <ISO 8601 time with Z or an offset, optional fraction>: print epoch seconds, or exit 1 with a message
  python3 -c '
import sys, datetime
text = sys.argv[1]
try:
    moment = datetime.datetime.fromisoformat(text.replace("Z", "+00:00"))
except ValueError:  # handled: exits 1 with a message that names the bad time
    sys.exit("transcripts: bad time: " + text)
if moment.tzinfo is None:
    sys.exit("transcripts: time has no Z or offset: " + text)
print(int(moment.timestamp()))' "$1"
}

# A jq definition for the time window. Bind $since and $until to epoch seconds or null (null: no bound).
# With a bound, a line counts only when its .timestamp (UTC, Z, optional fraction) lies inside the bounds.
transcript_window_jq='def in_window: if $since == null and $until == null then true
  else ((.timestamp? // "") | tostring | sub("\\.[0-9]+"; "") | try fromdateiso8601 catch null) as $at
    | $at != null and ($since == null or $at >= $since) and ($until == null or $at <= $until) end;'
