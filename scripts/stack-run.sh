#!/usr/bin/env bash
# Usage: stack-run.sh <stack id> [--feature <file>] [--scenario <name>] [--bundle <dir> [--fresh-bundle]]
#                     [--task <task id> --task-dir <dir>]
# Runs the scenarios of a stack that is up and writes the evidence (spec sections 11 to 13). Steps:
#   1. Checks: status up and a valid record for each tree (stack_records.py missing-trees): else exit 3, run
#      /wstack:stack. Each chosen tree id equals built.json from stack-up: else exit 5, run stack-build.sh again
#      (R143, R150).
#   2. The runner in the pinned python image on the stack network (ruling R100). Its output goes through the redact
#      step in the tools container, so only redacted text prints (ruling R101). stack_jobs.py runs next to it and
#      starts each stack.run job; the job logs go to logs/jobs/ in the bundle after step 3.
#   3. stack-collect.sh writes the bundle and scans it. A failure deletes the bundle.
#   4. Coverage and 5. report.md and report.html in the bundle (ruling R102), then the scan once more (R140).
#   6. The pass stamp, when a scenario ran, every runnable scenario passed, coverage has no gaps, both scans passed
#      (R103), and the run had no --feature or --scenario (R144). It holds the tree ids of built.json.
#      A full run that does not pass removes stamp.json (R159).
# The bundle folder is --bundle, else ~/.wstack/stacks/<id>/runs/<UTC timestamp>. It must be new or empty (R98).
# --fresh-bundle deletes it first, only inside /tmp/wstack-evidence/ or the stack's runs folder (R150).
# Exit 0 pass (stamp written), 1 fail or a Docker error, 2 bad call, 3 run /wstack:stack first, 5 a tree changed since
# the build: run stack-build.sh again (R138, R150).
set -euo pipefail

usage() {
  echo "usage: stack-run.sh <stack id> [--feature <file>] [--scenario <name>] [--bundle <dir> [--fresh-bundle]]" \
    "[--task <task id> --task-dir <dir>]" >&2
  exit 2
}
bad_call() { echo "stack-run: $1" >&2; exit 2; }
rebuild() { printf '%s\n' "$1" "stack-run: run /wstack:stack"; exit 3; }
# lib/stack-evidence.sh calls fail when the stack has no compose files or no render volume: the stack is not up.
fail() { rebuild "stack-run: $1"; }

[ $# -ge 1 ] || usage
stack_id="$1"
shift
feature="" scenario="" bundle_dir="" task_args=() is_fresh=no
while [ $# -gt 0 ]; do
  if [ "$1" = --fresh-bundle ]; then
    is_fresh=yes
    shift
    continue
  fi
  [ $# -ge 2 ] || usage
  case "$1" in
    --feature) feature="$2" ;;
    --scenario) scenario="$2" ;;
    --bundle) bundle_dir="$2" ;;
    --task)
      { [ $# -ge 4 ] && [ "$3" = --task-dir ]; } || usage
      task_args=(--task "$2" --task-dir "$4")
      shift 2 ;;
    *) usage ;;
  esac
  shift 2
done
# the pattern of stack_state.STACK_ID
[[ "$stack_id" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || bad_call "bad stack id: $stack_id"
[ -z "$feature" ] || [ -f "$feature" ] || bad_call "no feature file: $feature"
[ -z "$scenario" ] || [[ "$scenario" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || bad_call "bad scenario name: $scenario"

script_dir="${BASH_SOURCE[0]}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
stack_dir="$script_dir/stack"
report_py="$stack_dir/stack_report.py"
state_dir="$(python3 "$stack_dir/stack_state.py" state-dir "$stack_id")"
[ -n "$bundle_dir" ] || bundle_dir="$state_dir/runs/$(date -u +%Y%m%dT%H%M%SZ)"
# Python checks the resolved path and deletes with shutil.rmtree (ruling R150).
[ "$is_fresh" = no ] || python3 "$report_py" fresh-bundle "$stack_id" "$bundle_dir" || exit 2
[ ! -e "$bundle_dir" ] || { [ -d "$bundle_dir" ] && [ -z "$(ls -A "$bundle_dir")" ]; } \
  || bad_call "the bundle folder is not empty: $bundle_dir"

# Check 1 (ruling R99 for the records)
plan_status=""
if [ -f "$state_dir/plan.json" ]; then  # no plan.json means not up, and the rebuild line below says so
  plan_status="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("status") or "")' \
    "$state_dir/plan.json")" || rebuild "stack-run: plan.json of stack $stack_id cannot be read (see the error above)"
fi
[ "$plan_status" = up ] || rebuild "stack-run: stack $stack_id is not up"
status=0
lines="$(python3 "$stack_dir/stack_records.py" missing-trees "$stack_id" ${task_args[@]+"${task_args[@]}"})" \
  || status=$?
case "$status" in 0) ;; 1) rebuild "$lines" ;; *) exit 2 ;; esac
status=0
lines="$(python3 "$report_py" stale "$stack_id")" || status=$?
case "$status" in 0) ;; 1) printf '%s\n' "$lines"; exit 5 ;; *) exit 2 ;; esac
docker info >/dev/null 2>&1 || { echo "stack-run: Docker is not running"; exit 1; } # handled: names Docker and exits 1
source "$script_dir/lib/stack-evidence.sh"
evidence_init "$stack_id"

