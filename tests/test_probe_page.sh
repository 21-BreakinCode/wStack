#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
if ! command -v playwright-cli >/dev/null 2>&1; then
  echo "SKIP test_probe_page: playwright-cli not installed"
  exit 0
fi
source "$repo_root/tests/_assert.sh"
script="$repo_root/scripts/probe-page.sh"
fixtures="$repo_root/tests/fixtures/probe"

rc=0; out="$(bash "$script" "$fixtures/defects.html" 2>&1)" || rc=$?
assert "P7: a page with defects exits 1" '[ "$rc" = 1 ]'
assert "P7: a raw backtick gives one backtick line" '[ "$(grep -c "^backtick: " <<<"$out")" = 1 ]'
assert "P7: a dark-theme break gives one dark line" '[ "$(grep -c "^dark: contrast " <<<"$out")" = 1 ]'
assert "P7: an overflow at 375 px gives one overflow line, and 1366 px fits" '[ "$(grep -c "^overflow: " <<<"$out")" = 1 ] && grep -q "^overflow: 375 px: scrollWidth " <<<"$out"'

rc=0; out="$(bash "$script" "$fixtures/clean.html" 2>&1)" || rc=$?
assert "P7: a clean page (backtick inside code, dark colors set) exits 0 with no line" '[ "$rc" = 0 ] && [ -z "$out" ]'

rc=0; bash "$script" "$fixtures/none.html" >/dev/null 2>&1 || rc=$?
assert "P7: a missing page exits 2" '[ "$rc" = 2 ]'
finish
