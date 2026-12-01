#!/usr/bin/env bash
# Usage: render-page.sh <draft.md> <out.html> [--theme-file <theme.json>]
# Renders a draft with answer-me-with-html (template doc) in the Gate theme unless --theme-file is given, then checks the page at 375 px.
# Exit 0 rendered and fits, 1 too wide (width on stdout), 2 am.mjs not found, render failed, a missing draft or theme file, or an unknown third argument.
# WSTACK_AMJS (or EVAL_WSTACK_AMJS, the only name an eval case can set) overrides the am.mjs path.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
fail() { echo "render-page: $1" >&2; exit 2; }

draft="${1:-}" out_html="${2:-}" theme_file="$script_dir/../themes/gate.json"
[ -f "$draft" ] && [ -n "$out_html" ] || fail "usage: render-page.sh <draft.md> <out.html> [--theme-file <theme.json>]"
if [ "${3:-}" = "--theme-file" ]; then
  theme_file="${4:-}"
elif [ "$#" -gt 2 ]; then
  fail "unknown argument: $3"
fi
[ -f "$theme_file" ] || fail "theme file not found: $theme_file"

source "$script_dir/lib/am_path.sh"
find_amjs

theme_args=()
if [ -n "$theme_file" ]; then
  theme_home="$(mktemp -d)"
  trap 'rm -rf "$theme_home"' EXIT
  mkdir -p "$theme_home/themes"
  cp "$theme_file" "$theme_home/themes/"
  theme_name="$(basename "$theme_file" .json)"
  theme_args=(--theme "$theme_name")
  export AM_HOME="$theme_home"
fi

node "$amjs" render "$draft" -o "$out_html" --no-open --template doc ${theme_args[@]+"${theme_args[@]}"} >&2 || fail "render failed: fix the draft errors above. With no draft error, reinstall: $am_install_hint"
[ -s "$out_html" ] || fail "render produced no page: $out_html"

bash "$script_dir/check-page-width.sh" "$out_html" 375
