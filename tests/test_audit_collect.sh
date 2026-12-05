#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
script="$repo_root/scripts/audit-collect.sh"
fixtures="$repo_root/tests/fixtures/audit"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export WSTACK_GH="$fixtures/gh"
export FAKE_LOG="$work_dir/gh.log"

repo="$work_dir/repo"
git init -q "$repo"
commit_as() {  # <author> <date> <subject>: print the new sha
  GIT_AUTHOR_NAME="$1" GIT_COMMITTER_NAME="$1" GIT_AUTHOR_EMAIL=dev@example.com GIT_COMMITTER_EMAIL=dev@example.com \
    GIT_AUTHOR_DATE="$2" GIT_COMMITTER_DATE="$2" git -C "$repo" -c commit.gpgsign=false commit -q --allow-empty -m "$3"
  git -C "$repo" rev-parse HEAD
}
shipped_sha="$(commit_as Shipper 2026-11-20T00:00:00Z "feat: first")"
other_sha="$(commit_as "Other Dev" 2026-11-25T00:00:00Z "fix: tweak by other")"

task_root="$work_dir/2026-11-20-demo"
mkdir -p "$task_root/work"
write_task_md() {  # <pr> <shipped_head> <audited_head> [<audited_at>]
  printf -- '---\ntask_id: 2026-11-20-demo\nstatus: in-review\npr: %s\nshipped_head: %s\naudited_head: %s\naudited_at: %s\n---\n' "$1" "$2" "$3" "${4:-}" >"$task_root/task.md"
}
collect() {  # <fixture> <head>
  FAKE_GH_DIR="$fixtures/$1" FAKE_HEAD="$2" bash "$script" --task-dir "$task_root/work" --repo-path "$repo"
}

write_task_md 7 "$shipped_sha" "$other_sha"
started_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
out="$(collect quiet-pr "$other_sha")"
ended_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
collected_at="$(jq -r .collected_at <<<"$out")"
assert "collected_at is a UTC time taken during the run" '[[ "$collected_at" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] && [[ ! "$collected_at" < "$started_at" ]] && [[ ! "$collected_at" > "$ended_at" ]]'
assert "quiet-pr: review_decision APPROVED" '[ "$(jq -r .review_decision <<<"$out")" = APPROVED ]'
assert "quiet-pr: no comments, no commits, state OPEN" '[ "$(jq -c "[.comments, .new_commits, .state]" <<<"$out")" = "[[],[],\"OPEN\"]" ]'
assert "quiet-pr: since is audited_head and known" '[ "$(jq -r .since <<<"$out")" = "$other_sha" ] && [ "$(jq .since_known <<<"$out")" = true ]'
assert "quiet-pr: checks read" '[ "$(jq -c .checks <<<"$out")" = "[{\"name\":\"test\",\"conclusion\":\"SUCCESS\"}]" ]'

out="$(collect new-comments "$other_sha")"
assert "new-comments: only comments after since" '[ "$(jq -c "[.comments[].id]" <<<"$out")" = "[102,\"IC_new\",\"PRR_new\"]" ]'
assert "new-comments: inline comment keeps path and line" '[ "$(jq -c ".comments[0] | [.author, .path, .line, .url]" <<<"$out")" = "[\"reviewer-b\",\"src/app.sh\",9,\"https://github.com/o/r/pull/7#discussion_r102\"]" ]'
assert "new-comments: review_decision CHANGES_REQUESTED" '[ "$(jq -r .review_decision <<<"$out")" = CHANGES_REQUESTED ]'
assert "new-comments: comments of the gh login are left out" '[ "$(jq "[.comments[] | select(.author == \"me\")] | length" <<<"$out")" = 0 ]'
assert "new-comments: a pending review with no submittedAt is left out" '! jq -e ".comments[] | select(.id == \"PRR_pending\")" <<<"$out" >/dev/null'
assert "new-comments: failed and pending checks" '[ "$(jq -c "[.checks[].conclusion]" <<<"$out")" = "[\"FAILURE\",\"PENDING\"]" ]'

