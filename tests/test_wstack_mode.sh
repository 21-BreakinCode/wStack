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
   ("judge", 3, True), ("queue", 2, False), ("queue", 2, True), ("consent", 3, False), ("consent", 3, True)]))' 2>&1 || true)"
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

assert "queue record is hold level 2" '[ "$("$BASH" "$record" --source queue --cwd "$service_dir" --command "git push" --category "git push" --reason held 2>&1)" = "hold level 2" ]'
assert "queue entry keeps undo and reach empty" '[ "$(jq -c ".[-1] | [.undo, .reach, .task_id]" "$contract")" = "[null,null,null]" ]'
assert "consent record is stop level 3" '[ "$("$BASH" "$record" --source consent --cwd "$service_dir" --command "bash stack-confirm-tree.sh x" --category "tree approval" --reason "user yes" 2>&1)" = "stop level 3" ]'
judge_record "drop database" yes local >/dev/null 2>&1 || true
assert "judge undo no is stop level 3" '[ "$(judge_record "drop database" no local 2>&1)" = "stop level 3" ]'
assert "judge others outside the queue goes on" '[ "$(judge_record "gh pr comment 1" yes others 2>&1)" = "proceed level 2" ]'
night_team_repo="$work_dir/night-team-repo"; mkdir -p "$night_team_repo"; git -C "$night_team_repo" init -q
printf 'flip: day %s\n' "$(( $(date +%s) + 3600 ))" >"$night_team_repo/wStack.yaml"
night_judge() {  # <command> <undo> <reach>: a judgment in the night team repository
  "$BASH" "$record" --source judge --cwd "$night_team_repo" --command "$1" --category test \
    --undo "$2" --reach "$3" --undo-steps "revert it" --reason "test judgment"
}
assert "judge others by day in a team repository goes on" '[ "$(night_judge "gh pr comment 2" yes others 2>&1)" = "proceed level 2" ]'
printf 'flip: night %s\n' "$(( $(date +%s) + 3600 ))" >"$night_team_repo/wStack.yaml"
assert "judge others at night in a team repository is held" '[ "$(night_judge "gh pr comment 3" yes others 2>&1)" = "hold level 2" ]'

for bad_call in "--source maybe --cwd $service_dir --command x --category c --reason r" \
                "--source judge --cwd $service_dir --command x --category c --reason r" \
                "--source judge --cwd $service_dir --command x --category c --undo maybe --reach self --undo-steps s --reason r" \
                "--source queue --cwd relative/dir --command x --category c --reason r" \
                "--source queue --cwd $service_dir --command x --category c"; do
  set -f; bad_status="$(exit_code_of "$BASH" "$record" $bad_call)"; set +f
  assert "bad call exits 2: $bad_call" '[ "$bad_status" = 2 ]'
done

lookup() { "$BASH" "$record" lookup --cwd "$service_dir" --command "$1" 2>&1 || true; }
assert "lookup finds a fresh judgment" '[ "$(lookup "gh pr merge 1 --merge")" = proceed ]'
assert "lookup returns the newest judgment" '[ "$(lookup "drop database")" = stop ]'
assert "lookup of an unknown step is none" '[ "$(lookup "gh pr merge 9")" = none ]'
assert "lookup is bound to the folder" '[ "$("$BASH" "$record" lookup --cwd /w/other --command "gh pr merge 1 --merge" 2>&1)" = none ]'
assert "lookup ignores a queue entry" '[ "$(lookup "git push")" = none ]'
assert "lookup ignores a consent entry" '[ "$(lookup "bash stack-confirm-tree.sh x")" = none ]'
append_aged 61 "git push origin aged" || true
assert "lookup ignores a judgment 61 minutes old" '[ "$(lookup "git push origin aged")" = none ]'
append_aged 59 "git push origin recent" || true
assert "lookup finds a judgment 59 minutes old" '[ "$(lookup "git push origin recent")" = proceed ]'
assert "lookup in a night team repository flips a level-2 proceed to hold" '[ "$("$BASH" "$record" lookup --cwd "$night_team_repo" --command "gh pr comment 2" 2>&1)" = hold ]'
assert "lookup of the same step by day stays proceed" '[ "$(lookup "gh pr comment 1")" = proceed ]'

