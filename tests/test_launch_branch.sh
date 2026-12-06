#!/usr/bin/env bash
# launch-task.sh: a code task worktree starts at origin's default branch, and a ticket key in the Goal names the branch.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
source "$repo_root/scripts/lib/frontmatter.sh"
work_dir="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HERDR_CONFIG_PATH="$work_dir/herdr.toml"
printf '[worktrees]\ndirectory = "%s/wt"\n' "$work_dir" >"$HERDR_CONFIG_PATH"
vault="$work_dir/vault"; mkdir -p "$vault"
git_t() { git -c user.name=t -c user.email=t@t "$@"; }

# origin has staging as its default branch. The checkout sits on a feature branch with a commit staging lacks.
git init -q --bare -b staging "$work_dir/origin.git"
seed="$work_dir/seed"; git init -q -b staging "$seed"
git_t -C "$seed" commit -q --allow-empty -m base
git -C "$seed" push -q "$work_dir/origin.git" staging
repo="$work_dir/repo"; git clone -q "$work_dir/origin.git" "$repo"
git -C "$repo" config user.email "dev.person@example.com"
git -C "$repo" switch -q -c dev.person/CR-2717/other-work
git_t -C "$repo" commit -q --allow-empty -m "unrelated feature commit"
git_t -C "$seed" commit -q --allow-empty -m "newer staging"
git -C "$seed" push -q "$work_dir/origin.git" staging
: >"$repo/wStack.yaml"

new_task() {  # <slug> <idea>
  bash "$repo_root/scripts/new-task-folder.sh" --vault "$vault" --tasks-dir T --slug "$1" --date 2026-11-30 \
    --work-type code --idea "$2" | tail -n 1
}
launch() {  # <task dir>
  rc=0; (cd "$work_dir" && bash "$repo_root/scripts/launch-task.sh" --task-dir "$1" --repo-path "$repo" >/dev/null 2>&1) || rc=$?
}

task_dir="$(new_task doc-sync "Sync docs, see https://jira.example.net/browse/CR-2887 for scope")"
launch "$task_dir"
worktree="$(fm_get "$task_dir/spec.md" workspace_cwd)"
assert "exit 0" '[ "$rc" = 0 ]'
assert "ticket key names the branch" '[ "$(git -C "$worktree" branch --show-current)" = dev.person/CR-2887/doc-sync ]'
assert "task_branch is recorded" '[ "$(fm_get "$task_dir/spec.md" task_branch)" = dev.person/CR-2887/doc-sync ]'
assert "no commit outside origin/staging" '[ -z "$(git -C "$worktree" log --oneline origin/staging..HEAD)" ]'
assert "starts at the fresh fetch" '[ "$(git -C "$worktree" log -1 --format=%s)" = "newer staging" ]'
assert "base_commit in state.json is the sha of origin/staging" '[ "$(jq -r .handoff.base_commit "$task_dir/state.json")" = "$(git -C "$repo" rev-parse origin/staging)" ]'

task_dir="$(new_task plain-fix "Fix the UTF-8 header in the page title")"
launch "$task_dir"
worktree="$(fm_get "$task_dir/spec.md" workspace_cwd)"
assert "no key keeps wstack/<slug>" '[ "$(git -C "$worktree" branch --show-current)" = wstack/plain-fix ]'
assert "no key also starts at origin/staging" '[ -z "$(git -C "$worktree" log --oneline origin/staging..HEAD)" ]'

finish
