#!/usr/bin/env bash
# Usage: stack-build.sh --vault <vault> --tree <path> [--depth N] [--choose <app>=<tree path>]...
#                       [--task <task id> --task-dir <dir>]
#        stack-build.sh --tree <path> --id
# Runs the whole build of the stack whose root tree holds <path> (spec section 1, ruling R148). It prints
# "stack id: <id>" first, once a plan exists. It never runs an approval itself. Each approval that it needs prints as
# "next: <command>", the confirm command that the guard asks on. The caller runs each next command, then runs this
# script again. Steps:
#   1. A stack that is up, with each tree id and slice compose.yml sha256 equal to built.json, an approved full
#      table from the live slices, and the holder container running: exit 0, up to date, after a check of the tree
#      records. Any other up stack: stack-up.sh --down (local and wStack-owned).
#   2. stack-plan.sh. Without --depth, the depth of the last plan. An app without --choose keeps its last tree.
#      Then exit 1 if git cannot compute the tree id of a chosen tree, so built.json never holds null (R155).
#   3. The tree records: a next line per missing record (stack_records.py missing-trees, with the task flags).
#   4. The static render, the key gate on its keys (exit 1 on an unclassified, marked, or malformed key; stale
#      entries print as notes), and the table: a next line if the table is not approved.
#   5. The hooks: a next line if stack-hooks.sh list install names a repository without a recorded hook. A
#      repository whose install is refused gets a "no hook: <repo>: <reason>" line instead, also in no-hook.txt
#      for the run report (R155). The install skips it and installs the others (R156).
#   6. Exit 3 here if steps 3 to 5 printed a next line, so no Vault read comes before those approvals.
#   7. The real render, the key gate on its keys, and the full table: a next line if the table is not approved,
#      then exit 3.
#   8. stack-up.sh with the task flags.
# --id prints the id of the stack whose root tree holds <path>, and writes nothing. Run --down first to change the
# depth or a tree of a stack that is up.
# Exit 0 up or up to date, 1 a failed step (its output shown), 2 bad call or a missing prerequisite (Docker,
# VAULT_ADDR, the Vault token), 3 approvals needed (next lines), 4 a tree choice needed (choose lines).
set -euo pipefail

usage() {
  echo "usage: stack-build.sh --vault <vault> --tree <path> [--depth N] [--choose <app>=<tree path>]..." \
    "[--task <task id> --task-dir <dir>] | stack-build.sh --tree <path> --id" >&2
  exit 2
}
bad_call() { echo "stack-build: $1" >&2; exit 2; }
step_failed() { if [ "$1" = 2 ]; then exit 2; fi; exit 1; }

vault="" tree="" depth="" task_id="" task_dir="" is_id=no choices=()
while [ $# -gt 0 ]; do
  if [ "$1" = --id ]; then
    is_id=yes
    shift
    continue
  fi
  [ $# -ge 2 ] || usage
  case "$1" in
    --vault) vault="$2" ;;
    --tree) tree="$2" ;;
    --depth) depth="$2" ;;
    --choose) choices+=(--choose "$2") ;;
    --task) task_id="$2" ;;
    --task-dir) task_dir="$2" ;;
    *) usage ;;
  esac
  shift 2