rm -f "$contract"
write_twenty() {  # <writer name>
  local step=1
  while [ "$step" -le 20 ]; do
    "$BASH" "$record" --source queue --cwd "$service_dir" --command "step $1-$step" --category test --reason r >/dev/null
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
"$BASH" "$record" --source queue --cwd "$service_dir" --command "after the lock" --category test --reason r >/dev/null 2>&1 & waiting_writer=$!
sleep 1
assert "a held lock makes the writer wait" '[ "$(jq length "$contract")" = 40 ]'
rmdir "$lock_dir"
waiting_status=0; wait "$waiting_writer" || waiting_status=$?
assert "the writer goes on when the lock is free" '[ "$waiting_status" = 0 ] && [ "$(jq length "$contract")" = 41 ]'
mkdir "$lock_dir"; cp "$contract" "$work_dir/before-busy-lock"
assert "a lock younger than 30 s still waits: record exits 1 after 5 s" '[ "$(exit_code_of "$BASH" "$record" --source queue --cwd "$service_dir" --command x --category c --reason r)" = 1 ]'
assert "a lock younger than 30 s: the file is unchanged" 'cmp -s "$contract" "$work_dir/before-busy-lock"'
python3 -c 'import os, sys, time; os.utime(sys.argv[1], (time.time() - 60, time.time() - 60))' "$lock_dir"
stale_status="$(exit_code_of "$BASH" "$record" --source queue --cwd "$service_dir" --command "after a stale lock" --category c --reason r)"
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
corrupt_warning="$("$BASH" "$record" --source queue --cwd "$service_dir" --command "after corrupt" --category c --reason r 2>&1 >/dev/null)" || corrupt_status=$?
assert "corrupt contract: record exits 0 with one warning line" '[ "$corrupt_status" = 0 ] && [ "$(printf "%s\n" "$corrupt_warning" | grep -c .)" = 1 ]'
moved_aside="$(ls "$HOME/.wstack" | grep '^risk-contract\.json\.corrupt-' || true)"
assert "corrupt contract: the file is moved aside unchanged" '[ -n "$moved_aside" ] && cmp -s "$HOME/.wstack/$moved_aside" "$work_dir/corrupt-copy"'
assert "corrupt contract: the new entry lands in a new array" '[ "$(jq -c "[length, .[0].command]" "$contract")" = "[1,\"after corrupt\"]" ]'
[ -z "$moved_aside" ] || rm -f "$HOME/.wstack/$moved_aside"
printf '{}' >"$contract"
assert "a contract that is not an array: moved aside, record exits 0" \
  '[ "$(exit_code_of "$BASH" "$record" --source queue --cwd "$service_dir" --command x --category c --reason r)" = 0 ] && [ "$(jq length "$contract")" = 1 ] && ls "$HOME/.wstack" | grep_all "^risk-contract\.json\.corrupt-"'
rm -f "$contract"

judge_record "npm test" yes local >/dev/null 2>&1 || true
"$BASH" "$record" --source queue --cwd "$service_dir" --command "git push origin main" --category "git push" --reason held >/dev/null 2>&1 || true
"$BASH" "$record" --source consent --cwd "$service_dir" --command "bash stack-confirm-subs.sh x" --category "substitution approval" --reason "user yes" >/dev/null 2>&1 || true
append_aged 600000 "old step" 2>/dev/null || true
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
quiet_out="$(record_in quiet "$queue_repo" "git push quiet-alias")" && quiet_status=0 || quiet_status=$?  # handled: the check below wants exit 2
assert "--source quiet exits 2 and names queue, and records nothing" '[ "$quiet_status" = 2 ] && [[ "$quiet_out" == *"use --source queue"* ]] && [ "$(jq -r ".[-1].command" "$contract")" = "git push old" ]'
record_in queue "$queue_repo" "git push second" >/dev/null  # the second hold that the counts below expect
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
# Retro P9: a judgment matches on the command words without output redirections, in the record and in the lookup.
"$BASH" "$record" "${file_args[@]}" --command "git push origin wstack/p9" >/dev/null
assert "P9: a judgment recorded with --command matches the same command with 2>&1 added" '[ "$(lookup "git push origin wstack/p9 2>&1")" = proceed ]'
assert "P9: it also matches with 2>/dev/null, >&2, and &>/dev/null added" '[ "$(lookup "git push origin wstack/p9 2>/dev/null")" = proceed ] && [ "$(lookup "git push origin wstack/p9 >&2")" = proceed ] && [ "$(lookup "git push origin wstack/p9 &>/dev/null")" = proceed ]'
assert "P9: it does not match with > file added" '[ "$(lookup "git push origin wstack/p9 > out.log")" = none ]'
assert "P9: it does not match with > ~/.ssh/authorized_keys added" '[ "$(lookup "git push origin wstack/p9 > ~/.ssh/authorized_keys")" = none ]'
assert "P9: it does not match a command with another word" '[ "$(lookup "git push origin wstack/p9 && bash x.sh")" = none ] && [ "$(lookup "git push origin wstack/p9-other")" = none ]'
assert "P9: a quoted word keeps its quotes in the match" '[ "$(lookup "git push origin \"wstack/p9 2>&1\"")" = none ]'
"$BASH" "$record" "${file_args[@]}" --command "git push origin wstack/p9-redirected 2>&1" >/dev/null
assert "P9: a judgment recorded with 2>&1 matches the command without it" '[ "$(lookup "git push origin wstack/p9-redirected")" = proceed ]'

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
assert "held-count is gone" '[ "$(exit_code_of python3 "$risk_py" held-count)" = 2 ]'
# The queue of a repository counts the holds of its linked worktrees too, from the main worktree and from each worktree.
git -C "$queue_repo" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
linked_worktree="$work_dir/linked-worktree"; git -C "$queue_repo" worktree add -q -b linked "$linked_worktree"
record_in queue "$linked_worktree" "git push from a task worktree" >/dev/null || true
assert "queue-count counts a linked worktree from the main worktree" '[ "$(count_in "$queue_repo" "$since_epoch")" = 2 ]'
assert "queue-count counts the main worktree from a linked worktree" '[ "$(count_in "$linked_worktree" "$since_epoch")" = 2 ]'
# A Ship handles the queue of its task folder: holds up to the done file's time drop out, later holds count.
sleep 1; touch "$work_dir/ask-queue.done.md"; sleep 1
record_in queue "$linked_worktree" "git push after the ship" >/dev/null || true
assert "queue-count drops the holds a Ship handled" '[ "$(python3 "$risk_py" queue-count --cwd "$queue_repo" --since "$since_epoch" --handled "$linked_worktree" "$work_dir/ask-queue.done.md")" = 2 ]'
assert "queue-count with a done file that does not exist drops nothing" '[ "$(python3 "$risk_py" queue-count --cwd "$queue_repo" --since "$since_epoch" --handled "$linked_worktree" "$work_dir/none.md")" = 3 ]'

report_repo_out="$(python3 "$risk_py" report --cwd "$queue_repo" 2>&1 || true)"
assert "report --cwd keeps this repository" 'printf "%s\n" "$report_repo_out" | grep_all -F "git push below"'
assert "report --cwd leaves out the other repository" '! printf "%s\n" "$report_repo_out" | grep_all -F "git push elsewhere"'

# Subcommands: away, here, auto, set, allow, gone commands, and the status (night and day before 0.29.0)
cmd_repo="$work_dir/cmd-repo"; plain_dir="$work_dir/plain-dir"
mkdir -p "$cmd_repo" "$plain_dir"; git -C "$cmd_repo" init -q
cmd_repo="$(cd "$cmd_repo" && pwd -P)"  # the settings line prints the real path
run_mode() { (cd "$cmd_repo" && env -u WSTACK_VAULT_PATH -u CLAUDE_PLUGIN_OPTION_VAULT_PATH WSTACK_NOW="$(date +%s)" WSTACK_CLOCK="${CLOCK:-1 12 0}" "$BASH" "$mode" "$@" 2>&1); }
mode_exit() { local code=0; "$@" >/dev/null 2>&1 || code=$?; echo "$code"; }
rm -rf "$HOME/.wstack/personal-repos.txt" "$HOME/.wstack/away" "$HOME/.wstack/quiet"
plain_status="$(cd "$plain_dir" && env -u WSTACK_VAULT_PATH -u CLAUDE_PLUGIN_OPTION_VAULT_PATH WSTACK_CLOCK="1 12 0" "$BASH" "$mode" status 2>&1)"
assert "status without wStack.yaml: here, team, nothing queued or allowed" '[ "$plain_status" = "$(printf "%s\n" "work_mode: here (no wStack.yaml)" "scope: team" "queue: 0" "allow: none" "guard: on" "errors: 0" "settings: none" "trial_off: none" "enforce: off" "task: none")" ]'
run_mode init >/dev/null
assert "status with the template: lines in order" '[ "$(run_mode status)" = "$(printf "%s\n" "work_mode: here (window 22:00-08:00)" "scope: team" "queue: 0" "allow: none" "guard: on" "errors: 0" "settings: $cmd_repo/wStack.yaml" "trial_off: none" "enforce: off" "task: none")" ]'
assert "away: flips until the next window edge" '[ "$(run_mode away)" = "work_mode: away (flip until 22:00)" ] && grep_all "^flip: away [0-9]*$" "$cmd_repo/wStack.yaml"'
assert "status after away shows the flip" '[ "$(run_mode status | sed -n 1p)" = "work_mode: away (flip until 22:00)" ]'
assert "here in the away window: flips until the window end" '[ "$(CLOCK="1 23 0" run_mode here)" = "work_mode: here (flip until 08:00)" ] && [ "$(grep -c "^flip:" "$cmd_repo/wStack.yaml")" = 1 ]'
assert "auto: removes the flip and follows the window" '[ "$(CLOCK="1 23 0" run_mode auto)" = "work_mode: away (window 22:00-08:00)" ] && ! grep_all "^flip:" "$cmd_repo/wStack.yaml"'
for flip_word in away here auto night day; do
  assert "$flip_word with an argument exits 2" '[ "$(mode_exit run_mode $flip_word now)" = 2 ]'
  assert "$flip_word with no wStack.yaml exits 1" '[ "$(mode_exit "$BASH" -c "cd \"$plain_dir\" && \"$BASH\" \"$mode\" $flip_word")" = 1 ]'
done

assert "set scope prints the new value and writes it" '[ "$(run_mode set scope solo)" = "scope: solo" ] && [ "$(run_mode status | sed -n 2p)" = "scope: solo" ]'
assert "set away_window prints the new window" '[ "$(run_mode set away_window 20:00-06:00)" = "away_window: 20:00-06:00" ] && [ "$(run_mode status | sed -n 1p)" = "work_mode: here (window 20:00-06:00)" ]'
assert "set away_window with a bad value exits 2" '[ "$(mode_exit run_mode set away_window 8-9)" = 2 ]'
assert "set dev_mode exits 2 with the gone wording" '[ "$(mode_exit run_mode set dev_mode only_local)" = 2 ] && [[ "$(run_mode set dev_mode only_local || true)" == *"dev_mode in wStack.yaml is gone since 0.27.0"* ]]'
assert "set with no wStack.yaml exits 1" '[ "$(mode_exit "$BASH" -c "cd \"$plain_dir\" && \"$BASH\" \"$mode\" set scope solo")" = 1 ]'
run_mode set scope team >/dev/null; run_mode set away_window 22:00-08:00 >/dev/null

assert "allow add prints added" '[ "$(run_mode allow add deploy "argocd app rollback <app>" "rollback is one command")" = "allow: deploy added" ]'
assert "allow add with a match keeps # and : through the reader" '[ "$(run_mode allow add merge "git revert -m 1 #1: it" "reverts clean" "gh pr merge #12: x")" = "allow: merge added" ]'
assert "allow list reads both entries" '[ "$(source "$lib_dir/settings.sh"; allow_risk_moves "$cmd_repo" 2>&1)" = "$(printf "deploy\t\nmerge\tgh pr merge #12: x")" ]'
assert "allow undo text survives" '[ "$(source "$lib_dir/settings.sh"; allow_risk_move_undo merge "$cmd_repo")" = "git revert -m 1 #1: it" ]'
assert "status allow lists the moves" '[ "$(run_mode status | sed -n 4p)" = "allow: deploy, merge" ]'
assert "allow add of a listed move exits 1 and changes nothing" '[ "$(mode_exit run_mode allow add deploy x y)" = 1 ] && [ "$(grep -c "^ *- move: deploy" "$cmd_repo/wStack.yaml")" = 1 ]'
assert "allow add of an unknown move exits 2" '[ "$(mode_exit run_mode allow add rm-rf x y)" = 2 ]'
assert "allow add with too few words exits 2" '[ "$(mode_exit run_mode allow add push-main only-undo)" = 2 ]'
assert "allow add with a double quote exits 2" '[ "$(mode_exit run_mode allow add push-main "say \"hi\"" why)" = 2 ]'
assert "allow add keeps lines that follow the block" '{ printf "away_window: 21:00-07:00\n"; } >>"$cmd_repo/wStack.yaml" && run_mode allow add push-main "git revert" "small repo" >/dev/null && [ "$(run_mode status | sed -n 4p)" = "allow: deploy, merge, push-main" ] && grep_all "^away_window: 21:00-07:00$" "$cmd_repo/wStack.yaml"'
assert "allow remove prints removed and keeps the others" '[ "$(run_mode allow remove merge)" = "allow: merge removed" ] && [ "$(run_mode status | sed -n 4p)" = "allow: deploy, push-main" ] && ! grep_all "gh pr merge #12" "$cmd_repo/wStack.yaml"'
assert "allow remove of a move not listed exits 1" '[ "$(mode_exit run_mode allow remove merge)" = 1 ]'
assert "allow with no verb exits 2" '[ "$(mode_exit run_mode allow)" = 2 ] && [ "$(mode_exit run_mode allow remove)" = 2 ]'
run_mode allow remove deploy >/dev/null; run_mode allow remove push-main >/dev/null
assert "allow add on a file with no block creates it" '[ "$(run_mode status | sed -n 4p)" = "allow: none" ] && [ "$(run_mode allow add force-push "git push -f old" why)" = "allow: force-push added" ] && [ "$(run_mode status | sed -n 4p)" = "allow: force-push" ]'
run_mode allow remove force-push >/dev/null
printf '# a new file has only comments\n' >"$cmd_repo/wStack.yaml"
run_mode allow add r2-delete "restore from backup" "bucket has a copy" >/dev/null
assert "allow add into a comments-only file starts the block" '[ "$(head -n 2 "$cmd_repo/wStack.yaml" | tail -n 1)" = "allow_risk_move:" ]'
run_mode init >/dev/null; printf '# fresh\n' >"$cmd_repo/wStack.yaml"

for gone_command in "quiet" "quiet off" "personal add /x"; do
  set -f; gone_out="$(run_mode $gone_command || true)"; gone_code="$(mode_exit run_mode $gone_command)"; set +f
  assert "gone command exits 2: $gone_command" '[ "$gone_code" = 2 ] && [[ "$gone_out" == "wstack-mode: ${gone_command%% *} is gone since 0.27.0: "* ]]'
done
assert "quiet names away, here, auto" '[ "$(run_mode quiet off || true)" = "wstack-mode: quiet is gone since 0.27.0: use away|here|auto" ]'
assert "personal names scope: solo" '[ "$(run_mode personal add /x || true)" = "wstack-mode: personal is gone since 0.27.0: add scope: solo to wStack.yaml of that repository" ]'
assert "the gone commands write no flag file" '[ ! -e "$HOME/.wstack/away" ] && [ ! -e "$HOME/.wstack/quiet" ] && [ ! -e "$HOME/.wstack/personal-repos.txt" ]'
assert "bad calls exit 2" '[ "$(mode_exit run_mode)" = 2 ] && [ "$(mode_exit run_mode status now)" = 2 ] && [ "$(mode_exit run_mode set scope)" = 2 ] && [ "$(mode_exit run_mode away on)" = 2 ] && [ "$(mode_exit run_mode bogus)" = 2 ]'

printf 'decision: sleep\ndev_mode: only_local\n' >"$cmd_repo/wStack.yaml"
old_key_status="$(run_mode status)"
assert "status: an error line per old key, and the mode ignores them" 'grep_all -x "error: decision in wStack.yaml is gone since 0.27.0: delete the line, and use away_window: and /wstack:mode away|here|auto" <<<"$old_key_status" && grep_all -x "error: dev_mode in wStack.yaml is gone since 0.27.0: delete the line, and use scope:" <<<"$old_key_status" && grep_all -x "work_mode: here (window 22:00-08:00)" <<<"$old_key_status"'
assert "status: the error lines sit between settings and trial_off" '[ "$(grep -n "" <<<"$old_key_status" | sed -n "7,10p" | cut -d: -f2- | cut -c1-9 | tr "\n" " ")" = "settings: error: de error: de trial_off " ]'
# P3: a bad value falls back to its default, and status shows an error line for it.
printf 'away_window: 23:00-7:00\nscope: Me\nflip: tonight 5\nallow_risk_move:\n  - move: push_main\n    undo: git revert\n  - move: deploy\n' >"$cmd_repo/wStack.yaml"
bad_value_status="$(run_mode status)"
assert "status: an error line for a bad away window" 'grep_all -x "error: away_window: 23:00-7:00 is not HH:MM-HH:MM: uses 22:00-08:00" <<<"$bad_value_status"'
assert "status: an error line for a bad scope" 'grep_all -x "error: scope: Me is not solo or team: uses team" <<<"$bad_value_status" && grep_all -x "scope: team" <<<"$bad_value_status"'
assert "status: an error line for a bad flip line" 'grep_all -x "error: flip line '"'"'flip: tonight 5'"'"' is not '"'"'flip: away|here <epoch>'"'"': ignored" <<<"$bad_value_status"'
assert "status: an error line per invalid allow entry" 'grep_all -x "error: allow_risk_move entry 1: unknown move push_main" <<<"$bad_value_status" && grep_all -x "error: allow_risk_move entry 2: needs undo:" <<<"$bad_value_status" && grep_all -x "allow: none" <<<"$bad_value_status"'
assert "status: the bad value lines come in the order window, flip, allow, scope, each once" '[ "$(grep "^error: " <<<"$bad_value_status" | cut -d" " -f2 | tr "\n" " ")" = "away_window: flip allow_risk_move allow_risk_move scope: " ]'
# Every write keeps the file mode: set, allow add, allow remove, and a flip.
printf 'scope: team\n' >"$cmd_repo/wStack.yaml"; chmod 644 "$cmd_repo/wStack.yaml"
run_mode set scope solo >/dev/null; run_mode allow add deploy "redeploy old" why >/dev/null; run_mode allow remove deploy >/dev/null; run_mode away >/dev/null
assert "set, allow add, allow remove, and away keep the file mode 644" '[ "$(stat -f %Lp "$cmd_repo/wStack.yaml" 2>/dev/null || stat -c %a "$cmd_repo/wStack.yaml")" = 644 ] && grep_all -x "scope: solo" "$cmd_repo/wStack.yaml" && grep_all "^flip: away " "$cmd_repo/wStack.yaml"'  # expected: BSD stat first, then GNU stat
# A write that fails part way (a full disk, a write error) leaves the file as it was, and the call exits 2 with the
# error. The shims write one line, then fail, for the one write step of each call; every other call runs the real tool.
write_fail_bin="$work_dir/write-fail-bin"; mkdir -p "$write_fail_bin"
printf '#!/bin/bash\ncase " $* " in *" move="*|*" key="*) echo partial; echo "awk: write error" >&2; exit 2 ;; esac\n[ -z "${ENTRY:-}" ] || { echo partial; echo "awk: write error" >&2; exit 2; }\nexec %s "$@"\n' "$(command -v awk)" > "$write_fail_bin/awk"
printf '#!/bin/bash\ncase " $* " in *" -v ^flip: "*) echo partial; echo "grep: write error" >&2; exit 2 ;; esac\nexec %s "$@"\n' "$(command -v grep)" > "$write_fail_bin/grep"
chmod +x "$write_fail_bin/awk" "$write_fail_bin/grep"
while IFS='|' read -r label call; do
  printf 'away_window: 22:00-08:00\nscope: team\nallow_risk_move:\n  - move: deploy\n    undo: redeploy\n    why: x\n' >"$cmd_repo/wStack.yaml"
  cp "$cmd_repo/wStack.yaml" "$work_dir/settings-before"
  write_rc=0; write_out="$(eval "PATH=\"$write_fail_bin:\$PATH\" run_mode $call")" || write_rc=$?
  assert "a failed write in $label: exit 2, the error shows, the file and its folder are unchanged" '[ "$write_rc" = 2 ] && grep_all "write error" <<<"$write_out" && cmp -s "$work_dir/settings-before" "$cmd_repo/wStack.yaml" && [ -z "$(find "$cmd_repo" -maxdepth 1 -name "wStack.yaml.*")" ]'
