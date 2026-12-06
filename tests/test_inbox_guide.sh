#!/usr/bin/env bash
# inbox-guide.sh against a temp git repo and a fake plannotator that logs each call and answers from canned JSON.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
guide_script="$repo_root/scripts/inbox-guide.sh"

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"
mkdir -p "$HOME"

# A repo whose origin/main has a.txt, and a task branch that changes a.txt and adds b.txt.
code_dir="$work_dir/repo"
git init -q -b main "$code_dir"
git -C "$code_dir" -c user.name=t -c user.email=t@t commit -q --allow-empty -m root
printf 'one\n' >"$code_dir/a.txt"
git -C "$code_dir" add a.txt
git -C "$code_dir" -c user.name=t -c user.email=t@t commit -q -m base
git -C "$code_dir" update-ref refs/remotes/origin/main HEAD
git -C "$code_dir" switch -q -c wstack/guide-demo
printf 'two\n' >"$code_dir/a.txt"
printf 'new\n' >"$code_dir/b.txt"
git -C "$code_dir" add a.txt b.txt
git -C "$code_dir" -c user.name=t -c user.email=t@t commit -q -m change

task_id="2026-12-06-guide-demo"
task_dir="$work_dir/Tasks/$task_id/work"
mkdir -p "$task_dir"
cat >"$task_dir/spec.md" <<EOF
---
task_id: $task_id
work_type: code
workspace_cwd: $code_dir
task_branch: wstack/guide-demo
---
EOF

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
  broken) echo "invalid_guide: a.txt: refused" >&2; exit 1 ;;
esac
printf '{"message_id":"msg_9","thread_id":"msg_9","url":"http://localhost:5555/#thread=msg_9"}\n'
EOF
chmod +x "$fake"
export WSTACK_PLANNOTATOR="$fake" FAKE_LOG="$log"

full_guide="$work_dir/full.json"
cat >"$full_guide" <<'EOF'
{"title":"Demo","intent":"Show the change.","sections":[{"title":"Text","overview":"Edits text.","diffs":[{"file":"a.txt","summary":"one to two"}]}],"unplacedFiles":["b.txt"]}
EOF
short_guide="$work_dir/short.json"
jq '.unplacedFiles = []' "$full_guide" >"$short_guide"
stray_guide="$work_dir/stray.json"
jq '.unplacedFiles = ["b.txt","c.txt"]' "$full_guide" >"$stray_guide"
twice_guide="$work_dir/twice.json"
jq '.unplacedFiles = ["b.txt","a.txt"]' "$full_guide" >"$twice_guide"

run() {  # sets out and rc
  rc=0
  out="$(bash "$@" 2>&1)" || rc=$?
}

run "$guide_script" --task-dir "$task_dir" --guide "$short_guide"
assert "a guide that leaves out a changed file exits 2" '[ "$rc" -eq 2 ]'
assert "the refusal names the missing file" 'printf "%s" "$out" | grep_all "missing from the guide: b.txt"'
assert "a refused guide sends nothing" '[ ! -s "$log" ]'

run "$guide_script" --task-dir "$task_dir" --guide "$stray_guide"
assert "a file not in the patch exits 2 and is named" '[ "$rc" -eq 2 ] && printf "%s" "$out" | grep_all "not in the patch: c.txt"'

run "$guide_script" --task-dir "$task_dir" --guide "$twice_guide"
assert "a file placed twice exits 2 and is named" '[ "$rc" -eq 2 ] && printf "%s" "$out" | grep_all "placed twice: a.txt"'

run "$guide_script" --task-dir "$task_dir" --guide "$full_guide"
assert "a full guide exits 0" '[ "$rc" -eq 0 ]'
assert "it prints the link" 'printf "%s" "$out" | grep_all "^link: http://localhost:5555/#thread=msg_9"'
sent="$(grep '^submit_guide ' "$log" | tail -n 1 | cut -d' ' -f2-)"
assert "it calls submit_guide in the task thread" 'printf "%s" "$sent" | jq -e --arg t "$task_id" ".thread == \$t and .project_path == \"$code_dir\"" >/dev/null'
assert "the patch holds both changed files" 'printf "%s" "$sent" | jq -r .patch | grep_all "^+++ b/b.txt" && printf "%s" "$sent" | jq -r .patch | grep_all "^+two"'
assert "the guide goes as sent" 'printf "%s" "$sent" | jq -e ".guide.unplacedFiles == [\"b.txt\"]" >/dev/null'

FAKE_STATE=off run "$guide_script" --task-dir "$task_dir" --guide "$full_guide"
assert "Inbox off exits 3" '[ "$rc" -eq 3 ]'
FAKE_STATE=broken run "$guide_script" --task-dir "$task_dir" --guide "$full_guide"
assert "an Inbox refusal exits 1 with its text" '[ "$rc" -eq 1 ] && printf "%s" "$out" | grep_all "invalid_guide"'

git -C "$code_dir" switch -q main
run "$guide_script" --task-dir "$task_dir" --guide "$full_guide"
assert "no change against the base exits 2" '[ "$rc" -eq 2 ] && printf "%s" "$out" | grep_all "nothing to review"'

run "$guide_script" --task-dir "$task_dir"
assert "a missing --guide exits 2" '[ "$rc" -eq 2 ]'

finish
