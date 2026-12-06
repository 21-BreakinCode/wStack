#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"; mkdir -p "$HOME"
lib_dir="$repo_root/scripts/lib"
record="$repo_root/scripts/risk-record.sh"
mode="$repo_root/scripts/wstack-mode.sh"
contract="$HOME/.wstack/risk-contract.json"
service_dir="/w/example-service"

run_py() {  # <python code> [args...]: runs the code with risk_contract imported as rc
  local code="$1"; shift
  python3 -c "import sys; sys.path.insert(0, sys.argv[1]); import risk_contract as rc
$code" "$lib_dir" "$@"
}
exit_code_of() { "$@" >/dev/null 2>&1 && echo 0 || echo $?; }
judge_record() {  # <command> <undo> <reach>
  "$BASH" "$record" --source judge --cwd "$service_dir" --command "$1" --category test \
    --undo "$2" --reach "$3" --undo-steps "revert it" --reason "test judgment"
}
append_aged() {  # <minutes ago> <command>: a proceed judgment written with an old time
  run_py 'from datetime import datetime, timedelta, timezone
aged = datetime.now(timezone.utc) - timedelta(minutes=int(sys.argv[2]))
rc.append({"time": aged.strftime("%Y-%m-%dT%H:%M:%SZ"), "source": "judge", "cwd": sys.argv[4],
  "command": sys.argv[3], "category": "test", "undo": "yes", "undo_steps": "revert it", "reach": "self",
  "level": 1, "decision": "proceed", "reason": "aged judgment", "task_id": None})' "$1" "$2" "$service_dir" >/dev/null
}

assert "risk_contract.py parses as Python 3.9" 'python3 -c "import ast, sys; ast.parse(open(sys.argv[1]).read(), feature_version=(3, 9))" "$lib_dir/risk_contract.py"'

levels="$(run_py 'print(" ".join(str(rc.level_for(u, r)) for u, r in
  [("yes", "local"), ("yes", "self"), ("yes", "others"), ("no", "local"), ("yes", "shared")]))' 2>&1 || true)"
assert "level_for: local 0, self 1, others 2, undo no 3, shared 3" '[ "$levels" = "0 1 2 3 3" ]'
decisions="$(run_py 'print(" ".join(rc.decision_for(s, l, q) for s, l, q in
  [("judge", 0, False), ("judge", 1, True), ("judge", 2, False), ("judge", 2, True), ("judge", 3, False),
   ("judge", 3, True), ("quiet", 2, False), ("quiet", 2, True), ("consent", 3, False), ("consent", 3, True)]))' 2>&1 || true)"
assert "decision_for: every source in both modes" \
  '[ "$decisions" = "proceed proceed proceed hold stop stop hold hold stop stop" ]'
expected_sha="$(printf '%s\n%s' "$service_dir" "git push" | shasum -a 256 | cut -d' ' -f1)"
actual_sha="$(run_py 'print(rc.command_sha(sys.argv[2], sys.argv[3]))' "$service_dir" "git push" 2>&1 || true)"
assert "command_sha is sha256 of cwd, newline, command" '[ "$actual_sha" = "$expected_sha" ]'
mkdir -p "$work_dir/real-service"; ln -s "$work_dir/real-service" "$work_dir/linked-service"
same_sha="$(run_py 'print(rc.command_sha(sys.argv[2] + "/", "x") == rc.command_sha(sys.argv[3], "x"))' \
  "$work_dir/real-service" "$work_dir/linked-service" 2>&1 || true)"
assert "command_sha: a trailing slash and a symlink spell one folder with one sha" '[ "$same_sha" = True ]'

record_out="$("$BASH" "$record" --source judge --cwd "$service_dir" --command "gh pr merge 1 --merge" \
  --category "pull request merge" --undo yes --reach self --undo-steps "git revert -m 1 <merge sha>" \
  --reason "personal repository" --task t-1 2>&1 || true)"
assert "judge record prints decision and level" '[ "$record_out" = "proceed level 1" ]'
entry_keys="$(jq -c '.[0] | keys' "$contract" 2>/dev/null || true)"
assert "entry has every shared-shape field" \
  '[ "$entry_keys" = "[\"category\",\"command\",\"command_sha\",\"cwd\",\"decision\",\"level\",\"reach\",\"reason\",\"source\",\"task_id\",\"time\",\"undo\",\"undo_steps\"]" ]'
