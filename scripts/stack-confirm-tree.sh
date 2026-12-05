#!/usr/bin/env bash
# Usage: stack-confirm-tree.sh <stack id> <tree path> [--task <task_id> --task-dir <dir>]
# Writes the tree approval record ~/.wstack/stacks/<id>/confirmed/tree-<sha1 of tree path>.
# The guard asks the user before this script runs. The user's yes is the approval.
# This script is the only writer of tree records, so each record passes that ask.
# Exit 0 written, 2 bad call (tree not in plan.json, detached HEAD, bad task flags).
set -euo pipefail

usage() {
  echo "usage: stack-confirm-tree.sh <stack id> <tree path> [--task <task_id> --task-dir <dir>]" >&2
  exit 2
}
fail() { echo "stack-confirm-tree: $1" >&2; exit 2; }

[ $# -ge 2 ] || usage
stack_id="$1" tree="$2"
shift 2
task_id="" task_dir=""
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || usage
  case "$1" in
    --task) task_id="$2" ;;
    --task-dir) task_dir="$2" ;;
    *) usage ;;
  esac
  shift 2
done

script_dir="${BASH_SOURCE[0]}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
# the pattern of stack_state.STACK_ID
[[ "$stack_id" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || fail "not a stack id: $stack_id"
state_dir="$(python3 "$script_dir/stack/stack_state.py" state-dir "$stack_id")"
[ -f "$state_dir/plan.json" ] || fail "no plan.json for stack $stack_id"
jq -e --arg tree "$tree" '[(.services // {})[].chosen_tree, .env_repo.chosen_tree] | any(. == $tree)' \
  "$state_dir/plan.json" >/dev/null 2>&1 || fail "$tree is not a chosen tree in the plan of stack $stack_id" # handled: fail names the tree and the stack

scope=commit
if [ -n "$task_id" ] || [ -n "$task_dir" ]; then
  [ -n "$task_id" ] && [ -n "$task_dir" ] || usage
  case "$task_id" in *[:$'\t\n']*) fail "the task id must have no colon, tab, or new line: $task_id" ;; esac
  case "$task_dir" in *[$'\t\n']*) fail "the task dir must have no tab or new line: $task_dir" ;; esac
  [ -d "$task_dir" ] || fail "the task dir is not a folder: $task_dir"
  scope="task:$task_id:$(cd "$task_dir" && pwd)"
fi
sha="$(git -C "$tree" rev-parse --verify -q HEAD 2>/dev/null)" || fail "cannot read HEAD of $tree" # handled: fail names it
branch="$(git -C "$tree" symbolic-ref --short -q HEAD 2>/dev/null)" \
  || fail "$tree has a detached HEAD: switch to a branch, then approve again" # handled: fail names it

record="$state_dir/confirmed/$(python3 "$script_dir/stack/stack_state.py" tree-record-name "$tree")"
mkdir -p "$state_dir/confirmed"
temp_record="$(mktemp "$record.XXXXXX")"
trap 'rm -f "$temp_record"' EXIT
printf '%s\t%s\t%s\t%s\n' "$tree" "$branch" "$sha" "$scope" > "$temp_record"
mv -f "$temp_record" "$record"