done
[ -n "$tree" ] || usage
[ -z "$depth" ] || [[ "$depth" =~ ^[0-9]+$ ]] || usage
# A next line puts a path in double quotes, so these characters would change the command.
unquotable='*["$`\\]*'
task_args=() task_text=""
if [ -n "$task_id" ] || [ -n "$task_dir" ]; then
  [ -n "$task_id" ] && [ -n "$task_dir" ] || usage
  [[ "$task_id" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || bad_call "not a task id: $task_id"
  case "$task_dir" in $unquotable) bad_call "a quote, \$, \`, or \\ in the task dir: $task_dir" ;; esac
  task_args=(--task "$task_id" --task-dir "$task_dir")
  task_text=" --task $task_id --task-dir \"$task_dir\""
fi
tree_top="$(git -C "$tree" rev-parse --show-toplevel 2>/dev/null)" || bad_call "$tree is not in a git tree" # handled: bad_call names it

script_dir="${BASH_SOURCE[0]}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
stack_dir="$script_dir/stack"
stacks_root="$HOME/.wstack/stacks"
# The stack whose plan has this tree as the root's chosen tree, compared by real path.
stack_id="$(python3 -I -c '
import glob, json, os, sys
tree = os.path.realpath(sys.argv[2])
for path in sorted(glob.glob(os.path.join(glob.escape(sys.argv[1]), "*", "plan.json"))):
    try:
        with open(path, encoding="utf-8") as handle:
            plan = json.load(handle)
        chosen = plan["services"][plan["root"]]["chosen_tree"]
    except (OSError, ValueError, KeyError, TypeError): # expected: a plan that is unreadable or odd names no stack, so skip it
        continue
    if os.path.realpath(chosen) == tree:
        print(os.path.basename(os.path.dirname(path)))
        break
' "$stacks_root" "$tree_top")"
if [ "$is_id" = yes ]; then
  [ -n "$stack_id" ] || bad_call "no stack has the root tree $tree_top: run stack-build.sh first"
  echo "$stack_id"
  exit 0
fi
[ -n "$vault" ] || usage
docker info >/dev/null 2>&1 || bad_call "Docker is not running" # handled: bad_call names the problem

next_lines=()
# stop_for_approvals: prints the next lines and exits 3, if there are any
stop_for_approvals() {
  [ "${#next_lines[@]}" -gt 0 ] || return 0 # expected: no next lines means nothing to stop for
  printf 'next: %s\n' "${next_lines[@]}"
  exit 3
}
add_tree_lines() {
  local status=0 missing line
  missing="$(python3 "$stack_dir/stack_records.py" missing-trees "$stack_id" ${task_args[@]+"${task_args[@]}"})" \
    || status=$?
  case "$status" in 0) return 0 ;; 1) ;; *) exit 2 ;; esac
  while IFS= read -r line; do
    echo "stack-build: tree approval needed: $line"
    case "${line%: *}" in $unquotable) bad_call "a quote, \$, \`, or \\ in the tree path: ${line%: *}" ;; esac
    next_lines+=("bash \"$script_dir/stack-confirm-tree.sh\" $stack_id \"${line%: *}\"$task_text")
  done <<< "$missing"
}
add_table_line() {  # <static|full> [--static]
  local label="$1" written
  shift
  written="$(python3 "$stack_dir/stack_table.py" write "$stack_id" "$@")" || exit 2
  if python3 "$stack_dir/stack_records.py" subs-approved "$stack_id" "${written%% *}"; then
    echo "stack-build: the $label table is approved: ${written#* }"
  else
    echo "stack-build: the $label table is not approved: ${written#* }"
    next_lines+=("bash \"$script_dir/stack-confirm-subs.sh\" $stack_id ${written%% *}")
  fi
}

plan_file="$stacks_root/$stack_id/plan.json"
plan_value() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))' "$plan_file" "$1"; }
if [ -n "$stack_id" ]; then
  echo "stack id: $stack_id"
  [ -n "$depth" ] || depth="$(plan_value depth)"
  if [ "$(plan_value status)" = up ]; then
    holder="$(python3 "$stack_dir/stack_compose.py" names "$stack_id" | sed -n 's/^holder=//p')"
    holder_state="$(docker inspect -f '{{.State.Running}}' "$holder" 2>/dev/null || true)" # expected: no holder container means not running
    # the full table from the live slices and keys.json: a slice edit changes it, as a commit changes a tree id
    live_table_sha="$(python3 "$stack_dir/stack_table.py" sha "$stack_id")" || {
      echo "stack-build: cannot compute the table sha of stack $stack_id (see the error above), so it counts as not up to date" >&2
      live_table_sha=""
    }
    # A stale report means the stack is not up to date, so it is rebuilt. stderr stays visible, so a crash of the check shows.
    if [ "$holder_state" = true ] && python3 "$stack_dir/stack_report.py" stale "$stack_id" >/dev/null \
      && python3 "$stack_dir/stack_records.py" subs-approved "$stack_id" "$live_table_sha"; then
      add_tree_lines
      stop_for_approvals
      echo "stack-build: stack $stack_id is up to date"
      exit 0
    fi
    echo "stack-build: a tree, a compose.yml, or a table input changed since the build, or the holder container" \
      "stopped: the stack goes down"
    "$BASH" "$script_dir/stack-up.sh" "$stack_id" --down || exit 1
  fi
fi
[ -n "$depth" ] || depth=1

plan_status=0 plan_out=""
run_plan() {  # [<more --choose arguments>]: sets plan_status and plan_out
  plan_status=0
  plan_out="$("$BASH" "$script_dir/stack-plan.sh" --vault "$vault" --tree "$tree_top" --depth "$depth" \
    ${choices[@]+"${choices[@]}"} "$@")" || plan_status=$?
}
run_plan
if [ "$plan_status" = 4 ] && [ -n "$stack_id" ]; then
  # The last plan's tree, for each app whose choose lines list it again.
  remembered=()
  while IFS= read -r choice; do
    if [ -n "$choice" ]; then remembered+=(--choose "$choice"); fi
  done <<< "$(printf '%s\n' "$plan_out" | python3 -I -c '
