#!/usr/bin/env bash
# Usage: stack-swap.sh <stack id>
# Writes each stack.yaml swap value into the rendered files and env in the volume wstack-<id>-render (spec
# section 7, ruling R53). The plan step runs on the host on keys.json, which holds no value, and writes
# swaps.json. The apply step runs in the tools container against the volume, so no rendered file leaves it.
# A rendered value can be a secret: the output holds only counts and error lines that name the app, the group,
# the key path, and the reason. Run it after stack-render.sh and before the services start.
# Exit 0 applied, 1 a Docker or apply failure, 2 bad call, 3 a plan error.
set -euo pipefail

usage() { echo "usage: stack-swap.sh <stack id>" >&2; exit 2; }
bad_call() { echo "stack-swap: $1" >&2; exit 2; }

[ $# -eq 1 ] || usage
stack_id="$1"
# the pattern of stack_state.STACK_ID
[[ "$stack_id" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || bad_call "bad stack id: $stack_id"

script_dir="${BASH_SOURCE[0]}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
stack_dir="$script_dir/stack"
state_dir="$(python3 "$stack_dir/stack_state.py" state-dir "$stack_id")"
names_out="$(python3 "$stack_dir/stack_compose.py" names "$stack_id")"
name_of() { sed -n "s/^$1=//p" <<< "$names_out"; }
volume="$(name_of volume)"

status=0
python3 "$stack_dir/stack_swap.py" plan "$stack_id" || status=$?
case "$status" in
  0) ;;
  2|3) exit "$status" ;;
  *) echo "stack-swap: plan failed: exit $status"; exit 1 ;;
esac

docker info >/dev/null 2>&1 || { echo "stack-swap: Docker is not running"; exit 1; } # handled: names Docker and exits 1
# docker run would create a missing volume as a new empty one
docker volume inspect "$volume" >/dev/null 2>&1 || bad_call "no volume $volume: run stack-render.sh $stack_id first" # handled: bad_call names the problem
tools_dockerfile="$stack_dir/images/tools.Dockerfile"
tools_image="$(name_of tools_image)"
docker image inspect "$tools_image" >/dev/null 2>&1 || # expected: no image yet means build it
  docker build -q -t "$tools_image" -f "$tools_dockerfile" "$stack_dir/images" >/dev/null 2>&1 || # handled: the next line names the image
  { echo "stack-swap: cannot build image $tools_image"; exit 1; }

# stderr is dropped: a tool message can quote a rendered value. stdout holds only the lines of stack_swap.py.
# The state folder is mounted, not swaps.json alone: Docker Desktop can serve an old copy of a single-file mount
# after the plan step replaced the file. --read-only with a memory /tmp: no tool in the container can write a copy
# of a rendered file to the Docker disk.
status=0
apply_output="$(docker run --rm --label "wstack.stack=$stack_id" --network none --read-only --tmpfs /tmp \
  -v "$volume:/render" -v "$state_dir:/state:ro" -v "$stack_dir:/scripts:ro" \
  "$tools_image" python -I /scripts/stack_swap.py apply /render /state/swaps.json 2>/dev/null)" || status=$? # expected: stderr dropped on purpose (a tool message can quote a rendered value), the status is reported below
[ -z "$apply_output" ] || printf '%s\n' "$apply_output"
[ "$status" -eq 0 ] || { echo "stack-swap: apply failed: exit $status"; exit 1; }