assert "entry values" '[ "$(jq -r ".[0] | [.source, .level, .decision, .task_id, .reach, .undo] | join(\" \")" "$contract")" = "judge 1 proceed t-1 self yes" ]'
merge_sha="$(printf '%s\n%s' "$service_dir" "gh pr merge 1 --merge" | shasum -a 256 | cut -d' ' -f1)"
assert "entry command_sha" '[ "$(jq -r ".[0].command_sha" "$contract")" = "$merge_sha" ]'
assert "entry time is ISO UTC" 'jq -r ".[0].time" "$contract" | grep_all -E "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"'
contract_mode="$(stat -c %a "$contract" 2>/dev/null || stat -f %Lp "$contract" 2>/dev/null || true)"
assert "contract file mode is 0600" '[ "$contract_mode" = 600 ]'

assert "quiet record is hold level 2" '[ "$("$BASH" "$record" --source quiet --cwd "$service_dir" --command "git push" --category "git push" --reason held 2>&1)" = "hold level 2" ]'
assert "quiet entry keeps undo and reach empty" '[ "$(jq -c ".[-1] | [.undo, .reach, .task_id]" "$contract")" = "[null,null,null]" ]'
assert "consent record is stop level 3" '[ "$("$BASH" "$record" --source consent --cwd "$service_dir" --command "bash stack-confirm-tree.sh x" --category "tree approval" --reason "user yes" 2>&1)" = "stop level 3" ]'
judge_record "drop database" yes local >/dev/null 2>&1 || true
assert "judge undo no is stop level 3" '[ "$(judge_record "drop database" no local 2>&1)" = "stop level 3" ]'
assert "judge others outside quiet mode goes on" '[ "$(judge_record "gh pr comment 1" yes others 2>&1)" = "proceed level 2" ]'
mkdir -p "$HOME/.wstack" && touch "$HOME/.wstack/quiet"
assert "judge others in quiet mode is held" '[ "$(judge_record "gh pr comment 2" yes others 2>&1)" = "hold level 2" ]'
rm -f "$HOME/.wstack/quiet"

for bad_call in "--source maybe --cwd $service_dir --command x --category c --reason r" \
                "--source judge --cwd $service_dir --command x --category c --reason r" \
                "--source judge --cwd $service_dir --command x --category c --undo maybe --reach self --undo-steps s --reason r" \
                "--source quiet --cwd relative/dir --command x --category c --reason r" \
                "--source quiet --cwd $service_dir --command x --category c"; do
  set -f; bad_status="$(exit_code_of "$BASH" "$record" $bad_call)"; set +f
  assert "bad call exits 2: $bad_call" '[ "$bad_status" = 2 ]'
done

lookup() { "$BASH" "$record" lookup --cwd "$service_dir" --command "$1" 2>&1 || true; }
assert "lookup finds a fresh judgment" '[ "$(lookup "gh pr merge 1 --merge")" = proceed ]'
assert "lookup returns the newest judgment" '[ "$(lookup "drop database")" = stop ]'
assert "lookup of an unknown step is none" '[ "$(lookup "gh pr merge 9")" = none ]'
assert "lookup is bound to the folder" '[ "$("$BASH" "$record" lookup --cwd /w/other --command "gh pr merge 1 --merge" 2>&1)" = none ]'
assert "lookup ignores a quiet entry" '[ "$(lookup "git push")" = none ]'
assert "lookup ignores a consent entry" '[ "$(lookup "bash stack-confirm-tree.sh x")" = none ]'
append_aged 61 "git push origin aged" || true
assert "lookup ignores a judgment 61 minutes old" '[ "$(lookup "git push origin aged")" = none ]'
append_aged 59 "git push origin recent" || true
assert "lookup finds a judgment 59 minutes old" '[ "$(lookup "git push origin recent")" = proceed ]'
touch "$HOME/.wstack/quiet"
assert "lookup flips a level-2 proceed to hold when quiet mode turns on" '[ "$(lookup "gh pr comment 1")" = hold ]'
rm -f "$HOME/.wstack/quiet"

rm -f "$contract"
write_twenty() {  # <writer name>
  local step=1
  while [ "$step" -le 20 ]; do
    "$BASH" "$record" --source quiet --cwd "$service_dir" --command "step $1-$step" --category test --reason r >/dev/null
    step=$((step + 1))
  done
}
write_twenty a & writer_a=$!
write_twenty b & writer_b=$!
writers_ok=yes
wait "$writer_a" || writers_ok=no
wait "$writer_b" || writers_ok=no
assert "both writers finish" '[ "$writers_ok" = yes ]'
assert "2 writers with 20 entries each give 40 entries" '[ "$(jq length "$contract" 2>/dev/null)" = 40 ]'
assert "the lock folder is gone" '[ ! -e "$HOME/.wstack/risk-contract.lock" ]'

