#!/usr/bin/env bash
# Usage: launch-task.sh --task-dir <abs work folder> [--repo-path <abs>] [--vault <abs>]
# Sets workspace_cwd in spec.md and prints it as the last stdout line. The calling session works there.
# workspace_cwd: for a code task with a repository, a new worktree at <herdr worktrees root>/<repo>/<branch slug>;
# for a contract task with a repository, the repository; else the current folder.
# A code task worktree starts at a fresh fetch of origin/<base_branch> when --vault maps the repository to a contract
# (contract-path.sh), else of origin/HEAD (the remote default branch), never at the checkout's HEAD.
# A new worktree with poetry.lock gets `poetry install`; a failed install warns on stderr and the launch goes on.
# Its branch is <email local part>/<ticket key>/<slug> when the Goal names a ticket key, else wstack/<slug>.
# The branch name goes to task_branch in spec.md and to branch in task.md. The sha of the default branch goes to
# base_commit in work/state.json (task-state.py handoff), when the task has that file.
# A repository must have wStack.yaml (from /wstack:align-contract).
# Exit codes:
#   1 bad input
#   6 git could not create the worktree ("could not create worktree: <stderr>")
#   7 the repository has no wStack.yaml ("no wStack.yaml in <path>: run /wstack:align-contract in the repository first")
#   8 this session (CLAUDE_CODE_SESSION_ID) is in session_ids of another open task ("this session already holds the open task <id>: ...")
#   9 another session of this task is live ("session <id> of this task is live: ..."). Live: a session id in session_ids,
#     not the launching session, whose main transcript changed in the last 15 minutes. The task stays as it is.
# Exit 6, 7, and 8 set status to cancelled first, so the task leaves the open list.
set -euo pipefail

script_dir="${BASH_SOURCE[0]:-$0}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]:-$0}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
source "$script_dir/lib/frontmatter.sh"
source "$script_dir/lib/settings.sh"
source "$script_dir/lib/task-dir.sh"
source "$script_dir/lib/transcripts.sh"
live_minutes=15
fail() { echo "launch-task: $1" >&2; exit "${2:-1}"; }
cancel_and_fail() {  # <message> <exit code>: frontmatter-set.sh also mirrors the status into task.md
  bash "$script_dir/frontmatter-set.sh" "$task_dir/spec.md" status cancelled
  fail "$1" "$2"
}