import json, sys
plan = json.load(open(sys.argv[1], encoding="utf-8"))
entries = dict(plan.get("services") or {})
env_repo = plan.get("env_repo") or {}
entries[env_repo.get("app")] = env_repo
app, listed = None, {}
for line in sys.stdin.read().splitlines():
    if line.startswith("choose "):
        app = line[len("choose "):]
        listed[app] = []
    elif app is not None and line.startswith("  "):
        listed[app].append(line[2:].split("\t")[0])
for app, paths in sorted(listed.items()):
    chosen = (entries.get(app) or {}).get("chosen_tree")
    if chosen in paths:
        print(app + "=" + chosen)
' "$plan_file")"
  if [ "${#remembered[@]}" -gt 0 ]; then run_plan "${remembered[@]}"; fi
fi
case "$plan_status" in
  0) ;;
  1|4) printf '%s\n' "$plan_out"; exit "$plan_status" ;;
  *) exit 2 ;;
esac
planned_id="$(printf '%s\n' "$plan_out" | tail -n 1)"
[ "$planned_id" = "$stack_id" ] || echo "stack id: $planned_id"
printf '%s\n' "$plan_out" | sed '$d'  # the note lines of the plan, such as the env repo default tree
stack_id="$planned_id"
state_dir="$stacks_root/$stack_id"
no_tree_ids="$(python3 -I -c '
import json, sys
sys.path.insert(0, sys.argv[1])
from stack_coverage import current_tree_ids
plan = json.load(open(sys.argv[2], encoding="utf-8"))
for app, built_id in current_tree_ids(plan).items():
    if built_id is None:
        tree = ((plan.get("services") or {}).get(app) or plan.get("env_repo") or {}).get("chosen_tree")
        print("stack-build: git cannot compute the tree id of %s (%s): make each file in it readable" % (tree, app))
' "$stack_dir" "$state_dir/plan.json")"
[ -z "$no_tree_ids" ] || { printf '%s\n' "$no_tree_ids"; exit 1; }

add_tree_lines
"$BASH" "$script_dir/stack-render.sh" "$stack_id" --static || step_failed $?
python3 "$stack_dir/stack_up.py" gate "$stack_id" --static || step_failed $?
add_table_line static --static
eligible="$("$BASH" "$script_dir/stack-hooks.sh" list install "$stack_id")" || exit 2
recorded="$("$BASH" "$script_dir/stack-hooks.sh" list uninstall "$stack_id")" || exit 2
refused="$("$BASH" "$script_dir/stack-hooks.sh" list refused "$stack_id")" || exit 2
no_hook_lines=()
while IFS=$'\t' read -r common_dir reason; do
  if [ -n "$common_dir" ]; then no_hook_lines+=("${common_dir%/.git}: $reason"); fi
done <<< "$refused"
# list install leaves a refused repository out (ruling R156)
while IFS= read -r common_dir; do
  if [ -n "$common_dir" ] && ! printf '%s\n' "$recorded" | grep -qxF -- "$common_dir"; then
    next_lines+=("bash \"$script_dir/stack-hooks.sh\" install $stack_id")
    break
  fi
done <<< "$eligible"
# A tree on its default branch gets no pre-push hook (stack-hooks.sh eligible_common_dirs). Say so, so nobody waits for one.
python3 -I -c '
import json, sys
plan = json.load(open(sys.argv[1], encoding="utf-8"))
for app, service in sorted((plan.get("services") or {}).items()):
    tree = next((t for t in service.get("trees", []) if t.get("path") == service.get("chosen_tree")), {})
    if tree.get("branch") and tree.get("branch") == tree.get("default_branch"):
        print("stack-build: no pre-push hook for %s: its tree is on the default branch %s" % (app, tree["branch"]))
' "$state_dir/plan.json"
rm -f "$state_dir/no-hook.txt"
if [ "${#no_hook_lines[@]}" -gt 0 ]; then
  printf 'stack-build: no hook: %s\n' "${no_hook_lines[@]}"
  printf '%s\n' "${no_hook_lines[@]}" > "$state_dir/no-hook.txt"
fi
stop_for_approvals

"$BASH" "$script_dir/stack-render.sh" "$stack_id" || step_failed $?
python3 "$stack_dir/stack_up.py" gate "$stack_id" || step_failed $?
add_table_line full
stop_for_approvals
"$BASH" "$script_dir/stack-up.sh" "$stack_id" ${task_args[@]+"${task_args[@]}"} || step_failed $?
