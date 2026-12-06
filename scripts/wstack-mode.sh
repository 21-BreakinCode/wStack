#!/usr/bin/env bash
# Usage: wstack-mode.sh status | init | night | day | auto | set audience|night <value>
#        | allow add <move> <undo> <why> [<match>] | allow remove <move> | report [--since <ISO time>] [--cwd <dir>]
# night, day, and auto flip the mode of this repository until its next window edge (auto removes the flip).
# status prints: mode, audience, queue (holds in any worktree of the repository since the last night began, less the ones a Ship handled), allow, guard (the kill switch), errors, settings,
# an error line per old key and per bad night, audience, flip, or allow value, a note per old file, enforce (night with an open task and the guard on), and last "task: <task_id>|none".
# The vault is WSTACK_VAULT_PATH, else CLAUDE_PLUGIN_OPTION_VAULT_PATH; the session id is CLAUDE_CODE_SESSION_ID.
# Exit 0 done, 1 error, 2 bad call.
set -euo pipefail

case "${BASH_SOURCE[0]}" in */*) script_dir="${BASH_SOURCE[0]%/*}" ;; *) script_dir=. ;; esac  # no dirname start
script_dir="$(cd "$script_dir" && pwd)"
source "$script_dir/lib/modes.sh"
source "$script_dir/lib/frontmatter.sh"
source "$script_dir/lib/task-dir.sh"
contract_py="$script_dir/lib/risk_contract.py"
wstack_dir="$HOME/.wstack"
risk_moves="push-main force-push merge branch-delete repo-delete r2-delete deploy"

usage() {
  echo "usage: wstack-mode.sh status | init | night | day | auto | set audience|night <value> | allow add <move> <undo> <why> [<match>] | allow remove <move> | report [--since <ISO time>] [--cwd <dir>]" >&2
  exit 2
}
on_or_off() { if "$1"; then echo on; else echo off; fi; }
mode_line() {  # "mode: night (window 22:00-08:00)"
  local mode_name mode_rest
  read -r mode_name mode_rest <<<"$(mode_with_source "$PWD")"
  echo "mode: $mode_name ($mode_rest)"
}
need_settings_file() { settings_file "$PWD" || { echo "wstack-mode.sh: no wStack.yaml here: run wstack-mode.sh init first" >&2; exit 1; }; }

case "${1:-}" in
  away|quiet)
    echo "wstack-mode: $1 is gone since 0.27.0: use night|day|auto" >&2
    exit 2 ;;
  personal)
    echo "wstack-mode: personal is gone since 0.27.0: add audience: me to wStack.yaml of that repository" >&2
    exit 2 ;;
  night|day|auto)
    [ $# -eq 1 ] || usage
    settings_path="$(need_settings_file)"
    settings_flip "$settings_path" "$1"
    mode_line ;;
  status)
    [ $# -eq 1 ] || usage
    settings_cache_init "$PWD"  # status reads wStack.yaml many times, with one lookup
    # The open task of this session: its id in session_ids, in any folder, else the worktree that wStack made for a task_branch.
    vault="${WSTACK_VAULT_PATH:-${CLAUDE_PLUGIN_OPTION_VAULT_PATH:-}}"
    tasks_dir="${WSTACK_TASKS_DIR:-${CLAUDE_PLUGIN_OPTION_TASKS_DIR:-Workflow/Tasks}}"
    session_task="" worktree_task="" session_folder="$(pwd -P)" handled_args=()
    if [ -n "$vault" ]; then
      # Only the first and last columns: read with a tab IFS joins empty middle columns, so an empty workspace_cwd shifts the folder.
      while IFS= read -r open_task_line; do
        open_task_id="${open_task_line%%$'\t'*}"
        task_spec="$(work_dir_of "${open_task_line##*$'\t'}")/spec.md"
        case "$(fm_get "$task_spec" session_ids)" in *"\"${CLAUDE_CODE_SESSION_ID:-no session}\""*) session_task="$open_task_id" ;; esac
        workspace_cwd="$(fm_get "$task_spec" workspace_cwd)"  # cd "" succeeds in place, so an empty value must not reach it
        # Deliver renames ask-queue.md after the user's Ship: the queue of that task's folder up to then is handled.
        [ -z "$workspace_cwd" ] || handled_args+=(--handled "$workspace_cwd" "${task_spec%/*}/ask-queue.done.md")
        [ -n "$workspace_cwd" ] && [ -n "$(fm_get "$task_spec" task_branch)" ] && task_worktree="$(cd "$workspace_cwd" 2>/dev/null && pwd -P)" || continue  # expected: a task with no worktree folder, or one removed, matches no folder
        case "$session_folder/" in "$task_worktree"/*) worktree_task="$open_task_id" ;; esac
      done < <(bash "$script_dir/list-open-tasks.sh" --vault "$vault" --tasks-dir "$tasks_dir")
    fi
    mode_line
    echo "audience: $(settings_audience "$PWD")"
    if settings_path="$(settings_file "$PWD")"; then
      echo "queue: $(python3 "$contract_py" queue-count --cwd "$PWD" --since "$(settings_last_night_start_epoch "$PWD")" ${handled_args[@]+"${handled_args[@]}"})"
    else
      settings_path="none"; echo "queue: 0"
    fi
    allow_names="$(allow_risk_moves "$PWD" | cut -f1 | paste -sd, - | sed 's/,/, /g')"
    echo "allow: ${allow_names:-none}"
    if guard_off; then echo "guard: off"; else echo "guard: on"; fi
    error_count=0  # the lines of the error log that fail-open hooks write (lib/error_log.sh)
    [ ! -f "$wstack_dir/errors.log" ] || error_count="$(wc -l < "$wstack_dir/errors.log" | tr -d ' ')"
    echo "errors: $error_count"
    echo "settings: $settings_path"
    settings_gone_keys "$PWD" | sed 's/^/error: /'
    if [ "$settings_path" != none ]; then  # a bad value falls back with a warning on stderr: status shows it as an error line
      { settings_window "$PWD" >/dev/null; flip_line "$settings_path" >/dev/null; allow_risk_entries "$PWD" >/dev/null; } 2>&1 | sed 's/^settings: /error: /'  # handled: only the warnings on stderr count here
      audience_value="$(settings_raw_value "$settings_path" audience)"
      case "$audience_value" in ""|me|team) ;; *) echo "error: audience: $audience_value is not me or team: uses team" ;; esac
    fi
    if [ "$settings_path" != none ] && [ -n "$(settings_raw_value "$settings_path" device)" ]; then
      echo "note: device in wStack.yaml is unused since 0.26.3: delete that line"
    fi
    if [ -e "$wstack_dir/personal-repos.txt" ]; then
      while IFS= read -r personal_path || [ -n "$personal_path" ]; do
        [ -z "$personal_path" ] || echo "note: personal-repos.txt is gone since 0.27.0: add audience: me to wStack.yaml of $personal_path"
      done <"$wstack_dir/personal-repos.txt"
    fi
    for old_flag in away quiet; do
      [ ! -e "$wstack_dir/$old_flag" ] || echo "note: the $old_flag file in ~/.wstack is gone since 0.27.0: delete it"
    done
    session_task="${session_task:-${worktree_task:-none}}"
    # enforce: the night hooks act. The kill switch turns them off too, so the band never claims more than the guard does.
    if night_on && [ "$session_task" != none ] && ! guard_off; then echo "enforce: on"; else echo "enforce: off"; fi
    echo "task: $session_task" ;;
  set)
    [ $# -eq 3 ] || usage
    settings_path="$(need_settings_file)"
    settings_set "$settings_path" "$2" "$3" || exit 2
    echo "$2: $3" ;;
  allow)
    case "${2:-}:$#" in
      add:5|add:6)
        move="$3" undo="$4" why="$5" match_text="${6:-}"
        case " $risk_moves " in *" $move "*) ;; *) echo "wstack-mode.sh: unknown move $move: use one of $risk_moves" >&2; exit 2 ;; esac
        [ -n "$undo" ] && [ -n "$why" ] || usage
        case "$undo$why$match_text" in *\"*) echo "wstack-mode.sh: undo, why, and match cannot hold a double quote" >&2; exit 2 ;; esac
        settings_path="$(need_settings_file)"
        if allow_risk_moves "$PWD" | cut -f1 | grep -qx "$move"; then
          echo "wstack-mode.sh: $move is already allowed: run allow remove $move first" >&2; exit 1
        fi
        entry="  - move: $move"
        [ -z "$match_text" ] || entry="$entry"$'\n'"    match: \"$match_text\""
        entry="$entry"$'\n'"    undo: \"$undo\""$'\n'"    why: \"$why\""
        temp_file="$(mktemp "$settings_path.XXXXXX")"
        if grep -q '^allow_risk_move:' "$settings_path"; then
          ENTRY="$entry" awk '
            function put() { if (in_block && !put_done) { print ENVIRON["ENTRY"]; put_done = 1 } }
            /^allow_risk_move:/ { in_block = 1; print; next }
            in_block && /^[^ \t#]/ { put(); in_block = 0 }
            { print }
            END { put() }' "$settings_path" >"$temp_file"
        else
          { cat "$settings_path"; [ -z "$(tail -c1 "$settings_path")" ] || echo; printf 'allow_risk_move:\n%s\n' "$entry"; } >"$temp_file"  # a last line with no new line keeps its own line
        fi
        mv "$temp_file" "$settings_path"
        echo "allow: $move added" ;;
      remove:3)
        settings_path="$(need_settings_file)"
        allow_risk_moves "$PWD" | cut -f1 | grep -qx "$3" || { echo "wstack-mode.sh: $3 is not allowed here" >&2; exit 1; }
        temp_file="$(mktemp "$settings_path.XXXXXX")"
        # Entries split as allow_risk_entries splits them: each "- " line starts one, and its move: can be on any line of it.
        awk -v move="$3" '
          function value(text,   quote, close_at) {  # a quoted value ends at its closing quote
            sub(/^[^:]*:[ \t]*/, "", text); quote = substr(text, 1, 1)
            if (quote == "\"" || quote == "'"'"'") { close_at = index(substr(text, 2), quote); if (close_at > 0) return substr(text, 2, close_at - 1) }
            sub(/[ \t]+#.*$/, "", text); sub(/[ \t]+$/, "", text); return text
          }
          function flush() { if (entry_move != move) printf "%s", entry_text; entry_text = ""; entry_move = ""; in_entry = 0 }
          /^allow_risk_move:/ { in_block = 1; print; next }
          in_block && /^[^ \t#]/ { flush(); in_block = 0 }
          !in_block { print; next }
          /^[ \t]*-[ \t]/ { flush(); in_entry = 1; entry_line = $0; sub(/^[ \t]*-[ \t]+/, "", entry_line); if (entry_line ~ /^move:/) entry_move = value(entry_line); entry_text = $0 "\n"; next }
          in_entry { entry_text = entry_text $0 "\n"; if ($0 ~ /^[ \t]*move:/) entry_move = value($0); next }
          { print }
          END { flush() }' "$settings_path" >"$temp_file"
        if cmp -s "$temp_file" "$settings_path"; then
          rm -f "$temp_file"; echo "wstack-mode.sh: found no allow_risk_move entry for $3 to remove: edit wStack.yaml by hand" >&2; exit 1
        fi
        mv "$temp_file" "$settings_path"
        if allow_risk_moves "$PWD" | cut -f1 | grep -qx "$3"; then
          echo "wstack-mode.sh: $3 is still allowed after the remove: edit wStack.yaml by hand" >&2; exit 1
        fi
        echo "allow: $3 removed" ;;
      *) usage ;;
    esac ;;
  init)
    [ $# -eq 1 ] || usage
    settings_path="$(settings_init "$PWD")" || { echo "wstack-mode.sh: $PWD is not in a git repository" >&2; exit 1; }
    echo "settings: $settings_path" ;;
  report)
    shift
    exec python3 "$contract_py" report "$@" ;;
  *) usage ;;
esac
