#!/usr/bin/env bash
# launch-task.sh: sets workspace_cwd for the calling session, makes the worktree of a code task, and never calls herdr.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
source "$repo_root/scripts/lib/frontmatter.sh"
script="$repo_root/scripts/launch-task.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home dir"; mkdir -p "$HOME"
export HERDR_CONFIG_PATH="$work_dir/herdr config.toml"
printf '[worktrees]\ndirectory = "%s/wt"\n' "$work_dir" >"$HERDR_CONFIG_PATH"
# the fake herdr logs every call to FAKE_LOG, so a non-empty log means launch-task called herdr
export PATH="$repo_root/tests/fixtures/bin:$PATH" FAKE_LOG="$work_dir/herdr calls" HERDR_ENV=1 WSTACK_HERDR_SESSION=wstack-test
: >"$FAKE_LOG"
vault="$work_dir/my vault"; mkdir -p "$vault"
new_task() {  # <slug> <work_type>
  bash "$repo_root/scripts/new-task-folder.sh" --vault "$vault" --tasks-dir T --slug "$1" --date 2026-11-18 --work-type "$2" | tail -n 1
}
outside_dir="$work_dir/outside dir"; mkdir -p "$outside_dir"
real_repo="$work_dir/real repo"
git init -q -b main "$real_repo"
git -C "$real_repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
: >"$real_repo/wStack.yaml"  # launch-task needs the settings file from init-service
plain_dir="$work_dir/plain dir"; mkdir -p "$plain_dir"; : >"$plain_dir/wStack.yaml"  # a folder that is no git repository

code_dir="$(new_task fix-login code)"
rc=0; out="$(cd "$outside_dir" && bash "$script" --task-dir "$code_dir" --repo-path "$real_repo")" || rc=$?
code_worktree="$work_dir/wt/real repo/wstack-fix-login"
assert "code task: worktree made at the herdr root" '[ "$rc" = 0 ] && [ -e "$code_worktree/.git" ] && [ "$(fm_get "$code_dir/spec.md" workspace_cwd)" = "$code_worktree" ]'
assert "code task: last line is workspace_cwd" '[ "$(tail -n 1 <<<"$out")" = "$code_worktree" ]'
assert "code task: the worktree is on wstack/fix-login" '[ "$(git -C "$code_worktree" symbolic-ref --short HEAD)" = wstack/fix-login ]'
assert "code task: task.md gets the branch" '[ "$(fm_get "${code_dir%/work}/task.md" branch)" = wstack/fix-login ]'
assert "code task: the main checkout stays on main" '[ "$(git -C "$real_repo" symbolic-ref --short HEAD)" = main ]'
rc=0; (cd "$outside_dir" && bash "$script" --task-dir "$code_dir" --repo-path "$real_repo" >/dev/null 2>&1) || rc=$?
assert "code task: a second launch reuses the worktree" '[ "$rc" = 0 ] && [ "$(fm_get "$code_dir/spec.md" workspace_cwd)" = "$code_worktree" ]'

bad_code_dir="$(new_task bad-code code)"
rc=0; (cd "$outside_dir" && bash "$script" --task-dir "$bad_code_dir" --repo-path "$plain_dir" >/dev/null 2>"$work_dir/err") || rc=$?
assert "code task: not a git repository exits 6 and cancels" '[ "$rc" = 6 ] && grep -q "could not create worktree" "$work_dir/err" && [ "$(fm_get "$bad_code_dir/spec.md" status)" = cancelled ]'
assert "a cancelled launch mirrors cancelled into task.md" '[ "$(fm_get "${bad_code_dir%/work}/task.md" status)" = cancelled ]'
git -C "$real_repo" branch wstack/left-over
left_over_dir="$(new_task left-over code)"
rc=0; (cd "$outside_dir" && bash "$script" --task-dir "$left_over_dir" --repo-path "$real_repo" >/dev/null 2>"$work_dir/err") || rc=$?
assert "code task: a leftover wstack branch exits 6 and names the branch" '[ "$rc" = 6 ] && grep -q "wstack/left-over" "$work_dir/err" && [ ! -e "$work_dir/wt/real repo/wstack-left-over" ]'

# one config per case: missing key, relative value, single quotes with a trailing comment
launch_with_config() {  # <slug> <config content>; prints workspace_cwd
  local task_folder; task_folder="$(new_task "$1" code)"
  printf '%s\n' "$2" >"$work_dir/case.toml"
  (cd "$outside_dir" && HERDR_CONFIG_PATH="$work_dir/case.toml" bash "$script" --task-dir "$task_folder" --repo-path "$real_repo" >/dev/null 2>&1) || true
  fm_get "$task_folder/spec.md" workspace_cwd
}
cwd_no_key="$(launch_with_config no-key '[other]
directory = "/elsewhere"')"
cwd_relative="$(launch_with_config rel-root '[worktrees]
directory = "rel/wt"')"
cwd_quoted="$(launch_with_config quoted-root "[worktrees]
directory = '$work_dir/wt2' # note")"
assert "missing key falls back to ~/.herdr/worktrees" '[[ "$cwd_no_key" == "$HOME/.herdr/worktrees/"* ]]'
assert "relative value falls back" '[[ "$cwd_relative" == "$HOME/.herdr/worktrees/"* ]]'
assert "single quotes and a trailing comment resolve" '[[ "$cwd_quoted" == "$work_dir/wt2/"* ]]'