done <<'EOF'
allow remove|allow remove deploy
allow add|allow add merge "gh pr reopen" why
set|set scope solo
away|away
EOF
# An unreadable settings file: the reader's error never shows as an allow name.
chmod 000 "$cmd_repo/wStack.yaml"; unreadable_status="$(run_mode status || true)"; chmod 644 "$cmd_repo/wStack.yaml"  # expected: status fails on the unreadable file; its output is the check
assert "status on an unreadable settings file: allow: none, and the error stays out of the allow line" 'grep_all -x "allow: none" <<<"$unreadable_status" && ! grep_all "^allow: .*awk" <<<"$unreadable_status"'
assert "status: good settings print no error line" '! grep_all "^error:" <<<"$(printf "away_window: 23:00-07:00\nscope: solo\n" >"$cmd_repo/wStack.yaml"; run_mode status)"'
# A1: allow add on a file whose last line has no new line keeps that line.
printf 'scope: solo' >"$cmd_repo/wStack.yaml"
assert "allow add after a last line with no new line keeps it" '[ "$(run_mode allow add deploy "redeploy old" why)" = "allow: deploy added" ] && grep_all -x "scope: solo" "$cmd_repo/wStack.yaml" && [ "$(run_mode status | sed -n 2p)" = "scope: solo" ] && [ "$(run_mode status | sed -n 4p)" = "allow: deploy" ]'
# A2: an entry with move: on a later line is removed too.
printf 'allow_risk_move:\n  - undo: git revert x\n    move: push-main\n  - move: deploy\n    undo: redeploy\naway_window: 22:00-08:00\n' >"$cmd_repo/wStack.yaml"
assert "allow remove finds move: on a later line of its entry" '[ "$(run_mode allow remove push-main)" = "allow: push-main removed" ] && [ "$(run_mode status | sed -n 4p)" = "allow: deploy" ] && ! grep_all "git revert x" "$cmd_repo/wStack.yaml" && grep_all -x "away_window: 22:00-08:00" "$cmd_repo/wStack.yaml"'
printf 'scope: solo\n' >"$cmd_repo/wStack.yaml"
mkdir -p "$HOME/.wstack"
printf '/p/one\n/p/two\n' >"$HOME/.wstack/personal-repos.txt"; touch "$HOME/.wstack/away" "$HOME/.wstack/quiet"
old_file_status="$(run_mode status)"
assert "status: a note per listed personal path" 'grep_all -x "note: personal-repos.txt is gone since 0.27.0: add scope: solo to wStack.yaml of /p/one" <<<"$old_file_status" && grep_all -x "note: personal-repos.txt is gone since 0.27.0: add scope: solo to wStack.yaml of /p/two" <<<"$old_file_status"'
assert "status: a note for the away file and one for the quiet file" 'grep_all -x "note: the away file in ~/.wstack is gone since 0.27.0: delete it" <<<"$old_file_status" && grep_all -x "note: the quiet file in ~/.wstack is gone since 0.27.0: delete it" <<<"$old_file_status"'
assert "status: the old flag files do not change the mode" 'grep_all -x "work_mode: here (window 22:00-08:00)" <<<"$old_file_status" && grep_all -x "enforce: off" <<<"$old_file_status"'
assert "status never deletes the old files" '[ -e "$HOME/.wstack/personal-repos.txt" ] && [ -e "$HOME/.wstack/away" ] && [ -e "$HOME/.wstack/quiet" ]'
rm -f "$HOME/.wstack/personal-repos.txt" "$HOME/.wstack/away" "$HOME/.wstack/quiet"
# A listed repository that already says scope: solo (or the old audience: me) needs no note. With none left, one note says to delete the file.
mkdir -p "$HOME/me-repo"; printf 'audience: me\n' >"$HOME/me-repo/wStack.yaml"
printf '/p/one\n%s\n' "$HOME/me-repo" >"$HOME/.wstack/personal-repos.txt"
mixed_status="$(run_mode status)"
assert "status: no personal note for a listed repository with audience: me" 'grep_all -x "note: personal-repos.txt is gone since 0.27.0: add scope: solo to wStack.yaml of /p/one" <<<"$mixed_status" && ! grep_all "of $HOME/me-repo" <<<"$mixed_status" && ! grep_all "personal-repos.txt file" <<<"$mixed_status"'
printf '%s\n' "$HOME/me-repo" >"$HOME/.wstack/personal-repos.txt"
done_status="$(run_mode status)"
assert "status: one delete note when every listed repository has audience: me" '[ "$(grep -c "^note: " <<<"$done_status")" = 1 ] && grep_all -x "note: the personal-repos.txt file in ~/.wstack is gone since 0.27.0: delete it" <<<"$done_status"'
rm -rf "$HOME/.wstack/personal-repos.txt" "$HOME/me-repo"