herdr_worktree_root() {  # the [worktrees] directory of the herdr config, or ~/.herdr/worktrees
  local config_file="${HERDR_CONFIG_PATH:-$HOME/.config/herdr/config.toml}" root=""
  if [ -f "$config_file" ]; then
    root="$(awk '
      /^[[:space:]]*\[/ { in_worktrees = ($0 ~ /^[[:space:]]*\[worktrees\][[:space:]]*(#.*)?$/); next }
      in_worktrees && /^[[:space:]]*directory[[:space:]]*=/ {
        value = $0; sub(/^[^=]*=[[:space:]]*/, "", value)
        if (match(value, /^"[^"]*"/) || match(value, /^'"'"'[^'"'"']*'"'"'/)) value = substr(value, 2, RLENGTH - 2)
        else { sub(/[[:space:]]*#.*$/, "", value); sub(/[[:space:]]+$/, "", value) }
        print value; exit
      }' "$config_file")"
  fi
  case "$root" in
    "~") root="$HOME" ;;
    "~/"*) root="$HOME/${root#"~/"}" ;;
  esac
  [[ "$root" = /* ]] || root="$HOME/.herdr/worktrees"
  printf '%s\n' "$root"
}

task_dir="" repo_path="" vault=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --task-dir|--repo-path|--vault) [ "$#" -ge 2 ] || fail "missing value for $1"
      case "$1" in --task-dir) task_dir="$2" ;; --repo-path) repo_path="$2" ;; *) vault="$2" ;; esac; shift 2 ;;
    *) fail "unknown argument: $1" ;;
  esac
done

[[ "$task_dir" = /* ]] && [ -f "$task_dir/spec.md" ] || fail "no spec.md in task dir: $task_dir"
task_id="$(fm_get "$task_dir/spec.md" task_id)"
work_type="$(fm_get "$task_dir/spec.md" work_type)"
task_root="$(task_root_of "$task_dir")"
tasks_root="$(dirname "$task_root")"
# One session works one task: refuse when this session is in session_ids of another open task (as wstack-mode.sh status finds it).
if [ -n "${CLAUDE_CODE_SESSION_ID:-}" ]; then
  while IFS= read -r open_task_line; do
    open_folder="${open_task_line##*$'\t'}"
    [ "$open_folder" != "$task_root" ] || continue
    case "$(fm_get "$(work_dir_of "$open_folder")/spec.md" session_ids)" in *"\"$CLAUDE_CODE_SESSION_ID\""*)
      cancel_and_fail "this session already holds the open task ${open_task_line%%$'\t'*}: start a fresh Claude session for the new task" 8 ;;
    esac
  done < <(bash "$script_dir/list-open-tasks.sh" --vault "$(dirname "$tasks_root")" --tasks-dir "$(basename "$tasks_root")")
fi
# A second launch must not take a task from a session that still works on it.
while IFS= read -r task_session; do
  [ -n "$task_session" ] && [ "$task_session" != "${CLAUDE_CODE_SESSION_ID:-}" ] || continue
  while IFS= read -r transcript; do
    [ -z "$(find "$transcript" -mmin "-$live_minutes")" ] \
      || fail "session $task_session of this task is live (transcript changed in the last $live_minutes minutes): continue the task there" 9
  done < <(transcript_main_files "$task_session")
done < <(fm_get "$task_dir/spec.md" session_ids | jq -r '.[]? // empty' 2>/dev/null || true)  # expected: no or bad session_ids means no session to check
if [ -n "$repo_path" ] && ! settings_file "$repo_path" >/dev/null; then
  cancel_and_fail "no wStack.yaml in $repo_path: run /wstack:align-contract in the repository first" 7
fi
task_branch="" base_ref=""
if [ "$work_type" = code ] && [ -n "$repo_path" ]; then
  # shortcut: a ticket key is 2+ capitals, a dash, and 2+ digits, so UTF-8 is no key but ISO-8601 is; add a key list when one hits.
  ticket_key="$(awk '/^## /{in_goal=($0=="## Goal")} in_goal' "$task_dir/spec.md" \
    | grep -oE '(^|[^A-Za-z0-9])[A-Z]{2,}[A-Z0-9]*-[0-9]{2,}' | head -1 | sed 's/^[^A-Z]*//')" || ticket_key=""
  email_user="$(git -C "$repo_path" config user.email 2>/dev/null | sed 's/@.*//')" || email_user=""  # expected: no git email means the wstack/ branch name
  if [ -n "$ticket_key" ] && [ -n "$email_user" ]; then
    task_branch="$email_user/$ticket_key/$(slug_of "$task_id")"
  else
    task_branch="wstack/$(slug_of "$task_id")"
  fi
  default_ref="$(git -C "$repo_path" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null)" || default_ref=""  # expected: no origin/HEAD means no fetch and no base ref
  if [ -n "$vault" ] && contract_file="$(bash "$script_dir/contract-path.sh" --vault "$vault" "$repo_path")" && [ -f "$contract_file" ]; then
    contract_base="$(yq '.base_branch // ""' "$contract_file")" || fail "cannot read base_branch of $contract_file"
    [ -z "$contract_base" ] || default_ref="origin/$contract_base"
  fi
  if [ -n "$default_ref" ]; then  # a failed fetch still leaves the last fetched origin/<default>
    fetch_error="$(git -C "$repo_path" fetch -q origin "${default_ref#origin/}" 2>&1)" \
      || echo "launch-task: fetch failed, using the local $default_ref: $(printf '%s' "$fetch_error" | sed -E 's#://[^/@]+@#://***@#g' | tail -n 1)" >&2  # handled: the reason is printed with any URL credential masked
    base_ref="$default_ref"
  fi
  fm_set "$task_dir/spec.md" task_branch "$task_branch"
  task_md="$(task_root_of "$task_dir")/task.md"
  [ ! -f "$task_md" ] || fm_set "$task_md" branch "$task_branch"
fi
session_cwd="$PWD"
if [ -n "$repo_path" ] && { [ "$work_type" = code ] || [ "$work_type" = contract ]; }; then session_cwd="$repo_path"; fi
if [ -n "$repo_path" ] && [ "$work_type" = code ]; then  # a worktree keeps two tasks in one repository apart
  repo_name="$(basename "$(git -C "$repo_path" rev-parse --show-toplevel 2>/dev/null || echo "$repo_path")")"  # expected: a non-git path uses its own name
  session_cwd="$(herdr_worktree_root)/$repo_name/${task_branch//\//-}"  # herdr turns the branch slash into a dash
  if [ ! -e "$session_cwd/.git" ]; then
    mkdir -p "$(dirname "$session_cwd")"
    worktree_output="$(git -C "$repo_path" worktree add -b "$task_branch" "$session_cwd" ${base_ref:+"$base_ref"} 2>&1)" \
      || cancel_and_fail "could not create worktree: $worktree_output" 6
    if [ -f "$session_cwd/poetry.lock" ]; then
      install_output="$(cd "$session_cwd" && poetry install 2>&1)" \
        || echo "launch-task: poetry install failed, run it in $session_cwd: $(printf '%s' "$install_output" | tail -n 1)" >&2  # handled: the failure is printed and the launch goes on
    fi
  fi
fi
fm_set "$task_dir/spec.md" workspace_cwd "$session_cwd"
if [ -n "$task_branch" ] && [ -f "$task_dir/state.json" ]; then  # an old task has no state.json
  base_commit="$(git -C "$repo_path" rev-parse "${base_ref:-HEAD}")"
  python3 "$script_dir/task-state.py" handoff "$task_dir" --base-commit "$base_commit"
fi
printf '%s\n' "$session_cwd"
