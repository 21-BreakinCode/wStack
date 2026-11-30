#!/usr/bin/env bash
# decision-ask.sh and decision_server.py: the page shows the options, and the first valid answer lands in the file.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export WSTACK_NO_OPEN=1
page="$work_dir/decision 1.html"
printf '<html><body><h1>Which path?</h1><pre>a -> b</pre></body></html>' >"$page"
answer="$work_dir/decision 1.answer"

url="$(bash "$repo_root/scripts/decision-ask.sh" "$page" "$answer" "Path A <fast>" "Path B")"
assert "prints a local URL" '[[ "$url" == http://127.0.0.1:*/ ]]'
body="$(curl -s "$url")"
assert "page keeps its content" '[[ "$body" == *"<h1>Which path?</h1>"* ]]'
assert "page has escaped option buttons" '[[ "$body" == *"value=\"Path A &lt;fast&gt;\""* && "$body" == *"value=\"Path B\""* ]]'
assert "form sits before </body>" '[[ "$body" == *"</form></body>"* ]]'
assert "unknown option is refused" '[ "$(curl -s -o /dev/null -w "%{http_code}" -d "answer=Path C" "${url}answer")" = 400 ] && [ ! -e "$answer" ]'
assert "empty other is refused" '[ "$(curl -s -o /dev/null -w "%{http_code}" -d "answer=other&other=++" "${url}answer")" = 400 ]'
assert "valid answer is accepted" '[ "$(curl -s -o /dev/null -w "%{http_code}" --data-urlencode "answer=Path A <fast>" "${url}answer")" = 200 ]'
assert "answer file holds the option" '[ "$(cat "$answer")" = "Path A <fast>" ]'
sleep 1
assert "server stops after the answer" '! curl -s -m 2 -o /dev/null "$url"'
assert "pause-wait sees the answer" 'bash "$repo_root/scripts/pause-wait.sh" 2 "$answer"'

answer2="$work_dir/decision 2.answer"
url="$(bash "$repo_root/scripts/decision-ask.sh" "$page" "$answer2" "Yes" "No")"
curl -s -o /dev/null -d "answer=other&other=Yes%2C+but+keep+the+old+path" "${url}answer"
assert "other answer is recorded" '[ "$(cat "$answer2")" = "other: Yes, but keep the old path" ]'

rc=0; bash "$repo_root/scripts/decision-ask.sh" "$page" "$answer" 2>/dev/null || rc=$?
assert "no option is a bad call" '[ "$rc" = 2 ]'
rc=0; bash "$repo_root/scripts/decision-ask.sh" "$page" "$work_dir/x.answer" other 2>/dev/null || rc=$?
assert "the option name other is refused" '[ "$rc" = 1 ]'
finish
