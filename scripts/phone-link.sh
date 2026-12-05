#!/usr/bin/env bash
# Usage: phone-link.sh [page.html]
# Copies a wStack page into the pages folder of the page server as wstack-<task_id>-<page file name> and prints its phone link.
# With no page, it takes the newest *.html under $HOME/.wstack/pages/*/. <task_id> is the name of the folder that holds the page.
# The server home is ${WSTACK_SERVE_HOME:-$HOME/.wstack/serve}: the copy goes to <home>/pages/, and the link comes from <home>/serve.json
# of a live `page.mjs serve`. The script never starts the server.
# Exit 0 link printed, 2 usage error, missing page, or no page CLI, 3 no live server or a server without --tailscale (prints the start command).
set -euo pipefail

script_dir="${BASH_SOURCE[0]:-$0}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]:-$0}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
fail() { echo "phone-link: $1" >&2; exit 2; }
serve_port=8765
secret_file="$HOME/.wstack/am-serve-secret"

[ "$#" -le 1 ] || fail "usage: phone-link.sh [page.html]"
page="${1:-}"
if [ -z "$page" ]; then
  # shortcut: ls -t breaks on file names with a newline; wStack page names have none.
  page="$(ls -t "$HOME"/.wstack/pages/*/*.html 2>/dev/null | head -n 1 || true)"  # expected: no page is reported on the next line
  [ -n "$page" ] || fail "no page found under $HOME/.wstack/pages/*/"
fi
case "$page" in *.html) ;; *) fail "not an HTML page: $page" ;; esac
[ -f "$page" ] || fail "page not found: $page"

page_dir="$(cd "$(dirname "$page")" && pwd)"
task_id="$(basename "$page_dir")"
serve_home="${WSTACK_SERVE_HOME:-$HOME/.wstack/serve}"
copy_name="wstack-$task_id-$(basename "$page")"
(umask 077; mkdir -p "$serve_home/pages")  # private to the user: the pages can hold private code
cp "$page" "$serve_home/pages/$copy_name"

link_status=0
link="$(python3 "$script_dir/lib/serve_link.py" "$serve_home/serve.json" "$copy_name")" || link_status=$?
case "$link_status" in
  0) case "$link" in
       http://127.0.0.1:*) start_hint="The page server runs without --tailscale, so a phone cannot open its link. Stop it, then start it with:" ;;
       *) echo "link: $link"; exit 0 ;;
     esac ;;
  1) start_hint="No live page server. Start it on the Mac, then run phone-link again:" ;;
  *) fail "cannot make a link for $copy_name" ;;
esac

source "$script_dir/lib/page_cli.sh"
find_page_cli
echo "copied: $serve_home/pages/$copy_name"
echo "$start_hint"
echo "node \"$page_cli\" serve --tailscale --port $serve_port --secret-file \"$secret_file\""
echo "Tailscale must be running on the Mac and on the phone."
exit 3
