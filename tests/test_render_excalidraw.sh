#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
render="$repo_root/scripts/render-excalidraw.sh"
fixture="$repo_root/tests/fixtures/review/diagram.excalidraw"

# input checks need no browser
echo '{}' > "$work_dir/empty.excalidraw"
empty_exit=0
bash "$render" "$work_dir/empty.excalidraw" "$work_dir/empty.svg" >/dev/null 2>&1 || empty_exit=$?
assert "{} exits 1" '[ "$empty_exit" -eq 1 ]'
echo 'not json' > "$work_dir/bad.excalidraw"
bad_exit=0
bash "$render" "$work_dir/bad.excalidraw" "$work_dir/bad.svg" >/dev/null 2>&1 || bad_exit=$?
assert "invalid JSON exits 1" '[ "$bad_exit" -eq 1 ]'
bad_err="$(bash "$render" "$work_dir/bad.excalidraw" "$work_dir/bad.svg" 2>&1 >/dev/null || true)"
assert "invalid JSON shows the jq reason and names the file" '[[ "$bad_err" == *"jq: parse error"* && "$bad_err" == *"not valid JSON: $work_dir/bad.excalidraw"* ]]'
assert "no svg written on input error" '[ ! -e "$work_dir/empty.svg" ] && [ ! -e "$work_dir/bad.svg" ]'

if ! command -v playwright-cli >/dev/null 2>&1; then
  echo "SKIP render cases: playwright-cli not found"
elif ! curl -fs -m 20 -r 0-0 -o /dev/null "https://cdn.jsdelivr.net/npm/@excalidraw/utils@0.1.8/dist/prod/index.js"; then
  echo "SKIP render cases: cdn.jsdelivr.net not reachable"
else
  ok_exit=0
  bash "$render" "$fixture" "$work_dir/out.svg" >/dev/null 2>"$work_dir/render.err" || ok_exit=$?
  assert "fixture renders and exits 0 (stderr: $(tr '\n' ' ' < "$work_dir/render.err"))" '[ "$ok_exit" -eq 0 ]'
  assert "svg starts with <svg" '[ "$(head -c 4 "$work_dir/out.svg")" = "<svg" ]'
  assert "svg holds the fixture label" 'grep -q ">wStack<" "$work_dir/out.svg"'
fi

# The bundle downloads once into the cache and must match its sha256. A wrong download is not kept.
if command -v playwright-cli >/dev/null 2>&1; then
  mkdir -p "$work_dir/bad-curl"
  printf '#!/bin/sh\nwhile [ "$#" -gt 0 ]; do [ "$1" = -o ] && { echo not-the-bundle > "$2"; exit 0; }; shift; done\nexit 0\n' > "$work_dir/bad-curl/curl"
  chmod +x "$work_dir/bad-curl/curl"
  sha_exit=0
  sha_output="$(PATH="$work_dir/bad-curl:$PATH" WSTACK_CACHE_DIR="$work_dir/sha-cache" bash "$render" "$fixture" "$work_dir/sha.svg" 2>&1)" || sha_exit=$?
  assert "a download that misses the sha256: exit 2, named, and not cached ($sha_output)" \
    '[ "$sha_exit" -eq 2 ] && [[ "$sha_output" == *"does not match its sha256"* ]] && [ -z "$(ls -A "$work_dir/sha-cache")" ]'
  if [ "${ok_exit:-1}" = 0 ]; then
    cached_bundle="${WSTACK_CACHE_DIR:-$HOME/.wstack/cache}/excalidraw-utils-0.1.8.js"
    assert "a render leaves the bundle in the cache" '[ -s "$cached_bundle" ]'
    offline_exit=0
    PATH="$work_dir/bad-curl:$PATH" bash "$render" "$fixture" "$work_dir/cached.svg" >/dev/null 2>&1 || offline_exit=$?
    assert "a cached bundle renders with no download, the same svg" '[ "$offline_exit" -eq 0 ] && cmp -s "$work_dir/out.svg" "$work_dir/cached.svg"'
    # A damaged cache file is not used: it is removed, and the download (a wrong one here) is refused.
    mkdir -p "$work_dir/damaged-cache"; echo damaged > "$work_dir/damaged-cache/excalidraw-utils-0.1.8.js"
    damaged_exit=0
    damaged_output="$(PATH="$work_dir/bad-curl:$PATH" WSTACK_CACHE_DIR="$work_dir/damaged-cache" bash "$render" "$fixture" "$work_dir/damaged.svg" 2>&1)" || damaged_exit=$?
    assert "a damaged cache file is removed and downloads again ($damaged_output)" \
      '[ "$damaged_exit" -eq 2 ] && [[ "$damaged_output" == *"cached bundle does not match its sha256"* ]] && [ -z "$(ls -A "$work_dir/damaged-cache")" ]'
  fi
fi

# unreachable bundle URL: exit 2 with a cause
if command -v playwright-cli >/dev/null 2>&1; then
  net_exit=0
  net_output="$(WSTACK_EXCALIDRAW_BUNDLE_URL="http://127.0.0.1:1/none.js" bash "$render" "$fixture" "$work_dir/net.svg" 2>&1)" || net_exit=$?
  assert "unreachable bundle exits 2" '[ "$net_exit" -eq 2 ]'
  assert "unreachable bundle names a cause" '[[ "$net_output" == *"render-excalidraw: render failed"* ]]'
else
  echo "SKIP network-failure case: playwright-cli not found"
fi
finish
