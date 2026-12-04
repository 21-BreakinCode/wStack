#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/_assert.sh"
script="$here/../scripts/page-url.sh"

assert "plain path gives a file URL" '[ "$(bash "$script" /Users/me/.wstack/pages/t/task.html)" = "file:///Users/me/.wstack/pages/t/task.html" ]'
assert "anchor argument is appended" '[ "$(bash "$script" /Users/me/p/task.html design)" = "file:///Users/me/p/task.html#design" ]'
assert "anchor argument with a leading # is appended once" '[ "$(bash "$script" /Users/me/p/task.html "#design")" = "file:///Users/me/p/task.html#design" ]'
assert "anchor inside the path is kept" '[ "$(bash "$script" "/Users/me/p/task.html#develop-details")" = "file:///Users/me/p/task.html#develop-details" ]'
assert "space and non-ASCII are percent-encoded" '[ "$(bash "$script" "/Users/me/My Pages/頁.html")" = "file:///Users/me/My%20Pages/%E9%A0%81.html" ]'
assert "a relative path is made absolute" '[ "$(cd /tmp && bash "$script" a.html)" = "file:///tmp/a.html" ]'
assert "no argument exits 2" '! bash "$script" 2>/dev/null; [ "$(bash "$script" >/dev/null 2>&1; echo $?)" = 2 ]'
finish
