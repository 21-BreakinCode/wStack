#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
fixture_dir="$work_dir/tests with space"; mkdir -p "$fixture_dir"
lane_log="$work_dir/lane.log"
unset WSTACK_TEST_JOBS WSTACK_TEST_SLOWDOWN  # the outer run's values must not reach the runs below

printf '#!/usr/bin/env bash\necho "a ran"\n' > "$fixture_dir/test_a.sh"
printf '#!/usr/bin/env bash\necho "b ran"\nexit 3\n' > "$fixture_dir/test_b.sh"
for name in c d; do  # two serial files: each writes its start and end, with a pause between
  printf '#!/usr/bin/env bash\n# test-lane: serial (shares a fixed resource)\necho "start %s" >> "%s"\nsleep 1\necho "end %s" >> "%s"\n' \
    "$name" "$lane_log" "$name" "$lane_log" > "$fixture_dir/test_$name.sh"
done

status=0; output="$(/bin/bash "$repo_root/tests/run-all.sh" "$fixture_dir" 2>&1)" || status=$?
assert "a failed file makes the run exit 1" '[ "$status" = 1 ]'
assert "each file prints its output under its own header" '[[ "$output" == *"== test_a.sh"$'"'"'\n'"'"'"a ran"* ]] && [[ "$output" == *"== test_b.sh"$'"'"'\n'"'"'"b ran"* ]]'
assert "the summary names the failed file and its exit" '[[ "$output" == *"Failed files: test_b.sh (exit 3)"* ]]'
assert "the summary lists the slowest files and the count" '[[ "$output" == *"Slowest files:"* ]] && [[ "$output" == *"4 files in "*"s with 8 jobs."* ]]'
assert "the serial files run one after another" '[ "$(tr "\n" " " < "$lane_log")" = "start c end c start d end d " ]'

rm "$fixture_dir/test_b.sh"
status=0; output="$(/bin/bash "$repo_root/tests/run-all.sh" "$fixture_dir" 2>&1)" || status=$?
assert "all files pass: exit 0 and a pass line" '[ "$status" = 0 ] && [[ "$output" == *"All files passed."* ]]'

assert "the run records each file's time for the next run" 'grep -qx "[0-9]* test_a.sh" "$fixture_dir/.last-times"'
order_dir="$work_dir/order"; mkdir -p "$order_dir"; order_log="$work_dir/order.log"
for name in a z; do printf '#!/usr/bin/env bash\necho %s >> "%s"\n' "$name" "$order_log" > "$order_dir/test_$name.sh"; done
printf '1 test_a.sh\n9 test_z.sh\n' > "$order_dir/.last-times"
WSTACK_TEST_JOBS=1 /bin/bash "$repo_root/tests/run-all.sh" "$order_dir" > /dev/null 2>&1
assert "the file that was slowest last time starts first" '[ "$(tr "\n" " " < "$order_log")" = "z a " ]'

printf '1 test_a.sh\n9 test_z.sh\n' > "$order_dir/.last-times"
printf '#!/usr/bin/env bash\necho n >> "%s"\n' "$order_log" > "$order_dir/test_n.sh"; : > "$order_log"
WSTACK_TEST_JOBS=1 /bin/bash "$repo_root/tests/run-all.sh" "$order_dir" > /dev/null 2>&1
assert "a new file with no time yet starts before the timed files" '[ "$(tr "\n" " " < "$order_log")" = "n z a " ]'

crash_dir="$work_dir/crash"; mkdir -p "$crash_dir"
printf '#!/usr/bin/env bash\necho "a ran"\n' > "$crash_dir/test_a.sh"
printf '#!/usr/bin/env bash\nkill -9 $PPID\n' > "$crash_dir/test_k.sh"  # kills the job wrapper of the runner
status=0; output="$(/bin/bash "$repo_root/tests/run-all.sh" "$crash_dir" 2>&1)" || status=$?
assert "a killed job wrapper still prints the other logs and names the file that did not run" \
  '[ "$status" = 1 ] && [[ "$output" == *"== test_a.sh"$'"'"'\n'"'"'"a ran"* ]] && [[ "$output" == *"Failed files: test_k.sh (did not run)"* ]]'

status=0; output="$(WSTACK_TEST_JOBS=many /bin/bash "$repo_root/tests/run-all.sh" "$fixture_dir" 2>&1)" || status=$?
assert "a bad WSTACK_TEST_JOBS exits 2 and names the value" '[ "$status" = 2 ] && [[ "$output" == *"WSTACK_TEST_JOBS must be a whole number above 0, not '"'"'many'"'"'"* ]]'

mkdir "$work_dir/empty"
status=0; output="$(/bin/bash "$repo_root/tests/run-all.sh" "$work_dir/empty" 2>&1)" || status=$?
assert "a folder with no test files exits 2 and says so" '[ "$status" = 2 ] && [[ "$output" == *"no test_*.sh files in"* ]]'

# A port fixed in the test file, or picked in it and bound later, can clash with another file that runs at the same time.
# A server that binds port 0 itself, as scripts/lib/static_server.sh does, needs no serial lane.
unmarked_port_files=""; port_file_count=0
while IFS= read -r port_file; do
  port_file_count=$((port_file_count + 1))
  grep -q "^# test-lane: serial" "$port_file" || unmarked_port_files+="$port_file "
done < <(grep -lE "port=[0-9]{4,5}\$|free_port|getsockname" "$repo_root"/tests/test_*.sh | grep -v "/test_run_all.sh\$")
assert "each file that binds a port it chose first is in the serial lane (unmarked: ${unmarked_port_files:-none})" \
  '[ "$port_file_count" -gt 0 ] && [ -z "$unmarked_port_files" ]'

finish
