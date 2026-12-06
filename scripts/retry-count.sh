#!/usr/bin/env bash
# retry-count.sh <run-log.md> <finding key> <retry limit>
# Record one failed try and count the tries of its finding key.
# The finding key is the failed check name, or the finding kind plus its `Where:` line, for example
# `correctness src/parser.py:40`. Reviewer ids (F1, F2) restart each review, so they are never the key.
# It appends `- <UTC time> retry key: <finding key>` to run-log.md. Then it counts the `retry key: <finding key>` lines
# after the last `step retries reset` line. New findings do not stop the task; one key that returns as often as the
# retry limit does.
# Output: `retry: <key>, try <n> of <limit>`, and on a stop also `stop: <key> reached the retry limit <limit>`.
# Exit: 0 try again, 1 stop for the user (retry_limit reached), 2 bad input.
set -euo pipefail
usage="usage: retry-count.sh <run-log.md> <finding key> <retry limit>"
[ $# -eq 3 ] || { echo "$usage" >&2; exit 2; }
run_log="$1"; key="$(printf '%s' "$2" | tr -s ' \t' '  ' | sed 's/^ //; s/ $//')"; limit="$3"
[ -f "$run_log" ] || { echo "retry-count.sh: no run log: $run_log" >&2; exit 2; }
[ -n "$key" ] || { echo "retry-count.sh: the finding key is empty. $usage" >&2; exit 2; }
[[ "$limit" =~ ^[1-9][0-9]*$ ]] || { echo "retry-count.sh: the retry limit must be a whole number above 0: $limit" >&2; exit 2; }

printf -- '- %s retry key: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$key" >>"$run_log" \
  || { echo "retry-count.sh: cannot write to $run_log" >&2; exit 2; }
# The key goes through ENVIRON and plain string compares: awk -v would expand backslashes, and a regex would read . * [.
tries="$(RETRY_KEY="$key" awk '
  / step retries reset$/ { count = 0; next }
  { at = index($0, " retry key: "); if (at && substr($0, at + 12) == ENVIRON["RETRY_KEY"]) count++ }
  END { print count + 0 }' "$run_log")"
echo "retry: $key, try $tries of $limit"
if [ "$tries" -ge "$limit" ]; then
  echo "stop: $key reached the retry limit $limit"
  exit 1
fi
