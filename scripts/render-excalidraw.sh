#!/usr/bin/env bash
# Usage: render-excalidraw.sh <scene.excalidraw> <out.svg>
# Renders the scene to SVG with @excalidraw/utils 0.1.8 from the jsDelivr CDN (decision S3).
# Exit 0 rendered, 1 input is not valid JSON or has no "elements" array, 2 render or network failed.
# Needs playwright-cli on PATH (Node 26 first). The page is about:blank, so no server is needed.
# The bundle (about 20 MB) downloads once into $WSTACK_CACHE_DIR, else ~/.wstack/cache, and must match its sha256.
# The browser then gets it from that file, so a render needs no network. Each render downloaded it before.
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
if [ "$bundle_url" = "$pinned_url" ]; then
  cache_dir="${WSTACK_CACHE_DIR:-$HOME/.wstack/cache}"
  bundle_file="$cache_dir/excalidraw-utils-0.1.8.js"
  if [ -f "$bundle_file" ]; then  # checked on each render (about 50 ms), so a damaged file downloads again
    cached_sha="$(shasum -a 256 "$bundle_file")" || cached_sha=""  # handled: an unreadable file counts as damaged
    if [ "${cached_sha%% *}" != "$pinned_sha256" ]; then
      echo "render-excalidraw: the cached bundle does not match its sha256, so it downloads again: $bundle_file" >&2
      rm -f "$bundle_file"
    fi
  fi
  if [ ! -f "$bundle_file" ]; then
    mkdir -p "$cache_dir" || { echo "render-excalidraw: cannot create $cache_dir" >&2; exit 2; }
    download="$(mktemp "$bundle_file.XXXXXX")" || { echo "render-excalidraw: cannot write in $cache_dir" >&2; exit 2; }
    if ! curl_error="$(curl -fsSL --max-time 300 -o "$download" "$pinned_url" 2>&1)"; then
      rm -f "$download"; echo "render-excalidraw: bundle download failed: $curl_error" >&2; exit 2
    fi
    download_sha="$(shasum -a 256 "$download")"
    if [ "${download_sha%% *}" != "$pinned_sha256" ]; then
      rm -f "$download"; echo "render-excalidraw: the downloaded bundle does not match its sha256 (${download_sha%% *})" >&2; exit 2
    fi
    mv -f "$download" "$bundle_file"  # a rename, so a render at the same time reads a whole file
  fi
  bundle_file_js="$(jq -Rn --arg path "$bundle_file" '$path')"
  route_code="await page.route('$pinned_url', (route) => route.fulfill({ path: $bundle_file_js, contentType: 'text/javascript', headers: { 'Access-Control-Allow-Origin': '*' } }));"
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
