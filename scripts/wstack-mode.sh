#!/usr/bin/env bash
# Usage: wstack-mode.sh away on|off | quiet on|off | status | init | set <key> <value> | report [--since <ISO time>] | personal add <repo path>
# Sets the mode flags under ~/.wstack, prints the risk contract, and keeps the personal repository list.
# status also prints the wStack.yaml settings of the current project: dev_mode and decision. A device line, unused since 0.26.3, gets a note.
# It also prints "guard: on|off" (the kill switch) and "enforce: on|off" (away or sleep with an open task and the guard on).
# Its last line is the open task of this session, "task: <task_id>" or "task: none". The vault is WSTACK_VAULT_PATH,
# else CLAUDE_PLUGIN_OPTION_VAULT_PATH; the session id is CLAUDE_CODE_SESSION_ID.
# Exit 0 done, 1 error, 2 bad call.
set -euo pipefail

case "${BASH_SOURCE[0]}" in */*) script_dir="${BASH_SOURCE[0]%/*}" ;; *) script_dir=. ;; esac  # no dirname start
script_dir="$(cd "$script_dir" && pwd)"
source "$script_dir/lib/modes.sh"
source "$script_dir/lib/frontmatter.sh"
source "$script_dir/lib/task-dir.sh"
contract_py="$script_dir/lib/risk_contract.py"
wstack_dir="$HOME/.wstack"

usage() {
  echo "usage: wstack-mode.sh away on|off | quiet on|off | status | init | set <key> <value> | report [--since <ISO time>] | personal add <repo path>" >&2
  exit 2
}
on_or_off() { if "$1"; then echo on; else echo off; fi; }

case "${1:-}" in
  away|quiet)
    [ $# -eq 2 ] || usage
    case "$2" in
      on) mkdir -p "$wstack_dir"; touch "$wstack_dir/$1" ;;
      off) rm -f "$wstack_dir/$1" ;;
      *) usage ;;
    esac
    echo "$1: $2"
    if [ "$1:$2" = quiet:off ] && quiet_on; then
      read -r value value_source <<<"$(project_setting_with_source dev_mode "$PWD")"
      echo "quiet is still on: dev_mode $value ($value_source) in wStack.yaml. Run wstack-mode.sh set dev_mode to_remote for this project, or /wstack-set dev_mode to_remote."
    fi ;;
  status)
    [ $# -eq 1 ] || usage
    settings_cache_init "$PWD"  # status reads wStack.yaml seven times, with one lookup
    echo "away: $(on_or_off away_on)"
    echo "quiet: $(on_or_off quiet_on)"
    held_count="$(python3 "$contract_py" held-count)"
    echo "held: $held_count"
    if guard_off; then echo "guard: off"; else echo "guard: on"; fi
    error_count=0  # the lines of the error log that fail-open hooks write (lib/error_log.sh)
    [ ! -f "$wstack_dir/errors.log" ] || error_count="$(wc -l < "$wstack_dir/errors.log" | tr -d ' ')"
    echo "errors: $error_count"
    settings_path="$(settings_file "$PWD")" || settings_path="none"
    echo "settings: $settings_path"
    if [ "$settings_path" != none ] && [ -n "$(settings_raw_value "$settings_path" device)" ]; then
      echo "note: device in wStack.yaml is unused since 0.26.3: delete that line"
    fi
    for key in dev_mode decision; do
      read -r value value_source <<<"$(project_setting_with_source "$key" "$PWD")" || true  # expected: an unset key reads an empty line, and the next line prints "not set"
      if [ -n "${value:-}" ]; then echo "$key: $value ($value_source)"; else echo "$key: not set"; fi
    done
    # The open task of this session: its id in session_ids, in any folder, else the worktree that wStack made for a task_branch.
    vault="${WSTACK_VAULT_PATH:-${CLAUDE_PLUGIN_OPTION_VAULT_PATH:-}}"
    tasks_dir="${WSTACK_TASKS_DIR:-${CLAUDE_PLUGIN_OPTION_TASKS_DIR:-Workflow/Tasks}}"
    session_task="" worktree_task="" session_folder="$(pwd -P)"
    if [ -n "$vault" ]; then
      # Only the first and last columns: read with a tab IFS joins empty middle columns, so an empty workspace_cwd shifts the folder.
      while IFS= read -r open_task_line; do
        open_task_id="${open_task_line%%$'\t'*}"
        task_spec="$(work_dir_of "${open_task_line##*$'\t'}")/spec.md"
        case "$(fm_get "$task_spec" session_ids)" in *"\"${CLAUDE_CODE_SESSION_ID:-no session}\""*) session_task="$open_task_id" ;; esac
        workspace_cwd="$(fm_get "$task_spec" workspace_cwd)"  # cd "" succeeds in place, so an empty value must not reach it
        [ -n "$workspace_cwd" ] && [ -n "$(fm_get "$task_spec" task_branch)" ] && task_worktree="$(cd "$workspace_cwd" 2>/dev/null && pwd -P)" || continue  # expected: a task with no worktree folder, or one removed, matches no folder
        case "$session_folder/" in "$task_worktree"/*) worktree_task="$open_task_id" ;; esac
      done < <(bash "$script_dir/list-open-tasks.sh" --vault "$vault" --tasks-dir "$tasks_dir")
    fi
    session_task="${session_task:-${worktree_task:-none}}"
    # enforce: the sleep hooks act. The kill switch turns them off too, so the band never claims more than the guard does.
    if away_on && [ "$session_task" != none ] && ! guard_off; then echo "enforce: on"; else echo "enforce: off"; fi
    echo "task: $session_task" ;;
  set)
    [ $# -eq 3 ] || usage
    settings_path="$(settings_file "$PWD")" || { echo "wstack-mode.sh: no wStack.yaml here: run /wstack:align-contract first" >&2; exit 1; }
    settings_set "$settings_path" "$2" "$3" || exit 2
    read -r value value_source <<<"$(project_setting_with_source "$2" "$PWD")"
    echo "$2: $value ($value_source)" ;;
  init)
    [ $# -eq 1 ] || usage
    settings_path="$(settings_init "$PWD")" || { echo "wstack-mode.sh: $PWD is not in a git repository" >&2; exit 1; }
    echo "settings: $settings_path" ;;
  report)
    shift
    exec python3 "$contract_py" report "$@" ;;
  personal)
    [ $# -eq 3 ] && [ "$2" = add ] || usage
    [ -d "$3" ] || { echo "wstack-mode.sh: no folder $3" >&2; exit 1; }
    repo_path="$(cd "$3" && pwd)"
    personal_list="$wstack_dir/personal-repos.txt"
    mkdir -p "$wstack_dir"
    grep -qxF "$repo_path" "$personal_list" 2>/dev/null || echo "$repo_path" >>"$personal_list"  # expected: no list yet or no match, so add the line
    echo "personal: $repo_path" ;;
  *) usage ;;
esac
