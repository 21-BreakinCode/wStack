#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$repo_root/tests/_assert.sh"
confirm_sh="$repo_root/scripts/stack-confirm-tree.sh"

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
work_dir="$(cd "$work_dir" && pwd -P)"
export HOME="$work_dir/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
g() { git -c user.name=t -c user.email=t@example.com "$@"; }

make_repo() {  # <app>: a main checkout at $work_dir/ws/<app> with origin/HEAD on main
  local checkout="$work_dir/ws/$1"
  g init -q --bare -b main "$work_dir/origins/$1.git"
  g clone -q "$work_dir/origins/$1.git" "$checkout" 2>/dev/null
  g -C "$checkout" checkout -q -B main
  echo "$1" > "$checkout/README"
  g -C "$checkout" add -A
  g -C "$checkout" commit -q -m init
  g -C "$checkout" push -q -u origin main 2>/dev/null
  g -C "$checkout" remote set-head origin main
}
make_repo example-service
make_repo env-repo
main_tree="$work_dir/ws/example-service"
env_tree="$work_dir/ws/env-repo"
tree="$work_dir/trees/example-service/my tree"
g -C "$main_tree" worktree add -q -b feat/x "$tree" main
commit_in_tree() { echo "$1" >> "$tree/README"; g -C "$tree" commit -q -am "$1"; }

stack_id="example-service-1a2b3c4d"
plan_file="$HOME/.wstack/stacks/$stack_id/plan.json"
confirmed="$HOME/.wstack/stacks/$stack_id/confirmed"
write_plan() {  # <chosen tree of example-service>
  mkdir -p "$(dirname "$plan_file")"
  jq -n --arg id "$stack_id" --arg main "$main_tree" --arg tree "$tree" --arg chosen "$1" --arg env "$env_tree" '{
    stack_id: $id, status: "planned", org: "Acme", root: "example-service", depth: 1,
    services: {
      "example-service": {repo_path: $main, trees: [{path: $main, branch: "main"}, {path: $tree, branch: "feat/x"}],
                          chosen_tree: $chosen, needs_approval: true},
      "worker-a": {repo_path: "/w/worker-a", trees: [{path: "/w/worker-a", branch: "main"}],
                   chosen_tree: "/w/worker-a", needs_approval: false}},
    env_repo: {app: "env-repo", repo_path: $env, trees: [{path: $env, branch: "main"}],
               chosen_tree: $env, needs_approval: true},
    edges: []}' > "$plan_file"
}
write_plan "$tree"

missing() {  # [<task_id> <task_dir>]: one "<tree>\t<reason>" line per missing_trees item
  python3 - "$repo_root/scripts/stack" "$plan_file" "$@" <<'PY'
import json, sys
sys.path.insert(0, sys.argv[1])
from stack_records import missing_trees
plan = json.load(open(sys.argv[2]))
for tree, reason in missing_trees(plan, *sys.argv[3:]):
    print("%s\t%s" % (tree, reason))
PY
}
run_confirm() {  # sets out, err, status
  status=0
  out="$("$BASH" "$confirm_sh" "$@" 2>"$work_dir/err")" || status=$?
  err="$(cat "$work_dir/err")"
}
record_of() { cat "$confirmed/$(python3 "$repo_root/scripts/stack/stack_state.py" tree-record-name "$1")"; }
tab=$'\t'

# Commit scope
assert "before any approval: both trees are missing, worker-a needs none" '[ "$(missing)" = "$tree${tab}missing
$env_tree${tab}missing" ]'
run_confirm "$stack_id" "$env_tree"
assert "confirm the env repo tree exits 0" '[ "$status" = 0 ]'
run_confirm "$stack_id" "$tree"
assert "confirm the root tree exits 0" '[ "$status" = 0 ]'
assert "record holds path, branch, HEAD sha, commit scope" '[ "$(record_of "$tree")" = "$tree${tab}feat/x${tab}$(git -C "$tree" rev-parse HEAD)${tab}commit" ]'
assert "commit scope: nothing missing after the approval" '[ "$(missing)" = "" ]'
assert "commit scope: valid inside a task too" '[ "$(missing 2026-11-28-x "$work_dir/no-task")" = "" ]'
commit_in_tree one
assert "commit scope: a new commit asks again" '[ "$(missing)" = "$tree${tab}new commit" ]'
run_confirm "$stack_id" "$tree"
g -C "$tree" switch -q -c feat/y
assert "commit scope: another branch at the same sha" '[ "$(missing)" = "$tree${tab}branch changed" ]'
g -C "$tree" switch -q feat/x

