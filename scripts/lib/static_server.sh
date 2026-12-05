#!/usr/bin/env bash
# A local static file server on a port that the server picks itself. Source this file.
# The server binds port 0, so no other process can take the port between the pick and the bind,
# and two runs at the same time get two ports.
set -euo pipefail

# static_server_start <dir> <log file>: starts python3 -m http.server for dir on 127.0.0.1. Sets static_server_pid and
# static_server_port. Returns 1 when the server stops or prints no port line in 5 s. The log holds what it printed.
static_server_start() {
  static_server_port=""
  python3 -u -m http.server --bind 127.0.0.1 --directory "$1" 0 >"$2" 2>&1 &  # handled: the loop below reads its port or returns 1
  static_server_pid=$!
  for _ in $(seq 50); do
    static_server_port="$(sed -n 's/^Serving HTTP on [^ ]* port \([0-9][0-9]*\) .*/\1/p' "$2")"
    [ -z "$static_server_port" ] || return 0  # expected: the port line shows once the server listens
    kill -0 "$static_server_pid" 2>/dev/null || return 1  # expected: a server that stopped has no port
    sleep 0.1
  done
  return 1
}
