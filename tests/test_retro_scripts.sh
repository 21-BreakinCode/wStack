#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
collect="$repo_root/scripts/collect-sessions.py"
check="$repo_root/scripts/retro-check.py"
coverage="$repo_root/scripts/retro-coverage.py"
work_dir="$(mktemp -d)"
trap 'chmod -R u+rw "$work_dir"; rm -rf "$work_dir"' EXIT
work_dir="$(cd "$work_dir" && pwd -P)"
export HOME="$work_dir/home"

# A repository "shop" with one live worktree under a shared root, and a removed one under the same root.
repo="$work_dir/code/shop"
mkdir -p "$repo" "$work_dir/worktrees/shop"
git -C "$repo" init -q -b main
git -C "$repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$repo" worktree add -q "$work_dir/worktrees/shop/live" -b live
tasks="$work_dir/vault/Tasks"
mkdir -p "$tasks/2026-12-01-fix-a/work"

session_repo=11111111-1111-4111-8111-111111111111
session_gone_worktree=22222222-2222-4222-8222-222222222222
session_other_repo=33333333-3333-4333-8333-333333333333
session_task=44444444-4444-4444-8444-444444444444
session_old=55555555-5555-4555-8555-555555555555
session_only_injected=66666666-6666-4666-8666-666666666666
printf -- '---\nstatus: delivered\nsession_ids:\n  - %s\n---\n' "$session_task" > "$tasks/2026-12-01-fix-a/work/spec.md"

line_user() { jq -nc --arg cwd "$1" --arg ts "$2" --arg text "$3" '{type:"user",cwd:$cwd,gitBranch:"main",timestamp:$ts,message:{content:$text}}'; }
line_meta() { jq -nc --arg cwd "$1" --arg ts "$2" '{type:"user",isMeta:true,cwd:$cwd,timestamp:$ts,message:{content:"meta text"}}'; }
line_tool() { jq -nc --arg ts "$1" '{type:"assistant",timestamp:$ts,message:{content:[{type:"tool_use",name:"Bash",input:{command:"make test"}},{type:"text",text:"Ran   the tests."}]}}'; }
line_error() { jq -nc --arg ts "$1" '{type:"user",timestamp:$ts,message:{content:[{type:"tool_result",is_error:true,content:"boom"}]}}'; }
write_session() {  # <cwd> <id> <timestamp>: a session with one prompt, one injected line, one tool call, and one error
  local folder="$HOME/.claude/projects/$(printf '%s' "$1" | tr '/.' '--')"
  mkdir -p "$folder"
  { line_meta "$1" "$3"; line_user "$1" "$3" "<system-reminder>injected</system-reminder>"
    line_user "$1" "$3" "export the weekly report"; line_tool "$3"; line_error "$3"; echo '{"cut'; } > "$folder/$2.jsonl"
}
write_session "$repo" "$session_repo" 2026-12-04T10:00:00Z
write_session "$work_dir/worktrees/shop/gone" "$session_gone_worktree" 2026-12-03T10:00:00Z
write_session "$work_dir/code/shop-other" "$session_other_repo" 2026-12-04T10:00:00Z
write_session "$repo" "$session_task" 2026-12-04T10:00:00Z
write_session "$repo" "$session_old" 2026-11-01T10:00:00Z
mkdir -p "$HOME/.claude/projects/$(printf '%s' "$repo" | tr '/.' '--')"
line_user "$repo" 2026-12-04T10:00:00Z "<command-name>/clear</command-name>" > "$HOME/.claude/projects/$(printf '%s' "$repo" | tr '/.' '--')/$session_only_injected.jsonl"

