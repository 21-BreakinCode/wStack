#!/usr/bin/env bash
# Usage: page-url.sh <page path> [<anchor>]
# Prints a file:// URL for a local page: the absolute path, percent-encoded,
# then "#<anchor>" when one is given. A "#anchor" at the end of the path also counts.
# Terminals such as Herdr open a file:// link on Cmd-click, but not a plain path with "#anchor".
# Exit 0 printed, 2 bad call.
set -euo pipefail

[ "$#" -ge 1 ] && [ "$#" -le 2 ] && [ -n "$1" ] || { echo "usage: page-url.sh <page path> [<anchor>]" >&2; exit 2; }

page_path="$1"
anchor="${2:-}"
case "$page_path" in
  *'#'*) [ -z "$anchor" ] && anchor="${page_path#*#}"; page_path="${page_path%%#*}" ;;
esac
case "$page_path" in
  /*) ;;
  *) page_path="$PWD/$page_path" ;;
esac
anchor="${anchor#\#}"

python3 -c '
import sys, urllib.parse
path, anchor = sys.argv[1], sys.argv[2]
url = "file://" + urllib.parse.quote(path, safe="/-._~")
if anchor:
    url += "#" + urllib.parse.quote(anchor, safe="-._~")
print(url)
' "$page_path" "$anchor"
