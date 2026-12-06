#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
source "$repo_root/scripts/lib/static_server.sh"
work_dir="$(mktemp -d)"
static_server_pid=""
trap '[ -z "$static_server_pid" ] || kill "$static_server_pid" 2>/dev/null; rm -rf "$work_dir"' EXIT  # expected: the server may be gone already
render="$repo_root/scripts/render-excalidraw.sh"
fixture="$repo_root/tests/fixtures/review/diagram.excalidraw"
# The renders use a temp cache, so this test never writes into ~/.wstack.
export WSTACK_CACHE_DIR="$work_dir/cache"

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
  finish
  exit
fi

# Retro P9: a local static server serves the bundle, so no case below needs the CDN. It serves the real bundle when
# ~/.wstack/cache holds it, else a stub bundle with the one function the renderer calls. A stub shasum gives the stub
# the pinned sha256, and reads every other file with the real shasum.
pinned_sha256="d859cee50c6148ba53192da5454d48d8370ced75449a678b6baefc293c29fe6e"
bundle_name="excalidraw-utils-0.1.8.js"
real_bundle="$HOME/.wstack/cache/$bundle_name"
mkdir -p "$work_dir/served" "$work_dir/bin"
real_sha="$(shasum -a 256 "$real_bundle" 2>/dev/null || true)"  # expected: no cached bundle reads as an empty sum
if [ "${real_sha%% *}" = "$pinned_sha256" ]; then
  cp "$real_bundle" "$work_dir/served/$bundle_name"
else
  cat > "$work_dir/served/$bundle_name" <<'EOF'
export async function exportScene({ data }) {
  const ns = 'http://www.w3.org/2000/svg', svg = document.createElementNS(ns, 'svg');
  for (const element of data.elements.filter((e) => e.type === 'text')) {
    const text = document.createElementNS(ns, 'text'); text.textContent = element.text; svg.appendChild(text);
  }
  return svg;
}
EOF
  real_shasum="$(command -v shasum)"
  printf '#!/bin/sh\nfile="$3"\nif cmp -s "$file" "%s"; then echo "%s  $file"; else exec "%s" "$@"; fi\n' \
    "$work_dir/served/$bundle_name" "$pinned_sha256" "$real_shasum" > "$work_dir/bin/shasum"
  chmod +x "$work_dir/bin/shasum"
fi
static_server_start "$work_dir/served" "$work_dir/server.log" || { echo "FAIL: the static server did not start: $(cat "$work_dir/server.log")"; exit 1; }
local_url="http://127.0.0.1:$static_server_port/$bundle_name"
# The curl that the renderer starts for its download gets the local URL in place of the CDN URL, and logs each URL.
real_curl="$(command -v curl)"
printf '#!/bin/sh\nfor arg in "$@"; do shift; case "$arg" in https://cdn.jsdelivr.net/*) echo "$arg" >> "%s"; set -- "$@" "%s" ;; *) set -- "$@" "$arg" ;; esac; done\nexec "%s" "$@"\n' \
  "$work_dir/curl.log" "$local_url" "$real_curl" > "$work_dir/bin/curl"
chmod +x "$work_dir/bin/curl"
export PATH="$work_dir/bin:$PATH"

ok_exit=0
bash "$render" "$fixture" "$work_dir/out.svg" >/dev/null 2>"$work_dir/render.err" || ok_exit=$?
assert "fixture renders and exits 0 (stderr: $(tr '\n' ' ' < "$work_dir/render.err"))" '[ "$ok_exit" -eq 0 ]'
assert "svg starts with <svg" '[ "$(head -c 4 "$work_dir/out.svg")" = "<svg" ]'
assert "svg holds the fixture label" 'grep -q ">wStack<" "$work_dir/out.svg"'
assert "P9: the bundle comes from the local server, and the render makes no CDN request" \
  '[ "$(wc -l < "$work_dir/curl.log" | tr -d " ")" = 1 ] && grep -q "\"GET /$bundle_name HTTP" "$work_dir/server.log" && ! grep -q "from the CDN" "$work_dir/render.err"'

