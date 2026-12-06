#!/usr/bin/env bash
# Usage: probe-page.sh <page.html>
# Probes a rendered page in playwright-cli and prints one line per finding:
#   backtick: "<text>"                  a raw backtick in the rendered text outside pre, code, script, and style
#   dark: contrast <ratio> at <tag>: "<text>"  text under 3:1 contrast with its background with the dark color scheme
#   overflow: <width> px: scrollWidth <n>  horizontal overflow at 1366 and at 375 px
# Exit 0 no finding, 1 findings, 2 bad input or browser failure.
set -euo pipefail

page="${1:-}"
[ "$#" -eq 1 ] || { echo "usage: probe-page.sh <page.html>" >&2; exit 2; }
[ ! -f "$page" ] || page="$(cd "$(dirname "$page")" && pwd)/$(basename "$page")"
script_dir="${BASH_SOURCE[0]:-$0}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]:-$0}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
source "$script_dir/lib/browser_page.sh"
browser_open "$page" probe-page

# Each eval returns a JSON array of finding lines; --raw prints it as JSON.
backtick_js='() => {
  const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  const lines = [];
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    if (!node.nodeValue.includes("`") || node.parentElement.closest("pre, code, script, style")) continue;
    lines.push("backtick: " + JSON.stringify(node.nodeValue.trim().slice(0, 80)));
  }
  return lines;
}'
# shortcut: alpha is ignored and the canvas is white unless the page declares a dark color-scheme; upgrade if a page blends colors.
dark_js='() => {
  const rgb = (text) => (text.match(/[\d.]+/g) || []).map(Number);
  const opaque = (text) => text !== "transparent" && !(rgb(text).length === 4 && rgb(text)[3] === 0);
  const luminance = ([r, g, b]) => [r, g, b].map((c) => { c /= 255; return c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4; })
    .reduce((sum, c, i) => sum + c * [0.2126, 0.7152, 0.0722][i], 0);
  const canvas = getComputedStyle(document.documentElement).colorScheme.includes("dark") ? "rgb(18, 18, 18)" : "rgb(255, 255, 255)";
  const background = (element) => {
    for (let e = element; e; e = e.parentElement) { const bg = getComputedStyle(e).backgroundColor; if (opaque(bg)) return bg; }
    return canvas;
  };
  const lines = [];
  for (const element of document.body.querySelectorAll("*")) {
    const own = [...element.childNodes].filter((n) => n.nodeType === 3).map((n) => n.nodeValue).join("").trim();
    if (!own || element.closest("script, style") || !element.getClientRects().length) continue;
    const [a, b] = [luminance(rgb(getComputedStyle(element).color)), luminance(rgb(background(element)))];
    const ratio = (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
    if (ratio < 3) lines.push("dark: contrast " + ratio.toFixed(2) + " at " + element.tagName.toLowerCase() + ": " + JSON.stringify(own.slice(0, 60)));
  }
  return lines;
}'

findings="$(browser_do probe-page --raw eval "$backtick_js" | jq -r '.[]')"
for width in 1366 375; do
  browser_do probe-page resize "$width" 800 >/dev/null
  scroll_width="$(browser_do probe-page --raw eval "() => document.documentElement.scrollWidth")"
  [[ "$scroll_width" =~ ^[0-9]+$ ]] || { echo "probe-page: unexpected eval output: $scroll_width" >&2; exit 2; }
  [ "$scroll_width" -le "$width" ] || findings+=$'\n'"overflow: $width px: scrollWidth $scroll_width"
done
browser_do probe-page set-color-scheme dark >/dev/null
findings+=$'\n'"$(browser_do probe-page --raw eval "$dark_js" | jq -r '.[]')"

findings="$(printf '%s\n' "$findings" | sed '/^$/d')"
[ -n "$findings" ] || exit 0  # expected: no finding is a clean page
printf '%s\n' "$findings"
exit 1
