#!/usr/bin/env bash
# Usage: reply-pick.sh <reply_file> <page_title> <question>
# Reads one answer from a pasted page Reply. Prints each picked label on its own line, or "none".
# "none" also covers: another page, an unknown question, an untouched ask, and text quoted in Comments.
# Trailing spaces, CRLF line ends, and blank lines before the title are ignored.
# If two asks hold the same question, only the first is read.
# Exit 0 on any reply text. Exit 2 on a bad call.
set -euo pipefail

if [ $# -ne 3 ]; then
  echo "usage: reply-pick.sh <reply_file> <page_title> <question>" >&2
  exit 2
fi
reply_file="$1"
if [ ! -f "$reply_file" ]; then
  echo "reply-pick.sh: no such file: $reply_file" >&2
  exit 2
fi

REPLY_TITLE="# Re: $2" REPLY_QUESTION="$3" awk '
  BEGIN { title = ENVIRON["REPLY_TITLE"]; question = ENVIRON["REPLY_QUESTION"]; state = "title"; printed = 0 }
  { sub(/[ \t\r]+$/, "") }
  state == "title" && $0 == "" { next }
  state == "title" { if ($0 != title) exit; state = "seek"; next }
  /^## / { in_decisions = ($0 == "## Decisions"); if (state == "answer") exit; next }
  state == "seek" && in_decisions && /^[0-9]+\. \[/ {
    ask_text = $0
    sub(/^[0-9]+\. \[[^]]*\] /, "", ask_text)
    if (ask_text == question) state = "answer"
    next
  }
  state == "answer" {
    if ($0 ~ /not answered/ || $0 ~ /\*\*—\*\*/) exit
    answer = $0
    sub(/ _\(.*$/, "", answer)
    while (match(answer, /\*\*[^*]+\*\*/)) {
      print substr(answer, RSTART + 2, RLENGTH - 4); printed = 1
      answer = substr(answer, RSTART + RLENGTH)
    }
    exit
  }
  END { if (!printed) print "none" }
' "$reply_file"
