#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
trees_py="$repo_root/scripts/stack/stack_trees.py"

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
g() { git -c user.name=t -c user.email=t@example.com "$@"; }

g init -q --bare -b main "$work_dir/origin.git"
g clone -q "$work_dir/origin.git" "$work_dir/main-checkout" 2>/dev/null
main_dir="$work_dir/main-checkout"
g -C "$main_dir" checkout -q -B main
echo one > "$main_dir/a.txt"
g -C "$main_dir" add a.txt
g -C "$main_dir" commit -q -m one
g -C "$main_dir" push -q -u origin main 2>/dev/null
g -C "$main_dir" remote set-head origin main

feature_dir="$work_dir/tree with space"
g -C "$main_dir" worktree add -q -b feat/x "$feature_dir" main
echo two > "$feature_dir/b.txt"
g -C "$feature_dir" add b.txt
g -C "$feature_dir" commit -q -m two
echo junk > "$main_dir/untracked.txt"

gone_dir="$work_dir/gone-tree"
g -C "$main_dir" worktree add -q -b feat/gone "$gone_dir" main
rm -rf "$gone_dir"

# field <path suffix> <key>: prints the JSON value of one key of one tree in $out
field() {
  python3 -c '
import json, sys
trees = json.loads(sys.argv[1])
tree = next(t for t in trees if t["path"].endswith(sys.argv[2]))
print(json.dumps(tree[sys.argv[3]]))' "$out" "$1" "$2"
}
exit_code_of() { local code=0; "$@" >/dev/null 2>&1 || code=$?; echo "$code"; }

out="$(python3 "$trees_py" "$main_dir")"
assert "2 trees, prunable left out" '[ "$(python3 -c "import json,sys;print(len(json.loads(sys.argv[1])))" "$out")" = 2 ]'
assert "main branch" '[ "$(field main-checkout branch)" = "\"main\"" ]'
assert "main ahead 0" '[ "$(field main-checkout ahead)" = 0 ]'
assert "main dirty (untracked)" '[ "$(field main-checkout dirty)" = true ]'
assert "main default_branch" '[ "$(field main-checkout default_branch)" = "\"main\"" ]'
assert "worktree branch" '[ "$(field "tree with space" branch)" = "\"feat/x\"" ]'
assert "worktree ahead 1" '[ "$(field "tree with space" ahead)" = 1 ]'
assert "worktree behind 0" '[ "$(field "tree with space" behind)" = 0 ]'
assert "worktree clean" '[ "$(field "tree with space" dirty)" = false ]'
assert "worktree default_branch" '[ "$(field "tree with space" default_branch)" = "\"main\"" ]'
assert "sha is 40 chars" '[ "$(field main-checkout sha | tr -d "\"" | wc -c | tr -d " ")" = 41 ]'

g -C "$feature_dir" checkout -q --detach
out="$(python3 "$trees_py" "$main_dir")"
assert "detached branch null" '[ "$(field "tree with space" branch)" = null ]'
assert "detached ahead null" '[ "$(field "tree with space" ahead)" = null ]'

g -C "$main_dir" remote set-head origin -d >/dev/null
out="$(python3 "$trees_py" "$main_dir")"
assert "no origin HEAD: default_branch null" '[ "$(field main-checkout default_branch)" = null ]'
assert "no origin HEAD: ahead null" '[ "$(field main-checkout ahead)" = null ]'

assert "non-repo exits 2" '[ "$(exit_code_of python3 "$trees_py" "$work_dir")" = 2 ]'
assert "no args exits 2" '[ "$(exit_code_of python3 "$trees_py")" = 2 ]'
finish
