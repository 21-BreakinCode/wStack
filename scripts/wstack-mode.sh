#!/usr/bin/env bash
# Usage: wstack-mode.sh status | init | away | here | auto | set scope|away_window|trial_off|trial_tasks <value>
#        | allow add <move> <undo> <why> [<match>] | allow remove <move> | report [--since <ISO time>] [--cwd <dir>]
# away, here, and auto flip the work_mode of this repository until its next window edge (auto removes the flip).
# The old words night and day (and set audience|night) work for one release, with a rename warning on stderr.
# status prints: work_mode, scope, queue (holds in any worktree of the repository since the last away window began, less the ones a Ship handled), allow, guard (the kill switch), errors, settings,
# an error line per old key and per bad away_window, scope, flip, allow, trial_off, or trial_tasks value, a note per old file and per renamed key or value,
# trial_off: <part> (trial_tasks <n>)|none from part_on, enforce (away with an open task and the guard on), and last "task: <task_id>|none".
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

usage() {
  echo "usage: wstack-mode.sh status | init | away | here | auto | set scope|away_window|trial_off|trial_tasks <value> | allow add <move> <undo> <why> [<match>] | allow remove <move> | report [--since <ISO time>] [--cwd <dir>]" >&2
  exit 2
}
# mode_line prints "work_mode: away (window 22:00-08:00)". It sets mode_name to the inside word (night|day), and
# mode_warnings to the settings warnings that mode_with_source wrote on stderr (they come before its one stdout line).
mode_line() {
  local mode_output mode_rest
  mode_output="$(mode_with_source "$PWD" 2>&1)" || { printf '%s\n' "$mode_output" >&2; exit 1; }
  mode_warnings=""; [[ "$mode_output" != *$'\n'* ]] || mode_warnings="${mode_output%$'\n'*}"
  read -r mode_name mode_rest <<<"${mode_output##*$'\n'}"
  echo "work_mode: $(work_mode_word "$mode_name") ($mode_rest)"
}
need_settings_file() { settings_file "$PWD" || { echo "wstack-mode.sh: no wStack.yaml here: run wstack-mode.sh init first" >&2; exit 1; }; }

