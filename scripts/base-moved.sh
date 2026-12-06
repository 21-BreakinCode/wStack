#!/usr/bin/env bash
# Usage: base-moved.sh <repo dir> <base_commit> [<base_branch>]
# Deliver's base check. Fetches origin/<base_branch> (default: the branch of origin/HEAD) and compares it with
# base_commit, the commit the task branch started from (handoff.base_commit in state.json).
# Prints "base: origin/<branch> unchanged" or "warning: origin/<branch> moved <n> commits since base_commit <short sha>: ...".
# A failed fetch prints a warning line and compares the local ref. The warning never blocks: exit 0.
# Exit 1 bad input or no base ref.
set -euo pipefail

fail() { echo "base-moved: $1" >&2; exit 1; }
[ "$#" -ge 2 ] && [ "$#" -le 3 ] || fail "usage: base-moved.sh <repo dir> <base_commit> [<base_branch>]"
repo_dir="$1" base_commit="$2" base_branch="${3:-}"
git -C "$repo_dir" rev-parse --git-dir >/dev/null || fail "not a git repository: $repo_dir"
git -C "$repo_dir" rev-parse --verify -q "$base_commit^{commit}" >/dev/null || fail "unknown base_commit: $base_commit"
if [ -z "$base_branch" ]; then
  default_ref="$(git -C "$repo_dir" symbolic-ref --short refs/remotes/origin/HEAD)" || fail "no origin/HEAD in $repo_dir: pass the base branch"
  base_branch="${default_ref#origin/}"
fi
fetch_error="$(git -C "$repo_dir" fetch -q origin "$base_branch" 2>&1)" \
  || echo "warning: fetch failed, using the local origin/$base_branch: $(printf '%s' "$fetch_error" | sed -E 's#://[^/@]+@#://***@#g' | tail -n 1)"  # handled: the reason is printed with any URL credential masked
base_tip="$(git -C "$repo_dir" rev-parse --verify -q "origin/$base_branch")" || fail "no ref origin/$base_branch in $repo_dir"
if [ "$base_tip" = "$(git -C "$repo_dir" rev-parse "$base_commit^{commit}")" ]; then
  echo "base: origin/$base_branch unchanged"
  exit 0
fi
new_commits="$(git -C "$repo_dir" rev-list --count "$base_commit..$base_tip")"
echo "warning: origin/$base_branch moved $new_commits commits since base_commit ${base_commit:0:12}: rebase or merge before the pull request, or check the diff against origin/$base_branch"
