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

# P10: a vault with no contract for the repository keeps origin/HEAD.
task_dir="$(new_task no-contract "Tidy the readme")"
rc=0; (cd "$work_dir" && bash "$repo_root/scripts/launch-task.sh" --task-dir "$task_dir" --repo-path "$repo" --vault "$vault" >/dev/null 2>&1) || rc=$?
worktree="$(fm_get "$task_dir/spec.md" workspace_cwd)"
assert "P10: with no contract, a launch starts from origin/HEAD" '[ "$rc" = 0 ] && [ "$(git -C "$worktree" rev-parse HEAD)" = "$(git -C "$repo" rev-parse origin/staging)" ]'

# P10: the base check of Deliver. Unchanged base, then a moved base, then a bad base_commit.
base_commit="$(jq -r .handoff.base_commit "$task_dir/state.json")"
out="$(bash "$repo_root/scripts/base-moved.sh" "$worktree" "$base_commit")"
assert "P10: an unchanged base prints the unchanged line" '[ "$out" = "base: origin/staging unchanged" ]'
git_t -C "$seed" commit -q --allow-empty -m "staging after launch"
git -C "$seed" push -q "$work_dir/origin.git" staging
rc=0; out="$(bash "$repo_root/scripts/base-moved.sh" "$worktree" "$base_commit")" || rc=$?
assert "P10: if the base moved, the base check warns and exits 0" '[ "$rc" = 0 ] && [[ "$out" == "warning: origin/staging moved 1 commits since base_commit ${base_commit:0:12}:"* ]]'
assert "P10: an unknown base_commit exits 1" '! bash "$repo_root/scripts/base-moved.sh" "$worktree" 0000000000000000000000000000000000000000 2>/dev/null'

# P10: a repository with a contract starts from origin/<base_branch>, and poetry.lock runs one poetry install.
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
source "$(bash "$repo_root/tests/fixtures/contract/setup.sh" "$work_dir/world")"
git -C "$REPO" switch -q -c develop
: >"$REPO/poetry.lock"
git -C "$REPO" add poetry.lock
git -C "$REPO" commit -q -m "develop only"
git -C "$REPO" push -q origin develop
git -C "$REPO" switch -q main
git -C "$REPO" remote set-head origin main
yq -i '.base_branch = "develop"' "$CONTRACT"
: >"$REPO/wStack.yaml"
stub_bin="$work_dir/stub bin"; mkdir -p "$stub_bin"
printf '#!/bin/bash\necho "$*" >>"%s/poetry calls"\n' "$work_dir" >"$stub_bin/poetry"; chmod +x "$stub_bin/poetry"
contract_task="$(bash "$repo_root/scripts/new-task-folder.sh" --vault "$VAULT" --tasks-dir T --slug base-pick --date 2026-11-30 --work-type code --idea "Fix a bug" | tail -n 1)"
rc=0; (cd "$work_dir" && PATH="$stub_bin:$PATH" bash "$repo_root/scripts/launch-task.sh" --task-dir "$contract_task" --repo-path "$REPO" --vault "$VAULT" >/dev/null 2>&1) || rc=$?
worktree="$(fm_get "$contract_task/spec.md" workspace_cwd)"
assert "P10: a launch starts from origin/<base_branch> of the contract" '[ "$rc" = 0 ] && [ "$(git -C "$worktree" rev-parse HEAD)" = "$(git -C "$REPO" rev-parse origin/develop)" ]'
assert "P10: with poetry.lock, a stub poetry records one install call" '[ "$(cat "$work_dir/poetry calls")" = install ]'

finish
