#!/usr/bin/env bash
# Usage: phone-link.sh [page.html]
# Copies a wStack page into the answer-me-with-html pages folder as wstack-<task_id>-<page file name> and prints its phone link.
# With no page, it takes the newest *.html under $HOME/.wstack/pages/*/. <task_id> is the name of the folder that holds the page.
# The link comes from a live `am serve` (its serve.json in ${AM_HOME:-$HOME/.answer-me-with-html}). The script never starts the server.
# Exit 0 link printed, 2 usage error, missing page, or am.mjs not found, 3 no live server (prints the start command).
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
fail() { echo "phone-link: $1" >&2; exit 2; }
serve_port=8765
secret_file="$HOME/.wstack/am-serve-secret"

[ "$#" -le 1 ] || fail "usage: phone-link.sh [page.html]"
page="${1:-}"
if [ -z "$page" ]; then
  # shortcut: ls -t breaks on file names with a newline; wStack page names have none.
  page="$(ls -t "$HOME"/.wstack/pages/*/*.html 2>/dev/null | head -n 1 || true)"
  [ -n "$page" ] || fail "no page found under $HOME/.wstack/pages/*/"
fi
case "$page" in *.html) ;; *) fail "not an HTML page: $page" ;; esac
[ -f "$page" ] || fail "page not found: $page"

page_dir="$(cd "$(dirname "$page")" && pwd)"
task_id="$(basename "$page_dir")"
am_home="${AM_HOME:-$HOME/.answer-me-with-html}"
copy_name="wstack-$task_id-$(basename "$page")"
mkdir -p "$am_home/pages"
cp "$page" "$am_home/pages/$copy_name"

link_status=0
link="$(python3 "$script_dir/lib/serve_link.py" "$am_home/serve.json" "$copy_name")" || link_status=$?
case "$link_status" in
  0) echo "link: $link"; exit 0 ;;
  1) ;;
  *) fail "cannot make a link for $copy_name" ;;
esac

source "$script_dir/lib/am_path.sh"
find_amjs
echo "copied: $am_home/pages/$copy_name"
echo "No live am serve. Start it on the Mac, then run phone-link again:"
echo "node \"$amjs\" serve --tailscale --port $serve_port --secret-file \"$secret_file\""
echo "Tailscale must be running on the Mac and on the phone."
exit 3