run_id="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
runner_name="wstack-$stack_id-runner-$run_id"
mkdir -p "$bundle_dir"
bundle_dir="$(cd "$bundle_dir" && pwd -P)"
work_dir="$(cd "$(mktemp -d)" && pwd -P)"
# stack.run (spec section 11): the runner writes request files into jobs/, and stack_jobs.py on the host starts each
# job and keeps its redacted log in job-logs/ until the bundle exists. The runner gets no Docker access.
jobs_dir="$work_dir/jobs" job_log_dir="$work_dir/job-logs" jobs_pid=""
stop_jobs() {
  [ -n "$jobs_pid" ] || return 0 # expected: no jobs process was started
  kill "$jobs_pid" 2>/dev/null || true # expected: the jobs process may be gone
  wait "$jobs_pid" 2>/dev/null || true # expected: the jobs process may be gone
  jobs_pid=""
}
is_clean=no is_pass=no is_full_run=yes
[ -z "$feature$scenario" ] || is_full_run=no
# Ruling R159: a full run that does not pass removes the old stamp, because the feature files sit outside the tree id.
remove_stamp() {
  [ "$is_full_run" = yes ] && [ "$is_pass" = no ] && [ -e "$state_dir/stamp.json" ] || return 0 # expected: a passing, partial, or stampless run keeps the stamp
  rm -f "$state_dir/stamp.json"
  echo "stamp removed: the last full run did not pass"
}
# The bundle folder stays only when both scans passed. R98 made sure it was new or empty.
trap 'docker rm -f "$runner_name" >/dev/null 2>&1 || true; stop_jobs; rm -rf "$work_dir" # expected: cleanup of a runner that may not exist
  [ "$is_clean" = yes ] || rm -rf "$bundle_dir"; remove_stamp' EXIT
trap 'exit 130' INT TERM
# Ruling R157: no fault, call line, tap line, or stack.stub entry of an earlier run carries over. Each file keeps its owner.
docker run --rm --label "wstack.stack=$stack_id" --network none -v "$volume:/render" "$tools_image" sh -c \
  'for f in /render/recorder/calls.jsonl /render/taps/messages.jsonl; do [ ! -e "$f" ] || : > "$f"; done # expected: no file means nothing to empty
  [ ! -e /render/recorder/fault.json ] || echo "{}" > /render/recorder/fault.json
  rm -f /render/stubs/runtime.json' >/dev/null 2>&1 \
  || { echo "stack-run: the recorder files of the last run could not be emptied"; exit 1; } # handled: names the problem and exits 1
args_text="$(python3 "$report_py" runner "$stack_id" "$bundle_dir" "$run_id" "$runner_name" "$feature" "$scenario" \
  "$jobs_dir")" || exit 2
runner_args=()
while IFS= read -r line; do runner_args+=("$line"); done <<< "$args_text"

# Every redact step from here on (the runner output, the job logs, stack-collect.sh, step 5) and both scans read
# public-texts.txt (stack_redact.py), so it is written before the runner starts.
python3 "$report_py" public-texts "$stack_id" > "$state_dir/public-texts.txt" \
  || { echo "stack-run: the public texts of the stack could not be read"; exit 1; }
