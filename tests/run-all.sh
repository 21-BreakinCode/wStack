#!/usr/bin/env bash
# Runs every tests/test_*.sh, WSTACK_TEST_JOBS (default 8) files at a time.
# A file with the line "# test-lane: serial" shares herdr or a fixed port, so all such files run one after another in one lane.
# Usage: run-all.sh [<tests dir>]. Prints each file's output as one block, then the slowest files, and exits 1 if any file failed.
set -euo pipefail

if [ "${1-}" = --job ]; then  # internal: run-all.sh --job <results dir> <test file | serial>
  results_dir="$2"
  if [ "$3" = serial ]; then
    job_files=(); while IFS= read -r test_file; do job_files+=("$test_file"); done < "$results_dir/serial.list"
  else
    job_files=("$3")
  fi
  for test_file in "${job_files[@]}"; do
    name="$(basename "$test_file" .sh)"
    started=$SECONDS; status=0
    bash "$test_file" > "$results_dir/$name.log" 2>&1 || status=$?  # handled: the status is written and reported below
    echo "$status $((SECONDS - started))" > "$results_dir/$name.result"
  done
  exit 0
fi

tests_dir="$(cd "${1:-$(dirname "${BASH_SOURCE[0]}")}" && pwd)"
jobs="${WSTACK_TEST_JOBS:-8}"
case "$jobs" in ''|*[!0-9]*|0) echo "run-all.sh: WSTACK_TEST_JOBS must be a whole number above 0, not '$jobs'" >&2; exit 2 ;; esac
results_dir="$(mktemp -d)"
trap 'rm -rf "$results_dir"' EXIT
# Files that share the CPU run slower, so each wall-clock limit (time_limit_ms in _assert.sh) gets three times longer.
[ "$jobs" = 1 ] || export WSTACK_TEST_SLOWDOWN="${WSTACK_TEST_SLOWDOWN:-3}"
# One download cache for every file, though each file sets its own HOME: the diagram bundle is about 20 MB.
export WSTACK_CACHE_DIR="${WSTACK_CACHE_DIR:-$tests_dir/.cache}"

all_files=(); job_list=()
: > "$results_dir/serial.list"
for test_file in "$tests_dir"/test_*.sh; do
  [ -e "$test_file" ] || { echo "run-all.sh: no test_*.sh files in $tests_dir" >&2; exit 2; }
  all_files+=("$test_file")
  if grep -qx '# test-lane: serial.*' "$test_file"; then echo "$test_file" >> "$results_dir/serial.list"; else job_list+=("$test_file"); fi
done
[ ! -s "$results_dir/serial.list" ] || job_list=(serial ${job_list[@]+"${job_list[@]}"})
# The slowest jobs start first, by the times of the last run, so no long file starts last.
# A file with no time yet starts first of all, because it can be slow.
last_times="$tests_dir/.last-times"
if [ -f "$last_times" ]; then
  sorted_jobs=()
  while IFS= read -r job; do sorted_jobs+=("$job"); done < <(
    printf '%s\n' "${job_list[@]}" | awk -v times="$last_times" -v lane="$results_dir/serial.list" '
      BEGIN { while ((getline line < times) > 0) { split(line, part, " "); seconds[part[2]] = part[1] }
              while ((getline path < lane) > 0) { n = split(path, bits, "/"); lane_seconds += seconds[bits[n]] } }
      { n = split($0, bits, "/"); cost = ($0 == "serial") ? lane_seconds : ((bits[n] in seconds) ? seconds[bits[n]] : 99999)
        printf "%09.1f %06d %s\n", cost, NR, $0 }' | sort -k1,1r -k2,2n | cut -d" " -f3-)
  job_list=("${sorted_jobs[@]}")
fi

started=$SECONDS
xargs_status=0
printf '%s\0' "${job_list[@]}" | xargs -0 -n 1 -P "$jobs" bash "${BASH_SOURCE[0]}" --job "$results_dir" || xargs_status=$?  # handled: named below, and each file without a result fails
[ "$xargs_status" = 0 ] || echo "run-all.sh: a job wrapper stopped early (xargs exit $xargs_status). Each file that has no result is listed as did not run."

failed=(); timings=""
for test_file in "${all_files[@]}"; do
  name="$(basename "$test_file" .sh)"
  echo "== $name.sh"
  if [ ! -f "$results_dir/$name.result" ] || ! read -r status seconds < "$results_dir/$name.result"; then
    echo "run-all.sh: $name.sh did not run"; failed+=("$name.sh (did not run)"); continue
  fi
  cat "$results_dir/$name.log"
  [ "$status" = 0 ] || failed+=("$name.sh (exit $status)")
  timings+="$seconds $name.sh"$'\n'
done

printf '%s' "$timings" > "$last_times"
echo ""
echo "Slowest files:"
printf '%s' "$timings" | sort -rn | awk 'NR <= 10 { printf "  %4ss  %s\n", $1, $2 }'
echo "${#all_files[@]} files in $((SECONDS - started))s with $jobs jobs."
if [ "${#failed[@]}" -gt 0 ]; then
  echo "Failed files: ${failed[*]}"
  exit 1
fi
echo "All files passed."
