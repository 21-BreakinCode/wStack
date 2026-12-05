#!/usr/bin/env bash
# Usage: inbox-post.sh --task-dir <work> --page <task.html> --ask spec|ship|<ask.md>
#        inbox-post.sh --state-dir <dir> --thread <name> --project <dir> --page <page.html> --ask <ask.md>
# Posts the task page and one ask to the Plannotator Inbox thread named after the task id.
# The second form is for a page with no task folder, such as the retro page: it takes only an ask file,
# keeps the thread id in <dir>/inbox-thread, names the thread <name>, and files it under <dir of --project>.
# spec asks "Approve this spec?" (Approve, Change, Stop). ship asks "Ship this task?" (Deliver, Fix first, Hold)
# and attaches the evidence files in /tmp/wstack-evidence/<task_id>/. A file is sent as written: its :::question blocks become cards.
# The questions come from page-head.sh, so each ends with the version tag that inbox-read.sh pick compares.
# Before it asks, it closes the open questions of the thread, so an answer to an older round cannot arrive.
# It keeps the thread id in <work>/inbox-thread. The Inbox files the thread under workspace_cwd, else the task root.
# Prints "link: <url>" and "thread: <id>".
# Exit 0 sent, 1 the Inbox refused the send, 2 bad call, 3 plannotator missing or the Inbox off (stderr names the fix).
set -euo pipefail

script_dir="${BASH_SOURCE[0]:-$0}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]:-$0}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
source "$script_dir/lib/frontmatter.sh"
source "$script_dir/lib/task-dir.sh"
source "$script_dir/lib/inbox.sh"
usage="usage: inbox-post.sh --task-dir <work> --page <task.html> --ask spec|ship|<ask.md>, or --state-dir <dir> --thread <name> --project <dir> --page <page.html> --ask <ask.md>"
fail() { echo "inbox-post: $1" >&2; exit 2; }

task_dir="" state_dir="" thread_name="" project_path="" page="" ask=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --task-dir|--state-dir|--thread|--project|--page|--ask) [ "$#" -ge 2 ] || fail "missing value for $1" ;;
    *) fail "unknown argument: $1. $usage" ;;
  esac
  case "$1" in
    --task-dir) task_dir="$2" ;;
    --state-dir) state_dir="$2" ;;
    --thread) thread_name="$2" ;;
    --project) project_path="$2" ;;
    --page) page="$2" ;;
    --ask) ask="$2" ;;
  esac
  shift 2
done
[ -n "$page" ] && [ -n "$ask" ] || fail "$usage"
if [ -n "$task_dir" ]; then
  [ -z "$state_dir$thread_name$project_path" ] || fail "--task-dir takes no --state-dir, --thread, or --project. $usage"
  [ -f "$task_dir/spec.md" ] || fail "no spec.md in task dir: $task_dir"
  thread_name="$(fm_get "$task_dir/spec.md" task_id)"
  [ -n "$thread_name" ] || fail "spec.md has no task_id: $task_dir/spec.md"
  project_path="$(fm_get "$task_dir/spec.md" workspace_cwd)"
  [ -n "$project_path" ] && [ -d "$project_path" ] || project_path="$(task_root_of "$task_dir")"
  state_dir="$task_dir"
  page_label="The task page"
else
  [ -n "$state_dir" ] && [ -n "$thread_name" ] && [ -n "$project_path" ] || fail "$usage"
  [ -d "$project_path" ] || fail "project folder not found: $project_path"
  case "$ask" in spec|ship) fail "--ask $ask needs --task-dir" ;; esac
  mkdir -p "$state_dir"
  page_label="The page"
fi
[ -f "$page" ] || fail "page not found: $page"

attachments=("$page")
case "$ask" in
  spec)
    question="$(bash "$script_dir/page-head.sh" question spec "$task_dir")"
    intro="The spec is ready."
    block=$'\n'":::question"$'\n'"$question"$'\n\n'"Stopped: Execute starts only after the spec is approved"$'\n\n'"- [ ] Approve"$'\n'"- [ ] Change — write the changes in your reply"$'\n'"- [ ] Stop — cancel the task"$'\n\n'"Recommended: Approve"$'\n'":::" ;;
  ship)
    question="$(bash "$script_dir/page-head.sh" question ship "$task_dir")"
    intro="The work passed the review gate. Deliver approves the targets in the Develop details table."
    block=$'\n'":::question"$'\n'"$question"$'\n\n'"Stopped: Deliver starts only after your answer"$'\n\n'"- [ ] Deliver"$'\n'"- [ ] Fix first — write the changes in your reply"$'\n'"- [ ] Hold"$'\n\n'"Recommended: Deliver"$'\n'":::"
    evidence_dir="/tmp/wstack-evidence/$thread_name"
    if [ -d "$evidence_dir" ]; then
      for evidence_file in "$evidence_dir"/*; do
        [ -f "$evidence_file" ] || continue
        attachments+=("$evidence_file")
      done
    fi ;;
  *)
    [ -f "$ask" ] || fail "ask file not found: $ask (expected spec, ship, or a file)"
    grep -q '^:::question' "$ask" || fail "ask file has no :::question block: $ask"
    intro="A question waits for you."
    block=$'\n'"$(cat "$ask")" ;;
esac

page_name="$(basename "$page")"
body="**$thread_name**: $intro [$page_label]($page_name) holds the details."$'\n'"$block"

open_questions='[]'
thread_file="$state_dir/inbox-thread"
if [ -s "$thread_file" ]; then
  thread_id="$(cat "$thread_file")"
  thread_json="$(inbox_call read_thread "$(jq -n --arg thread "$thread_id" '{thread_id:$thread, format:"full"}')")"
  open_questions="$(printf '%s' "$thread_json" | jq -c '[.thread.messages[]? | .id as $message | (.questions // [])[] | select(.state == "open" or .state == "picked") | "\($message)/\(.key)"]')"
fi

attachments_json="$(printf '%s\n' "${attachments[@]}" | jq -R . | jq -sc .)"
request="$(jq -n --arg thread "$thread_name" --arg subject "$thread_name" --arg body "$body" --arg project "$project_path" \
  --argjson attachments "$attachments_json" --argjson supersedes "$open_questions" \
  '{thread:$thread, subject:$subject, body:$body, project_path:$project, attachments:$attachments}
   + (if ($supersedes | length) > 0 then {supersedes:$supersedes} else {} end)')"
result="$(inbox_call send_message "$request")"

thread_id="$(printf '%s' "$result" | jq -r '.thread_id // empty')"
url="$(printf '%s' "$result" | jq -r '.url // empty')"
[ -n "$thread_id" ] || { echo "inbox-post: the Inbox answered without a thread id: $result" >&2; exit 1; }
printf '%s\n' "$thread_id" >"$thread_file"
echo "link: $url"
echo "thread: $thread_id"
