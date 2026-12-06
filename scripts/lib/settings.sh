#!/usr/bin/env bash
# Project settings in wStack.yaml at the repository root. Source this file.
# device left in 0.26.3: the Plannotator Inbox shows every ask on the laptop and the phone, so nothing reads it.
set -euo pipefail
case "${BASH_SOURCE[0]}" in */*) source "${BASH_SOURCE[0]%/*}/frontmatter.sh" ;; *) source frontmatter.sh ;; esac  # fm_replace: a write keeps the file mode

risk_moves="push-main force-push merge branch-delete repo-delete r2-delete deploy"  # the moves an allow_risk_move entry can name
night_window_re='^([01][0-9]|2[0-3]):[0-5][0-9]-([01][0-9]|2[0-3]):[0-5][0-9]$'  # HH:MM-HH:MM
trial_parts="orientation-smoke reviewer"  # the part ids that trial_off can name: the id column of "Bets to test again" in docs/why-and-how.md
trial_tasks_default=5

# settings_time_init sets settings_time to "<epoch> <weekday 1-7> <hour 0-23> <minute 0-59>" with one date start per
# shell: a caller that reads the time many times calls it first, so its subshells reuse it. The clock is in the zone of
# WSTACK_TIMEZONE, else UTC+8; the epoch has no zone. WSTACK_NOW and WSTACK_CLOCK override them for tests, and a
# WSTACK_CLOCK without minutes means minute 0. A changed override reads again.
settings_time="" settings_time_key=""
settings_time_init() {
  local key="${WSTACK_NOW:-}|${WSTACK_CLOCK:-}" zone="${WSTACK_TIMEZONE:-}" zone_file="/usr/share/zoneinfo/${WSTACK_TIMEZONE:-}"
  local epoch weekday hour minute
  [ -z "$settings_time" ] || [ "$settings_time_key" != "$key" ] || return 0  # expected: the time of this shell is read already
  if [ -n "${WSTACK_NOW:-}" ] && [ -n "${WSTACK_CLOCK:-}" ]; then
    epoch="$WSTACK_NOW"
  else
    case "$zone" in /*|*..*) zone_file="" ;; esac  # a path, not a zone name
    # date reads an unknown zone as UTC without an error, so only a file of the zone database counts.
    if [ -z "${WSTACK_CLOCK:-}" ] && [ -n "$zone" ] && [ ! -f "$zone_file" ]; then
      echo "wStack: WSTACK_TIMEZONE=$zone is not a zone name such as Asia/Taipei. wStack uses UTC+8." >&2
      zone=""
    fi
    IFS=' ' read -r epoch weekday hour minute <<<"$(TZ="${zone:-UTC-8}" date '+%s %u %H %M')"
  fi
  [ -z "${WSTACK_CLOCK:-}" ] || IFS=' ' read -r weekday hour minute <<<"$WSTACK_CLOCK"
  settings_time="${WSTACK_NOW:-$epoch} $weekday $((10#$hour)) $((10#${minute:-0}))" settings_time_key="$key"  # 10# reads 08 and 09 as decimal
}
settings_clock() { settings_time_init; printf '%s\n' "${settings_time#* }"; }  # "<weekday> <hour> <minute>"

main_worktree() {  # <dir>: the folder of the main worktree of the repository of dir. Fails outside a repository.
  local main_top
  main_top="$(git -c core.fsmonitor=false -C "$1" worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')"  # expected: outside a repository the next line fails, as documented
  [ -n "$main_top" ] && printf '%s\n' "$main_top"
}

# settings_cache_init <dir> finds the wStack.yaml of dir once. Later settings_file calls for the same dir, in this shell,
# its subshells, and its child processes, start no git. Only short scripts that do not create wStack.yaml call it:
# guard.sh and wstack-mode.sh status. settings_init clears it in the shell that runs settings_init.
settings_cache_init() {
  local found
  [ "${WSTACK_SETTINGS_DIR-}" != "$1" ] || return 0  # expected: this dir is cached already
  found="$(settings_file "$1")" || found=""  # expected: no wStack.yaml is cached as an empty path
  export WSTACK_SETTINGS_DIR="$1" WSTACK_SETTINGS_FILE="$found"
}

settings_file() {  # [dir]: the wStack.yaml of the worktree of dir, else of its main worktree. Fails when none.
  local dir="${1:-$PWD}" top main_top
  if [ "${WSTACK_SETTINGS_DIR-}" = "$dir" ]; then  # settings_cache_init found it already
    [ -n "${WSTACK_SETTINGS_FILE-}" ] || return 1
    printf '%s\n' "$WSTACK_SETTINGS_FILE"; return 0
  fi
  top="$(git -c core.fsmonitor=false -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || top="$dir"  # expected: outside a repository, look in dir itself
  if [ -f "$top/wStack.yaml" ]; then printf '%s\n' "$top/wStack.yaml"; return 0; fi
  main_top="$(main_worktree "$dir")" || return 1
  [ -f "$main_top/wStack.yaml" ] || return 1
  printf '%s\n' "$main_top/wStack.yaml"
}

# settings_init <dir> writes wStack.yaml from the template to the main worktree when it is missing, and git ignores it
# through .git/info/exclude. It keeps a file that exists. Prints the path. Fails outside a repository.
# A new file only adds the defaults, so it can make the modes stricter, never looser.
settings_init() {
  local lib_dir main_top
  unset WSTACK_SETTINGS_DIR WSTACK_SETTINGS_FILE  # the file can be new
  lib_dir="${BASH_SOURCE[0]}"; lib_dir="${lib_dir%/*}"; [ "$lib_dir" != "${BASH_SOURCE[0]}" ] || lib_dir=.; lib_dir="$(cd "$lib_dir" && pwd)"
  main_top="$(main_worktree "$1")" || return 1
  [ -e "$main_top/wStack.yaml" ] || cp "$lib_dir/../../templates/wStack.yaml" "$main_top/wStack.yaml"
  bash "$lib_dir/../handover/ensure-exclude.sh" "$main_top" /wStack.yaml >/dev/null
  printf '%s\n' "$main_top/wStack.yaml"
}

settings_raw_value() {  # <file> <key>: the value after "<key>:", without quotes and comments. Empty when unset.
  local line value  # bash, not awk: the file is a few lines, and each program start costs about 5 ms
  while IFS= read -r line || [ -n "$line" ]; do
    [[ "$line" == "$2:"* ]] || continue
    value="${line:$((${#2} + 1))}"; value="${value%%#*}"; value="${value//[\"\'[:space:]]/}"
    printf '%s\n' "$value"; return 0
  done <"$1"
}

# A write to the settings file checks each step, because its callers run it in an "||" list, where set -e is off.
settings_write_failed() {  # <temp file> <file>: drops the temp file, names the file, and returns 2
  rm -f "$1"
  echo "settings: cannot write $2: it is unchanged" >&2
  return 2
}

# The keys and values renamed in 0.29.0. The old ones work for one release, and status names each one.
settings_new_key() {  # <key>: the new name of an old key, else the key itself
  case "$1" in audience) echo scope ;; night) echo away_window ;; *) echo "$1" ;; esac
}
settings_old_key() {  # <key>: the old name of a new key, else nothing
  case "$1" in scope) echo audience ;; away_window) echo night ;; esac
}
renamed_text() {  # <old name>: the rename warning of an old key, value, or mode word
  case "$1" in
    audience) echo "wstack: audience is renamed to scope (solo|team)" ;;
    me) echo "wstack: me is renamed to solo (scope: solo)" ;;
    night) echo "wstack: night is renamed to away_window (HH:MM-HH:MM)" ;;
    night-word) echo "wstack: night is renamed to away (/wstack:mode away|here|auto)" ;;
    day-word) echo "wstack: day is renamed to here (/wstack:mode away|here|auto)" ;;
  esac
}
work_mode_word() {  # <night|day>: the work_mode name a person sees (away|here). The scripts keep night|day inside.
  case "$1" in night) echo away ;; day) echo here ;; *) echo "$1" ;; esac
}
settings_key_value() {  # <file> <new key>: the value of the new key, else of its old key. Empty when unset.
  local value old_key
  value="$(settings_raw_value "$1" "$2")"
  old_key="$(settings_old_key "$2")"
  [ -n "$value" ] || [ -z "$old_key" ] || value="$(settings_raw_value "$1" "$old_key")"
  printf '%s\n' "$value"
}

# settings_set <file> <key> <value> sets one key: scope solo|team, away_window HH:MM-HH:MM, trial_off <part id>|none
# (a second part needs none first), or trial_tasks <n>. The old key audience
# (me|team) or night is written as its new key, with a rename warning on stderr.
# It replaces the line that settings_raw_value reads (the first one that starts with "<key>:" or "<old key>:"), else the
# first "# <key>: <word>" line (never a help line), else appends one. It drops each later "<key>:" and "<old key>:"
# line, so a file never holds both names. Returns 1 on an unknown key or value, and 2 when the write fails (the file is unchanged).
settings_set() {
  local file="$1" key="$2" value="$3" new_line temp_file old_key current_part
  case "$key" in audience|night) renamed_text "$key" >&2; key="$(settings_new_key "$key")" ;; esac
  [ "$key:$value" != scope:me ] || { renamed_text me >&2; value=solo; }
  old_key="$(settings_old_key "$key")"
  case "$key:$value" in
    scope:solo|scope:team) new_line="$key: $value" ;;
    away_window:*)
      [[ "$value" =~ $night_window_re ]] || { echo "settings: away_window $value is not HH:MM-HH:MM" >&2; return 1; }
      new_line="$key: $value" ;;
    trial_off:*)
      case " none $trial_parts " in *" $value "*) ;; *) echo "settings: trial_off $value is not a part id: use one of $trial_parts, or none" >&2; return 1 ;; esac
      current_part="$(settings_raw_value "$file" trial_off)"
      case " $trial_parts " in
        *" $current_part "*) [ "$value" = none ] || [ "$value" = "$current_part" ] || { echo "settings: trial_off is $current_part already: one part at a time. Run set trial_off none first" >&2; return 1; } ;;
      esac
      new_line="$key: $value" ;;
    trial_tasks:*)
      [[ "$value" =~ ^[1-9][0-9]*$ ]] || { echo "settings: trial_tasks $value is not a positive whole number" >&2; return 1; }
      new_line="$key: $value" ;;
    device:*) echo "settings: device is gone since 0.26.3, because the Plannotator Inbox shows every ask on the laptop and the phone: delete the device line of wStack.yaml" >&2; return 1 ;;
    decision:*|dev_mode:*) echo "settings: $(settings_gone_text "$key")" >&2; return 1 ;;
    *) echo "settings: unknown key or value: $key $value" >&2; return 1 ;;
  esac
  temp_file="$(mktemp "$file.XXXXXX")" || { settings_write_failed "" "$file"; return 2; }
  awk -v key="$key" -v old_key="${old_key:-$key}" -v new_line="$new_line" '
    function is_key_line() { return index($0, key ":") == 1 || index($0, old_key ":") == 1 }
    NR == FNR {  # first pass: find the line to replace
      if (!read_line && is_key_line()) read_line = FNR
      if (!template_line && $0 ~ ("^# " key ": [a-z_]+[[:space:]]*$")) template_line = FNR  # never a help line
      next
    }
    FNR == (read_line ? read_line : template_line) { print new_line; done = 1; next }
    is_key_line() { next }  # a later key line is never read, and an old key line would read as a second setting
    { print }
    END { if (!done) print new_line }' "$file" "$file" >"$temp_file" || { settings_write_failed "$temp_file" "$file"; return 2; }
  fm_replace "$temp_file" "$file" || { settings_write_failed "$temp_file" "$file"; return 2; }
}

# ---- work_mode away|here (0.27.0 as night mode, renamed in 0.29.0) ----

settings_now_epoch() { settings_time_init; printf '%s\n' "${settings_time%% *}"; }

settings_window() {  # [dir]: the away_window (else the old night key), HH:MM-HH:MM, default 22:00-08:00
  local default_window=22:00-08:00 file raw
  file="$(settings_file "${1:-$PWD}")" || { echo "$default_window"; return 0; }  # handled: no file means the default window
  raw="$(settings_key_value "$file" away_window)"
  if [ -z "$raw" ]; then echo "$default_window"; return 0; fi
  if [[ "$raw" =~ $night_window_re ]]; then echo "$raw"; return 0; fi
  echo "settings: away_window: $raw is not HH:MM-HH:MM: uses $default_window" >&2
  echo "$default_window"
}

settings_audience() {  # [dir]: the scope (else the old audience key), solo or team, default team. The old value me reads as solo. A bad value warns on stderr.
  local file value
  file="$(settings_file "${1:-$PWD}")" || { echo team; return 0; }  # handled: no file means the default
  value="$(settings_key_value "$file" scope)"
  case "$value" in
    solo|me) echo solo ;;
    ""|team) echo team ;;
    *) echo "settings: scope: $value is not solo or team: uses team" >&2; echo team ;;
  esac
}

# ---- one-part trials (0.29.0): trial_off turns one part off until the user sets it to none ----

settings_trial_off() {  # [dir]: the part id that trial_off names, else none. A bad value warns on stderr and reads as none, so every part stays on.
  local file value
  file="$(settings_file "${1:-$PWD}")" || { echo none; return 0; }  # handled: no file has no trial
  value="$(settings_raw_value "$file" trial_off)"
  case " none $trial_parts " in
    *" ${value:-none} "*) echo "${value:-none}" ;;
    *) echo "settings: trial_off: $value is not a part id ($trial_parts): no part is off" >&2; echo none ;;
  esac
}

settings_trial_tasks() {  # [dir]: trial_tasks, a positive whole number, default 5. A bad value warns on stderr.
  local file value
  file="$(settings_file "${1:-$PWD}")" || { echo "$trial_tasks_default"; return 0; }  # handled: no file means the default
  value="$(settings_raw_value "$file" trial_tasks)"
  if [ -z "$value" ]; then echo "$trial_tasks_default"; return 0; fi
  if [[ "$value" =~ ^[1-9][0-9]*$ ]]; then echo "$value"; return 0; fi
  echo "settings: trial_tasks: $value is not a positive whole number: uses $trial_tasks_default" >&2
  echo "$trial_tasks_default"
}

part_on() {  # <part id> [dir]: exit 0 when the part is on, 1 when trial_off turns it off, 2 for an unknown part id
  case " $trial_parts " in *" $1 "*) ;; *) echo "settings: part_on: $1 is not a part id: use one of $trial_parts" >&2; return 2 ;; esac
  [ "$(settings_trial_off "${2:-$PWD}")" != "$1" ]
}

window_minutes() {  # <window>: "<start minute> <end minute>" of the day
  local window="$1"
  echo "$((10#${window:0:2} * 60 + 10#${window:3:2})) $((10#${window:6:2} * 60 + 10#${window:9:2}))"
}
clock_minute() { local epoch weekday hour minute; settings_time_init; IFS=' ' read -r epoch weekday hour minute <<<"$settings_time"; echo "$((hour * 60 + minute))"; }
floor_now_epoch() { local now; now="$(settings_now_epoch)"; echo "$((now - now % 60))"; }

settings_next_edge_epoch() {  # [dir]: epoch of the next window edge, in whole minutes. An edge at this minute counts a day later.
  local start end now_minute to_start to_end
  settings_time_init
  IFS=' ' read -r start end <<<"$(window_minutes "$(settings_window "${1:-$PWD}")")"
  now_minute="$(clock_minute)"
  to_start=$(( (start - now_minute + 1439) % 1440 + 1 )); to_end=$(( (end - now_minute + 1439) % 1440 + 1 ))
  echo "$(( $(floor_now_epoch) + 60 * (to_start < to_end ? to_start : to_end) ))"
}

settings_last_night_start_epoch() {  # [dir]: epoch of the latest window start at or before now, in whole minutes
  local start end
  settings_time_init
  IFS=' ' read -r start end <<<"$(window_minutes "$(settings_window "${1:-$PWD}")")"
  echo "$(( $(floor_now_epoch) - 60 * ((($(clock_minute) - start) % 1440 + 1440) % 1440) ))"
}

flip_line() {  # <file>: "<night|day> <epoch>" of the line "flip: away|here <epoch>" (or the old night|day). Nothing when there is none. A bad line warns.
  local line flip_mode flip_epoch
  while IFS= read -r line || [ -n "$line" ]; do  # bash, not grep: no program start
    [[ "$line" == flip:* ]] || continue
    IFS=' ' read -r _ flip_mode flip_epoch <<<"$line"
    case "$flip_mode" in away) flip_mode=night ;; here) flip_mode=day ;; esac
    if [[ "$flip_mode" =~ ^(night|day)$ && "$flip_epoch" =~ ^[0-9]+$ ]]; then echo "$flip_mode $flip_epoch"; return 0; fi
    echo "settings: flip line '$line' is not 'flip: away|here <epoch>': ignored" >&2
    return 0
  done <"$1"
}

# mode_with_source [dir]: night window 22:00-08:00 | day window 22:00-08:00 | night flip until 08:00 | day flip until 22:00 | day no wStack.yaml
mode_with_source() {
  local dir="${1:-$PWD}" file window flip flip_mode flip_epoch start end now_minute until_minute
  file="$(settings_file "$dir")" || { echo "day no wStack.yaml"; return 0; }  # handled: the answer is the day line
  settings_time_init
  window="$(settings_window "$dir")"
  flip="$(flip_line "$file")"
  now_minute="$(clock_minute)"
  if [ -n "$flip" ]; then
    IFS=' ' read -r flip_mode flip_epoch <<<"$flip"
    if [ "$flip_epoch" -gt "$(settings_now_epoch)" ]; then
      until_minute=$(( (now_minute + (flip_epoch - $(floor_now_epoch)) / 60) % 1440 ))
      printf '%s flip until %02d:%02d\n' "$flip_mode" "$((until_minute / 60))" "$((until_minute % 60))"; return 0
    fi
  fi
  IFS=' ' read -r start end <<<"$(window_minutes "$window")"
  if { [ "$start" -lt "$end" ] && [ "$now_minute" -ge "$start" ] && [ "$now_minute" -lt "$end" ]; } \
    || { [ "$start" -ge "$end" ] && { [ "$now_minute" -ge "$start" ] || [ "$now_minute" -lt "$end" ]; }; }; then
    echo "night window $window"
  else
    echo "day window $window"
  fi
}

# settings_flip <file> away|here|auto: writes "flip: <mode> <epoch of the next window edge>", or auto removes the line.
# Returns 2 when the write fails (the file is unchanged).
settings_flip() {
  local file="$1" flip_mode="$2" dir="${1%/*}" temp_file next_edge grep_status=0
  case "$flip_mode" in away|here|auto) ;; *) echo "settings: flip needs away, here, or auto, not $flip_mode" >&2; return 1 ;; esac
  next_edge="$(settings_next_edge_epoch "$dir")"
  temp_file="$(mktemp "$file.XXXXXX")" || { settings_write_failed "" "$file"; return 2; }
  grep -v '^flip:' "$file" >"$temp_file" || grep_status=$?  # handled: 1 means no line is left; 2 or more is an error, returned below
  [ "$grep_status" -le 1 ] || { settings_write_failed "$temp_file" "$file"; return 2; }
  if [ "$flip_mode" != auto ] && ! echo "flip: $flip_mode $next_edge" >>"$temp_file"; then settings_write_failed "$temp_file" "$file"; return 2; fi
  fm_replace "$temp_file" "$file" || { settings_write_failed "$temp_file" "$file"; return 2; }
}

# The awk value() of an allow_risk_move line: a quoted value ends at its closing quote. allow_risk_entries and
# allow_risk_remove both read entries with it.
allow_value_awk='
  function value(text, drop_comment,   quote, close_at) {
    sub(/^[^:]*:[ \t]*/, "", text); quote = substr(text, 1, 1)
    if (quote == "\"" || quote == "'"'"'") { close_at = index(substr(text, 2), quote); if (close_at > 0) return substr(text, 2, close_at - 1) }
    if (drop_comment) sub(/[ \t]+#.*$/, "", text)
    sub(/[ \t]+$/, "", text); return text
  }'

# allow_risk_entries [dir]: "<move>\t<match>\t<undo>" per valid entry of the allow_risk_move block. Invalid entries warn on stderr.
allow_risk_entries() {
  local file
  file="$(settings_file "${1:-$PWD}")" || return 0  # handled: no file means no entries
  awk -v risk_moves="$risk_moves" "$allow_value_awk"'
    BEGIN { split(risk_moves, names, " "); for (i in names) valid_move[names[i]] = 1 }
    function flush(   why) {
      if (!in_entry) return
      if (move == "") why = "needs move:"
      else if (!(move in valid_move)) why = "unknown move " move
      else if (undo == "") why = "needs undo:"
      if (why != "") print "settings: allow_risk_move entry " entry_number ": " why > "/dev/stderr"
      else print move "\t" match_text "\t" undo
      in_entry = 0; move = ""; undo = ""; match_text = ""
    }
    /^allow_risk_move:/ { in_block = 1; next }
    in_block && /^[^ \t#]/ { flush(); in_block = 0 }
    !in_block { next }
    /^[ \t]*-[ \t]/ { flush(); in_entry = 1; entry_number++; sub(/^[ \t]*-[ \t]+/, "") }
    in_entry && /^[ \t]*move:/ { move = value($0, 1) }
    in_entry && /^[ \t]*undo:/ { undo = value($0) }
    in_entry && /^[ \t]*match:/ { match_text = value($0) }
    END { flush() }' "$file"
}

allow_risk_moves() { allow_risk_entries "${1:-$PWD}" | cut -f1,2; }  # [dir]: "<move>\t<match>" per valid entry
allow_risk_move_names() { allow_risk_entries "${1:-$PWD}" | cut -f1; }  # [dir]: "<move>" per valid entry

# allow_risk_remove <file> <move> drops every allow_risk_move entry whose move: is that move, and keeps the file mode.
# Entries split as allow_risk_entries splits them: each "- " line starts one, and its move: can be on any line of it.
# Returns 1 when no line changed, and 2 when the write fails (the file is unchanged).
allow_risk_remove() {
  local file="$1" temp_file
  temp_file="$(mktemp "$file.XXXXXX")" || { settings_write_failed "" "$file"; return 2; }
  awk -v move="$2" "$allow_value_awk"'
    function flush() { if (entry_move != move) printf "%s", entry_text; entry_text = ""; entry_move = ""; in_entry = 0 }
    /^allow_risk_move:/ { in_block = 1; print; next }
    in_block && /^[^ \t#]/ { flush(); in_block = 0 }
    !in_block { print; next }
    /^[ \t]*-[ \t]/ { flush(); in_entry = 1; entry_line = $0; sub(/^[ \t]*-[ \t]+/, "", entry_line); if (entry_line ~ /^move:/) entry_move = value(entry_line, 1); entry_text = $0 "\n"; next }
    in_entry { entry_text = entry_text $0 "\n"; if ($0 ~ /^[ \t]*move:/) entry_move = value($0, 1); next }
    { print }
    END { flush() }' "$file" >"$temp_file" || { settings_write_failed "$temp_file" "$file"; return 2; }
  if cmp -s "$temp_file" "$file"; then rm -f "$temp_file"; return 1; fi
  fm_replace "$temp_file" "$file" || { settings_write_failed "$temp_file" "$file"; return 2; }
}

allow_risk_move_undo() {  # <move> [dir]: the undo text of the first entry for that move
  allow_risk_entries "${2:-$PWD}" | awk -F '\t' -v move="$1" '$1 == move && !printed { print $3; printed = 1 }'
}

settings_gone_text() {  # <key>
  case "$1" in
    decision) echo "decision in wStack.yaml is gone since 0.27.0: delete the line, and use away_window: and /wstack:mode away|here|auto" ;;
    dev_mode) echo "dev_mode in wStack.yaml is gone since 0.27.0: delete the line, and use scope:" ;;
  esac
}

settings_gone_keys() {  # [dir]: one line per old key present in wStack.yaml, read in one pass
  local file line has_decision=0 has_dev_mode=0
  file="$(settings_file "${1:-$PWD}")" || return 0  # handled: no file has no old keys
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in decision:*) has_decision=1 ;; dev_mode:*) has_dev_mode=1 ;; esac
  done <"$file"
  [ "$has_decision" = 0 ] || settings_gone_text decision
  [ "$has_dev_mode" = 0 ] || settings_gone_text dev_mode
}

settings_renamed_keys() {  # [dir]: one rename warning per old key or old value in wStack.yaml (renamed in 0.29.0)
  local file
  file="$(settings_file "${1:-$PWD}")" || return 0  # handled: no file has no old keys
  [ -z "$(settings_raw_value "$file" night)" ] || renamed_text night
  [ -z "$(settings_raw_value "$file" audience)" ] || renamed_text audience
  [ "$(settings_key_value "$file" scope)" != me ] || renamed_text me
}