lock_dir="$HOME/.wstack/risk-contract.lock"
mkdir "$lock_dir"
"$BASH" "$record" --source quiet --cwd "$service_dir" --command "after the lock" --category test --reason r >/dev/null 2>&1 & waiting_writer=$!
sleep 1
assert "a held lock makes the writer wait" '[ "$(jq length "$contract")" = 40 ]'
rmdir "$lock_dir"
waiting_status=0; wait "$waiting_writer" || waiting_status=$?
assert "the writer goes on when the lock is free" '[ "$waiting_status" = 0 ] && [ "$(jq length "$contract")" = 41 ]'
mkdir "$lock_dir"; cp "$contract" "$work_dir/before-busy-lock"
assert "a lock younger than 30 s still waits: record exits 1 after 5 s" '[ "$(exit_code_of "$BASH" "$record" --source quiet --cwd "$service_dir" --command x --category c --reason r)" = 1 ]'
assert "a lock younger than 30 s: the file is unchanged" 'cmp -s "$contract" "$work_dir/before-busy-lock"'
python3 -c 'import os, sys, time; os.utime(sys.argv[1], (time.time() - 60, time.time() - 60))' "$lock_dir"
stale_status="$(exit_code_of "$BASH" "$record" --source quiet --cwd "$service_dir" --command "after a stale lock" --category c --reason r)"
assert "a lock older than 30 s is broken: record exits 0 and adds an entry" \
  '[ "$stale_status" = 0 ] && [ "$(jq length "$contract")" = 42 ] && [ ! -e "$lock_dir" ] && ! ls "$HOME/.wstack" | grep_all stale'
term_status=0
run_py 'import os, signal, time
with rc._contract_lock():
    os.kill(os.getpid(), signal.SIGTERM)
    time.sleep(5)' >/dev/null 2>&1 || term_status=$?
assert "a TERM inside the lock removes the lock" '[ "$term_status" = 143 ] && [ ! -e "$lock_dir" ]'
rm -rf "$lock_dir"

printf '[{"broken"' >"$contract"; cp "$contract" "$work_dir/corrupt-copy"
assert "corrupt contract: lookup is none" '[ "$("$BASH" "$record" lookup --cwd "$service_dir" --command x 2>/dev/null)" = none ]'
corrupt_status=0
corrupt_warning="$("$BASH" "$record" --source quiet --cwd "$service_dir" --command "after corrupt" --category c --reason r 2>&1 >/dev/null)" || corrupt_status=$?
assert "corrupt contract: record exits 0 with one warning line" '[ "$corrupt_status" = 0 ] && [ "$(printf "%s\n" "$corrupt_warning" | grep -c .)" = 1 ]'
moved_aside="$(ls "$HOME/.wstack" | grep '^risk-contract\.json\.corrupt-' || true)"
assert "corrupt contract: the file is moved aside unchanged" '[ -n "$moved_aside" ] && cmp -s "$HOME/.wstack/$moved_aside" "$work_dir/corrupt-copy"'
assert "corrupt contract: the new entry lands in a new array" '[ "$(jq -c "[length, .[0].command]" "$contract")" = "[1,\"after corrupt\"]" ]'
[ -z "$moved_aside" ] || rm -f "$HOME/.wstack/$moved_aside"
printf '{}' >"$contract"
assert "a contract that is not an array: moved aside, record exits 0" \
  '[ "$(exit_code_of "$BASH" "$record" --source quiet --cwd "$service_dir" --command x --category c --reason r)" = 0 ] && [ "$(jq length "$contract")" = 1 ] && ls "$HOME/.wstack" | grep_all "^risk-contract\.json\.corrupt-"'
rm -f "$contract"

flag_state() { if "$1"; then echo on; else echo off; fi; }
"$BASH" "$mode" away on >/dev/null 2>&1 || true
assert "away on creates the flag" '[ -f "$HOME/.wstack/away" ]'
source "$lib_dir/modes.sh" 2>/dev/null || true
assert "away_on sees the flag" '[ "$(flag_state away_on 2>/dev/null)" = on ]'
assert "quiet_on sees no flag" '[ "$(flag_state quiet_on 2>/dev/null)" = off ]'
touch "$HOME/.wstack/guard-off"
assert "guard_off sees the flag" '[ "$(flag_state guard_off 2>/dev/null)" = on ]'
rm -f "$HOME/.wstack/guard-off"

