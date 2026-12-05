#!/usr/bin/env bash
# Shared assert helper for code-reviewer bash tests.
PASS=0; FAIL=0
assert() {  # <label> <condition-string>
  if eval "$2"; then echo "  PASS  $1"; PASS=$((PASS+1))
  else echo "  FAIL  $1 (cond: $2)"; FAIL=$((FAIL+1)); fi
}
finish() { echo ""; echo "Passed: $PASS  Failed: $FAIL"; [ "$FAIL" -eq 0 ]; }
# grep_all <grep args>: grep -q without the early exit. grep -q stops at the first match, so a writer on a pipe
# into it can get SIGPIPE, and pipefail then turns the match into a miss. Same exit code, all input read.
grep_all() { grep "$@" > /dev/null; }
# time_limit_ms <ms>: a wall-clock limit, scaled by WSTACK_TEST_SLOWDOWN when run-all.sh runs files at the same time.
time_limit_ms() { echo $(( $1 * ${WSTACK_TEST_SLOWDOWN:-1} )); }