# Step 2. shortcut: the redact step prints when the runner ends, not line by line; stream it if runs get long.
echo "stack-run: running the scenarios; the redacted runner output prints when the run ends"
mkdir -p "$jobs_dir" "$job_log_dir"
python3 "$stack_dir/stack_jobs.py" watch "$stack_id" "$run_id" "$jobs_dir" "$job_log_dir" </dev/null &
jobs_pid=$!
set +e
docker run "${runner_args[@]}" </dev/null 2>&1 | redact_step - none text cat
statuses=("${PIPESTATUS[@]}")
set -e
stop_jobs
[ "${statuses[1]}" = 0 ] || { echo "stack-run: the redact step failed, so the runner output stays hidden"; exit 1; }
[ "${statuses[0]}" -le 1 ] || { echo "stack-run: the runner failed with exit ${statuses[0]}"; exit 1; }
[ -f "$bundle_dir/results.json" ] || { echo "stack-run: the runner wrote no results.json"; exit 1; }
# stack-collect.sh needs a new or empty bundle folder, so results.json waits outside it.
mv "$bundle_dir/results.json" "$work_dir/results.json"

# Step 3
"$BASH" "$stack_dir/stack-collect.sh" "$stack_id" "$bundle_dir" "$work_dir/results.json" \
  || { echo "stack-run: stack-collect.sh failed, so there is no report and no stamp"; exit 1; }
# The job logs are redacted already. The scan of ruling R140 covers them.
for file in "$job_log_dir"/*.log; do
  [ -f "$file" ] || continue
  mkdir -p "$bundle_dir/logs/jobs"
  cp "$file" "$bundle_dir/logs/jobs/"
done

# Steps 4 and 5
status=0
python3 "$report_py" report "$stack_id" "$bundle_dir" "$work_dir/results.json" "$work_dir/report" || status=$?
[ "$status" -le 1 ] || { echo "stack-run: the report failed: $bundle_dir"; exit 1; }
is_ready="$status"
# report.md and results.json get the value pass of the redact step, so the scan below sees them as redacted text.
# Not the name rule: it cuts a table row at a key path such as db-secret/production_password: and report.html then
# fails. Each text in them is a name, a ref, a scenario header, or runner output that is in results.json too.
# report.html comes from the redacted report.md.
step_args=(-v "$bundle_dir:/bundle")
redact_step results.json none value cat < "$work_dir/report/results.json" \
  || { echo "stack-run: the redact step failed for results.json: $bundle_dir"; exit 1; }
redact_step report.md none value cat < "$work_dir/report/report.md" \
  || { echo "stack-run: the redact step failed for report.md: $bundle_dir"; exit 1; }
render_status=0
render_out="$("$BASH" "$script_dir/render-page.sh" "$bundle_dir/report.md" "$bundle_dir/report.html" 2>&1 >/dev/null)" \
  || render_status=$?
# render-page.sh exits 1 for a page wider than 375 px, and 2 for a failed render or a failed width check
if [ ! -s "$bundle_dir/report.html" ]; then
  printf '%s\n' "$render_out" "stack-run: render-page.sh failed: the bundle has report.md only"
elif [ "$render_status" = 0 ]; then
  echo "stack-run: wrote report.html"
else
  echo "stack-run: wrote report.html; its 375 px width check exited $render_status"
fi
# Ruling R140: the scan once more, now with report.md, report.html, and the final results.json. It prints the file,
# line, and Vault ref of each hit, never a form. Any exit but 0 is not clean.
status=0
evidence_run none python -I /scripts/stack/stack_redact.py scan /bundle </dev/null || status=$?
if [ "$status" != 0 ]; then
  # the summary lines hold counts only, from the redacted report.md, so the outcome stays visible
  grep -E '^- (Result|Scenarios|Coverage gaps):' "$bundle_dir/report.md" 2>/dev/null | sed 's/^- /stack-run: /' || true # expected: no report.md or no matching line is normal
  echo "stack-run: the scan exited $status: the bundle is deleted"
  exit 1
fi
is_clean=yes

# Step 6
if [ -n "$feature$scenario" ]; then
  echo "stack-run: partial run: no stamp"  # ruling R144: the stamp needs every scenario of every feature file
  is_ready=1
fi
if [ "$is_ready" = 0 ] && python3 "$report_py" stamp "$stack_id" "$bundle_dir/results.json"; then
  is_pass=yes
  echo "stack-run: pass: $bundle_dir"
  exit 0
fi
echo "stack-run: fail, no pass stamp: $bundle_dir"
exit 1
