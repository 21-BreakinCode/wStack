#!/usr/bin/env bash
# inbox-post.sh and inbox-read.sh against a fake plannotator that logs each call and answers from canned JSON.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
post="$repo_root/scripts/inbox-post.sh"
read_script="$repo_root/scripts/inbox-read.sh"

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"
mkdir -p "$HOME"

# The pid keeps the /tmp/wstack-evidence/<task_id> folder of this run apart from a suite running beside it.
task_id="2026-12-06-inbox-demo-$$"
task_root="$work_dir/Tasks/$task_id"
task_dir="$task_root/work"
mkdir -p "$task_dir" "$work_dir/repo"
cat >"$task_dir/spec.md" <<EOF
---
task_id: $task_id
work_type: code
status: awaiting-approval
workspace_cwd: $work_dir/repo
task_branch: wstack/inbox-demo
---

## Goal

The demo task does one thing.
EOF
page="$work_dir/task.html"
printf '<html><body>page</body></html>\n' >"$page"

# The fake: logs "<action>" and the request JSON, then prints the canned answer for the action.
fake="$work_dir/plannotator"
log="$work_dir/calls.log"
cat >"$fake" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
action="$3"
request="$(jq -c .)"
printf '%s %s\n' "$action" "$request" >>"$FAKE_LOG"
case "${FAKE_STATE:-on}" in
  off) echo "inbox_not_running: The Plannotator Inbox is off on this computer." >&2; exit 1 ;;
  broken) echo "validation_error: body: refused" >&2; exit 1 ;;
esac
cat "$FAKE_DIR/$action.json"
EOF
chmod +x "$fake"
export WSTACK_PLANNOTATOR="$fake" FAKE_LOG="$log" FAKE_DIR="$work_dir"
printf '{"message_id":"msg_1","thread_id":"msg_1","url":"http://localhost:5555/#thread=msg_1"}\n' >"$work_dir/send_message.json"

run() {  # sets out and rc
  rc=0
  out="$(bash "$@" 2>&1)" || rc=$?
}

spec_question="$(bash "$repo_root/scripts/page-head.sh" question spec "$task_dir")"

# Missing plannotator: exit 3 with the install line, nothing written
WSTACK_PLANNOTATOR="$work_dir/no-such-binary" run "$post" --task-dir "$task_dir" --page "$page" --ask spec
assert "missing plannotator exits 3 and names the install" '[ "$rc" -eq 3 ] && [[ "$out" == *"plannotator is not installed"* ]] && [[ "$out" == *"install.sh"* ]]'
assert "missing plannotator writes no thread file" '[ ! -e "$task_dir/inbox-thread" ]'

# Inbox off: exit 3 with the turn-on command
FAKE_STATE=off run "$post" --task-dir "$task_dir" --page "$page" --ask spec
assert "an Inbox that is off exits 3 and names plannotator inbox" '[ "$rc" -eq 3 ] && [[ "$out" == *"Run plannotator inbox once"* ]]'

# Another Inbox error: exit 1 with its text
FAKE_STATE=broken run "$post" --task-dir "$task_dir" --page "$page" --ask spec
assert "another Inbox error exits 1 and shows its text" '[ "$rc" -eq 1 ] && [[ "$out" == *"validation_error: body: refused"* ]]'

# Bad calls
run "$post" --task-dir "$task_dir" --page "$page"
assert "a missing --ask exits 2" '[ "$rc" -eq 2 ]'
run "$post" --task-dir "$task_dir" --page "$work_dir/none.html" --ask spec
assert "a missing page exits 2" '[ "$rc" -eq 2 ] && [[ "$out" == *"page not found"* ]]'
printf 'no question here\n' >"$work_dir/plain.md"
run "$post" --task-dir "$task_dir" --page "$page" --ask "$work_dir/plain.md"
assert "an ask file with no :::question block exits 2" '[ "$rc" -eq 2 ] && [[ "$out" == *":::question"* ]]'

