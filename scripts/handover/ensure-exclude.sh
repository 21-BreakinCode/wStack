#!/usr/bin/env bash
# Usage: ensure-exclude.sh <repo_dir> [pattern]. Adds the pattern (default /handover) to .git/info/exclude,
# so git ignores the path on this computer only. Prints "added" or "already present". Exit 2: not a git work tree.
set -euo pipefail
repo_dir="${1:?usage: ensure-exclude.sh <repo_dir> [pattern]}"
pattern="${2:-/handover}"
git -C "$repo_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "not a git work tree: $repo_dir" >&2; exit 2; }  # handled: prints the reason and exits 2
repo_dir="$(git -C "$repo_dir" rev-parse --show-toplevel)"
if git -C "$repo_dir" check-ignore -q --no-index "${pattern#/}"; then
  echo "already present"
  exit 0
fi
exclude_file="$(git -C "$repo_dir" rev-parse --path-format=absolute --git-path info/exclude)"
mkdir -p "$(dirname "$exclude_file")"
if [ -s "$exclude_file" ] && [ -n "$(tail -c1 "$exclude_file")" ]; then
  echo >> "$exclude_file"
fi
echo "$pattern" >> "$exclude_file"
echo "added"
