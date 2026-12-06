# Shared setup for the test_guard*.sh files that judge guard.sh. The caller sets repo_root and sources _assert.sh.
# Each file gets its own temp HOME, so the files can run at the same time.
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
guard="$repo_root/scripts/guard.sh"
export FAKE_LOG="$work_dir/fake.log"
export PATH="$repo_root/tests/fixtures/bin:$PATH"

main_repo="$work_dir/main-repo"; feature_repo="$work_dir/feature-repo"
for repo in "$main_repo" "$feature_repo"; do git init -q -b main "$repo"; git -C "$repo" remote add origin "https://example.com/${repo##*/}.git"; done
git -C "$feature_repo" symbolic-ref HEAD refs/heads/wstack/feature

# The hook input is built in bash, with no jq start (about 6 ms per check). jq builds it for text with a control
# character other than tab, CR, and LF, or for text over 4096 bytes, where bash pattern edits slow down.
json_into() {  # <variable> <text>: sets the variable to the text as a JSON string
  local text="$2" LC_ALL=C
  if [ "${#text}" -gt 4096 ] || [[ "$text" == *[$'\001'-$'\010'$'\013'$'\014'$'\016'-$'\037'$'\177']* ]]; then
    printf -v "$1" '%s' "$(jq -n --arg text "$text" '$text')"; return 0
  fi
  text="${text//\\/\\\\}"; text="${text//\"/\\\"}"
  text="${text//$'\n'/\\n}"; text="${text//$'\t'/\\t}"; text="${text//$'\r'/\\r}"
  printf -v "$1" '"%s"' "$text"
}
guard_payload() {  # <cwd> <tool> <command> [<file_path>]: sets payload. agent_type is AGENT_TYPE, or null when unset.
  local cwd_json tool_json command_json file_json="" agent_json=null
  json_into cwd_json "$1"; json_into tool_json "$2"; json_into command_json "$3"
  [ -z "${4-}" ] || { json_into file_json "$4"; file_json=",\"file_path\":$file_json"; }
  [ -z "${AGENT_TYPE+set}" ] || json_into agent_json "$AGENT_TYPE"
  payload="{\"tool_name\":$tool_json,\"tool_input\":{\"command\":$command_json$file_json},\"cwd\":$cwd_json,\"agent_type\":$agent_json}"
}
decide_in() {  # <cwd> <tool> <command> [<file_path>] -> decision or "pass"
  local payload output
  guard_payload "$@"
  output="$(printf '%s' "$payload" | "$BASH" "$guard")"
  # The decision is one word in a fixed spot of emit's JSON, so bash reads it with no jq start (about 6 ms per check).
  if [ -z "$output" ]; then echo pass; return 0; fi
  case "$output" in
    *'"permissionDecision":"'*) output="${output#*\"permissionDecision\":\"}"; echo "${output%%\"*}" ;;
    *) printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecision' ;;  # another shape: jq names what is wrong
  esac
}
decide() { decide_in "$feature_repo" Bash "$1"; }

