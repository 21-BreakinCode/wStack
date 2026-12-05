#!/usr/bin/env bash
# Wait for checkpoint files. Usage: pause-wait.sh <seconds> <file>...
# Checks every 2 seconds. Exit: 0 all files exist, 1 limit passed (missing files printed), 2 bad argument.
set -euo pipefail

case "${1:-}" in ''|*[!0-9]*|0*) echo "usage: pause-wait.sh <seconds, 1 or more> <file>..." >&2; exit 2 ;; esac
[ $# -ge 2 ] || { echo "usage: pause-wait.sh <seconds> <file>..." >&2; exit 2; }
limit_seconds="$1"; shift

missing_files() {
  for checkpoint_file in "$@"; do [ -e "$checkpoint_file" ] || printf '%s\n' "$checkpoint_file"; done
}

waited_seconds=0
while :; do
  still_missing="$(missing_files "$@")"
  [ -n "$still_missing" ] || exit 0  # expected: nothing missing means nothing to wait for
  if [ "$waited_seconds" -ge "$limit_seconds" ]; then printf '%s\n' "$still_missing"; exit 1; fi
  sleep 2; waited_seconds=$((waited_seconds + 2))
done
