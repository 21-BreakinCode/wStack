#!/usr/bin/env bash
# Usage: inbox-guide.sh --task-dir <work> --guide <guide.json> [--base <ref>]
# Posts a guided code review of the task branch to the Plannotator Inbox thread of the task.
# The patch is "git diff <merge base of --base and HEAD>" in workspace_cwd, so it holds commits and uncommitted edits.
# --base defaults to origin/main. The guide is the JSON shape of the Inbox get_guide_brief: title, intent,
# sections[].diffs[].file, and unplacedFiles. Every changed file must appear exactly once, and no other file.
# The person's line comments come back in the Inbox reply, which inbox-read.sh reply saves.
# Prints "link: <url>" and "thread: <id>".
# Exit 0 sent, 1 the Inbox refused the send, 2 bad call or a guide that does not match the patch,
# 3 plannotator missing or the Inbox off (stderr names the fix).
set -euo pipefail

script_dir="${BASH_SOURCE[0]:-$0}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]:-$0}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
source "$script_dir/lib/frontmatter.sh"
source "$script_dir/lib/inbox.sh"
usage="usage: inbox-guide.sh --task-dir <work> --guide <guide.json> [--base <ref>]"
fail() { echo "inbox-guide: $1" >&2; exit 2; }

task_dir="" guide_file="" base_ref="origin/main"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --task-dir|--guide|--base) [ "$#" -ge 2 ] || fail "missing value for $1" ;;
    *) fail "unknown argument: $1. $usage" ;;
  esac
  case "$1" in
    --task-dir) task_dir="$2" ;;
    --guide) guide_file="$2" ;;
    --base) base_ref="$2" ;;
  esac
  shift 2
done
[ -n "$task_dir" ] && [ -n "$guide_file" ] || fail "$usage"
[ -f "$task_dir/spec.md" ] || fail "no spec.md in task dir: $task_dir"
[ -f "$guide_file" ] || fail "guide not found: $guide_file"
jq -e 'type == "object"' "$guide_file" >/dev/null || fail "guide is not a JSON object: $guide_file"
task_id="$(fm_get "$task_dir/spec.md" task_id)"
repo_dir="$(fm_get "$task_dir/spec.md" workspace_cwd)"
[ -n "$task_id" ] || fail "spec.md has no task_id: $task_dir/spec.md"
[ -n "$repo_dir" ] && [ -d "$repo_dir" ] || fail "workspace_cwd is not a folder: ${repo_dir:-empty}"

merge_base="$(git -C "$repo_dir" merge-base "$base_ref" HEAD)" || fail "no merge base of $base_ref and HEAD in $repo_dir"
# The patch goes through a file, so a large diff never hits the argument size limit of jq.
patch_file="$(mktemp "${TMPDIR:-/tmp}/wstack-guide-patch.XXXXXX")"
trap 'rm -f "$patch_file"' EXIT
git -C "$repo_dir" diff "$merge_base" >"$patch_file"
[ -s "$patch_file" ] || fail "no changes against $base_ref in $repo_dir, so there is nothing to review"
changed_json="$(git -C "$repo_dir" diff --name-only "$merge_base" | jq -R . | jq -sc .)"

# One line per problem: a changed file the guide leaves out, a file placed twice, or a file the patch does not have.
problems="$(jq -r --argjson changed "$changed_json" '
  ([.sections[]?.diffs[]?.file] + (.unplacedFiles // [])) as $placed
  | ($changed - $placed | map("missing from the guide: " + .)),
    ($placed - $changed | map("not in the patch: " + .)),
    ($placed | group_by(.) | map(select(length > 1) | "placed twice: " + .[0]))
  | .[]' "$guide_file")"
[ -z "$problems" ] || fail "the guide does not match the patch against $base_ref. Fix the guide:
$problems"

body="**$task_id**: a guided review of the task branch against $base_ref. Comment on any diff line; your reply comes back to the task."
request="$(jq -n --slurpfile guide "$guide_file" --rawfile patch "$patch_file" --arg thread "$task_id" --arg body "$body" --arg project "$repo_dir" \
  '{guide:$guide[0], patch:$patch, thread:$thread, subject:$thread, body:$body, project_path:$project}')"
result="$(inbox_call submit_guide "$request")"

thread_id="$(printf '%s' "$result" | jq -r '.thread_id // empty')"
url="$(printf '%s' "$result" | jq -r '.url // empty')"
[ -n "$thread_id" ] || { echo "inbox-guide: the Inbox answered without a thread id: $result" >&2; exit 1; }
echo "link: $url"
echo "thread: $thread_id"
