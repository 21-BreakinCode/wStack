#!/usr/bin/env bash
# Usage: reply-comments.sh <reply_file>
# Prints each entry under "## Comments" and "## Remarks" of a saved page Reply that no other file in its folder holds.
# The page restores old panel comments from browser storage, so every later Reply repeats them. An entry that an earlier
# saved Reply of the task already holds is stale, and Claude does not ask it back again.
# An entry is its "- " line and the indented lines under it. Trailing spaces and CRLF line ends are ignored.
# Prints nothing when the Reply has no new entry. Exit 0 on any reply text. Exit 2 on a bad call.
set -euo pipefail

if [ $# -ne 1 ]; then
  echo "usage: reply-comments.sh <reply_file>" >&2
  exit 2
fi
reply_file="$1"
if [ ! -f "$reply_file" ]; then
  echo "reply-comments.sh: no such file: $reply_file" >&2
  exit 2
fi

set -- "$reply_file"
for other_file in "$(dirname "$reply_file")"/*; do
  if [ -f "$other_file" ] && [ "${other_file##*/}" != "${reply_file##*/}" ]; then set -- "$@" "$other_file"; fi
done

REPLY_FILE="$reply_file" awk '
  function flush() {
    if (entry != "") { if (entry_is_new) order[++count] = entry; else seen[entry] = 1 }
    entry = ""
  }
  FNR == 1 { flush(); in_comments = 0 }
  { sub(/[ \t\r]+$/, "") }
  /^## / { flush(); in_comments = ($0 == "## Comments" || $0 == "## Remarks"); next }
  !in_comments { next }
  /^- / { flush(); entry = $0; entry_is_new = (FILENAME == ENVIRON["REPLY_FILE"]); next }
  entry != "" && /^[ \t]/ { entry = entry "\n" $0; next }
  { flush() }
  END { flush(); for (i = 1; i <= count; i++) if (!(order[i] in seen)) print order[i] }
' "$@"
