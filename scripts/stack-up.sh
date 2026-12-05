#!/usr/bin/env bash
# Usage: stack-up.sh <stack id> [--task <task id> --task-dir <dir>]
#        stack-up.sh <stack id> --down
#        stack-up.sh <stack id> --forget
# Starts a stack (spec sections 9 and 10): the hard checks, the files under the state folder, the swap step, infra
# up, the resolver IP, services up with health waits, the tap, ports.json, the index, and status up. If a step fails
# from infra up on, it removes the compose project, the holder container, and the render volume, so the secrets
# leave Docker. --down removes the same, sets status down, and keeps the index entries, confirmed/, and runs/ (R160).
# A service can print a secret at start, so this script prints no compose output: only step names and counts.
# --forget runs --down on a stack that is up, removes the index entries, and deletes the state folder. It never removes
# a hook (ruling R134): if hooks.json lists the stack, it exits 4: run stack-hooks.sh uninstall <id> first.
# Exit 0 up or down, 1 a Docker error (plan.json keeps its status), 2 bad call, 3 a hard check failed.
set -euo pipefail

usage() {
  echo "usage: stack-up.sh <stack id> [--task <task id> --task-dir <dir>] | stack-up.sh <stack id> --down | stack-up.sh <stack id> --forget" >&2
  exit 2
}
bad_call() { echo "stack-up: $1" >&2; exit 2; }
docker_error() { echo "stack-up: docker error: $1"; exit 1; }