check() {  # <expected> <command>
  expected="$1"; actual="$(decide "$2")"
  assert "$1: $2" '[ "$actual" = "$expected" ]'
}
mkdir -p "$HOME/.wstack"
g() { git -c user.name=t -c user.email=t@example.com "$@"; }
guard_reason() {  # <command> -> the reason of the guard's answer
  local payload
  guard_payload "$feature_repo" Bash "$1"
  printf '%s' "$payload" | "$BASH" "$guard" | jq -r '.hookSpecificOutput.permissionDecisionReason' | sed '/^If you say yes: /d'
}
records_reason="wStack: approval records change only through the approval scripts"
write_subs_table() {  # <data rows> [<cell text>]: a made-up table, then subs_sha is its sha256
  local n
  { printf 'Table hash: %064d\n\n' 0
    printf '| service | remote resource | status | local substitute | known gaps |\n|---|---|---|---|---|\n'
    for n in $(seq -w 1 "$1"); do printf '| worker-a | key.%s | replaced | stub | gap %s%s |\n' "$n" "$n" "${2-}"; done
  } > "$subs_file"
  subs_sha="$(shasum -a 256 "$subs_file")"; subs_sha="${subs_sha%% *}"
}
up_plan="$HOME/.wstack/stacks/up-stack/plan.json"
mkdir -p "$work_dir/failing-python"; printf '#!/bin/sh\nexit 1\n' > "$work_dir/failing-python/python3"
chmod +x "$work_dir/failing-python/python3"
risk_contract="$HOME/.wstack/risk-contract.json"
source_entries() { jq --arg source "$1" '[.[] | select(.source == $source)] | length' "$risk_contract" 2>/dev/null || echo 0; }  # expected: no contract yet counts 0
queue_entries() { source_entries queue; }
check_queued() {  # <category> <command>: night with audience team denies and records one queue entry with this category
  before="$(queue_entries)"; actual="$(decide "$2")"; queued="$1"
  assert "queue: $1: $2" '[ "$actual" = deny ] && [ "$(queue_entries)" = "$((before + 1))" ] && [ "$(jq -r ".[-1].category" "$risk_contract")" = "$queued" ]'
}
queue_reason() { echo "wStack night: $1 waits in the morning queue for ${2:-$feature_repo} (audience team)."; }  # <category> [<folder whose rule queued it>]
# set_mode <night|day> <me|team> [<allow block>]: the settings file in both repositories, and the clock that picks the mode.
night_clock="1 23 30" day_clock="1 12 0"
set_mode() {
  local repo
  for repo in "$main_repo" "$feature_repo"; do
    printf 'night: 22:00-08:00\naudience: %s\n%s' "$2" "${3-}" > "$repo/wStack.yaml"
  done
  if [ "$1" = night ]; then export WSTACK_CLOCK="$night_clock"; else export WSTACK_CLOCK="$day_clock"; fi
}
clear_mode() { rm -f "$main_repo/wStack.yaml" "$feature_repo/wStack.yaml"; export WSTACK_CLOCK="$night_clock"; }  # no file is day, even at 23:30
clear_mode
now_ms() { python3 -c 'import time; print(int(time.time() * 1000))'; }
timed_decision() {  # <command>: sets decision and elapsed_ms for the guard under /bin/bash
  local start_ms; start_ms="$(now_ms)"
  decision="$(jq -n --arg cmd "$1" --arg cwd "$feature_repo" '{tool_name:"Bash", tool_input:{command:$cmd}, cwd:$cwd}' \
    | /bin/bash "$guard" | jq -r '.hookSpecificOutput.permissionDecision')"
  elapsed_ms=$(( $(now_ms) - start_ms ))
}
guard_output() {  # <tool> <command> [<file_path>] [<cwd>] -> the guard's JSON, or nothing
  local payload
  guard_payload "${4:-$feature_repo}" "$1" "$2" "${3-}"
  printf '%s' "$payload" | "$BASH" "$guard"
}
run_guard() {  # <tool> <command> [<file_path>] [<cwd>]: sets decision ("pass" for no output) and reason
  local output; output="$(guard_output "$@")"
  decision="$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecision // empty')"; decision="${decision:-pass}"
  reason="$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' | sed '/^If you say yes: /d')"
}
consent_entries() { source_entries consent; }
night_entries() { source_entries night; }
at_night() { run_guard "$@"; night_decisions+=" $decision"; }  # <tool> <command> [<file_path>] [<cwd>]: keeps each decision for RF3d
record_judgment() {  # <undo> <reach> <command> [<minutes ago>]: a judge entry for the command in $feature_repo
  python3 - "$repo_root/scripts/lib" "$feature_repo" "$@" <<'EOF'
import sys; sys.path.insert(0, sys.argv[1])
from datetime import datetime, timedelta, timezone; import risk_contract as rc
cwd, undo, reach, command = sys.argv[2:6]; level = rc.level_for(undo, reach)
when = datetime.now(timezone.utc) - timedelta(minutes=int(sys.argv[6]) if len(sys.argv) > 6 else 0)
rc.append({"time": when.strftime("%Y-%m-%dT%H:%M:%SZ"), "source": "judge", "cwd": cwd, "command": command,
           "category": "unknown", "undo": undo, "undo_steps": "x", "reach": reach, "level": level,
           "decision": rc.decision_for("judge", level, False), "reason": "test", "task_id": None})
EOF
}
consent_reason() { echo "wStack night: $1 needs the user's own yes. It waits in the morning queue."; }

make_stack_fixture() {  # rule 1: a stack with a main repo, a feature tree, and its plan.json
  stack_main="$work_dir/ws/example-service"
  stack_tree="$work_dir/trees/my tree"
  g init -q --bare -b main "$work_dir/origin.git"
  g clone -q "$work_dir/origin.git" "$stack_main" 2>/dev/null
  echo a > "$stack_main/README"; g -C "$stack_main" add -A; g -C "$stack_main" commit -q -m init
  g -C "$stack_main" push -q -u origin main 2>/dev/null; g -C "$stack_main" remote set-head origin main
  g -C "$stack_main" worktree add -q -b feat/x "$stack_tree" main
  echo b >> "$stack_tree/README"; g -C "$stack_tree" commit -q -am one
  stack_id="example-service-1a2b3c4d"
  mkdir -p "$HOME/.wstack/stacks/$stack_id"
  jq -n --arg id "$stack_id" --arg tree "$stack_tree" --arg main "$stack_main" '{stack_id: $id,
    services: {"example-service": {trees: [{path: $main}, {path: $tree}], chosen_tree: $tree, needs_approval: true}},
    env_repo: {app: "env-repo", trees: [{path: $main}], chosen_tree: $main, needs_approval: true}}' \
    > "$HOME/.wstack/stacks/$stack_id/plan.json"
  short_sha="$(git -C "$stack_tree" rev-parse --short HEAD)"
  tree_reason="wStack stack $stack_id: approve tree $stack_tree of example-service: branch feat/x, sha $short_sha, 1 ahead / 0 behind origin/main, clean"
  task_reason="$tree_reason"$'\n'"task-scoped for task 2026-11-28-x: covers later fast-forward commits on feat/x until the task ends"
}
make_subs_fixture() {  # rule 2: a substitution table of 12 rows, and the call that approves it
  subs_file="$HOME/.wstack/stacks/$stack_id/substitutions.md"
  mismatch_reason="wStack: table file does not match the hash"
  write_subs_table 12
  subs_reason="wStack stack $stack_id: approve these substitutions ($subs_sha), full table: $subs_file"
  for n in 01 02 03 04 05 06 07 08 09; do subs_reason+=$'\n'"| worker-a | key.$n | replaced | stub | gap $n |"; done
  subs_reason+=$'\n'"(+3 more rows in the file)"
  subs_call="bash scripts/stack-confirm-subs.sh $stack_id $subs_sha"
}
