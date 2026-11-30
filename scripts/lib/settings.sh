#!/usr/bin/env bash
# Project settings in wStack.yaml at the repository root. Source this file.
# project_setting <key> [dir] prints the value of device, dev_mode, or decision for the project of dir.
# It prints nothing when the project has no wStack.yaml, so a caller keeps its behavior from before the file.
set -euo pipefail

# shortcut: the default windows are fixed to UTC+8, add a timezone key when a user outside UTC+8 asks.
settings_clock() {  # prints "<weekday 1-7> <hour 0-23>" in UTC+8. WSTACK_CLOCK overrides it for tests.
  if [ -n "${WSTACK_CLOCK:-}" ]; then printf '%s\n' "$WSTACK_CLOCK"; return 0; fi
  TZ=UTC-8 date '+%u %H' | awk '{ print $1, $2 + 0 }'
}

settings_file() {  # [dir]: the wStack.yaml of the worktree of dir, else of its main worktree. Fails when none.
  local dir="${1:-$PWD}" top common_dir
  top="$(git -c core.fsmonitor=false -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || top="$dir"
  if [ -f "$top/wStack.yaml" ]; then printf '%s\n' "$top/wStack.yaml"; return 0; fi
  common_dir="$(git -c core.fsmonitor=false -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
  [ -f "$(dirname "$common_dir")/wStack.yaml" ] || return 1
  printf '%s\n' "$(dirname "$common_dir")/wStack.yaml"
}

settings_raw_value() {  # <file> <key>: the value after "<key>:", without quotes and comments. Empty when unset.
  awk -v key="$2" '
    index($0, key ":") == 1 {
      value = substr($0, length(key) + 2)
      sub(/#.*$/, "", value); gsub(/["'\''[:space:]]/, "", value)
      print value; exit
    }' "$1"
}

settings_default() {  # <key>: the value for a key that wStack.yaml leaves unset
  local weekday hour
  read -r weekday hour <<<"$(settings_clock)"
  case "$1" in
    device) echo laptop ;;
    dev_mode) if [ "$weekday" -le 5 ] && [ "$hour" -ge 9 ] && [ "$hour" -lt 18 ]; then echo work; else echo quiet; fi ;;
    decision) if [ "$hour" -ge 23 ] || [ "$hour" -lt 9 ]; then echo sleep; else echo interact; fi ;;
  esac
}

# project_setting_with_source <key> [dir] prints "<value> <source>". The source is wStack.yaml, default, or invalid.
# An invalid value counts as the value that shows the least to other people and asks the user: laptop, quiet, interact.
project_setting_with_source() {
  local key="$1" file raw
  file="$(settings_file "${2:-$PWD}")" || return 0
  raw="$(settings_raw_value "$file" "$key")"
  case "$key:$raw" in
    *:) echo "$(settings_default "$key") default" ;;
    device:laptop|device:mobile|dev_mode:work|dev_mode:quiet|decision:sleep|decision:interact) echo "$raw wStack.yaml" ;;
    device:*) echo "laptop invalid" ;;
    dev_mode:*) echo "quiet invalid" ;;
    decision:*) echo "interact invalid" ;;
  esac
}

project_setting() {  # <key> [dir]
  local value_and_source
  value_and_source="$(project_setting_with_source "$@")"
  [ -z "$value_and_source" ] || printf '%s\n' "${value_and_source%% *}"
}