# Task scope
task_id="2026-11-28-x"
task_dir="$work_dir/vault/wStack/Tasks/$task_id"
mkdir -p "$task_dir"
set_status() { printf -- '---\ntask_id: %s\nstatus: %s\n---\n\n# Spec\n' "$task_id" "$1" > "$task_dir/spec.md"; }
set_status verifying
run_confirm "$stack_id" "$tree" --task "$task_id" --task-dir "$task_dir"
assert "confirm with --task exits 0" '[ "$status" = 0 ]'
assert "task record scope is task:<id>:<dir>" '[ "$(record_of "$tree")" = "$tree${tab}feat/x${tab}$(git -C "$tree" rev-parse HEAD)${tab}task:$task_id:$task_dir" ]'
commit_in_tree two
commit_in_tree three
assert "task scope: two fast-forward commits need no new approval" '[ "$(missing "$task_id" "$task_dir")" = "" ]'
assert "task scope: checked without --task counts as missing" '[ "$(missing)" = "$tree${tab}missing" ]'
assert "task scope: checked for another task counts as missing" '[ "$(missing 2026-11-28-other "$task_dir")" = "$tree${tab}missing" ]'
run_confirm "$stack_id" "$tree" --task "$task_id" --task-dir "$task_dir"
g -C "$tree" commit -q --amend -m "three, amended"
assert "task scope: git commit --amend of the approved sha is not a fast forward" '[ "$(missing "$task_id" "$task_dir")" = "$tree${tab}not a fast forward" ]'
run_confirm "$stack_id" "$tree" --task "$task_id" --task-dir "$task_dir"
g -C "$tree" switch -q -c other
assert "task scope: git switch -c other is branch changed" '[ "$(missing "$task_id" "$task_dir")" = "$tree${tab}branch changed" ]'
g -C "$tree" switch -q --detach
assert "task scope: a detached HEAD is branch changed" '[ "$(missing "$task_id" "$task_dir")" = "$tree${tab}branch changed" ]'
g -C "$tree" switch -q feat/x
assert "task scope: back on the branch, valid again" '[ "$(missing "$task_id" "$task_dir")" = "" ]'
set_status delivered
assert "task scope: status delivered is task ended" '[ "$(missing "$task_id" "$task_dir")" = "$tree${tab}task ended" ]'
set_status cancelled
assert "task scope: status cancelled is task ended" '[ "$(missing "$task_id" "$task_dir")" = "$tree${tab}task ended" ]'
set_status verifying
mv "$task_dir" "$work_dir/moved-task"
assert "task scope: the task folder removed is task ended" '[ "$(missing "$task_id" "$task_dir")" = "$tree${tab}task ended" ]'
mv "$work_dir/moved-task" "$task_dir"
assert "task scope: folder back, valid again" '[ "$(missing "$task_id" "$task_dir")" = "" ]'
assert "task scope: a task id with no task dir is task ended" '[ "$(missing "$task_id")" = "$tree${tab}task ended" ]'
write_plan "$main_tree"
assert "a record for another tree of the same app is tree changed" '[ "$(missing "$task_id" "$task_dir")" = "$main_tree${tab}tree changed" ]'
write_plan "$tree"

# Bad calls
run_confirm "$stack_id" "/w/t"
assert "a tree not in plan.json exits 2" '[ "$status" = 2 ] && [[ "$err" == *"/w/t"* ]]'
run_confirm "$stack_id" "$main_tree"
assert "a tree that is not a chosen tree exits 2" '[ "$status" = 2 ]'
run_confirm no-such-stack "$tree"
assert "an unknown stack exits 2" '[ "$status" = 2 ] && [[ "$err" == *"no-such-stack"* ]]'
run_confirm "../$stack_id" "$tree"
assert "a stack id with a path part exits 2" '[ "$status" = 2 ]'
run_confirm "$stack_id" "$tree" --task "$task_id"
assert "--task without --task-dir exits 2" '[ "$status" = 2 ]'
run_confirm "$stack_id" "$tree" --task "a:b" --task-dir "$task_dir"
assert "a task id with a colon exits 2" '[ "$status" = 2 ]'
run_confirm "$stack_id" "$tree" --task "a${tab}b" --task-dir "$task_dir"
assert "a task id with a tab exits 2" '[ "$status" = 2 ]'
run_confirm "$stack_id" "$tree" --task "$task_id" --task-dir "$work_dir/no-task"
assert "a task dir that does not exist exits 2" '[ "$status" = 2 ]'
before="$(record_of "$tree")"
g -C "$tree" switch -q --detach
run_confirm "$stack_id" "$tree"
assert "a detached HEAD exits 2 with a clear message" '[ "$status" = 2 ] && [[ "$err" == *"detached HEAD"* ]]'
assert "a refused approval keeps the old record" '[ "$(record_of "$tree")" = "$before" ]'
g -C "$tree" switch -q feat/x

# Only stack-confirm-tree.sh, which the guard asks on, writes a record. The old Python entry point is gone.
tree_record="$confirmed/$(python3 "$repo_root/scripts/stack/stack_state.py" tree-record-name "$tree")"
rm "$tree_record"
python3 "$repo_root/scripts/stack/stack_records.py" confirm "$stack_id" "$tree" >/dev/null 2>&1 || true
assert "stack_records.py confirm writes no record" '[ ! -e "$tree_record" ]'
finish
