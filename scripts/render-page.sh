#!/usr/bin/env bash
# Usage: render-page.sh <draft.md> <out.html> [--theme-file <theme.json>]
# Renders a draft with the wStack page CLI (scripts/page/page.mjs, template doc) in the Night Shift theme unless --theme-file is given, then checks the page at 375 px.
# Night Shift is <AM_HOME or ~/.answer-me-with-html>/themes/cr-nightshift.json when that file exists, else the bundled copy themes/night-shift.json.
# Exit 0 rendered and fits, 1 too wide (width on stdout), 2 node or the page CLI not found, render failed, a missing draft or theme file, or an unknown third argument.
# WSTACK_PAGE_CLI overrides the page CLI path, for tests.
set -euo pipefail

script_dir="${BASH_SOURCE[0]:-$0}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]:-$0}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
fail() { echo "render-page: $1" >&2; exit 2; }

am_theme_file="${AM_HOME:-$HOME/.answer-me-with-html}/themes/cr-nightshift.json"  # the user's live copy, when answer-me-with-html is installed
draft="${1:-}" out_html="${2:-}" theme_file="$script_dir/../themes/night-shift.json"
[ ! -f "$am_theme_file" ] || theme_file="$am_theme_file"
[ -f "$draft" ] && [ -n "$out_html" ] || fail "usage: render-page.sh <draft.md> <out.html> [--theme-file <theme.json>]"
if [ "${3:-}" = "--theme-file" ]; then
  theme_file="${4:-}"
elif [ "$#" -gt 2 ]; then
  fail "unknown argument: $3"
fi
[ -f "$theme_file" ] || fail "theme file not found: $theme_file"

source "$script_dir/lib/page_cli.sh"
find_page_cli

node "$page_cli" render "$draft" -o "$out_html" --template doc --theme-file "$theme_file" >&2 || fail "render failed: read the errors above"
[ -s "$out_html" ] || fail "render produced no page: $out_html"

bash "$script_dir/check-page-width.sh" "$out_html" 375
