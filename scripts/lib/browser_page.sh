#!/usr/bin/env bash
# Open a local HTML page in a playwright-cli session. Source this file. Used by diagram-preview.sh and probe-page.sh.
# Method of decision S2, as in check-page-width.sh: serve the folder over http (Playwright blocks file://).
set -euo pipefail

# browser_open <page.html> <script name>: serves the folder of the page on 127.0.0.1 and opens the page in the
# session $browser_session. Moves into a throwaway folder, because playwright-cli writes .playwright-cli/ into its
# working folder, so callers make their paths absolute first. Sets an EXIT trap that closes the session, stops the
# server, and deletes the folder. On failure it prints "<script name>: <reason>" and exits 2.
browser_open() {
  local page="$1" name="$2" page_dir lib_dir browser_output
  [ -f "$page" ] || { echo "$name: no such page: $page" >&2; exit 2; }
  command -v playwright-cli >/dev/null 2>&1 || { echo "$name: playwright-cli not found. install: npm i -g @playwright/cli@0.1.24" >&2; exit 2; }  # handled: prints the install hint and exits 2
  page_dir="$(cd "$(dirname "$page")" && pwd)"
  lib_dir="${BASH_SOURCE[0]%/*}"
  browser_session="wstack-$name-$$"
  browser_server_pid=""
  browser_scratch="$(mktemp -d)"
  cd "$browser_scratch"
  trap browser_close EXIT
  source "$lib_dir/static_server.sh"
  static_server_start "$page_dir" "$browser_scratch/server.log" \
    || { browser_server_pid="$static_server_pid"; echo "$name: the local server did not start: $(tail -n 1 "$browser_scratch/server.log")" >&2; exit 2; }
  browser_server_pid="$static_server_pid"
  disown "$browser_server_pid"  # no "Terminated" job notice when browser_close kills it
  browser_output="$(playwright-cli -s "$browser_session" open "http://127.0.0.1:$static_server_port/$(basename "$page")" 2>&1)" \
    || { echo "$name: could not open the page: $browser_output" >&2; exit 2; }
}

browser_close() {
  playwright-cli -s "$browser_session" close >/dev/null 2>&1 || true  # expected: no open session is normal; close first, it fails from a deleted folder
  [ -z "$browser_server_pid" ] || kill "$browser_server_pid" 2>/dev/null || true  # expected: the server may be gone
  rm -rf "$browser_scratch"
}

# browser_do <script name> <playwright-cli args>...: runs one command in the session, prints its output, or exits 2.
browser_do() {
  local name="$1" output
  shift
  output="$(playwright-cli -s "$browser_session" "$@" 2>&1)" || { echo "$name: $1 failed: $output" >&2; exit 2; }
  printf '%s\n' "$output"
}