case "${1:-}" in
  quiet)
    echo "wstack-mode: $1 is gone since 0.27.0: use away|here|auto" >&2
    exit 2 ;;
  personal)
    echo "wstack-mode: personal is gone since 0.27.0: add scope: solo to wStack.yaml of that repository" >&2
    exit 2 ;;
  away|here|auto|night|day)
    [ $# -eq 1 ] || usage
    flip_word="$1"
    case "$1" in night|day) renamed_text "$1-word" >&2; flip_word="$(work_mode_word "$1")" ;; esac
    settings_path="$(need_settings_file)"
    settings_flip "$settings_path" "$flip_word" || exit 2
    mode_line
    [ -z "$mode_warnings" ] || printf '%s\n' "$mode_warnings" >&2 ;;
  status)
    [ $# -eq 1 ] || usage
    settings_cache_init "$PWD"  # status reads wStack.yaml many times, with one lookup
    settings_time_init  # and the clock many times, with one date start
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
    # Each reader runs once. Its warnings on stderr ("settings: ...") become the error lines below.
    mode_line
    audience_output="$(settings_audience "$PWD" 2>&1)"
    echo "scope: ${audience_output##*$'\n'}"
    # part_on decides the trial_off line: the skills read it to skip a part.
    trial_off_part=none trial_warnings=""
    for trial_part in $trial_parts; do
      part_status=0; trial_warnings="$(part_on "$trial_part" "$PWD" 2>&1)" || part_status=$?  # handled: 1 means the trial turns this part off; each call prints the same warnings
      [ "$part_status" != 1 ] || trial_off_part="$trial_part"
    done
    trial_tasks_output="$(settings_trial_tasks "$PWD" 2>&1)"
    if ! settings_path="$(settings_file "$PWD")"; then
      settings_path="none"; echo "queue: 0"
    elif [ ! -f "$wstack_dir/risk-contract.json" ]; then
      echo "queue: 0"  # no contract holds nothing, so python3 does not start
    else
      echo "queue: $(python3 "$contract_py" queue-count --cwd "$PWD" --since "$(settings_last_night_start_epoch "$PWD")" ${handled_args[@]+"${handled_args[@]}"})"
    fi
    allow_names="" allow_warnings=""
    while IFS= read -r allow_line; do
      case "$allow_line" in
        "") ;;
        "settings: "*) allow_warnings+="$allow_line"$'\n' ;;
        *$'\t'*) allow_names+="${allow_names:+, }${allow_line%%$'\t'*}" ;;
        *) allow_warnings+="$allow_line"$'\n' ;;  # an entry always has tabs, so this is an error line (awk cannot read the file)
      esac
    done <<<"$(allow_risk_entries "$PWD" 2>&1)"
    echo "allow: ${allow_names:-none}"
    if guard_off; then echo "guard: off"; else echo "guard: on"; fi
    error_count=0  # the lines of the error log that fail-open hooks write (lib/error_log.sh)
    [ ! -f "$wstack_dir/errors.log" ] || error_count="$(wc -l < "$wstack_dir/errors.log" | tr -d ' ')"
    echo "errors: $error_count"
    echo "settings: $settings_path"
    settings_gone_keys "$PWD" | sed 's/^/error: /'
    # A bad value falls back with a warning: status shows it as an error line, in the order window, flip, allow, scope.
    while IFS= read -r warning_line; do
      [ -z "$warning_line" ] || echo "error: ${warning_line#settings: }"
    done <<<"$mode_warnings"$'\n'"$allow_warnings${audience_output%"${audience_output##*$'\n'}"}"$'\n'"$trial_warnings"$'\n'"${trial_tasks_output%"${trial_tasks_output##*$'\n'}"}"
    if [ "$settings_path" != none ] && [ -n "$(settings_raw_value "$settings_path" device)" ]; then
      echo "note: device in wStack.yaml is unused since 0.26.3: delete that line"
    fi
    settings_renamed_keys "$PWD" | sed 's/^/note: /'
    if [ -e "$wstack_dir/personal-repos.txt" ]; then
      personal_note_count=0
      while IFS= read -r personal_path || [ -n "$personal_path" ]; do
        [ -n "$personal_path" ] || continue
        if [ -f "$personal_path/wStack.yaml" ]; then
          case "$(settings_key_value "$personal_path/wStack.yaml" scope)" in solo|me) continue ;; esac
        fi
        echo "note: personal-repos.txt is gone since 0.27.0: add scope: solo to wStack.yaml of $personal_path"
        personal_note_count=$((personal_note_count + 1))
      done <"$wstack_dir/personal-repos.txt"
      [ "$personal_note_count" -gt 0 ] || echo "note: the personal-repos.txt file in ~/.wstack is gone since 0.27.0: delete it"
    fi
    for old_flag in away quiet; do
      [ ! -e "$wstack_dir/$old_flag" ] || echo "note: the $old_flag file in ~/.wstack is gone since 0.27.0: delete it"
    done
    if [ "$trial_off_part" = none ]; then echo "trial_off: none"; else echo "trial_off: $trial_off_part (trial_tasks ${trial_tasks_output##*$'\n'})"; fi
    session_task="${session_task:-${worktree_task:-none}}"
    # enforce: the away hooks act. The kill switch turns them off too, so the band never claims more than the guard does.
    if [ "$mode_name" = night ] && [ "$session_task" != none ] && ! guard_off; then echo "enforce: on"; else echo "enforce: off"; fi
    echo "task: $session_task" ;;
  set)
    [ $# -eq 3 ] || usage
    settings_path="$(need_settings_file)"
    settings_set "$settings_path" "$2" "$3" || exit 2
    new_key="$(settings_new_key "$2")"
    echo "$new_key: $(settings_raw_value "$settings_path" "$new_key")" ;;
  allow)
    case "${2:-}:$#" in
      add:5|add:6)
        move="$3" undo="$4" why="$5" match_text="${6:-}"
        case " $risk_moves " in *" $move "*) ;; *) echo "wstack-mode.sh: unknown move $move: use one of $risk_moves" >&2; exit 2 ;; esac
        [ -n "$undo" ] && [ -n "$why" ] || usage
        case "$undo$why$match_text" in *\"*) echo "wstack-mode.sh: undo, why, and match cannot hold a double quote" >&2; exit 2 ;; esac
        settings_path="$(need_settings_file)"
        if allow_risk_move_names "$PWD" | grep -qx "$move"; then
          echo "wstack-mode.sh: $move is already allowed: run allow remove $move first" >&2; exit 1
        fi
        entry="  - move: $move"
        [ -z "$match_text" ] || entry="$entry"$'\n'"    match: \"$match_text\""
        entry="$entry"$'\n'"    undo: \"$undo\""$'\n'"    why: \"$why\""
        temp_file="$(mktemp "$settings_path.XXXXXX")" || { settings_write_failed "" "$settings_path"; exit 2; }
        if grep -q '^allow_risk_move:' "$settings_path"; then
          ENTRY="$entry" awk '
            function put() { if (in_block && !put_done) { print ENVIRON["ENTRY"]; put_done = 1 } }
            /^allow_risk_move:/ { in_block = 1; print; next }
            in_block && /^[^ \t#]/ { put(); in_block = 0 }
            { print }
            END { put() }' "$settings_path" >"$temp_file" || { settings_write_failed "$temp_file" "$settings_path"; exit 2; }
        else
          # a last line with no new line keeps its own line
          { cat "$settings_path" && { [ -z "$(tail -c1 "$settings_path")" ] || echo; } && printf 'allow_risk_move:\n%s\n' "$entry"; } >"$temp_file" \
            || { settings_write_failed "$temp_file" "$settings_path"; exit 2; }
        fi
        fm_replace "$temp_file" "$settings_path" || { settings_write_failed "$temp_file" "$settings_path"; exit 2; }
        echo "allow: $move added" ;;
      remove:3)
        settings_path="$(need_settings_file)"
        allow_risk_move_names "$PWD" | grep -qx "$3" || { echo "wstack-mode.sh: $3 is not allowed here" >&2; exit 1; }
        remove_status=0; allow_risk_remove "$settings_path" "$3" || remove_status=$?  # handled: each status is named below
        [ "$remove_status" != 1 ] || { echo "wstack-mode.sh: found no allow_risk_move entry for $3 to remove: edit wStack.yaml by hand" >&2; exit 1; }
        [ "$remove_status" = 0 ] || exit 2  # the write failed: stderr named the file, which is unchanged
        if allow_risk_move_names "$PWD" | grep -qx "$3"; then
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
