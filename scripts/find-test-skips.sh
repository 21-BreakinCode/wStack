#!/usr/bin/env bash
# Usage: find-test-skips.sh <log file> [--spec <spec.md>]
# With --spec, a skip line that holds <text> of a "- allowed skip: <text>: <reason>" line under "## Verification plan" is dropped.
# Prints each line of a saved test output that reports a skip.
# It drops a passing test line (first word PASS, ok, or ✓, with no TAP "# skip") and a zero count (Skipped: 0, 0 skipped, skipped=0).
# Exit 0: no skip line. Exit 1: skip lines found. Exit 2: bad input, or the log cannot be read.
set -euo pipefail

skip_word='(skip|skipped|skipping|xfail|xfailed)'
skip_pattern="(^|[^[:alnum:]_])${skip_word}([^[:alnum:]_]|$)|no tests ran|collected 0 items"

spec=""
if [ "$#" -eq 3 ] && [ "$2" = "--spec" ]; then
  spec="$3"
  [ -f "$spec" ] || { echo "find-test-skips.sh: spec not found: $spec" >&2; exit 2; }
elif [ "$#" -ne 1 ]; then
  set --
fi
if [ "$#" -eq 0 ] || [ ! -f "$1" ]; then
  echo "usage: find-test-skips.sh <log file> [--spec <spec.md>]" >&2
  exit 2
fi

skip_lines="$(LC_ALL=C /usr/bin/awk -v skip="$skip_pattern" -v word="$skip_word" '
  /^[[:space:]]*(PASS|ok|✓):?([[:space:]]|$)/ && tolower($0) !~ /#[[:space:]]*skip/ { next }
  {
    line = tolower($0)
    gsub("(^|[^[:alnum:]_.])0[[:space:]]*" word "([^[:alnum:]_]|$)", " ", line)
    gsub(word "[[:space:]]*[:=]?[[:space:]]*0([^[:alnum:]_.]|$)", " ", line)
  }
  line ~ skip
' "$1")" || exit 2
if [ -n "$spec" ] && [ -n "$skip_lines" ]; then
  allowed_texts="$(awk '/^## /{ in_plan = ($0 == "## Verification plan"); next }
    in_plan && /^- allowed skip: /{ text = substr($0, 17); if (match(text, /: +[^ ]/)) print substr(text, 1, RSTART - 1) }' "$spec")"
  while IFS= read -r allowed_text; do
    [ -n "$allowed_text" ] || continue
    skip_lines="$(printf '%s\n' "$skip_lines" | { grep -v -F -e "$allowed_text" || true; })"  # expected: all lines allowed leaves no output
  done <<<"$allowed_texts"
fi
[ -n "$skip_lines" ] || exit 0  # expected: no skips is a clean result
printf '%s\n' "$skip_lines"
exit 1
