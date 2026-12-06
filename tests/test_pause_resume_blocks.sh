#!/usr/bin/env bash
# Runs the resume restore block and the pause trace block of the skill text, in bash and in zsh when zsh exists.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
source "$repo_root/scripts/lib/frontmatter.sh"
resume_skill="$repo_root/skills/start-task/references/continue.md"
pause_skill="$repo_root/skills/pause-work/SKILL.md"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"; mkdir -p "$HOME"
test_shells=bash
if command -v zsh >/dev/null 2>&1; then test_shells="bash zsh"; fi
note_time=2026-11-22T10-00-00Z

sh_block_after() {  # <file> <text>: the first sh block after the first line that holds <text>
  awk -v marker="$2" '
    !found && index($0, marker) { found = 1; next }
    found && /^[[:space:]]*```sh[[:space:]]*$/ { inside = 1; next }
    inside && /^[[:space:]]*```[[:space:]]*$/ { exit }
    inside { sub(/^[[:space:]]+/, ""); print }
  ' "$1"
}
restore_block="$(sh_block_after "$resume_skill" '- Task note: read the status and `paused_from` first' | sed "s/<time>/$note_time/g")"
assert "restore block is in the skill text" 'grep -qF "if [ \"\$current_status\" = paused ]; then" <<<"$restore_block"'

run_restore() {  # <shell> <case> <status> <paused_from> [user_status]: sets rc and task_dir
  task_dir="$work_dir/$1-$2/my task"
  mkdir -p "$task_dir"
  printf -- '---\ntask_id: my-task\nstatus: %s\npaused_from: %s\n---\n\n# Spec\n' "$3" "$4" >"$task_dir/spec.md"
  if [ "${pause_layout:-file}" = folder ]; then mkdir -p "$task_dir/pause"; printf '# Job\n' >"$task_dir/pause/job.md"; else printf '# Pause\n' >"$task_dir/pause.md"; fi
  local preset
  preset="scripts='$repo_root/scripts'; task_dir='$task_dir'"
  [ "$#" -lt 5 ] || preset="$preset; user_status='$5'"
  rc=0; "$1" -c "$preset
$restore_block" >/dev/null 2>&1 || rc=$?
}
renamed() { [ ! -e "$task_dir/pause.md" ] && [ -f "$task_dir/pause-$note_time.md" ]; }
note_kept() { [ -f "$task_dir/pause.md" ] && [ ! -e "$task_dir/pause-$note_time.md" ]; }

for shell in $test_shells; do
  run_restore "$shell" cancelled cancelled executing
  assert "$shell: a status that is not paused stays" '[ "$rc" = 0 ] && [ "$(fm_get "$task_dir/spec.md" status)" = cancelled ] && [ -z "$(fm_get "$task_dir/spec.md" paused_from)" ] && renamed'
  run_restore "$shell" normal paused waiting-user
  assert "$shell: paused restores paused_from" '[ "$rc" = 0 ] && [ "$(fm_get "$task_dir/spec.md" status)" = waiting-user ] && [ -z "$(fm_get "$task_dir/spec.md" paused_from)" ] && renamed'
  run_restore "$shell" typo paused exectuing
  assert "$shell: a typo stops the block and keeps paused_from and the note" '[ "$rc" != 0 ] && [ "$(fm_get "$task_dir/spec.md" status)" = paused ] && [ "$(fm_get "$task_dir/spec.md" paused_from)" = exectuing ] && note_kept'
  run_restore "$shell" empty paused ''
  assert "$shell: an empty paused_from with no answer stops the block" '[ "$rc" != 0 ] && [ "$(fm_get "$task_dir/spec.md" status)" = paused ] && note_kept'
  run_restore "$shell" user paused '' drafting
  assert "$shell: the user status wins" '[ "$rc" = 0 ] && [ "$(fm_get "$task_dir/spec.md" status)" = drafting ] && renamed'
  pause_layout=folder run_restore "$shell" job paused waiting-user
  assert "$shell: a task job folder is renamed to pause-<time>" '[ "$rc" = 0 ] && [ "$(fm_get "$task_dir/spec.md" status)" = waiting-user ] && [ ! -e "$task_dir/pause" ] && [ -f "$task_dir/pause-$note_time/job.md" ]'
  pause_layout=folder run_restore "$shell" jobtypo paused exectuing
  assert "$shell: a typo keeps the task job folder" '[ "$rc" != 0 ] && [ -f "$task_dir/pause/job.md" ] && [ ! -e "$task_dir/pause-$note_time" ]'
done

# The parent of the shell that runs the trace block is the session. Its command line holds the folder, so it must not be listed.
# Its child holds the folder too and must be listed as traced. The shell that runs the block holds "grep -F", so the block skips it.
trace_folder="$work_dir/trace folder"
trace_block="$(sh_block_after "$pause_skill" 'Run this in one Bash call. It lists the candidates' | sed "s|<path>|$trace_folder|g")"
session_script='echo "session=$$"
"$0" -c "sleep 5; :" "$1" 2>/dev/null & child=$!
echo "child=$child"
"$0" -c "$TRACE_BLOCK"
pkill -P "$child" sleep 2>/dev/null || true
kill "$child" 2>/dev/null || true
:'
for shell in $test_shells; do
  trace_out="$(TRACE_BLOCK="$trace_block" bash -c "$session_script" "$shell" "$trace_folder")"
  session_pid="$(sed -n 's/^session=//p' <<<"$trace_out")"
  child_pid="$(sed -n 's/^child=//p' <<<"$trace_out")"
  assert "$shell: the trace lists a child of the session as traced" '[ -n "$child_pid" ] && grep -q "^traced $child_pid " <<<"$trace_out"'
  assert "$shell: the trace never lists the session process" '[ -n "$session_pid" ] && ! grep -qE "^(traced|other) $session_pid " <<<"$trace_out"'
