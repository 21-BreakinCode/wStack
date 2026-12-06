#!/usr/bin/env bash
# Usage: diagram-preview.sh <diagram.html> <out.png> [width=1280]
# Screenshots the full diagram page to a PNG, served by a local server and drawn by playwright-cli.
# Prints the PNG path. Exit 0 written, 2 bad input, browser failure, or an empty PNG.
set -euo pipefail

page="${1:-}" out="${2:-}" width="${3:-1280}"
[ -n "$page" ] && [ -n "$out" ] || { echo "usage: diagram-preview.sh <diagram.html> <out.png> [width=1280]" >&2; exit 2; }
[[ "$width" =~ ^[0-9]+$ ]] || { echo "diagram-preview: bad width: $width" >&2; exit 2; }
[[ "$out" == *.png ]] || { echo "diagram-preview: the output must end in .png: $out" >&2; exit 2; }
out_dir="$(cd "$(dirname "$out")" && pwd)" || { echo "diagram-preview: no folder for $out" >&2; exit 2; }  # handled: names the missing folder
out="$out_dir/$(basename "$out")"
[ ! -f "$page" ] || page="$(cd "$(dirname "$page")" && pwd)/$(basename "$page")"

script_dir="${BASH_SOURCE[0]:-$0}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]:-$0}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
source "$script_dir/lib/browser_page.sh"
rm -f "$out"
browser_open "$page" diagram-preview
browser_do diagram-preview resize "$width" 800 >/dev/null
browser_do diagram-preview screenshot --full-page --filename="$out" >/dev/null
[ -s "$out" ] || { echo "diagram-preview: the screenshot is empty or missing: $out" >&2; exit 2; }
echo "$out"