judge_record "npm test" yes local >/dev/null 2>&1 || true
"$BASH" "$record" --source quiet --cwd "$service_dir" --command "git push origin main" --category "git push" --reason held >/dev/null 2>&1 || true
"$BASH" "$record" --source consent --cwd "$service_dir" --command "bash stack-confirm-subs.sh x" --category "substitution approval" --reason "user yes" >/dev/null 2>&1 || true
append_aged 600000 "old step" 2>/dev/null || true
status_out="$("$BASH" "$mode" status 2>&1 || true)"
assert "status prints away mode" 'printf "%s\n" "$status_out" | grep_all -x "away: on"'
assert "status prints quiet mode" 'printf "%s\n" "$status_out" | grep_all -x "quiet: off"'
assert "status prints the held count" 'printf "%s\n" "$status_out" | grep_all -x "held: 2"'
"$BASH" "$mode" away off >/dev/null 2>&1 || true
assert "away off removes the flag" '[ ! -e "$HOME/.wstack/away" ]'
"$BASH" "$mode" quiet on >/dev/null 2>&1 || true
assert "quiet on creates the flag" '[ -f "$HOME/.wstack/quiet" ]'
assert "status after the switches" '[ "$(cd "$HOME" && "$BASH" "$mode" status 2>&1 | head -n 2 | tr "\n" " ")" = "away: off quiet: on " ]'
"$BASH" "$mode" quiet off >/dev/null 2>&1 || true
assert "quiet off removes the flag" '[ ! -e "$HOME/.wstack/quiet" ]'

report_out="$("$BASH" "$mode" report 2>&1 || true)"
section_of() {  # <text>: the "## " heading above the first line that holds <text>
  printf '%s\n' "$report_out" | awk -v needle="$1" '/^## /{ section = substr($0, 4) } index($0, needle) { print section; exit }'
}
assert "report: a proceed entry is under Went on" '[ "$(section_of "npm test")" = "Went on" ]'
assert "report: a hold entry is under Held" '[ "$(section_of "git push origin main")" = "Held" ]'
assert "report: a stop entry is under Stopped" '[ "$(section_of "stack-confirm-subs.sh")" = "Stopped" ]'
day_ago="$(python3 -c 'from datetime import datetime, timedelta, timezone
print((datetime.now(timezone.utc) - timedelta(days=1)).strftime("%Y-%m-%dT%H:%M:%SZ"))')"
since_out="$("$BASH" "$mode" report --since "$day_ago" 2>&1 || true)"
assert "report --since keeps a new entry" 'printf "%s\n" "$since_out" | grep_all -F "npm test"'
assert "report --since leaves out an older entry" 'printf "%s\n" "$report_out" | grep_all -F "old step" && ! printf "%s\n" "$since_out" | grep_all -F "old step"'
assert "report --since with a bad time exits 2" '[ "$(exit_code_of "$BASH" "$mode" report --since yesterday)" = 2 ]'

mkdir -p "$work_dir/repo-a"
"$BASH" "$mode" personal add "$work_dir/repo-a" >/dev/null 2>&1 || true
(cd "$work_dir" && "$BASH" "$mode" personal add repo-a >/dev/null 2>&1) || true
assert "personal add appends the absolute path once" '[ "$(cat "$HOME/.wstack/personal-repos.txt" 2>/dev/null)" = "$work_dir/repo-a" ]'
assert "personal add of a missing folder fails" '[ "$(exit_code_of "$BASH" "$mode" personal add "$work_dir/missing")" != 0 ]'
for bad_call in "" "away" "away maybe" "quiet on now" "personal remove x" "status now"; do
  set -f; bad_status="$(exit_code_of "$BASH" "$mode" $bad_call)"; set +f
  assert "wstack-mode bad call exits 2: '$bad_call'" '[ "$bad_status" = 2 ]'
done

