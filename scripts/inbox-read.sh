#!/usr/bin/env bash
# Usage: inbox-read.sh pick <work> <question> | inbox-read.sh reply <work>
# Reads the Plannotator Inbox thread of the task (its id is in <work>/inbox-thread, written by inbox-post.sh).
# pick prints each label that the user picked and sent for the question whose text is exactly <question>, one per line,
# or "none": no thread, no sent answer, or only an Other text. Pass the output of page-head.sh question, so an answer
# to an older version of the page (another version tag) gives none.
# reply prints the words of the newest message of the user in the thread, or nothing.
# Exit 0 read, 1 the Inbox refused the read, 2 bad call, 3 plannotator missing or the Inbox off (stderr names the fix).
set -euo pipefail

script_dir="${BASH_SOURCE[0]:-$0}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]:-$0}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
source "$script_dir/lib/inbox.sh"
fail() { echo "inbox-read: $1" >&2; exit 2; }

mode="${1:-}"
case "$mode" in
  pick) [ "$#" -eq 3 ] || fail "usage: inbox-read.sh pick <work> <question>" ;;
  reply) [ "$#" -eq 2 ] || fail "usage: inbox-read.sh reply <work>" ;;
  *) fail "usage: inbox-read.sh pick <work> <question> | inbox-read.sh reply <work>" ;;
esac
task_dir="$2"
[ -d "$task_dir" ] || fail "task dir not found: $task_dir"

thread_file="$task_dir/inbox-thread"
if [ ! -s "$thread_file" ]; then
  [ "$mode" = reply ] || echo none
  exit 0
fi
thread_json="$(inbox_call read_thread "$(jq -n --arg thread "$(cat "$thread_file")" '{thread_id:$thread, format:"full"}')")"

if [ "$mode" = reply ]; then
  printf '%s' "$thread_json" | jq -r '[.thread.messages[]? | select(.author.kind == "person")] | last | .body // empty'
  exit 0
fi
printf '%s' "$thread_json" | jq -r --arg question "$3" '
  [.thread.messages[]? | (.questions // [])[] | select(.prompt == $question and .state == "sent")] | last
  | (.answer.selected // []) | if length == 0 then "none" else .[] end'
