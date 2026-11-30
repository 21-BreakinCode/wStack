#!/usr/bin/env bash
# Usage: decision-ask.sh <page.html> <answer file> <option>...
# Starts decision_server.py in the background for one decision page, opens the page in the browser, and prints its URL.
# The server writes the user's answer to <answer file> and stops. Wait for the file with pause-wait.sh.
# Exit 0 started, 1 the server did not start, 2 bad call.
set -euo pipefail

[ $# -ge 3 ] || { echo "usage: decision-ask.sh <page.html> <answer file> <option>..." >&2; exit 2; }
page="$1" answer_file="$2"
shift 2
[ -f "$page" ] || { echo "decision-ask: no page $page" >&2; exit 2; }
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
url_file="$answer_file.url"
rm -f "$answer_file" "$url_file"

option_args=()
for option in "$@"; do option_args+=(--option "$option"); done
nohup python3 "$script_dir/lib/decision_server.py" --page "$page" --answer "$answer_file" "${option_args[@]}" \
  >"$url_file" 2>"$answer_file.log" </dev/null &

waited=0
until [ -s "$url_file" ]; do
  [ "$waited" -lt 50 ] || { echo "decision-ask: the server did not start: $(cat "$answer_file.log")" >&2; exit 1; }
  sleep 0.1; waited=$((waited + 1))
done
url="$(head -n 1 "$url_file")"
[ "${WSTACK_NO_OPEN:-}" = 1 ] || open "$url" >/dev/null 2>&1 || true
echo "$url"
