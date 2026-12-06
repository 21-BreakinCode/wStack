#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
script="$repo_root/scripts/collect-week.sh"
vault="$repo_root/tests/fixtures/week/My Vault"
out="$(bash "$script" --vault "$vault" --tasks-dir Tasks --today 2026-11-18)"
assert "every finished task is read, whatever its date" '[ "$(jq length <<<"$out")" = 5 ]'
assert "old finished folder is present" '[ "$(jq -r "[.[] | select(.task_id == \"2026-10-20-old-task\")] | length" <<<"$out")" = 1 ]'
assert "retry fixture has retries 3" '[ "$(jq -r ".[] | select(.task_id == \"2026-11-16-fix-date-parser\") | .run_log.retries" <<<"$out")" = 3 ]'
assert "stopped_for_user is parsed JSON" '[ "$(jq -r ".[] | select(.task_id == \"2026-11-16-fix-date-parser\") | .run_log.stopped_for_user[0].stage" <<<"$out")" = verify ]'
assert "folder path keeps the space" '[ "$(jq -r ".[1].folder" <<<"$out")" = "$vault/Tasks/2026-11-12-export-notes" ]'
assert "report frontmatter is present" '[ "$(jq -r ".[1].report.approval_needed" <<<"$out")" = false ]'
# retro_read mark, state, age_days, facts_file
mark_vault="$(mktemp -d)/mark vault"
trap 'rm -rf "$(dirname "$mark_vault")"' EXIT
mk_task() {  # <id> <status> <retro_read>
  mkdir -p "$mark_vault/Tasks/$1"
  printf -- '---\ntask_id: %s\nstatus: %s\nretro_read: %s\n---\n' "$1" "$2" "$3" > "$mark_vault/Tasks/$1/spec.md"
}
mk_task 2026-11-10-long delivered ""
mk_task 2026-11-28-read delivered 2026-11-29
mk_task 2026-11-25-open executing ""
mk_task 2026-11-20-cancelled cancelled ""
mkdir -p "$mark_vault/Tasks/_archive/2026-11-01-old"
mk_task _archive/2026-11-01-old delivered ""
printf -- '---\ncontract_file: %s/Services/app/app.contract.yaml\n---\n' "$mark_vault" > "$mark_vault/Tasks/2026-11-10-long/contract-brief.md"
mkdir -p "$mark_vault/Tasks/2026-11-20-cancelled"
printf -- '---\ncontract_file: %s/Services/old/old.md\n---\n' "$mark_vault" > "$mark_vault/Tasks/2026-11-20-cancelled/contract-brief.md"
mkdir -p "$mark_vault/Tasks/2026-11-12-newlayout/work"
printf -- '---\ntask_id: 2026-11-12-newlayout\nstatus: delivered\n---\n' > "$mark_vault/Tasks/2026-11-12-newlayout/task.md"
printf -- '---\ntask_id: 2026-11-12-newlayout\nstatus: delivered\nretro_read:\n---\n' > "$mark_vault/Tasks/2026-11-12-newlayout/work/spec.md"
mark_out="$(bash "$script" --vault "$mark_vault" --tasks-dir Tasks --today 2026-11-30)"
assert "finished task 20 days old is read" 'jq -e ".[] | select(.task_id==\"2026-11-10-long\") | .state==\"finished\"" <<<"$mark_out" >/dev/null'
assert "a new-layout delivered task is counted as finished" 'jq -e ".[] | select(.task_id==\"2026-11-12-newlayout\") | .state==\"finished\" and .spec.status==\"delivered\"" <<<"$mark_out" >/dev/null'
assert "task with retro_read is skipped" '! jq -e ".[] | select(.task_id==\"2026-11-28-read\")" <<<"$mark_out" >/dev/null'
assert "open task carries state and age_days" 'jq -e ".[] | select(.task_id==\"2026-11-25-open\") | .state==\"open\" and .age_days==5" <<<"$mark_out" >/dev/null'
assert "cancelled task is finished" 'jq -e ".[] | select(.task_id==\"2026-11-20-cancelled\") | .state==\"finished\"" <<<"$mark_out" >/dev/null'
assert "finished task carries age_days" 'jq -e ".[] | select(.task_id==\"2026-11-10-long\") | .age_days==20" <<<"$mark_out" >/dev/null'
assert "archive is never read" '! jq -e ".[] | select(.task_id==\"2026-11-01-old\")" <<<"$mark_out" >/dev/null'
assert "facts_file comes from contract-brief.md" 'jq -e ".[] | select(.task_id==\"2026-11-10-long\") | .facts_file==\"$mark_vault/Services/app/app.facts.md\"" <<<"$mark_out" >/dev/null'
assert "an old .md contract_file still gives its facts_file" 'jq -e ".[] | select(.task_id==\"2026-11-20-cancelled\") | .facts_file==\"$mark_vault/Services/old/old.facts.md\"" <<<"$mark_out" >/dev/null'
assert "no contract-brief.md gives null" 'jq -e ".[] | select(.task_id==\"2026-11-25-open\") | .facts_file==null" <<<"$mark_out" >/dev/null'
assert "--days is gone" '! bash "$script" --vault "$mark_vault" --tasks-dir Tasks --days 7 2>/dev/null'
# --repo and --summary
mk_repo_task() {  # <id> <status> <retro_read>
  mkdir -p "$mark_vault/Tasks/$1"
  printf -- '---\ntask_id: %s\nrepo: acme/app\nstatus: %s\nretro_read: %s\n---\n' "$1" "$2" "$3" > "$mark_vault/Tasks/$1/spec.md"
}
mk_repo_task 2026-11-26-app-a delivered ""
mk_repo_task 2026-11-27-app-b executing ""
mk_repo_task 2026-11-24-app-read delivered 2026-11-29
repo_out="$(bash "$script" --vault "$mark_vault" --tasks-dir Tasks --today 2026-11-30 --repo acme/app)"
assert "--repo keeps only the unread tasks of that repo" '[ "$(jq -c "[.[].task_id] | sort" <<<"$repo_out")" = "[\"2026-11-26-app-a\",\"2026-11-27-app-b\"]" ]'
summary_out="$(bash "$script" --vault "$mark_vault" --tasks-dir Tasks --today 2026-11-30 --summary)"
assert "--summary counts finished and open per repo, most finished first" '[ "$(jq -c ".[0]" <<<"$summary_out")" = "{\"repo\":\"none\",\"finished\":3,\"open\":1,\"oldest\":\"2026-11-10\"}" ] && [ "$(jq -c ".[1]" <<<"$summary_out")" = "{\"repo\":\"acme/app\",\"finished\":1,\"open\":1,\"oldest\":\"2026-11-26\"}" ]'
assert "--summary with --repo gives one row" '[ "$(bash "$script" --vault "$mark_vault" --tasks-dir Tasks --today 2026-11-30 --summary --repo acme/app | jq length)" = 1 ]'
assert "a bad --repo exits 1" '! bash "$script" --vault "$mark_vault" --tasks-dir Tasks --repo "a b" 2>/dev/null'