# Spec ask: first send has no thread yet, so no read and no supersedes
: >"$log"
run "$post" --task-dir "$task_dir" --page "$page" --ask spec
request="$(sed -n 's/^send_message //p' "$log")"
assert "the spec ask exits 0 and prints the link and the thread" '[ "$rc" -eq 0 ] && [[ "$out" == *"link: http://localhost:5555/#thread=msg_1"* ]] && [[ "$out" == *"thread: msg_1"* ]]'
assert "the thread id is kept in the work folder" '[ "$(cat "$task_dir/inbox-thread")" = msg_1 ]'
assert "the first send reads no thread" '! grep -q "^read_thread" "$log"'
assert "the send names the task thread and the workspace" '[ "$(jq -r .thread <<<"$request")" = "$task_id" ] && [ "$(jq -r .project_path <<<"$request")" = "$work_dir/repo" ]'
assert "the send attaches the page" '[ "$(jq -r ".attachments[0]" <<<"$request")" = "$page" ]'
assert "the body asks the versioned spec question with three choices" '[[ "$(jq -r .body <<<"$request")" == *":::question"$'"'"'\n'"'"'"$spec_question"* ]] && [[ "$(jq -r .body <<<"$request")" == *"- [ ] Approve"*"- [ ] Change"*"- [ ] Stop"* ]]'
assert "the first send has no supersedes" '[ "$(jq -r "has(\"supersedes\")" <<<"$request")" = false ]'

# Second send: reads the thread and closes its open and picked questions only
cat >"$work_dir/read_thread.json" <<EOF
{"thread":{"messages":[
 {"id":"msg_1","author":{"kind":"agent"},"body":"x","questions":[{"key":"q-a","prompt":"$spec_question","state":"open"},{"key":"q-b","prompt":"old","state":"sent"}]},
 {"id":"msg_2","author":{"kind":"agent"},"body":"y","questions":[{"key":"q-c","prompt":"other","state":"picked"}]}]}}
EOF
: >"$log"
run "$post" --task-dir "$task_dir" --page "$page" --ask spec
request="$(sed -n 's/^send_message //p' "$log")"
assert "a later send reads the kept thread" '[ "$(sed -n "s/^read_thread //p" "$log" | jq -r .thread_id)" = msg_1 ]'
assert "a later send supersedes the open and picked questions only" '[ "$(jq -c .supersedes <<<"$request")" = "[\"msg_1/q-a\",\"msg_2/q-c\"]" ]'

# Ship ask attaches each evidence file after the page, and no folder
evidence_dir="/tmp/wstack-evidence/$task_id"
rm -rf "$evidence_dir"; mkdir -p "$evidence_dir/gh"
printf 'log\n' >"$evidence_dir/check-1.txt"
printf 'png\n' >"$evidence_dir/shot.png"
cat >"$task_dir/review.md" <<EOF
---
task_id: $task_id
result: pass
blocking_findings: 0
---

## Findings
EOF
: >"$log"
run "$post" --task-dir "$task_dir" --page "$page" --ask ship
request="$(sed -n 's/^send_message //p' "$log")"
assert "the ship ask asks Deliver, Fix first, or Hold" '[ "$rc" -eq 0 ] && [[ "$(jq -r .body <<<"$request")" == *"Ship this task? (v"*"- [ ] Deliver"*"- [ ] Fix first"*"- [ ] Hold"* ]]'
assert "the ship ask attaches the page, then the evidence files" '[ "$(jq -c .attachments <<<"$request")" = "[\"$page\",\"$evidence_dir/check-1.txt\",\"$evidence_dir/shot.png\"]" ]'
rm -rf "$evidence_dir"

# An ask file is sent as written
printf ':::question\nWhich path?\n\n- [ ] A\n- [ ] B\n:::\n' >"$task_dir/ask-1.md"
: >"$log"
run "$post" --task-dir "$task_dir" --page "$page" --ask "$task_dir/ask-1.md"
request="$(sed -n 's/^send_message //p' "$log")"
assert "an ask file goes into the body as written" '[ "$rc" -eq 0 ] && [[ "$(jq -r .body <<<"$request")" == *":::question"$'"'"'\n'"'"'"Which path?"* ]]'

# A workspace that is gone files the thread under the task root
sed -i.bak "s#^workspace_cwd: .*#workspace_cwd: $work_dir/gone#" "$task_dir/spec.md"
: >"$log"
run "$post" --task-dir "$task_dir" --page "$page" --ask spec
assert "a missing workspace files the thread under the task root" '[ "$(sed -n "s/^send_message //p" "$log" | jq -r .project_path)" = "$task_root" ]'