done

# A task pause that did not finish leaves pause/ behind. The next pause renames it and writes a fresh pause/.
task_folder_block="$(sh_block_after "$pause_skill" 'For a task pause, create the folder in one Bash call')"
assert "task folder block is in the skill text" 'grep -qF "pause-abandoned-" <<<"$task_folder_block"'
for shell in $test_shells; do
  task_dir="$work_dir/$shell-abandoned/my task"
  mkdir -p "$task_dir/pause/agents"; printf '# Job: old\n' >"$task_dir/pause/job.md"
  rc=0; "$shell" -c "task_dir='$task_dir'
$task_folder_block" >/dev/null 2>&1 || rc=$?
  abandoned_jobs="$(find "$task_dir" -maxdepth 2 -path '*/pause-abandoned-*/job.md' | wc -l | tr -d ' ')"
  assert "$shell: an unfinished pause/ becomes pause-abandoned-<time> and a fresh pause/ is made" '[ "$rc" = 0 ] && [ -d "$task_dir/pause/agents" ] && [ ! -e "$task_dir/pause/job.md" ] && [ "$abandoned_jobs" = 1 ]'
done

# The redact block runs over job.md and every file under agents/, and reports a file it cannot redact.
redact_block="$(sh_block_after "$pause_skill" 'Redact the job, for a task job and a session job alike')"
assert "redact block is in the skill text" 'grep -qF "redact-log.sh" <<<"$redact_block"'
for shell in $test_shells; do
  job_dir="$work_dir/$shell-redact/live job"
  mkdir -p "$job_dir/agents" "$job_dir-empty/agents"
  printf -- '- folder: /x/app\nAuthorization: Bearer abc123\n' >"$job_dir/job.md"
  printf 'url https://x.test/?password=hunter2\n' >"$job_dir/agents/reviewer.md"
  printf 'api_key: zzz\n' >"$job_dir/agents/locked.md"; chmod 000 "$job_dir/agents/locked.md"
  redact_out="$("$shell" -c "scripts='$repo_root/scripts'
$(sed "s|<abs job folder>|$job_dir|g" <<<"$redact_block")" 2>&1)" || true
  chmod 600 "$job_dir/agents/locked.md"
  assert "$shell: job.md and agents/ are redacted in place" 'grep -qF "[REDACTED]" "$job_dir/job.md" && ! grep -qF "abc123" "$job_dir/job.md" && grep -qxF -- "- folder: /x/app" "$job_dir/job.md" && ! grep -qF "hunter2" "$job_dir/agents/reviewer.md"'
  assert "$shell: a file that cannot be redacted is reported and kept" 'grep -qF "redaction failed: $job_dir/agents/locked.md" <<<"$redact_out" && grep -qF "zzz" "$job_dir/agents/locked.md"'
  printf 'token: abc\n' >"$job_dir-empty/job.md"
  rc=0; "$shell" -c "scripts='$repo_root/scripts'
$(sed "s|<abs job folder>|$job_dir-empty|g" <<<"$redact_block")" >/dev/null 2>&1 || rc=$?
  assert "$shell: an empty agents/ folder is fine" '[ "$rc" = 0 ] && ! grep -qF "abc" "$job_dir-empty/job.md"'
done

# The job.json block writes a session job that task-state.py check proves, with the stopped agents and shells.
job_json_block="$(sh_block_after "$pause_skill" 'Write `job.json` next to `job.md`')"
assert "job.json block is in the skill text" 'grep -qF "task-state.py\" job" <<<"$job_json_block"'
for shell in $test_shells; do
  job_dir="$work_dir/$shell-job-json/live job"; mkdir -p "$job_dir"
  filled_block="$(sed -e "s|<abs job folder>|$job_dir|g" -e "s|<the first of the next steps>|run the tests|g" -e "s|<name>|builder|g" -e "s|<command> in <folder>|npm run dev in /x/app|g" <<<"$job_json_block")"
  rc=0; "$shell" -c "scripts='$repo_root/scripts'
$filled_block" >/dev/null 2>&1 || rc=$?
  assert "$shell: the block writes job.json that passes the check" '[ "$rc" = 0 ] && python3 "$repo_root/scripts/task-state.py" check "$job_dir/job.json" >/dev/null'
  assert "$shell: job.json holds the next step, the agent, the shell, and null task fields" '[ "$(jq -r .handoff.next "$job_dir/job.json")" = "run the tests" ] && [ "$(jq -r .agents[0] "$job_dir/job.json")" = builder ] && [ "$(jq -r .shells[0] "$job_dir/job.json")" = "npm run dev in /x/app" ] && [ "$(jq -r .task_id "$job_dir/job.json")" = null ]'
done
finish
