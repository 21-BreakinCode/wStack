#!/usr/bin/env bash
# Usage: stack-job.sh <stack id> <log dir> <container name> <log name> <service> [NAME=value]... -- <command>...
# One stack.run job (spec section 11). stack_jobs.py checked every argument first. It runs docker compose run --rm
# --no-deps of the service with the stack's compose files, the compose/env values, and the resolver IP, so the job
# gets the image, env, mounts, network, and resolver of the service. Compose runs with a clean environment, as in
# stack-up.sh (ruling R119). The job's stdout and stderr go through the redact step into <log dir>/<log name>, so raw
# output never reaches the disk. Each NAME=value becomes -e NAME=value. Prints one line, never job output or an env
# value: "exit <code>", or "error <step>".
set -euo pipefail

fail() { echo "error $1"; exit 1; }
[ $# -ge 7 ] || fail "bad call"
stack_id="$1" log_dir="$2" container="$3" log_name="$4" service="$5"
shift 5
env_args=()
while [ $# -gt 0 ] && [ "$1" != -- ]; do
  env_args+=(-e "$1")
  shift
done
[ $# -ge 2 ] || fail "bad call"
shift
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/stack-evidence.sh"
evidence_init "$stack_id"
resolver_id="$(evidence_compose ps -q resolver 2>/dev/null)" || fail "resolver ip" # expected: stderr dropped on purpose (it can quote a value), the handler names the step
resolver_ip="$(docker inspect -f "{{(index .NetworkSettings.Networks \"$network\").IPAddress}}" "$resolver_id" \
  2>/dev/null)" || fail "resolver ip" # expected: stderr dropped on purpose (it can quote a value), the handler names the step
[ -n "$resolver_ip" ] || fail "resolver ip"
kept_env=()
for name in PATH HOME USER LOGNAME TMPDIR DOCKER_CONFIG DOCKER_HOST DOCKER_CONTEXT DOCKER_CERT_PATH DOCKER_TLS_VERIFY; do
  if [ -n "${!name+set}" ]; then kept_env+=("$name=${!name}"); fi
done
step_args=(-v "$log_dir:/bundle")
set +e
env -i ${kept_env[@]+"${kept_env[@]}"} ${compose_env[@]+"${compose_env[@]}"} "WSTACK_RESOLVER_IP=$resolver_ip" \
  docker compose -p "$project" --project-directory "$compose_dir" "${compose_files[@]}" \
  run --rm --no-deps -T --name "$container" ${env_args[@]+"${env_args[@]}"} "$service" "$@" </dev/null 2>&1 | redact_step "$log_name" none text cat
statuses=("${PIPESTATUS[@]}")
set -e
[ "${statuses[1]}" = 0 ] || fail "redact step"
echo "exit ${statuses[0]}"
