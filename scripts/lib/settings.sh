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

# settings_set <file> <key> <value> sets one key. The value "default" comments the key out, so its default applies.
# It replaces the line that settings_raw_value reads (the first one that starts with "<key>:"), else the first "# <key>: <word>"
# line (never a help line), else appends one. It drops each later "<key>:" line. Fails on an unknown key or value.
settings_set() {
  local file="$1" key="$2" value="$3" new_line temp_file
  case "$key:$value" in
    dev_mode:to_remote|dev_mode:only_local|decision:sleep|decision:interact) new_line="$key: $value" ;;
    dev_mode:default|decision:default) new_line="# $key: $(settings_default "$key")" ;;
    device:*) echo "settings: device is gone since 0.26.3, because the Plannotator Inbox shows every ask on the laptop and the phone: delete the device line of wStack.yaml" >&2; return 1 ;;
    dev_mode:work) echo "settings: dev_mode work is now to_remote: set dev_mode to_remote" >&2; return 1 ;;
    dev_mode:quiet|dev_mode:local_only) echo "settings: dev_mode $value is now only_local: set dev_mode only_local" >&2; return 1 ;;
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
