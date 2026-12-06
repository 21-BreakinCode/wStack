#!/usr/bin/env bash
# Usage: new-task-folder.sh --vault <abs> --tasks-dir <rel> --slug <slug>
#          [--date YYYY-MM-DD] [--work-type code|ops|thinking|blog|video|contract] [--repo owner/repo]
#          [--idea <text>]   (written under ## Goal in spec.md as one line, and its first line as the Goal line of task.md)
#          [--size-flag light|full]   (the /wstack:start-task flag, written as size_flag in spec.md for Confirmation)
# Creates <task folder>/task.md, <task folder>/work/{spec,run-log,review,report}.md, and work/state.json (task-state.py init).
# Prints the absolute work/ folder path as the last stdout line.
set -euo pipefail

script_dir="${BASH_SOURCE[0]:-$0}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]:-$0}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
source "$script_dir/lib/task-dir.sh"
templates_dir="$script_dir/../templates"
fail() { echo "new-task-folder: $1" >&2; exit 1; }

vault="" tasks_dir="" slug="" date_stamp="$(date +%Y-%m-%d)" work_type=code repo="" idea="" size_flag=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --vault|--tasks-dir|--slug|--date|--work-type|--repo|--idea|--size-flag) [ "$#" -ge 2 ] || fail "missing value for $1" ;;
    *) fail "unknown argument: $1" ;;
  esac
  case "$1" in
    --vault) vault="$2" ;;
    --tasks-dir) tasks_dir="$2" ;;
    --slug) slug="$2" ;;
    --date) date_stamp="$2" ;;
    --work-type) work_type="$2" ;;
    --repo) repo="$2" ;;
    --idea) idea="$2" ;;
    --size-flag) size_flag="$2" ;;
  esac
  shift 2
done

slug_ok "$slug" || fail "bad slug: $slug"
[[ "$date_stamp" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || fail "bad date: $date_stamp"
case "$work_type" in code|ops|thinking|blog|video|contract) ;; *) fail "bad work type: $work_type" ;; esac
case "$size_flag" in ''|light|full) ;; *) fail "bad size flag: $size_flag (use light or full)" ;; esac
[ -z "$repo" ] || [[ "$repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || fail "bad repo: $repo"
[[ "$vault" = /* ]] && [ -d "$vault" ] || fail "vault is not an absolute existing directory: $vault"
[ -n "$tasks_dir" ] && [[ "$tasks_dir" != /* ]] && [[ "/$tasks_dir/" != *"/../"* ]] || fail "bad tasks dir: $tasks_dir"

tasks_root="$vault/$tasks_dir"
mkdir -p "$tasks_root"

candidate_slug="$slug"
attempt=1
# A slug is taken by a folder of any date, archived or not: the slug is also the branch name.
until [ -z "$(find "$tasks_root" -maxdepth 1 -name "????-??-??-$candidate_slug" -print -quit)" ] &&
  [ -z "$(find "$tasks_root/_archive" -mindepth 2 -maxdepth 2 -name "????-??-??-$candidate_slug" -print -quit 2>/dev/null)" ] &&  # expected: no _archive folder yet is normal
  mkdir "$tasks_root/$date_stamp-$candidate_slug" 2>/dev/null; do  # expected: a taken folder name retries with a suffix
  attempt=$((attempt + 1))
  [ "$attempt" -le 999 ] || fail "too many folders for slug: $slug"
  suffix="-$attempt"
  trimmed="${slug:0:$((32 - ${#suffix}))}"
  while [ "${trimmed%-}" != "$trimmed" ]; do trimmed="${trimmed%-}"; done
  candidate_slug="$trimmed$suffix"
done
task_id="$date_stamp-$candidate_slug"
folder="$tasks_root/$task_id"
work_folder="$folder/work"
mkdir "$work_folder"
page="$HOME/.wstack/pages/$task_id/task.html"

created_at="$(date +%Y-%m-%dT%H:%M:%S%z | sed 's/\([0-9][0-9]\)$/:\1/')"
for name in spec run-log review report; do
  sed -e "s|{{task_id}}|$task_id|g" -e "s|{{work_type}}|$work_type|g" -e "s|{{repo}}|$repo|g" \
      -e "s|{{created_at}}|$created_at|g" \
      "$templates_dir/$name.md" >"$work_folder/$name.md"
done
# page holds HOME, which can hold "|" or "&", so it goes through ENVIRON, not a sed replacement.
sed -e "s|{{task_id}}|$task_id|g" -e "s|{{status}}|drafting|g" -e "s|{{work_type}}|$work_type|g" -e "s|{{repo}}|$repo|g" \
    "$templates_dir/task.md" \
  | GOAL="${idea%%$'\n'*}" PAGE="$page" awk '
    { line = ""; rest = $0; while ((at = index(rest, "{{page}}"))) { line = line substr(rest, 1, at - 1) ENVIRON["PAGE"]; rest = substr(rest, at + 8) }; $0 = line rest }
    /^Goal: / && ENVIRON["GOAL"] != "" { $0 = "Goal: " ENVIRON["GOAL"] }
    { print }' >"$folder/task.md"
if [ -n "$idea" ]; then
  # ENVIRON keeps backslashes and & literal, unlike sed replacement or awk -v
  IDEA_TEXT="${idea//$'\n'/ }" awk '{ print } /^## Goal$/ && !done { print ""; print "Rough idea from launch: " ENVIRON["IDEA_TEXT"]; done = 1 }' \
    "$work_folder/spec.md" >"$work_folder/spec.md.tmp"
  mv "$work_folder/spec.md.tmp" "$work_folder/spec.md"
fi
[ -z "$size_flag" ] || bash "$script_dir/frontmatter-set.sh" "$work_folder/spec.md" size_flag "$size_flag"
python3 "$script_dir/task-state.py" init "$work_folder"
echo "$work_folder"
