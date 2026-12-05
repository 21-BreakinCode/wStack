#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
script="$repo_root/scripts/phone-link.sh"
serve_link="$repo_root/scripts/lib/serve_link.py"
page_cli="$repo_root/scripts/page/page.mjs"

work_dir="$(mktemp -d)"
server_pid=""
stop_server() {
  [ -z "$server_pid" ] || kill "$server_pid" 2>/dev/null || true
  rm -rf "$work_dir"
}
trap stop_server EXIT
export HOME="$work_dir/home"
serve_home="$HOME/.wstack/serve"
fake_cli="$work_dir/page.mjs"
touch "$fake_cli"
export WSTACK_PAGE_CLI="$fake_cli"
now_ms="$(date +%s)000"

run_link() {  # sets out and rc
  rc=0
  out="$(bash "$script" "$@" 2>&1)" || rc=$?
}

# No page at all
run_link
assert "no page under ~/.wstack/pages exits 2" '[ "$rc" -eq 2 ] && [[ "$out" == *"no page found"* ]]'

mkdir -p "$HOME/.wstack/pages/2026-11-30-old-task" "$HOME/.wstack/pages/2026-12-01-new-task"
echo '<p>old</p>' >"$HOME/.wstack/pages/2026-11-30-old-task/spec.html"
echo '<p>new</p>' >"$HOME/.wstack/pages/2026-12-01-new-task/review.html"
touch -t 202611300900 "$HOME/.wstack/pages/2026-11-30-old-task/spec.html"
new_copy="$serve_home/pages/wstack-2026-12-01-new-task-review.html"

# No serve.json: exit 3 with the copy and the start command
run_link
assert "no serve.json exits 3" '[ "$rc" -eq 3 ]'
assert "phone-link makes the serve home and its pages folder private to the user" '[ "$(stat -f %Lp "$serve_home")" = 700 ] && [ "$(stat -f %Lp "$serve_home/pages")" = 700 ]'
assert "no argument picks the newest page and copies it as wstack-<task_id>-<file>" '[ "$(cat "$new_copy")" = "<p>new</p>" ] && [ ! -e "$serve_home/pages/wstack-2026-11-30-old-task-spec.html" ]'
assert "exit 3 prints the copied path" '[[ "$out" == *"copied: $new_copy"* ]]'
assert "exit 3 prints the start command on port 8765 with the wStack secret file" '[[ "$out" == *"node \"$fake_cli\" serve --tailscale --port 8765 --secret-file \"$HOME/.wstack/am-serve-secret\""* ]]'
assert "exit 3 names Tailscale on the Mac and the phone" '[[ "$out" == *"Tailscale must be running on the Mac and on the phone."* ]]'

echo '<p>new 2</p>' >"$HOME/.wstack/pages/2026-12-01-new-task/review.html"
run_link "$HOME/.wstack/pages/2026-11-30-old-task/spec.html"
assert "a named page is copied" '[ "$rc" -eq 3 ] && [ -f "$serve_home/pages/wstack-2026-11-30-old-task-spec.html" ]'
run_link "$HOME/.wstack/pages/2026-12-01-new-task/review.html"
assert "a new copy overwrites the older copy" '[ "$rc" -eq 3 ] && [ "$(cat "$new_copy")" = "<p>new 2</p>" ]'

# Dead pid
sh -c 'exit 0' &
dead_pid=$!
wait "$dead_pid" || true
printf '{"pid":%s,"port":45678,"secret":"%s","startedAt":%s}\n' "$dead_pid" "$(printf 'a%.0s' $(seq 64))" "$now_ms" >"$serve_home/serve.json"
run_link
assert "a dead server pid exits 3" '[ "$rc" -eq 3 ] && [[ "$out" == *"No live page server"* ]]'

