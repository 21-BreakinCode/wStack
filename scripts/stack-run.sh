#!/usr/bin/env bash
# Usage: stack-run.sh <stack id> [--feature <file>] [--scenario <name>] [--bundle <dir>]
#                     [--task <task id> --task-dir <dir>]
# Runs the scenarios of a stack that is up and writes the evidence (spec sections 11 to 13). Steps:
#   1. Checks: status up, a valid record for each tree (stack_records.py missing-trees), no tree HEAD change since
#      the build. A failed check exits 3: run /build-stack.
#   2. The runner in the pinned python image on the stack network (ruling R100). Its output goes through the redact
#      step in the tools container, so only redacted text prints (ruling R101).
#   3. stack-collect.sh writes the bundle and scans it. A failure deletes the bundle.
#   4. Coverage and 5. report.md and report.html in the bundle (ruling R102).
#   6. The pass stamp, when every runnable scenario passed, coverage has no gaps, and the collect passed (R103).
# The bundle folder is --bundle, else ~/.wstack/stacks/<id>/runs/<UTC timestamp>. It must be new or empty (R98).
# Exit 0 pass (stamp written), 1 fail or a Docker error, 2 bad call, 3 run /build-stack first.
set -euo pipefail

usage() {
  echo "usage: stack-run.sh <stack id> [--feature <file>] [--scenario <name>] [--bundle <dir>]" \
    "[--task <task id> --task-dir <dir>]" >&2
  exit 2
}
bad_call() { echo "stack-run: $1" >&2; exit 2; }
rebuild() { printf '%s\n' "$1" "stack-run: run /build-stack"; exit 3; }
# lib/stack-evidence.sh calls fail when the stack has no compose files or no render volume: the stack is not up.
fail() { rebuild "stack-run: $1"; }

[ $# -ge 1 ] || usage
stack_id="$1"
shift
feature="" scenario="" bundle_dir="" task_args=()
while [ $# -gt 0 ]; do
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
[[ "$stack_id" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || bad_call "bad stack id: $stack_id"
[ -z "$feature" ] || [ -f "$feature" ] || bad_call "no feature file: $feature"
[ -z "$scenario" ] || [[ "$scenario" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || bad_call "bad scenario name: $scenario"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
stack_dir="$script_dir/stack"
report_py="$stack_dir/stack_report.py"
state_dir="$(python3 "$stack_dir/stack_state.py" state-dir "$stack_id")"
[ -n "$bundle_dir" ] || bundle_dir="$state_dir/runs/$(date -u +%Y%m%dT%H%M%SZ)"
[ ! -e "$bundle_dir" ] || { [ -d "$bundle_dir" ] && [ -z "$(ls -A "$bundle_dir")" ]; } \
  || bad_call "the bundle folder is not empty: $bundle_dir"

# Check 1 (ruling R99 for the records)
plan_status="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("status") or "")' \
  "$state_dir/plan.json" 2>/dev/null)" || plan_status=""
[ "$plan_status" = up ] || rebuild "stack-run: stack $stack_id is not up"
status=0
lines="$(python3 "$stack_dir/stack_records.py" missing-trees "$stack_id" ${task_args[@]+"${task_args[@]}"})" \
  || status=$?
case "$status" in 0) ;; 1) rebuild "$lines" ;; *) exit 2 ;; esac
status=0
lines="$(python3 "$report_py" heads "$stack_id")" || status=$?
case "$status" in 0) ;; 1) rebuild "$lines" ;; *) exit 2 ;; esac
docker info >/dev/null 2>&1 || { echo "stack-run: Docker is not running"; exit 1; }
source "$script_dir/lib/stack-evidence.sh"
evidence_init "$stack_id"

run_id="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
runner_name="wstack-$stack_id-runner-$run_id"
mkdir -p "$bundle_dir"
bundle_dir="$(cd "$bundle_dir" && pwd -P)"
work_dir="$(mktemp -d)"
is_collected=no
# The bundle folder stays only when stack-collect.sh wrote a clean bundle into it. R98 made sure it was new or empty.
trap 'docker rm -f "$runner_name" >/dev/null 2>&1 || true; rm -rf "$work_dir"
  [ "$is_collected" = yes ] || rm -rf "$bundle_dir"' EXIT
trap 'exit 130' INT TERM
args_text="$(python3 "$report_py" runner "$stack_id" "$bundle_dir" "$run_id" "$runner_name" "$feature" "$scenario")" \
  || exit 2
runner_args=()
while IFS= read -r line; do runner_args+=("$line"); done <<< "$args_text"

# Step 2. shortcut: the redact step prints when the runner ends, not line by line; stream it if runs get long.
echo "stack-run: running the scenarios; the redacted runner output prints when the run ends"
set +e
docker run "${runner_args[@]}" </dev/null 2>&1 | redact_step - none text cat
statuses=("${PIPESTATUS[@]}")
set -e
[ "${statuses[1]}" = 0 ] || { echo "stack-run: the redact step failed, so the runner output stays hidden"; exit 1; }
[ "${statuses[0]}" -le 1 ] || { echo "stack-run: the runner failed with exit ${statuses[0]}"; exit 1; }
[ -f "$bundle_dir/results.json" ] || { echo "stack-run: the runner wrote no results.json"; exit 1; }
# stack-collect.sh needs a new or empty bundle folder, so results.json waits outside it.
mv "$bundle_dir/results.json" "$work_dir/results.json"

# Step 3
"$BASH" "$stack_dir/stack-collect.sh" "$stack_id" "$bundle_dir" "$work_dir/results.json" \
  || { echo "stack-run: stack-collect.sh failed, so there is no report and no stamp"; exit 1; }
is_collected=yes

# Steps 4 and 5
status=0
python3 "$report_py" report "$stack_id" "$bundle_dir" "$work_dir/results.json" || status=$?
[ "$status" -le 1 ] || { echo "stack-run: the report failed: $bundle_dir"; exit 1; }
is_ready="$status"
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

# Step 6
if [ "$is_ready" = 0 ] && python3 "$report_py" stamp "$stack_id" "$bundle_dir/results.json"; then
  echo "stack-run: pass: $bundle_dir"
  exit 0
fi
echo "stack-run: fail, no pass stamp: $bundle_dir"
exit 1