# The state-dir form: a page with no task folder, such as the retro page
retro_state="$work_dir/retro-state"
rm -f "$work_dir/read_thread.json"
: >"$log"
run "$post" --state-dir "$retro_state" --thread "Retro 2026-W49" --project "$work_dir/repo" --page "$page" --ask "$task_dir/ask-1.md"
request="$(sed -n 's/^send_message //p' "$log")"
assert "the state-dir form sends the ask file under its thread name and project" '[ "$rc" -eq 0 ] && [ "$(jq -r .thread <<<"$request")" = "Retro 2026-W49" ] && [ "$(jq -r .project_path <<<"$request")" = "$work_dir/repo" ] && [[ "$(jq -r .body <<<"$request")" == *"Which path?"* ]]'
assert "the state-dir form keeps the thread id in the state folder" '[ "$(cat "$retro_state/inbox-thread")" = msg_1 ]'
run "$post" --state-dir "$retro_state" --thread "Retro 2026-W49" --project "$work_dir/repo" --page "$page" --ask spec
assert "the state-dir form refuses the spec ask" '[ "$rc" -eq 2 ] && [[ "$out" == *"needs --task-dir"* ]]'
run "$post" --task-dir "$task_dir" --thread x --page "$page" --ask spec
assert "--task-dir with --thread exits 2" '[ "$rc" -eq 2 ]'
run "$post" --state-dir "$retro_state" --thread "Retro 2026-W49" --project "$work_dir/nowhere" --page "$page" --ask "$task_dir/ask-1.md"
assert "a missing project folder exits 2" '[ "$rc" -eq 2 ] && [[ "$out" == *"project folder not found"* ]]'

# inbox-read.sh pick
cat >"$work_dir/read_thread.json" <<EOF
{"thread":{"messages":[
 {"id":"msg_1","author":{"kind":"agent"},"body":"x","questions":[
   {"key":"q-a","prompt":"$spec_question","state":"sent","answer":{"selected":["Change"]}},
   {"key":"q-old","prompt":"Approve this spec? (v000000)","state":"sent","answer":{"selected":["Approve"]}}]},
 {"id":"msg_2","author":{"kind":"person"},"body":"First words"},
 {"id":"msg_3","author":{"kind":"agent"},"body":"y","questions":[
   {"key":"q-b","prompt":"$spec_question","state":"sent","answer":{"selected":["Approve"]}},
   {"key":"q-c","prompt":"Pick many","state":"sent","answer":{"selected":["A","B"]}},
   {"key":"q-d","prompt":"Open one","state":"open"},
   {"key":"q-e","prompt":"Other only","state":"sent","answer":{"selected":[],"other":"something"}}]},
 {"id":"msg_4","author":{"kind":"person"},"body":"Answered 1 question.\n\nPlease rename the flag."}]}}
EOF
run "$read_script" pick "$task_dir" "$spec_question"
assert "pick prints the newest sent answer to the exact question" '[ "$rc" -eq 0 ] && [ "$out" = Approve ]'
run "$read_script" pick "$task_dir" "Approve this spec? (v999999)"
assert "pick of another version tag prints none" '[ "$out" = none ]'
run "$read_script" pick "$task_dir" "Pick many"
assert "pick prints each picked label on its own line" '[ "$out" = "$(printf "A\nB")" ]'
run "$read_script" pick "$task_dir" "Open one"
assert "pick of an open question prints none" '[ "$out" = none ]'
run "$read_script" pick "$task_dir" "Other only"
assert "pick of an Other-only answer prints none" '[ "$out" = none ]'
run "$read_script" reply "$task_dir"
assert "reply prints the newest words of the user" '[ "$out" = "$(printf "Answered 1 question.\n\nPlease rename the flag.")" ]'

# No thread yet
mkdir -p "$work_dir/empty"
run "$read_script" pick "$work_dir/empty" "$spec_question"
assert "pick with no thread prints none and exits 0" '[ "$rc" -eq 0 ] && [ "$out" = none ]'
run "$read_script" reply "$work_dir/empty"
assert "reply with no thread prints nothing and exits 0" '[ "$rc" -eq 0 ] && [ -z "$out" ]'
FAKE_STATE=off run "$read_script" pick "$task_dir" "$spec_question"
assert "pick with the Inbox off exits 3" '[ "$rc" -eq 3 ]'
run "$read_script" pick "$task_dir"
assert "pick with no question exits 2" '[ "$rc" -eq 2 ]'

finish
