#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
if ! command -v playwright-cli >/dev/null 2>&1; then
  echo "SKIP test_diagram_preview: playwright-cli not installed"
  exit 0
fi
source "$repo_root/tests/_assert.sh"
script="$repo_root/scripts/diagram-preview.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

cat >"$work_dir/flow.html" <<'HTML'
<!doctype html><meta charset="utf-8"><title>flow</title>
<svg width="400" height="120"><rect x="10" y="10" width="120" height="60" fill="#36c"/><text x="20" y="45">pier</text></svg>
HTML
rc=0; out="$(bash "$script" "$work_dir/flow.html" "$work_dir/out dir/../flow.png" 2>&1)" || rc=$?
assert "P7: a missing output folder exits 2" '[ "$rc" = 2 ]'
mkdir -p "$work_dir/out dir"
rc=0; out="$(bash "$script" "$work_dir/flow.html" "$work_dir/out dir/flow.png" 2>&1)" || rc=$?
assert "P7: diagram-preview.sh writes a non-empty PNG and prints its path" '[ "$rc" = 0 ] && [ -s "$work_dir/out dir/flow.png" ] && [ "$out" = "$work_dir/out dir/flow.png" ]'
assert "P7: the file is a PNG" '[ "$(head -c 8 "$work_dir/out dir/flow.png" | od -An -tx1 | tr -d " \n")" = 89504e470d0a1a0a ]'
rc=0; bash "$script" "$work_dir/flow.html" "$work_dir/flow.jpg" >/dev/null 2>&1 || rc=$?
assert "P7: a non-PNG output name exits 2" '[ "$rc" = 2 ]'
rc=0; bash "$script" "$work_dir/none.html" "$work_dir/none.png" >/dev/null 2>&1 || rc=$?
assert "P7: a missing page exits 2" '[ "$rc" = 2 ] && [ ! -e "$work_dir/none.png" ]'
finish