# Live pid: the test shell itself
secret="$(printf 'b%.0s' $(seq 64))"
printf '{"pid":%s,"port":45678,"secret":"%s","startedAt":%s}\n' "$$" "$secret" "$now_ms" >"$serve_home/serve.json"
run_link
token_pattern='[A-Za-z0-9_-]{22}'
assert "a live server without --tailscale exits 3, since a phone cannot open 127.0.0.1" '[ "$rc" -eq 3 ] && [[ "$out" == *"runs without --tailscale"* ]] && [[ "$out" == *"serve --tailscale"* ]] && [[ "$out" != *"link:"* ]]'
printf '{"pid":%s,"port":45678,"secret":"%s","startedAt":%s,"baseUrl":"http://100.64.0.1:45678"}\n' "$$" "$secret" "$now_ms" >"$serve_home/serve.json"
run_link
assert "a live server with baseUrl links on that origin" '[ "$rc" -eq 0 ] && [[ "$out" =~ ^link:\ http://100\.64\.0\.1:45678/p/${token_pattern}/wstack-2026-12-01-new-task-review\.html$ ]]'
WSTACK_SERVE_HOME="$work_dir/other-home" run_link
assert "WSTACK_SERVE_HOME moves the copy and the serve.json lookup" '[ "$rc" -eq 3 ] && [ -f "$work_dir/other-home/pages/wstack-2026-12-01-new-task-review.html" ]'
printf '{"pid":%s,"port":45678,"secret":"\\ud800","startedAt":%s}\n' "$$" "$now_ms" >"$serve_home/serve.json"
run_link
assert "an odd serve.json secret exits 2, not the no-server 3" '[ "$rc" -eq 2 ]'
printf '{"pid":%s,"port":45678,"secret":"%s","startedAt":1000}\n' "$$" "$secret" >"$serve_home/serve.json"
run_link
assert "a serve.json from before the boot exits 3" '[ "$rc" -eq 3 ]'

# Usage errors
run_link a.html b.html
assert "two arguments exit 2" '[ "$rc" -eq 2 ] && [[ "$out" == *"usage:"* ]]'
run_link "$work_dir/none.html"
assert "a missing page exits 2" '[ "$rc" -eq 2 ] && [[ "$out" == *"page not found"* ]]'
echo 'text' >"$work_dir/notes.md"
run_link "$work_dir/notes.md"
assert "a page that is not HTML exits 2" '[ "$rc" -eq 2 ]'
rm -f "$serve_home/serve.json"
rc=0
out="$(WSTACK_PAGE_CLI="$work_dir/missing.mjs" bash "$script" 2>&1)" || rc=$?
assert "no live server and a missing page CLI exit 2" '[ "$rc" -eq 2 ] && [[ "$out" == *"page CLI not found"* ]]'

# Drift check: the link of serve_link.py opens the page on the real page server.
if command -v node >/dev/null 2>&1 && command -v curl >/dev/null 2>&1; then
  export WSTACK_SERVE_HOME="$work_dir/serve-real"
  node "$page_cli" serve --port 0 >"$work_dir/serve.log" 2>&1 &
  server_pid=$!
  for _ in $(seq 50); do
    [ -s "$WSTACK_SERVE_HOME/serve.json" ] && break
    sleep 0.2
  done
  drift_page="drift page (1)!.html"
  printf '# Drift\n\n## Goal\n\nShort text.\n' >"$work_dir/drift.md"
  node "$page_cli" render "$work_dir/drift.md" -o "$WSTACK_SERVE_HOME/pages/$drift_page" >/dev/null 2>&1 || true
  ours="$(python3 "$serve_link" "$WSTACK_SERVE_HOME/serve.json" "$drift_page" || true)"
  served="$(curl -s "$ours" || true)"
  assert "the page server makes its home and pages folder private to the user" '[ "$(stat -f %Lp "$WSTACK_SERVE_HOME")" = 700 ] && [ "$(stat -f %Lp "$WSTACK_SERVE_HOME/pages")" = 700 ]'
  assert "drift: serve_link.py makes a link" '[[ "$ours" == http://127.0.0.1:* ]]'
  assert "drift: the page server serves the page at that link" '[[ "$served" == *"<title>Drift</title>"* ]]'
  kill "$server_pid" 2>/dev/null || true
  wait "$server_pid" 2>/dev/null || true
  server_pid=""
else
  echo "SKIP drift check: node or curl not found"
fi
finish