queue_status_repo="$cmd_repo"; printf '# queue test\n' >"$cmd_repo/wStack.yaml"
rm -f "$contract"
record_in queue "$queue_status_repo" "git push queued" >/dev/null || true
record_in queue "$other_repo" "git push elsewhere again" >/dev/null || true
assert "status queue: holds in this repository since the night began" '[ "$(CLOCK="1 23 0" run_mode status | sed -n 3p)" = "queue: 1" ]'
run_py 'from datetime import datetime, timedelta, timezone
aged = datetime.now(timezone.utc) - timedelta(hours=3)
rc.append({"time": aged.strftime("%Y-%m-%dT%H:%M:%SZ"), "source": "queue", "cwd": sys.argv[2],
  "command": "git push aged hold", "category": "test", "undo": None, "undo_steps": None, "reach": None,
  "level": 2, "decision": "hold", "reason": "aged hold", "task_id": None})' "$queue_status_repo" >/dev/null || true
assert "status queue: a hold from before the last night start is left out" '[ "$(CLOCK="1 23 0" run_mode status | sed -n 3p)" = "queue: 1" ] && [ "$(CLOCK="1 12 0" run_mode status | sed -n 3p)" = "queue: 2" ]'
assert "status enforce: away with no task is off" '[ "$(CLOCK="1 23 0" run_mode status | grep "^enforce:")" = "enforce: off" ]'
touch "$HOME/.wstack/guard-off"
assert "status guard: off with the kill switch" 'grep_all -x "guard: off" <<<"$(run_mode status)"'
rm -f "$HOME/.wstack/guard-off"

finish