write_task_md 7 "$shipped_sha" ""
out="$(collect pushed-by-other "$other_sha")"
assert "since falls back to shipped_head" '[ "$(jq -r .since <<<"$out")" = "$shipped_sha" ]'
assert "pushed-by-other: new commit with its author" '[ "$(jq -c ".new_commits | map([.sha, .author, .subject])" <<<"$out")" = "[[\"$other_sha\",\"Other Dev\",\"fix: tweak by other\"]]" ]'
assert "pushed-by-other: base moved and conflicts" '[ "$(jq -c "[.base_moved, .conflicts]" <<<"$out")" = "[true,true]" ]'

out="$(collect merged "$other_sha")"
assert "merged: state MERGED" '[ "$(jq -r .state <<<"$out")" = MERGED ]'
assert "no reviewDecision: review_decision is empty" '[ "$(jq -r .review_decision <<<"$out")" = "" ]'

write_task_md 7 "$shipped_sha" 0000000000000000000000000000000000000abc
out="$(collect pushed-by-other "$other_sha")"
assert "unknown since: since_known false, every commit counts" '[ "$(jq -c "[.since_known, (.new_commits | length), .new_commits[1].author]" <<<"$out")" = "[false,2,\"other-dev\"]" ]'
out="$(collect new-comments "$other_sha")"
assert "unknown since: every comment counts" '[ "$(jq ".comments | length" <<<"$out")" = 5 ]'

write_task_md 7 "$shipped_sha" "$other_sha" 2026-11-28T12:00:00Z
out="$(collect audited-same-head "$other_sha")"
assert "audited earlier at the same head: comments before audited_at are not new" '[ "$(jq -c "[.comments[].id]" <<<"$out")" = "[203,\"IC_after_audit\"]" ]'
assert "a comment in the same second as audited_at shows again" '[ "$(jq -c "[.comments[] | select(.id == 203) | .line]" <<<"$out")" = "[6]" ]'
write_task_md 7 "$shipped_sha" "$other_sha" "yesterday"
status=0; collect audited-same-head "$other_sha" >/dev/null 2>&1 || status=$?
assert "audited_at that is not a UTC time: exit 1" '[ "$status" -eq 1 ]'

write_task_md 7 "$shipped_sha" ""
status=0; FAKE_GH_FAIL=1 collect quiet-pr "$other_sha" >/dev/null 2>&1 || status=$?
assert "gh failure: exit 2" '[ "$status" -eq 2 ]'

write_task_md "" "$shipped_sha" ""
status=0; collect quiet-pr "$other_sha" >/dev/null 2>&1 || status=$?
assert "no pr: exit 1" '[ "$status" -eq 1 ]'
write_task_md 7 "--output=x" ""
status=0; collect quiet-pr "$other_sha" >/dev/null 2>&1 || status=$?
assert "since that is not a sha: exit 1" '[ "$status" -eq 1 ]'
status=0; bash "$script" --task-dir "$work_dir/none/work" --repo-path "$repo" >/dev/null 2>&1 || status=$?
assert "no task.md: exit 1" '[ "$status" -eq 1 ]'

old_root="$work_dir/2026-11-10-old"  # an old task: spec.md and task.md in one folder, no work/
mkdir -p "$old_root"
printf -- '---\ntask_id: 2026-11-10-old\npr: 7\nshipped_head: %s\n---\n' "$shipped_sha" >"$old_root/task.md"
out="$(FAKE_GH_DIR="$fixtures/pushed-by-other" FAKE_HEAD="$other_sha" bash "$script" --task-dir "$old_root" --repo-path "$repo")"
assert "old task with no work/: reads task.md in the task folder" '[ "$(jq -r .since <<<"$out")" = "$shipped_sha" ] && [ "$(jq ".new_commits | length" <<<"$out")" = 1 ]'

assert "gh calls only read" '! grep -qE "pr (merge|comment|create|edit|close|review)|--method|-X |-f |--field|--raw-field" "$FAKE_LOG"'
finish
