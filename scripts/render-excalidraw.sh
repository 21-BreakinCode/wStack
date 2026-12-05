#!/usr/bin/env bash
# Usage: render-excalidraw.sh <scene.excalidraw> <out.svg>
# Renders the scene to SVG with @excalidraw/utils 0.1.8 from the jsDelivr CDN (decision S3).
# Exit 0 rendered, 1 input is not valid JSON or has no "elements" array, 2 render or network failed.
# Needs playwright-cli on PATH (Node 26 first). The page is about:blank, so no server is needed.
# The bundle (about 20 MB) downloads once into $WSTACK_CACHE_DIR, else ~/.wstack/cache, and must match its sha256.
# The browser then gets it from that file, so a render needs no network. Each render downloaded it before.
# Without a usable cache, a warning names why, and the browser downloads it from the CDN.
# WSTACK_EXCALIDRAW_BUNDLE_URL overrides the bundle URL, with no cache. Tests use it to simulate a network failure.
set -euo pipefail

scene_file="${1:-}" svg_file="${2:-}"
[ -f "$scene_file" ] && [ -n "$svg_file" ] || { echo "render-excalidraw: usage: render-excalidraw.sh <scene.excalidraw> <out.svg>" >&2; exit 1; }

svg_file="$(cd "$(dirname "$svg_file")" && pwd)/$(basename "$svg_file")"
scene_json="$(jq -c . "$scene_file")" || { echo "render-excalidraw: not valid JSON: $scene_file" >&2; exit 1; }
[ "$(jq -r '.elements | type' <<<"$scene_json")" = "array" ] || { echo "render-excalidraw: no elements array: $scene_file" >&2; exit 1; }
command -v playwright-cli >/dev/null 2>&1 || { echo "render-excalidraw: playwright-cli not found. install: npm i -g @playwright/cli@0.1.24" >&2; exit 2; }  # handled: prints the install hint and exits 2

pinned_url="https://cdn.jsdelivr.net/npm/@excalidraw/utils@0.1.8/dist/prod/index.js"
pinned_sha256="d859cee50c6148ba53192da5454d48d8370ced75449a678b6baefc293c29fe6e"
bundle_url="${WSTACK_EXCALIDRAW_BUNDLE_URL:-$pinned_url}"
route_code=""  # with the cached bundle, the page gets the URL from the file
bundle_sha() { local sum; sum="$(shasum -a 256 "$1")" && printf '%s' "${sum%% *}"; }  # <file>
# cache_bundle makes sure that $bundle_file holds the pinned bundle. It checks the file on each render (about 50 ms).
# A damaged file is replaced by a rename, never removed first, so a render at the same time always reads a whole file.
# When a step cannot run, it prints why and returns 1, and the browser downloads the bundle from the CDN as before.
cache_bundle() {
  local download curl_error download_sha
  command -v shasum >/dev/null 2>&1 || { echo "render-excalidraw: warning: shasum not found, so no cached bundle" >&2; return 1; }  # handled: the warning names it, and the CDN renders
  if [ -f "$bundle_file" ]; then
    [ "$(bundle_sha "$bundle_file" || true)" != "$pinned_sha256" ] || return 0  # expected: an unreadable file counts as damaged
    echo "render-excalidraw: warning: the cached bundle does not match its sha256, so it downloads again: $bundle_file" >&2
  fi
  mkdir -p "$cache_dir" 2>/dev/null || { echo "render-excalidraw: warning: cannot create $cache_dir" >&2; return 1; }  # handled: the warning names it, and the CDN renders
  download="$(mktemp "$bundle_file.XXXXXX" 2>/dev/null)" || { echo "render-excalidraw: warning: cannot write in $cache_dir" >&2; return 1; }  # handled: the warning names it, and the CDN renders
  if ! curl_error="$(curl -fsSL --max-time 300 -o "$download" "$pinned_url" 2>&1)"; then
    rm -f "$download"; echo "render-excalidraw: warning: bundle download failed: $curl_error" >&2; return 1
  fi
  download_sha="$(bundle_sha "$download" || true)"  # handled: an empty sum fails the match below
  if [ "$download_sha" != "$pinned_sha256" ]; then
    rm -f "$download"; echo "render-excalidraw: warning: the downloaded bundle does not match its sha256 ($download_sha)" >&2; return 1
  fi
  mv -f "$download" "$bundle_file" || { rm -f "$download"; echo "render-excalidraw: warning: cannot move the bundle into $cache_dir" >&2; return 1; }
}
if [ "$bundle_url" = "$pinned_url" ]; then
  cache_dir="${WSTACK_CACHE_DIR:-$HOME/.wstack/cache}"
  case "$cache_dir" in /*) ;; *) cache_dir="$PWD/$cache_dir" ;; esac  # the script changes folder below
  bundle_file="$cache_dir/excalidraw-utils-0.1.8.js"
  if cache_bundle; then
    bundle_file_js="$(jq -Rn --arg path "$bundle_file" '$path')"
    route_code="await page.route('$pinned_url', (route) => route.fulfill({ path: $bundle_file_js, contentType: 'text/javascript', headers: { 'Access-Control-Allow-Origin': '*' } }));"
  else
    echo "render-excalidraw: warning: the browser downloads the bundle from the CDN" >&2
  fi
fi
session="wstack-excalidraw-$$"
# playwright-cli writes .playwright-cli/page-*.yml into its working folder. Run it in a throwaway folder.
scratch_dir="$(mktemp -d)"
cd "$scratch_dir"
trap 'playwright-cli -s "$session" close >/dev/null 2>&1 || true; rm -rf "$scratch_dir"' EXIT  # expected: the session may be closed already

code="async (page) => {
  $route_code
  await page.addScriptTag({ type: 'module', content: \"import('$bundle_url').then((U) => { window.__U = U; window.__ready = 'ok'; }).catch((e) => { window.__ready = 'failed: ' + e; });\" });
  await page.waitForFunction(() => window.__ready !== undefined, null, { timeout: 60000 });
  return await page.evaluate(async (scene) => {
    if (window.__ready !== 'ok') throw new Error('bundle import ' + window.__ready);
    const svg = await window.__U.exportScene({ type: 'svg', data: { elements: scene.elements, appState: scene.appState, files: scene.files } });
    return svg.outerHTML;
  }, $scene_json);
}"

browser_output="$(playwright-cli -s "$session" open about:blank 2>&1)" || { echo "render-excalidraw: could not open the browser: $browser_output" >&2; exit 2; }
raw_output="$(playwright-cli -s "$session" --raw run-code "$code" 2>&1)" || { echo "render-excalidraw: render failed: $raw_output" >&2; exit 2; }
svg="$(jq -r 'if type == "string" then . else empty end' <<<"$raw_output" 2>/dev/null)" || svg=""  # expected: the case below prints the raw output
case "$svg" in
  "<svg"*) printf '%s\n' "$svg" > "$svg_file" ;;
  *) echo "render-excalidraw: render failed: $raw_output" >&2; exit 2 ;;
esac