[ $# -ge 1 ] || usage
stack_id="$1"
shift
mode=up task_args=()
if [ "$*" = --down ]; then
  mode=down
elif [ "$*" = --forget ]; then
  mode=forget
elif [ $# -gt 0 ]; then
  { [ $# -eq 4 ] && [ "$1" = --task ] && [ "$3" = --task-dir ]; } || usage
  task_args=("$@")
fi
# the pattern of stack_state.STACK_ID
[[ "$stack_id" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || bad_call "bad stack id: $stack_id"

script_dir="${BASH_SOURCE[0]}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
stack_dir="$script_dir/stack"
up_py="$stack_dir/stack_up.py"
state_dir="$(python3 "$stack_dir/stack_state.py" state-dir "$stack_id")"
compose_dir="$state_dir/compose"
names_out="$(python3 "$stack_dir/stack_compose.py" names "$stack_id")"
name_of() { sed -n "s/^$1=//p" <<< "$names_out"; }
project="$(name_of project)" network="$(name_of network)" volume="$(name_of volume)" holder="$(name_of holder)"

compose_env=() compose_files=() secret_env_names=()
# compose/env holds the wStack values without secrets that every compose call gets in its environment (ruling R62).
# compose/secret-env-names names the host variables that a compose build secret reads (ruling R119).
read_compose_env() {
  local line
  compose_env=()
  secret_env_names=()
  [ -f "$compose_dir/env" ] || return 0 # expected: a stack without a compose env has none to read
  while IFS= read -r line; do compose_env+=("$line"); done < "$compose_dir/env"
  [ -f "$compose_dir/secret-env-names" ] || return 0 # expected: a stack started before ruling R119 has no secret names
  while IFS= read -r line; do secret_env_names+=("$line"); done < "$compose_dir/secret-env-names"
}
# compose/infra.json first, then each compose/<app>.json
collect_compose_files() {
  local file
  compose_files=()
  if [ -f "$compose_dir/infra.json" ]; then compose_files=(-f "$compose_dir/infra.json"); fi
  for file in "$compose_dir"/*.json; do
    if [ -f "$file" ] && [ "$file" != "$compose_dir/infra.json" ]; then compose_files+=(-f "$file"); fi
  done
}
# Compose runs with a clean environment (ruling R119), so a host token cannot reach a container through ${VAR} or a
# pass-through item. It keeps the Docker client variables, the build secret variables, and the wStack values.
client_env_names=(PATH HOME USER LOGNAME TMPDIR
  DOCKER_CONFIG DOCKER_HOST DOCKER_CONTEXT DOCKER_CERT_PATH DOCKER_TLS_VERIFY)
compose() {
  local name kept_env=()
  for name in "${client_env_names[@]}" ${secret_env_names[@]+"${secret_env_names[@]}"}; do
    if [ -n "${!name+set}" ]; then kept_env+=("$name=${!name}"); fi
  done
  env -i ${kept_env[@]+"${kept_env[@]}"} ${compose_env[@]+"${compose_env[@]}"} \
    docker compose -p "$project" --project-directory "$compose_dir" "$@"
}
# remove_stack: compose down with every compose file, then the holder container, then the render volume. Each step
# runs, also after an earlier step fails. Returns 1 if a step failed. A volume that is already gone is no failure.
remove_stack() {
  local failed=0
  collect_compose_files
  compose ${compose_files[@]+"${compose_files[@]}"} down -v --remove-orphans >/dev/null 2>&1 \
    || { echo "stack-up: docker error: compose down"; failed=1; } # handled: names the step and returns 1
  docker rm -f "$holder" >/dev/null 2>&1 || { echo "stack-up: docker error: holder remove"; failed=1; } # handled: names the step and returns 1
  if ! docker volume rm "$volume" >/dev/null 2>&1 && docker volume inspect "$volume" >/dev/null 2>&1; then # handled: a volume that stays names the step and returns 1
    echo "stack-up: docker error: volume remove"
    failed=1
  fi
  return "$failed"
}

plan_file="$state_dir/plan.json"
down_stack() {
  local failed=0
  read_compose_env
  remove_stack || failed=1
  python3 "$up_py" mark "$stack_id" down || failed=1
  return "$failed"
}

if [ "$mode" = down ]; then
  down_stack || exit 1
  echo "stack-up: stack $stack_id is down"
  exit 0
fi

if [ "$mode" = forget ]; then
  if grep -qF "\"$stack_id\"" "$(dirname "$state_dir")/hooks.json" 2>/dev/null; then # expected: no hooks.json is normal
    echo "stack-up: run stack-hooks.sh uninstall $stack_id first"
    exit 4
  fi
  # The removal runs whatever plan.json says (ruling R147): a failed --down leaves status down with the holder and the
  # render volume still in Docker. It skips mark, because plan.json may be missing and the folder goes next.
  read_compose_env
  remove_stack || exit 1
  python3 "$stack_dir/stack_state.py" index-remove "$stack_id"
  python3 "$stack_dir/stack_state.py" forget "$stack_id"
  echo "stack-up: stack $stack_id is forgotten"
  exit 0
fi

# The hard checks (ruling R59). Checks 1 and 2 here, checks 3 to 8 in stack_up.py check.
[ -f "$plan_file" ] || bad_call "no plan.json for stack $stack_id: run stack-plan.sh first"
plan_status="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("status") or "")' \
  "$plan_file" 2>/dev/null)" || bad_call "cannot read $plan_file" # handled: bad_call names it
[ "$plan_status" != up ] || bad_call "stack $stack_id is up: run stack-up.sh $stack_id --down first"
status=0
missing_trees="$(python3 "$stack_dir/stack_records.py" missing-trees "$stack_id" \
  ${task_args[@]+"${task_args[@]}"})" || status=$?
case "$status" in
  0) ;;
  1) printf '%s\n' "$missing_trees"; exit 3 ;;
  *) exit 2 ;;
esac
docker info >/dev/null 2>&1 || { echo "stack-up: Docker is not running"; exit 1; } # handled: names Docker and exits 1
python3 "$up_py" check "$stack_id" || exit $?
echo "stack-up: hard checks passed"
python3 "$up_py" files "$stack_id" || exit $?
"$BASH" "$script_dir/stack-swap.sh" "$stack_id" || exit $?

read_compose_env
infra=(-f "$compose_dir/infra.json")
image_of() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["services"][sys.argv[2]]["image"])' \
  "$compose_dir/infra.json" "$1"; }
env_value() { sed -n "s/^$1=//p" "$compose_dir/env"; }
recorder_image="$(image_of recorder)"
tools_image="$(image_of tools)"
pubsub_host="$(env_value WSTACK_PUBSUB_HOST)"
local_project="$(env_value WSTACK_PROJECT)"
# The recorder image drops from root to its own user, so that user must own /render/recorder (Task 17 concern 2).
recorder_uid="$(docker run --rm --network none --entrypoint id "$recorder_image" -u mitmproxy 2>/dev/null)" \
  || docker_error "recorder user" # expected: stderr dropped on purpose (it can quote a value), the handler names the step
[[ "$recorder_uid" =~ ^[0-9]+$ ]] || docker_error "recorder user"
docker run --rm --label "wstack.stack=$stack_id" --network none -v "$volume:/render" "$tools_image" \
  sh -c 'mkdir -p /render/recorder /render/taps && chown "$1" /render/recorder' sh "$recorder_uid" >/dev/null 2>&1 \
  || docker_error "render folders" # handled: docker_error names the step; stderr stays hidden because it can quote a value

remove_on_exit=no
on_exit() {
  [ "$remove_on_exit" = yes ] || return 0 # expected: nothing to remove
  remove_on_exit=no
  if remove_stack; then
    echo "stack-up: removed the stack, the holder container, and the render volume"
  else
    echo "stack-up: the render volume may remain: run stack-up.sh $stack_id --down"
  fi
  exit 1
}
trap on_exit EXIT
trap 'exit 130' INT TERM
remove_on_exit=yes

compose "${infra[@]}" up -d --wait >/dev/null 2>&1 || docker_error "infra up" # handled: docker_error names the step; stderr stays hidden because it can quote a value
echo "stack-up: infra up"
resolver_id="$(compose "${infra[@]}" ps -q resolver 2>/dev/null)" || docker_error "resolver ip" # expected: stderr dropped on purpose (it can quote a value), the handler names the step
resolver_ip="$(docker inspect -f "{{(index .NetworkSettings.Networks \"$network\").IPAddress}}" "$resolver_id" \
  2>/dev/null)" || docker_error "resolver ip" # expected: stderr dropped on purpose (it can quote a value), the handler names the step
[ -n "$resolver_ip" ] || docker_error "resolver ip"
echo "stack-up: resolver at $resolver_ip"
compose_env+=("WSTACK_RESOLVER_IP=$resolver_ip")
collect_compose_files
# services_up_failed <compose output>: the error lines of compose, then the last redacted log lines of each app
# (stack-logs.sh pipes them through the redact step), before on_exit removes the stack. Then exit 1.
services_up_failed() {
  printf '%s\n' "$1" | grep -iE 'error|failed|unhealthy|exited|denied' | cut -c1-300 | tail -n 15 \
    | sed 's/^/stack-up: compose: /' || true # expected: no matching line is normal
  local app_file app
  for app_file in "$compose_dir"/*.json; do
    app="$(basename "$app_file" .json)"
    [ "$app" != infra ] || continue
    echo "stack-up: the last log lines of $app, redacted:"
    "$BASH" "$script_dir/stack-logs.sh" "$stack_id" "$app" 2>/dev/null | tail -n 30 | sed 's/^/  /' || true # expected: logs of a failed app are best effort
  done
  docker_error "services up"
}
compose_out="$(compose "${compose_files[@]}" up -d --build --wait --wait-timeout 300 2>&1)" \
  || services_up_failed "$compose_out"
echo "stack-up: services up"
python3 "$up_py" lint "$stack_id" || true # expected: a warning only: it never changes the exit code
tools_id="$(compose "${infra[@]}" ps -q tools 2>/dev/null)" || docker_error "tap" # expected: stderr dropped on purpose (it can quote a value), the handler names the step
# Task 22 adds stack_tap.py. One tap reads every topic of the local project.
docker exec -d "$tools_id" python3 /scripts/stack_tap.py --emulator "$pubsub_host" --project "$local_project" \
  --out /render/taps/messages.jsonl --interval 5 >/dev/null 2>&1 || docker_error "tap" # handled: docker_error names the step; stderr stays hidden because it can quote a value
echo "stack-up: tap started"
ps_json="$(compose "${compose_files[@]}" ps --format json 2>/dev/null)" || docker_error "ports" # expected: stderr dropped on purpose (it can quote a value), the handler names the step
printf '%s\n' "$ps_json" | python3 "$up_py" ports "$stack_id"
python3 "$up_py" mark "$stack_id" up
remove_on_exit=no
echo "stack-up: stack $stack_id is up"