out="$(python3 "$collect" --repo-dir "$repo" --since 2026-11-29 --tasks-root "$tasks")"
ids() { jq -r '[.sessions[].session_id] | sort | join(" ")' <<<"$1"; }
assert "sessions: repo and removed worktree under the shared root count" '[ "$(ids "$out")" = "$session_repo $session_gone_worktree" ]'
assert "sessions: newest first" '[ "$(jq -r ".sessions[0].session_id" <<<"$out")" = "$session_repo" ]'
assert "sessions: a task session drops out and is counted" '[ "$(jq .task_sessions_skipped <<<"$out")" = 1 ]'
card="$(jq -c ".sessions[0]" <<<"$out")"
assert "card: injected and meta lines are no prompts" '[ "$(jq -c "[.user_turns, .prompts]" <<<"$card")" = "[1,[\"export the weekly report\"]]" ]'
assert "card: last reply has collapsed spaces" '[ "$(jq -r .last_reply <<<"$card")" = "Ran the tests." ]'
assert "card: tool calls, tool errors, branch" '[ "$(jq -c "[.tool_calls, .tool_errors, .branch]" <<<"$card")" = "[{\"Bash\":1},1,\"main\"]" ]'

limited="$(python3 "$collect" --repo-dir "$repo" --since 2026-11-29 --tasks-root "$tasks" --limit 1)"
assert "limit: keeps the newest and counts the rest" '[ "$(jq -c "[(.sessions | length), .over_limit]" <<<"$limited")" = "[1,1]" ]'

chmod 000 "$HOME/.claude/projects/$(printf '%s' "$repo" | tr '/.' '--')/$session_repo.jsonl"
rc=0; partial="$(python3 "$collect" --repo-dir "$repo" --since 2026-11-29 --tasks-root "$tasks" 2>"$work_dir/err")" || rc=$?
chmod 644 "$HOME/.claude/projects/$(printf '%s' "$repo" | tr '/.' '--')/$session_repo.jsonl"
assert "unreadable: exit 3, listed, and named on stderr" '[ "$rc" = 3 ] && [ "$(jq ".unreadable | length" <<<"$partial")" = 1 ] && grep_all -F "cannot read" "$work_dir/err"'
rc=0; python3 "$collect" --repo-dir "$repo" --since 12/01 2>"$work_dir/err" || rc=$?
assert "bad since: exit 1 and a named fix" '[ "$rc" = 1 ] && grep_all -F "expected YYYY-MM-DD" "$work_dir/err"'
rc=0; python3 "$collect" --repo-dir "$work_dir/vault" --since 2026-11-29 2>"$work_dir/err" || rc=$?
assert "no git repository: exit 1" '[ "$rc" = 1 ] && grep_all -F "not a git repository" "$work_dir/err"'

