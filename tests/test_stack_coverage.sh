#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
fixture_dir="$repo_root/tests/fixtures/stack/contracts"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"
mkdir -p "$HOME"

# Temp repo with uncommitted changes
repo="$work_dir/repo"
git init -q "$repo"
git -C "$repo" config user.email t@example.com
git -C "$repo" config user.name t
echo one > "$repo/a.txt"
git -C "$repo" add a.txt
git -C "$repo" commit -q -m first
echo two > "$repo/a.txt"
echo new > "$repo/b.txt"

python3 "$repo_root/tests/fixtures/stack/coverage_check.py" "$repo_root" "$fixture_dir" "$repo" "$work_dir"
echo "  PASS  python checks"
finish
