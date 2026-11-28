#!/usr/bin/env bash
# Usage: stack-confirm-tree.sh <stack id> <tree path> [--task <task_id> --task-dir <dir>]
# Writes the tree approval record ~/.wstack/stacks/<id>/confirmed/tree-<sha1 of tree path>.
# The guard asks the user before this script runs. The user's yes is the approval.
# Exit 0 written, 2 bad call (tree not in plan.json, detached HEAD, bad task flags).
set -euo pipefail

usage() {
  echo "usage: stack-confirm-tree.sh <stack id> <tree path> [--task <task_id> --task-dir <dir>]" >&2
  exit 2
}

[ $# -ge 2 ] || usage
stack_id="$1" tree="$2"
shift 2
task_id="" task_dir="" task_args=()
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || usage
  case "$1" in
    --task) task_id="$2" ;;
    --task-dir) task_dir="$2" ;;
    *) usage ;;
  esac
  shift 2
done
if [ -n "$task_id" ] || [ -n "$task_dir" ]; then
  [ -n "$task_id" ] && [ -n "$task_dir" ] || usage
  task_args=("$task_id" "$task_dir")
fi

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
python3 "$script_dir/stack/stack_records.py" confirm "$stack_id" "$tree" ${task_args[@]+"${task_args[@]}"}
