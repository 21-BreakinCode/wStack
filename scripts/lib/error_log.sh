#!/usr/bin/env bash
# wstack_log_error <message>: append one timestamped line to ~/.wstack/errors.log.
# A hook that must not block the session (fail open) calls it, so its error is never swallowed:
# `wstack-mode.sh status` prints the count as "errors: <n>", and the band shows it until the user clears the file.
wstack_log_error() {
  mkdir -p "$HOME/.wstack" && printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${1//$'\n'/ }" >> "$HOME/.wstack/errors.log"
}
