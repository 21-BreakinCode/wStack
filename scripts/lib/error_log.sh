#!/usr/bin/env bash
# wstack_log_error <message>: append one timestamped line to ~/.wstack/errors.log.
# A hook that must not block the session (fail open) calls it, so its error is never swallowed:
# `wstack-mode.sh status` prints the count as "errors: <n>", and the band shows it until the user clears the file.
# The same message as the last line is not written again, so one repeating error counts once in the band.
wstack_log_error() {
  local message="${1//$'\n'/ }" log="$HOME/.wstack/errors.log"
  mkdir -p "$HOME/.wstack" || return 1
  if [ -f "$log" ] && [ "$(tail -n 1 "$log" | cut -d' ' -f2-)" = "$message" ]; then return 0; fi
  printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$message" >> "$log"
}