# 0.27.0 risk contract: queue source, night records, command file, queue-count, report --cwd
rm -f "$contract"
queue_repo="$work_dir/queue-repo"; other_repo="$work_dir/other-repo"
mkdir -p "$queue_repo/sub" "$other_repo"
git -C "$queue_repo" init -q; git -C "$other_repo" init -q
risk_py="$lib_dir/risk_contract.py"
record_in() {  # <source> <cwd> <command>
  "$BASH" "$record" --source "$1" --cwd "$2" --command "$3" --category test --reason r 2>&1
}
assert "queue record is hold level 2" '[ "$(record_in queue "$queue_repo" "git push old")" = "hold level 2" ]'
assert "quiet is stored as queue" '[ "$(record_in quiet "$queue_repo" "git push quiet-alias")" = "hold level 2" ] && [ "$(jq -r ".[-1].source" "$contract")" = queue ]'
assert "night record is proceed level 1" '[ "$(record_in night "$queue_repo" "git push night")" = "proceed level 1" ]'
assert "night record takes its level from undo and reach" '[ "$("$BASH" "$record" --source night --cwd "$queue_repo" --command "gh pr comment 5" --category test --undo yes --reach others --reason r 2>&1)" = "proceed level 2" ]'
assert "night record with undo no is still proceed" '[ "$("$BASH" "$record" --source night --cwd "$queue_repo" --command "rm data" --category test --undo no --reach local --reason r 2>&1)" = "proceed level 3" ]'

printf 'git push from file\n' > "$work_dir/command.txt"
file_args=(--source judge --cwd "$service_dir" --category test --undo yes --reach self --undo-steps "revert it" --reason r)
assert "command-file records the file text" '[ "$("$BASH" "$record" "${file_args[@]}" --command-file "$work_dir/command.txt" 2>&1)" = "proceed level 1" ]'
assert "lookup by the same text finds the command-file record" '[ "$(lookup "git push from file")" = proceed ]'
assert "lookup by command-file finds it too" '[ "$("$BASH" "$record" lookup --cwd "$service_dir" --command-file "$work_dir/command.txt" 2>&1)" = proceed ]'
printf 'line one\nline "two"\n' > "$work_dir/multi.txt"
assert "command-file keeps inner newlines and quotes" '"$BASH" "$record" "${file_args[@]}" --command-file "$work_dir/multi.txt" >/dev/null 2>&1 && [ "$(jq -r ".[-1].command" "$contract")" = "$(printf "line one\nline \"two\"")" ]'
: > "$work_dir/empty.txt"
assert "empty command-file exits 2" '[ "$(exit_code_of "$BASH" "$record" "${file_args[@]}" --command-file "$work_dir/empty.txt")" = 2 ]'
assert "missing command-file exits 2" '[ "$(exit_code_of "$BASH" "$record" "${file_args[@]}" --command-file "$work_dir/none.txt")" = 2 ]'
assert "command and command-file together exit 2" '[ "$(exit_code_of "$BASH" "$record" "${file_args[@]}" --command x --command-file "$work_dir/command.txt")" = 2 ]'
assert "neither command nor command-file exits 2" '[ "$(exit_code_of "$BASH" "$record" "${file_args[@]}")" = 2 ]'

sleep 1  # the entry time has one-second resolution
since_epoch="$(date +%s)"
record_in queue "$queue_repo/sub" "git push below" >/dev/null || true
record_in queue "$other_repo" "git push elsewhere" >/dev/null || true
count_in() { python3 "$risk_py" queue-count --cwd "$1" --since "$2" 2>&1; }
assert "queue-count counts this repository and below, since the epoch" '[ "$(count_in "$queue_repo" "$since_epoch")" = 1 ]'
assert "queue-count from a subfolder uses the repository top" '[ "$(count_in "$queue_repo/sub" "$since_epoch")" = 1 ]'
assert "queue-count leaves out the other repository" '[ "$(count_in "$other_repo" 0)" = 1 ]'
assert "queue-count from epoch 0 counts every hold in the repository" '[ "$(count_in "$queue_repo" 0)" = 3 ]'
assert "queue-count outside a repository counts that folder" '[ "$(count_in "$work_dir/not-a-repo" 0)" = 0 ]'
assert "queue-count needs --since" '[ "$(exit_code_of python3 "$risk_py" queue-count --cwd "$queue_repo")" = 2 ]'
assert "held-count still counts every hold and stop" '[ "$(python3 "$risk_py" held-count)" -ge 4 ]'

report_repo_out="$(python3 "$risk_py" report --cwd "$queue_repo" 2>&1 || true)"
assert "report --cwd keeps this repository" 'printf "%s\n" "$report_repo_out" | grep_all -F "git push below"'
assert "report --cwd leaves out the other repository" '! printf "%s\n" "$report_repo_out" | grep_all -F "git push elsewhere"'

finish