ops_dir="$(new_task check-logs ops)"
rc=0; out="$(cd "$outside_dir" && bash "$script" --task-dir "$ops_dir")" || rc=$?
assert "ops task: workspace_cwd is the current folder" '[ "$rc" = 0 ] && [ "$(fm_get "$ops_dir/spec.md" workspace_cwd)" = "$outside_dir" ] && [ "$(tail -n 1 <<<"$out")" = "$outside_dir" ]'
assert "ops task: task.md has no branch" '[ -z "$(fm_get "${ops_dir%/work}/task.md" branch)" ]'
contract_dir="$(new_task set-contract contract)"
rc=0; (cd "$outside_dir" && bash "$script" --task-dir "$contract_dir" --repo-path "$real_repo" >/dev/null) || rc=$?
assert "contract task: workspace_cwd is the repository" '[ "$rc" = 0 ] && [ "$(fm_get "$contract_dir/spec.md" workspace_cwd)" = "$real_repo" ]'

no_file_repo="$work_dir/no file repo"; git init -q -b main "$no_file_repo"
no_file_dir="$(new_task no-file code)"
rc=0; (cd "$outside_dir" && bash "$script" --task-dir "$no_file_dir" --repo-path "$no_file_repo" >/dev/null 2>"$work_dir/err") || rc=$?
assert "no wStack.yaml: exit 7" '[ "$rc" = 7 ] && grep -q "run /wstack:align-contract" "$work_dir/err" && [ "$(fm_get "$no_file_dir/spec.md" status)" = cancelled ] && [ "$(fm_get "${no_file_dir%/work}/task.md" status)" = cancelled ]'

busy_session=56565656-5656-4656-8656-565656565656
bash "$repo_root/scripts/session-id-add.sh" "$ops_dir/spec.md" "$busy_session"
second_dir="$(new_task second-idea ops)"
rc=0; (cd "$outside_dir" && CLAUDE_CODE_SESSION_ID="$busy_session" bash "$script" --task-dir "$second_dir" >/dev/null 2>"$work_dir/err") || rc=$?
assert "P5: a launch from a session that holds an open task exits 8, names the task, and cancels" '[ "$rc" = 8 ] && grep -q "already holds the open task 2026-11-18-check-logs" "$work_dir/err" && [ "$(fm_get "$second_dir/spec.md" status)" = cancelled ]'
third_dir="$(new_task third-idea ops)"
rc=0; (cd "$outside_dir" && CLAUDE_CODE_SESSION_ID=78787878-7878-4878-8878-787878787878 bash "$script" --task-dir "$third_dir" >/dev/null) || rc=$?
assert "P5: a session with no open task launches" '[ "$rc" = 0 ]'
rc=0; (cd "$outside_dir" && CLAUDE_CODE_SESSION_ID="$busy_session" bash "$script" --task-dir "$ops_dir" >/dev/null) || rc=$?
assert "P5: the session may launch its own task again" '[ "$rc" = 0 ]'

live_session=34343434-3434-4434-8434-343434343434
live_dir="$(new_task live-task ops)"
bash "$repo_root/scripts/session-id-add.sh" "$live_dir/spec.md" "$live_session"
mkdir -p "$HOME/.claude/projects/-p"; : >"$HOME/.claude/projects/-p/$live_session.jsonl"
rc=0; (cd "$outside_dir" && bash "$script" --task-dir "$live_dir" >/dev/null 2>"$work_dir/err") || rc=$?
assert "P10: a second launch on the same task stops with exit 9 while its session is live" '[ "$rc" = 9 ] && grep -q "session $live_session of this task is live" "$work_dir/err" && [ "$(fm_get "$live_dir/spec.md" status)" != cancelled ]'
rc=0; (cd "$outside_dir" && CLAUDE_CODE_SESSION_ID="$live_session" bash "$script" --task-dir "$live_dir" >/dev/null) || rc=$?
assert "P10: the live session itself may launch its task again" '[ "$rc" = 0 ]'
touch -t 202001010000 "$HOME/.claude/projects/-p/$live_session.jsonl"
rc=0; (cd "$outside_dir" && bash "$script" --task-dir "$live_dir" >/dev/null) || rc=$?
assert "P10: a session idle for over 15 minutes does not stop the launch" '[ "$rc" = 0 ]'

rc=0; bash "$script" --task-dir "$ops_dir" --mobile >/dev/null 2>&1 || rc=$?
assert "an unknown argument exits 1" '[ "$rc" = 1 ]'
assert "never calls herdr" '[ ! -s "$FAKE_LOG" ]'
finish
