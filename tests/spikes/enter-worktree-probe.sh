#!/usr/bin/env bash
# Probe: which worktrees can a session enter with EnterWorktree path.
set -euo pipefail

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
A="$TMP/repo-a"
B="$TMP/repo-b"

make_repo() {
  git init -q "$1"
  git -C "$1" -c user.name=probe -c user.email=probe@example.com commit -q --allow-empty -m init
}
make_repo "$A"
make_repo "$B"
git -C "$A" worktree add -q -b probe "$TMP/wt-a"
git -C "$B" worktree add -q -b probe "$TMP/wt-b"

# timeout is GNU coreutils: absent from stock macOS, so run without it there.
with_timeout() { if command -v timeout >/dev/null 2>&1; then timeout 240 "$@"; else "$@"; fi; }

LOAD="First call ToolSearch with query select:EnterWorktree,ExitWorktree. "
run_case() {
  local n="$1" prompt="$2" out result
  out="$( cd "$A" && with_timeout env -u HERDR_ENV -u HERDR_WORKSPACE_ID -u HERDR_TAB_ID -u HERDR_PANE_ID \
    claude -p --permission-mode bypassPermissions --output-format text "$LOAD$prompt" 2>&1 )" || true
  result="$(printf '%s\n' "$out" | grep 'RESULT:' | tail -1 || true)"
  if [ -z "$result" ]; then result="RESULT: no RESULT line"; fi
  printf 'case %s: %s\n' "$n" "$result"
}

run_case 1 "Call EnterWorktree with path $TMP/wt-a. Then run pwd. Print one line: RESULT: <pwd output, or the tool error text>."
run_case 2 "Call EnterWorktree with path $TMP/wt-b. If it works, run pwd. Print one line: RESULT: <pwd output, or the tool error text>."
run_case 3 "Call EnterWorktree with path $TMP/wt-a. Then call ExitWorktree with action keep. Then call EnterWorktree with path $TMP/wt-a again, then run pwd. Print one line: RESULT: <pwd after the second enter, or the tool error text of the failing step>."
