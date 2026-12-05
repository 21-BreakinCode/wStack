#!/usr/bin/env bash
# Shared by stack-logs.sh and stack/stack-collect.sh (spec section 12): the compose calls of one stack and the redact
# step (ruling R87). Source this file, then call evidence_init <stack id>. The caller defines fail <message>.
set -euo pipefail

evidence_scripts_dir="${BASH_SOURCE[0]}"; evidence_scripts_dir="${evidence_scripts_dir%/*}"; [ "$evidence_scripts_dir" != "${BASH_SOURCE[0]}" ] || evidence_scripts_dir=.; evidence_scripts_dir="$(cd "$evidence_scripts_dir/.." && pwd)"
step_args=() # extra docker run arguments of the redact step: the bundle mount, and the R90 test switch

# The redact step, in the tools container. The raw text comes from stdin (the command cat) or from a collector command,
# and stays in the container's memory /tmp. With passes text, stack_redact.py replaces each secret form, then
# redact-log.sh each secret name. With passes json, the command (stack_collect.py har or taps) already redacted its JSON
# string by string, and a text pass would break that JSON (ruling R95). With passes value, only stack_redact.py runs:
# a JSON file such as results.json stays valid JSON, because each JSON-escaped form is in the list. The result goes to
# /bundle/<dest>, or to stdout for -. WSTACK_SKIP_REDACT=1 skips the text passes: only the test mode of stack-collect.sh sets it (ruling R90).
redact_step_script='set -euo pipefail
dest="$1" passes="$2"
shift 2
"$@" > /tmp/raw
if [ "${WSTACK_SKIP_REDACT:-}" = 1 ] || [ "$passes" = json ]; then
  cp /tmp/raw /tmp/out
elif [ "$passes" = value ]; then
  python -I /scripts/stack/stack_redact.py redact < /tmp/raw > /tmp/out
else
  python -I /scripts/stack/stack_redact.py redact < /tmp/raw > /tmp/value
  bash /scripts/redact-log.sh /tmp/value /tmp/out
fi
if [ "$dest" = - ]; then cat /tmp/out; else mkdir -p "$(dirname "/bundle/$dest")" && cp /tmp/out "/bundle/$dest"; fi'

# evidence_init <stack id>: sets stack_id, state_dir, compose_dir, project, volume, network, tools_image, compose_env,
# and compose_files from the files that stack-up.sh wrote. A stack with no render volume is not up.
evidence_init() {
  local file line
  stack_id="$1"
  state_dir="$(python3 "$evidence_scripts_dir/stack/stack_state.py" state-dir "$stack_id")"
  compose_dir="$state_dir/compose"
  names_out="$(python3 "$evidence_scripts_dir/stack/stack_compose.py" names "$stack_id")"
  project="$(sed -n 's/^project=//p' <<< "$names_out")"
  volume="$(sed -n 's/^volume=//p' <<< "$names_out")" network="$(sed -n 's/^network=//p' <<< "$names_out")"
  { [ -f "$compose_dir/infra.json" ] && [ -f "$compose_dir/env" ]; } \
    || fail "no compose files for stack $stack_id: run stack-up.sh $stack_id first"
  # docker run would create a missing volume as a new empty one
  volume_error="$(docker volume inspect "$volume" 2>&1 >/dev/null)" \
    || fail "stack $stack_id is not up: no volume $volume ($volume_error)"  # handled: fail names the volume and the docker reason
  tools_image="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["services"]["tools"]["image"])' \
    "$compose_dir/infra.json")"
  # logs, stop, start, and ps create no container, so the dns key needs no resolver IP. A set value keeps Compose from
  # writing an unset-variable warning into the log text.
  compose_env=(WSTACK_RESOLVER_IP=)
  while IFS= read -r line; do compose_env+=("$line"); done < "$compose_dir/env"
  compose_files=(-f "$compose_dir/infra.json")
  for file in "$compose_dir"/*.json; do
    [ "$file" = "$compose_dir/infra.json" ] || compose_files+=(-f "$file")
  done
}

# evidence_compose <compose command>...: docker compose with every compose file and the compose/env values (R62).
evidence_compose() {
  env ${compose_env[@]+"${compose_env[@]}"} docker compose -p "$project" --project-directory "$compose_dir" \
    "${compose_files[@]}" "$@"
}

# evidence_run <network> <command>...: runs a command in a read-only tools container with a memory /tmp. It mounts the
# render volume and scripts/ read-only, plus step_args. stack-run.sh writes public-texts.txt (stack_report.py
# public-texts); when it exists, it is mounted at /public-texts.txt, where stack_redact.py reads it.
evidence_run() {
  local run_network="$1" public_args=()
  shift
  [ ! -f "$state_dir/public-texts.txt" ] || public_args=(-v "$state_dir/public-texts.txt:/public-texts.txt:ro")
  docker run -i --rm --label "wstack.stack=$stack_id" --network "$run_network" --read-only --tmpfs /tmp \
    -v "$volume:/render:ro" -v "$evidence_scripts_dir:/scripts:ro" ${public_args[@]+"${public_args[@]}"} \
    ${step_args[@]+"${step_args[@]}"} "$tools_image" "$@"
}

# redact_step <dest> <network> <text|value|json> <command>...: the redact step for the output of the command. Its stderr is
# dropped, because a tool message can quote raw text.
redact_step() {
  local dest="$1" run_network="$2" passes="$3"
  shift 3
  evidence_run "$run_network" bash -c "$redact_step_script" redact-step "$dest" "$passes" "$@" 2>/dev/null  # expected: stderr can quote raw unredacted text; the exit status still reports a failure
}

# app_logs <app> <dest> [compose logs options]...: the logs of every compose service of one app through the redact
# step. The raw text exists only in the pipe.
app_logs() {
  local app="$1" dest="$2" service services=()
  shift 2
  while IFS= read -r service; do services+=("$service"); done < <(python3 -c \
    'import json, sys; print("\n".join(json.load(open(sys.argv[1]))["services"]))' "$compose_dir/$app.json")
  evidence_compose logs --no-color "$@" "${services[@]}" </dev/null 2>&1 | redact_step "$dest" none text cat
}
