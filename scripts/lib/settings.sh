#!/usr/bin/env bash
# Project settings in wStack.yaml at the repository root. Source this file.
# project_setting <key> [dir] prints the value of dev_mode or decision for the project of dir.
# device left in 0.26.3: the Plannotator Inbox shows every ask on the laptop and the phone, so nothing reads it.
# It prints nothing when the project has no wStack.yaml, so a caller keeps its behavior from before the file.
set -euo pipefail

# settings_clock prints "<weekday 1-7> <hour 0-23> <minute 0-59>" in the zone of WSTACK_TIMEZONE, else in UTC+8.
# WSTACK_CLOCK overrides it for tests, and a WSTACK_CLOCK without minutes means minute 0.
settings_clock() {
  if [ -n "${WSTACK_CLOCK:-}" ]; then printf '%s\n' "$WSTACK_CLOCK"; return 0; fi
  local zone="${WSTACK_TIMEZONE:-}" zone_file="/usr/share/zoneinfo/${WSTACK_TIMEZONE:-}"
  case "$zone" in /*|*..*) zone_file="" ;; esac  # a path, not a zone name
  # date reads an unknown zone as UTC without an error, so only a file of the zone database counts.
  if [ -n "$zone" ] && [ ! -f "$zone_file" ]; then
    echo "wStack: WSTACK_TIMEZONE=$zone is not a zone name such as Asia/Taipei. wStack uses UTC+8." >&2
    zone=""
  fi
  local weekday hour minute
  read -r weekday hour minute <<<"$(TZ="${zone:-UTC-8}" date '+%u %H %M')"
  printf '%s %s %s\n' "$weekday" "$((10#$hour))" "$((10#$minute))"  # 10# reads 08 and 09 as decimal
}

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

settings_default() {  # <key>: the value for a key that wStack.yaml leaves unset
  local weekday hour minute day_minute work_start_minute=$((9 * 60)) work_end_minute=$((18 * 60 + 30))
  read -r weekday hour minute <<<"$(settings_clock)"
  day_minute=$((hour * 60 + ${minute:-0}))
  case "$1" in
    dev_mode) if [ "$weekday" -le 5 ] && [ "$day_minute" -ge "$work_start_minute" ] && [ "$day_minute" -lt "$work_end_minute" ]; then echo to_remote; else echo only_local; fi ;;
    decision) if [ "$hour" -ge 23 ] || [ "$hour" -lt 9 ]; then echo sleep; else echo interact; fi ;;
  esac
}

# project_setting_with_source <key> [dir] prints "<value> <source>". The source is wStack.yaml, default, or invalid.
# An invalid value counts as the value that shows the least to other people and asks the user: only_local, interact.
# The old dev_mode names still read: work as to_remote, and quiet or local_only (0.16.0) as only_local, with a rename note in the source.
project_setting_with_source() {
  local key="$1" file raw
  file="$(settings_file "${2:-$PWD}")" || return 0  # expected: no wStack.yaml prints nothing, as documented above
  raw="$(settings_raw_value "$file" "$key")"
  case "$key:$raw" in
    *:) echo "$(settings_default "$key") default" ;;
    dev_mode:to_remote|dev_mode:only_local|decision:sleep|decision:interact) echo "$raw wStack.yaml" ;;
    dev_mode:work) echo "to_remote wStack.yaml, old name work: rename it" ;;
    dev_mode:quiet|dev_mode:local_only) echo "only_local wStack.yaml, old name $raw: rename it" ;;
    dev_mode:*) echo "only_local invalid" ;;
    decision:*) echo "interact invalid" ;;
  esac
}

# settings_set <file> <key> <value> sets one key: audience me|team, or night HH:MM-HH:MM.
# It replaces the line that settings_raw_value reads (the first one that starts with "<key>:"), else the first "# <key>: <word>"
# line (never a help line), else appends one. It drops each later "<key>:" line. Fails on an unknown key or value.
settings_set() {
  local file="$1" key="$2" value="$3" new_line temp_file
  case "$key:$value" in
    audience:me|audience:team) new_line="$key: $value" ;;
    night:*)
      [[ "$value" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]-([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || { echo "settings: night $value is not HH:MM-HH:MM" >&2; return 1; }
      new_line="$key: $value" ;;
    device:*) echo "settings: device is gone since 0.26.3, because the Plannotator Inbox shows every ask on the laptop and the phone: delete the device line of wStack.yaml" >&2; return 1 ;;
    decision:*|dev_mode:*) echo "settings: $(settings_gone_text "$key")" >&2; return 1 ;;
    *) echo "settings: unknown key or value: $key $value" >&2; return 1 ;;
  esac
  temp_file="$(mktemp "$file.XXXXXX")"
  awk -v key="$key" -v new_line="$new_line" '
    NR == FNR {  # first pass: find the line to replace
      if (!read_line && index($0, key ":") == 1) read_line = FNR
      if (!template_line && $0 ~ ("^# " key ": [a-z_]+[[:space:]]*$")) template_line = FNR  # never a help line
      next
    }
    FNR == (read_line ? read_line : template_line) { print new_line; done = 1; next }
    done && index($0, key ":") == 1 { next }  # a later key line is never read, and it would come back after a default
    { print }
    END { if (!done) print new_line }' "$file" "$file" >"$temp_file" && mv "$temp_file" "$file"
}

project_setting() {  # <key> [dir]
  local value_and_source
  value_and_source="$(project_setting_with_source "$@")"
  [ -z "$value_and_source" ] || printf '%s\n' "${value_and_source%% *}"
}

# ---- night mode (0.27.0) ----

settings_now_epoch() { printf '%s\n' "${WSTACK_NOW:-$(date +%s)}"; }

settings_window() {  # [dir]: HH:MM-HH:MM, default 22:00-08:00
  local default_window=22:00-08:00 file raw
  file="$(settings_file "${1:-$PWD}")" || { echo "$default_window"; return 0; }  # handled: no file means the default window
  raw="$(settings_raw_value "$file" night)"
  if [ -z "$raw" ]; then echo "$default_window"; return 0; fi
  if [[ "$raw" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]-([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then echo "$raw"; return 0; fi
  echo "settings: night: $raw is not HH:MM-HH:MM: uses $default_window" >&2
  echo "$default_window"
}

settings_audience() {  # [dir]: me or team, default team
  local file
  file="$(settings_file "${1:-$PWD}")" || { echo team; return 0; }  # handled: no file means the default
  if [ "$(settings_raw_value "$file" audience)" = me ]; then echo me; else echo team; fi
}

window_minutes() {  # <window>: "<start minute> <end minute>" of the day
  local window="$1"
  echo "$((10#${window:0:2} * 60 + 10#${window:3:2})) $((10#${window:6:2} * 60 + 10#${window:9:2}))"
}
clock_minute() { local weekday hour minute; IFS=' ' read -r weekday hour minute <<<"$(settings_clock)"; echo "$((hour * 60 + ${minute:-0}))"; }
floor_now_epoch() { local now; now="$(settings_now_epoch)"; echo "$((now - now % 60))"; }

settings_next_edge_epoch() {  # [dir]: epoch of the next window edge, in whole minutes. An edge at this minute counts a day later.
  local start end now_minute to_start to_end
  IFS=' ' read -r start end <<<"$(window_minutes "$(settings_window "${1:-$PWD}")")"
  now_minute="$(clock_minute)"
  to_start=$(( (start - now_minute + 1439) % 1440 + 1 )); to_end=$(( (end - now_minute + 1439) % 1440 + 1 ))
  echo "$(( $(floor_now_epoch) + 60 * (to_start < to_end ? to_start : to_end) ))"
}

settings_last_night_start_epoch() {  # [dir]: epoch of the latest window start at or before now, in whole minutes
  local start end
  IFS=' ' read -r start end <<<"$(window_minutes "$(settings_window "${1:-$PWD}")")"
  echo "$(( $(floor_now_epoch) - 60 * ((($(clock_minute) - start) % 1440 + 1440) % 1440) ))"
}

flip_line() {  # <file>: "<night|day> <epoch>" of the flip line. Nothing when there is none. A bad line warns.
  local line flip_mode flip_epoch
  line="$(grep -m1 '^flip:' "$1")" || return 0  # expected: no flip line is the normal case
  IFS=' ' read -r _ flip_mode flip_epoch <<<"$line"
  if [[ "$flip_mode" =~ ^(night|day)$ && "$flip_epoch" =~ ^[0-9]+$ ]]; then echo "$flip_mode $flip_epoch"; return 0; fi
  echo "settings: flip line '$line' is not 'flip: night|day <epoch>': ignored" >&2
}

# mode_with_source [dir]: night window 22:00-08:00 | day window 22:00-08:00 | night flip until 08:00 | day flip until 22:00 | day no wStack.yaml
mode_with_source() {
  local dir="${1:-$PWD}" file window flip flip_mode flip_epoch start end now_minute until_minute
  file="$(settings_file "$dir")" || { echo "day no wStack.yaml"; return 0; }  # handled: the answer is the day line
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

# settings_flip <file> night|day|auto: writes "flip: <mode> <epoch of the next window edge>", or auto removes the line.
settings_flip() {
  local file="$1" flip_mode="$2" dir="${1%/*}" temp_file next_edge
  case "$flip_mode" in night|day|auto) ;; *) echo "settings: flip needs night, day, or auto, not $flip_mode" >&2; return 1 ;; esac
  next_edge="$(settings_next_edge_epoch "$dir")"
  temp_file="$(mktemp "$file.XXXXXX")"
  { grep -v '^flip:' "$file" || true; [ "$flip_mode" = auto ] || echo "flip: $flip_mode $next_edge"; } >"$temp_file" && mv "$temp_file" "$file"  # expected: grep -v exits 1 when no line is left
  if [ "$flip_mode" = auto ]; then mode_with_source "$dir"; return 0; fi
  echo "mode: $(mode_with_source "$dir" | sed 's/^\([a-z]*\) flip until \(.*\)$/\1 (flip until \2)/')"
}

# allow_risk_entries [dir]: "<move>\t<match>\t<undo>" per valid entry of the allow_risk_move block. Invalid entries warn on stderr.
allow_risk_entries() {
  local file
  file="$(settings_file "${1:-$PWD}")" || return 0  # handled: no file means no entries
  awk '
    BEGIN { split("push-main force-push merge branch-delete repo-delete r2-delete deploy", names, " "); for (i in names) valid_move[names[i]] = 1 }
    function value(text, drop_comment,   quote, close_at) {  # a quoted value ends at its closing quote
      sub(/^[^:]*:[ \t]*/, "", text); quote = substr(text, 1, 1)
      if (quote == "\"" || quote == "'"'"'") { close_at = index(substr(text, 2), quote); if (close_at > 0) return substr(text, 2, close_at - 1) }
      if (drop_comment) sub(/[ \t]+#.*$/, "", text)
      sub(/[ \t]+$/, "", text); return text
    }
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

allow_risk_move_undo() {  # <move> [dir]: the undo text of the first entry for that move
  allow_risk_entries "${2:-$PWD}" | awk -F '\t' -v move="$1" '$1 == move && !printed { print $3; printed = 1 }'
}

settings_gone_text() {  # <key>
  case "$1" in
    decision) echo "decision in wStack.yaml is gone since 0.27.0: delete the line, and use night: and /wstack:mode night|day|auto" ;;
    dev_mode) echo "dev_mode in wStack.yaml is gone since 0.27.0: delete the line, and use audience:" ;;
  esac
}

settings_gone_keys() {  # [dir]: one line per old key present in wStack.yaml
  local file key
  file="$(settings_file "${1:-$PWD}")" || return 0  # handled: no file has no old keys
  for key in decision dev_mode; do
    if grep -q "^$key:" "$file"; then settings_gone_text "$key"; fi
  done
}
