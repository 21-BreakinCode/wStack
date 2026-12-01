#!/usr/bin/env bash
# herdr helpers of board.sh. Source this file.
set -euo pipefail

herdr_cmd() {
  if [ -n "${WSTACK_HERDR_SESSION:-}" ]; then herdr --session "$WSTACK_HERDR_SESSION" "$@"; else herdr "$@"; fi
}

# Prints one field of herdr JSON. Fails when jq fails or the field is missing, so callers can handle it.
json_field() {  # <json> <jq path>
  local value
  value="$(jq -r "$2" <<<"$1")" || return 1
  [ -n "$value" ] && [ "$value" != null ] || return 1
  printf '%s\n' "$value"
}