# The bundle downloads once into the cache and must match its sha256.
cached_bundle="$WSTACK_CACHE_DIR/$bundle_name"
assert "a render leaves the bundle in the cache" '[ -s "$cached_bundle" ]'
mkdir -p "$work_dir/bad-curl"
printf '#!/bin/sh\nwhile [ "$#" -gt 0 ]; do [ "$1" = -o ] && { echo not-the-bundle > "$2"; exit 0; }; shift; done\nexit 0\n' > "$work_dir/bad-curl/curl"
chmod +x "$work_dir/bad-curl/curl"
offline_exit=0
PATH="$work_dir/bad-curl:$PATH" bash "$render" "$fixture" "$work_dir/cached.svg" >/dev/null 2>&1 || offline_exit=$?
assert "a cached bundle renders with no download, the same svg" '[ "$offline_exit" -eq 0 ] && cmp -s "$work_dir/out.svg" "$work_dir/cached.svg"'
mkdir -p "$work_dir/damaged-cache"; echo damaged > "$work_dir/damaged-cache/$bundle_name"
damaged_exit=0
damaged_output="$(WSTACK_CACHE_DIR="$work_dir/damaged-cache" bash "$render" "$fixture" "$work_dir/damaged.svg" 2>&1)" || damaged_exit=$?
assert "a damaged cache file is replaced by a good download ($damaged_output)" \
  '[ "$damaged_exit" -eq 0 ] && [[ "$damaged_output" == *"cached bundle does not match its sha256"* ]] && cmp -s "$cached_bundle" "$work_dir/damaged-cache/$bundle_name"'
mkdir -p "$work_dir/rel"; cp "$cached_bundle" "$work_dir/rel/"; relative_exit=0
(cd "$work_dir" && PATH="$work_dir/bad-curl:$PATH" WSTACK_CACHE_DIR=rel bash "$render" "$fixture" "$work_dir/relative.svg" >/dev/null 2>&1) || relative_exit=$?
assert "a relative cache folder works" '[ "$relative_exit" -eq 0 ] && cmp -s "$work_dir/out.svg" "$work_dir/relative.svg"'

# Without a usable cache, the browser downloads the bundle from the CDN. These two cases need the network, so they run
# only with WSTACK_TEST_NETWORK=1.
if [ "${WSTACK_TEST_NETWORK:-0}" = 1 ]; then
  sha_exit=0
  sha_output="$(PATH="$work_dir/bad-curl:$PATH" WSTACK_CACHE_DIR="$work_dir/sha-cache" bash "$render" "$fixture" "$work_dir/sha.svg" 2>&1)" || sha_exit=$?
  assert "a download that misses the sha256 is not kept, and the CDN renders ($sha_output)" \
    '[ "$sha_exit" -eq 0 ] && [[ "$sha_output" == *"does not match its sha256"* && "$sha_output" == *"from the CDN"* ]] && [ -z "$(ls -A "$work_dir/sha-cache")" ]'
  readonly_exit=0
  readonly_output="$(WSTACK_CACHE_DIR=/dev/null/cache bash "$render" "$fixture" "$work_dir/readonly.svg" 2>&1)" || readonly_exit=$?
  assert "a cache folder that cannot exist: a warning, and the CDN renders ($readonly_output)" \
    '[ "$readonly_exit" -eq 0 ] && [[ "$readonly_output" == *"cannot create /dev/null/cache"* ]] && [ -s "$work_dir/readonly.svg" ]'
else
  echo "note: the two CDN cases run only with WSTACK_TEST_NETWORK=1"
fi

# unreachable bundle URL: exit 2 with a cause
net_exit=0
net_output="$(WSTACK_EXCALIDRAW_BUNDLE_URL="http://127.0.0.1:1/none.js" bash "$render" "$fixture" "$work_dir/net.svg" 2>&1)" || net_exit=$?
assert "unreachable bundle exits 2" '[ "$net_exit" -eq 2 ]'
assert "unreachable bundle names a cause" '[[ "$net_output" == *"render-excalidraw: render failed"* ]]'
finish