# retro-check.py
printf '%s\n' "$out" > "$work_dir/sessions.json"
jq -n --arg task 2026-12-01-fix-a '[{task_id: $task, state: "finished", facts_file: "/v/shop.facts.md", has_retro_note: true, transcript_stats: {}}]' > "$work_dir/data.json"
proposal() {  # <target> <delete first> <evidence>
  printf '### P1 Script the report\n- Target: %s\n- Evidence: %s\n- Delete first: %s\n- Change: add scripts/report.sh\n- Expected gain: 2 steps less\n\n## Questions\n- Target: nonsense\n' "$1" "$3" "$2"
}
run_check() {  # <scope> <proposals text>: print the exit code
  printf '%s' "$2" > "$work_dir/reply.md"
  local rc=0
  python3 "$check" --proposals "$work_dir/reply.md" --data "$work_dir/data.json" --sessions "$work_dir/sessions.json" --scope "$1" 2>"$work_dir/err" >/dev/null || rc=$?  # handled: the exit code is the result
  echo "$rc"
}
assert "check: a full block with task evidence passes" '[ "$(run_check o/shop "$(proposal project "no, the report goes to the client" "2026-12-01-fix-a ran it 3 times")")" = 0 ]'
assert "check: session evidence alone passes" '[ "$(run_check o/shop "$(proposal wstack "yes, drop the step" "$session_repo asked 2 times")")" = 0 ]'
assert "check: a Delete first with no yes or no fails and names P1" '[ "$(run_check o/shop "$(proposal project "maybe later" "2026-12-01-fix-a 3 times")")" = 1 ] && grep_all -F "P1: Delete first must start with yes or no" "$work_dir/err"'
assert "check: a bare yes fails" '[ "$(run_check o/shop "$(proposal project "yes" "2026-12-01-fix-a 3 times")")" = 1 ]'
assert "check: unknown ids fail" '[ "$(run_check o/shop "$(proposal project "no, keep it" "some task 3 times")")" = 1 ] && grep_all -F "names no task id" "$work_dir/err"'
assert "check: evidence with no number fails" '[ "$(run_check o/shop "$(proposal project "no, keep it" "2026-12-01-fix-a again")")" = 1 ] && grep_all -F "no number" "$work_dir/err"'
assert "check: project target in the all scope fails" '[ "$(run_check all "$(proposal project "no, keep it" "2026-12-01-fix-a 3 times")")" = 1 ] && grep_all -F "needs a project scope" "$work_dir/err"'
assert "check: facts target needs a known facts file" '[ "$(run_check o/shop "$(proposal facts "no, keep it" "2026-12-01-fix-a 3 times")")" = 1 ] && grep_all -F "Facts file" "$work_dir/err"'
assert "check: a missing line is named" '[ "$(run_check o/shop "### P1 Thin
- Target: wstack")" = 1 ] && grep_all -F "P1: no '"'"'- Evidence:'"'"' line" "$work_dir/err"'
assert "check: P2 before P1 fails" '[ "$(run_check o/shop "$(proposal wstack "yes, drop it" "2026-12-01-fix-a 3 times" | sed "s/### P1/### P2/")")" = 1 ] && grep_all -F "expected P1" "$work_dir/err"'
assert "check: an examples target needs an Example line" '[ "$(run_check o/shop "$(proposal examples "no, the reviewer needs it" "2026-12-01-fix-a missed 1 bug")")" = 1 ] && grep_all -F "needs a '"'"'- Example:" "$work_dir/err"'
assert "check: an examples target with an Example line passes" '[ "$(run_check o/shop "$(proposal examples "no, the reviewer needs it" "2026-12-01-fix-a missed 1 bug" | sed "s/^- Change:/- Example: auth: a token check on the retry path\n- Change:/")")" = 0 ]'
assert "check: No proposals. passes" '[ "$(run_check o/shop "No proposals.")" = 0 ]'
assert "check: an empty reply fails" '[ "$(run_check o/shop "")" = 1 ]'

# retro-coverage.py
jq -n '[{repo: "o/shop", finished: 1, open: 0}, {repo: "o/blog", finished: 2, open: 1}]' > "$work_dir/summary.json"
jq '. + [{task_id: "2026-12-02-b", state: "finished", has_retro_note: false, transcript_stats: null}]' "$work_dir/data.json" > "$work_dir/data-gaps.json"
cover() { python3 "$coverage" "$@"; }
assert "coverage: project scope counts every gap" '[ "$(cover --data "$work_dir/data-gaps.json" --scope o/shop --summary "$work_dir/summary.json" --sessions "$work_dir/sessions.json")" = "Not checked: 3 unread tasks of other repositories, 1 finished tasks with no transcript stats, 1 tasks with no retro-note.md." ]'
assert "coverage: no gap prints None" '[ "$(cover --data "$work_dir/data.json" --scope o/shop --summary <(echo "[]") --sessions "$work_dir/sessions.json")" = "Not checked: None." ]'
assert "coverage: limit and unreadable sessions count" '[ "$(cover --data "$work_dir/data.json" --scope o/shop --summary <(echo "[]") --sessions <(printf "%s" "$partial" | jq ".over_limit = 4"))" = "Not checked: 4 sessions since 2026-11-29 over the limit, 1 unreadable session files." ]'
assert "coverage: a scan that did not run is a gap" 'cover --data "$work_dir/data.json" --scope o/shop --summary <(echo "[]") | grep_all -F "the session scan did not run"'
assert "coverage: the all scope reads no sessions" '[ "$(cover --data "$work_dir/data.json" --scope all)" = "Not checked: the Claude sessions outside wStack tasks (the all scope reads none)." ]'
rc=0; cover --data "$work_dir/nope.json" --scope all 2>"$work_dir/err" || rc=$?
assert "coverage: a missing data file is exit 2" '[ "$rc" = 2 ] && grep_all -F "cannot read the data file" "$work_dir/err"'

finish