# macOS date -j fills a missing time of day from the clock. This fake date makes each date-only parse one second later.
clock_dir="$(dirname "$mark_vault")/clock"
mkdir -p "$clock_dir"
cat > "$clock_dir/date" <<'FAKE'
#!/bin/bash
if [ "$1 $2 $3" = "-j -f %Y-%m-%d" ]; then
  calls=$(( $(cat "$0.calls" 2>/dev/null || echo 0) + 1 )); echo "$calls" > "$0.calls"
  echo $(( $(/bin/date -j -f '%Y-%m-%d %H:%M:%S' "$4 00:00:00" +%s) + calls ))
  exit 0
fi
exec /bin/date "$@"
FAKE
chmod +x "$clock_dir/date"
tick_out="$(PATH="$clock_dir:$PATH" bash "$script" --vault "$mark_vault" --tasks-dir Tasks --today 2026-11-30)"
assert "age_days stays exact when the clock ticks during the run" 'jq -e ".[] | select(.task_id==\"2026-11-25-open\") | .age_days==5" <<<"$tick_out" >/dev/null'
assert "task with retro-note.md has_retro_note true" '[ "$(jq -r ".[] | select(.task_id == \"2026-11-17-write-intro\") | .has_retro_note" <<<"$out")" = true ]'
assert "task without retro-note.md has_retro_note false" '[ "$(jq -r ".[] | select(.task_id == \"2026-11-16-fix-date-parser\") | .has_retro_note" <<<"$out")" = false ]'
assert "no session_ids gives null transcript_stats" '[ "$(jq -c ".[] | select(.task_id == \"2026-11-16-fix-date-parser\") | .transcript_stats" <<<"$out")" = null ]'
# transcript_stats comes from spec.session_ids
stats_home="$(mktemp -d)"
stats_vault="$stats_home/vault"
stats_session=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa
mkdir -p "$stats_vault/Tasks/2026-11-18-with-sessions" "$stats_home/.claude/projects/-proj"
printf -- '---\ntask_id: 2026-11-18-with-sessions\nsession_ids: ["%s"]\n---\n' "$stats_session" > "$stats_vault/Tasks/2026-11-18-with-sessions/spec.md"
cp "$repo_root/tests/fixtures/transcripts/session-a.jsonl" "$stats_home/.claude/projects/-proj/$stats_session.jsonl"
stats_out="$(HOME="$stats_home" bash "$script" --vault "$stats_vault" --tasks-dir Tasks --today 2026-11-18)"
# a bad id in one task must not stop the run or another task's stats
mkdir -p "$stats_vault/Tasks/2026-11-18-bad-id" "$stats_vault/Tasks/2026-11-18-only-bad-id"
printf -- '---\ntask_id: x\nsession_ids: ["%s", "not-a-uuid"]\n---\n' "$stats_session" > "$stats_vault/Tasks/2026-11-18-bad-id/spec.md"
printf -- '---\ntask_id: y\nsession_ids: ["not-a-uuid"]\n---\n' > "$stats_vault/Tasks/2026-11-18-only-bad-id/spec.md"
bad_id_out="$(HOME="$stats_home" bash "$script" --vault "$stats_vault" --tasks-dir Tasks --today 2026-11-18)"
assert "bad id is dropped, good id still counted" '[ "$(jq -r ".[] | select(.task_id == \"2026-11-18-bad-id\") | .transcript_stats.found" <<<"$bad_id_out")" = 1 ]'
assert "only bad ids gives null" '[ "$(jq -c ".[] | select(.task_id == \"2026-11-18-only-bad-id\") | .transcript_stats" <<<"$bad_id_out")" = null ]'
assert "other task keeps its stats" '[ "$(jq -r ".[] | select(.task_id == \"2026-11-18-with-sessions\") | .transcript_stats.found" <<<"$bad_id_out")" = 1 ]'
assert "session_ids gives transcript_stats with found 1" '[ "$(jq -r ".[0].transcript_stats.found" <<<"$stats_out")" = 1 ]'
assert "transcript_stats counts the compaction" '[ "$(jq -r ".[0].transcript_stats.compactions" <<<"$stats_out")" = 1 ]'
# A run-log window (+08:00 times) reaches the stats: session-a lines run 10:20Z-10:26Z, the window is 10:22Z-10:25Z.
window_vault="$stats_home/window-vault"; window_task="$window_vault/Tasks/2026-11-22-windowed"
mkdir -p "$window_task"
printf -- '---\ntask_id: 2026-11-22-windowed\nsession_ids: ["%s"]\n---\n' "$stats_session" > "$window_task/spec.md"
printf -- '---\nstarted_at: 2026-11-22T18:22:00+08:00\nended_at: 2026-11-22T20:00:00+08:00\n---\n\n## Steps\n- 2026-11-22T18:23:00+08:00 step one\n- 2026-11-22T18:25:00+08:00 step two\n' > "$window_task/run-log.md"
window_out="$(HOME="$stats_home" bash "$script" --vault "$window_vault" --tasks-dir Tasks --today 2026-11-22)"
assert "P5: collect-week passes --since started_at and --until the last run-log line to the stats" '[ "$(jq -c ".[0].transcript_stats | [.started_at, .ended_at]" <<<"$window_out")" = "[\"2026-11-22T10:22:00Z\",\"2026-11-22T10:25:00Z\"]" ]'
# stats failure: an unreadable transcript gives null, one stderr line, exit 0
chmod 000 "$stats_home/.claude/projects/-proj/$stats_session.jsonl"
trap 'chmod 644 "$stats_home/.claude/projects/-proj/$stats_session.jsonl" 2>/dev/null || true; rm -rf "$stats_home" "$(dirname "$mark_vault")"' EXIT
fail_rc=0; fail_out="$(HOME="$stats_home" bash "$script" --vault "$stats_vault" --tasks-dir Tasks --today 2026-11-18 2>"$stats_home/err")" || fail_rc=$?
assert "stats failure exits 0 with transcript_stats null" '[ "$fail_rc" = 0 ] && [ "$(jq -c ".[] | select(.task_id == \"2026-11-18-with-sessions\") | .transcript_stats" <<<"$fail_out")" = null ]'
assert "stats failure prints one stderr line naming the task (jq may add its own)" '[ "$(grep -c "transcript stats failed for 2026-11-18-with-sessions" "$stats_home/err")" = 1 ]'
chmod 644 "$stats_home/.claude/projects/-proj/$stats_session.jsonl"
rm -rf "$stats_home"
assert "bad vault exits 1" '! bash "$script" --vault "$vault" --tasks-dir Nope --today 2026-11-18 2>/dev/null'
finish
