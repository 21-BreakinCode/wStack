#!/usr/bin/env bash
# Usage: stack-render.sh <stack id> [--static]
# Renders each stack service's configuration from the env repo (consul-template, then helm template), in
# containers only. Without --static: into the tmpfs volume wstack-<id>-render, which the holder container
# wstack-<id>-holder keeps alive until --down. It reads the Vault at VAULT_ADDR with ~/.vault-token, mounted
# read-only, and writes keys.json. With --static: against a throwaway dev Vault seeded with placeholders,
# into a throwaway volume, and writes keys-static.json. It reads no real Vault.
# Tool output can quote a Vault value, so a failure prints only an exit code and a fixed label. With --static it
# also prints the first error line of consul-template or helm, because the dev Vault holds only placeholders.
# Exit 0 rendered, 1 render failure (after the volume and the holder are removed), 2 bad call, 3 without --static:
# the static table is not approved (ruling R149).
set -euo pipefail

usage() { echo "usage: stack-render.sh <stack id> [--static]" >&2; exit 2; }
bad_call() { echo "stack-render: $1" >&2; exit 2; }

[ $# -eq 1 ] || { [ $# -eq 2 ] && [ "$2" = "--static" ]; } || usage
stack_id="$1"
mode=real
[ $# -eq 1 ] || mode=static
# the pattern of stack_state.STACK_ID
[[ "$stack_id" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || bad_call "bad stack id: $stack_id"

script_dir="${BASH_SOURCE[0]}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
stack_dir="$script_dir/stack"
state_dir="$(python3 "$stack_dir/stack_state.py" state-dir "$stack_id")"
token_file="$HOME/.vault-token"
[ -f "$state_dir/plan.json" ] || bad_call "no plan.json for stack $stack_id: run stack-plan.sh first"
if [ "$mode" = real ]; then
  [ -n "${VAULT_ADDR:-}" ] || bad_call "VAULT_ADDR is not set"
  [ -s "$token_file" ] || bad_call "$token_file is missing or empty"
  # Ruling R149: the user approved the static table, whose Vault row names each path, before any Vault read.
  # The table hashes the live slices, trees, and keys-static.json, so an edit after stack-build wrote it fails here.
  if ! static_sha="$(python3 "$stack_dir/stack_table.py" sha "$stack_id" --static)" \
    || ! python3 "$stack_dir/stack_records.py" subs-approved "$stack_id" "$static_sha"; then
    written_sha="$(shasum -a 256 "$state_dir/substitutions.md" 2>/dev/null || true)" # expected: a missing file leaves it empty, the check below says not approved
    if python3 "$stack_dir/stack_records.py" subs-approved "$stack_id" "${written_sha%% *}"; then
      echo "stack-render: the static table of stack $stack_id changed after its approval: a slice, a tree, or" \
        "keys-static.json changed. Run stack-build.sh again"
    else
      echo "stack-render: the static table of stack $stack_id is not approved: run stack-build.sh"
    fi
    exit 3
  fi
fi
docker info >/dev/null 2>&1 || bad_call "Docker is not running" # handled: bad_call names the problem

run_id="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
stack_label="wstack.stack=$stack_id"
run_label="wstack.render-run=$run_id"
names_out="$(python3 "$stack_dir/stack_compose.py" names "$stack_id")"
name_of() { sed -n "s/^$1=//p" <<< "$names_out"; }
project="$(name_of project)"
if [ "$mode" = real ]; then
  volume="$(name_of volume)" holder="$(name_of holder)" keys_file=keys.json
  holder_labels=(--label "$stack_label")
else
  volume="$project-static-$run_id" holder="$project-static-$run_id-holder" keys_file=keys-static.json
  holder_labels=(--label "$stack_label" --label "$run_label")
  network="$volume" vault_name="$volume-vault"
  dev_root_token="wstack-static-dev-root" # root token of the throwaway dev Vault, not a real token
fi
volume_created=no keep_volume=no network_created=no step_output=""

cleanup() {
  local container_ids
  container_ids="$(docker ps -aq --filter "label=$run_label" 2>/dev/null || true)" # expected: cleanup of something that may not exist
  [ -z "$container_ids" ] || docker rm -f $container_ids >/dev/null 2>&1 || true # expected: cleanup of something that may not exist
  if [ "$volume_created" = yes ] && [ "$keep_volume" = no ]; then
    docker rm -f "$holder" >/dev/null 2>&1 || true # expected: cleanup of something that may not exist
    docker volume rm "$volume" >/dev/null 2>&1 || true # expected: cleanup of something that may not exist
  fi
  [ "$network_created" = no ] || docker network rm "$network" >/dev/null 2>&1 || true # expected: cleanup of something that may not exist
  rm -rf "$work_dir"
}
work_dir="$(mktemp -d)"
trap cleanup EXIT
trap 'exit 130' INT TERM

label_pattern='[A-Za-z0-9._-]+: (permission denied|secret missing|vault unreachable|template error( in [A-Za-z0-9._/-]+)?|helm error|yq error|unknown error)'
# render_failed <exit code> <step output>: prints the step's label line only if it is a fixed label
render_failed() {
  local label="unknown error" last_line
  last_line="$(printf '%s\n' "$2" | tail -n 1)"
  if printf '%s\n' "$last_line" | grep -Eqx "$label_pattern"; then label="$last_line"; fi
  echo "stack-render: render failed: exit $1, $label"
  # static only: the throwaway dev Vault holds placeholders, so a tool error line holds no real value
  if [ "$mode" = static ]; then
    printf '%s\n' "$2" | grep -E '^[A-Za-z0-9._-]+: (detail|hint): ' | cut -c1-400 | sed 's/^/stack-render: /' || true # expected: no detail line is normal
  fi
  exit 1
}
# in_container <docker run arguments>: one throwaway step container. Its stderr is dropped.
in_container() {
  local status=0
  step_output="$(docker run --rm --label "$stack_label" --label "$run_label" "$@" 2>/dev/null)" || status=$? # expected: stderr dropped on purpose, render_failed names the failure
  [ "$status" -eq 0 ] || render_failed "$status" "$step_output"
}
# local_image <name> [tag]: builds scripts/stack/images/<name>.Dockerfile once per content, prints the tag
local_image() {
  local dockerfile="$stack_dir/images/$1.Dockerfile" tag="${2:-}"
  [ -n "$tag" ] || tag="wstack-$1:$(shasum -a 256 "$dockerfile" | cut -c1-12)"
  docker image inspect "$tag" >/dev/null 2>&1 || # expected: no image yet means build it
    docker build -q -t "$tag" -f "$dockerfile" "$stack_dir/images" >/dev/null 2>&1 || # handled: the next line names the image
    { echo "stack-render: cannot build image $tag" >&2; return 1; }
  echo "$tag"
}
pinned_image() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$stack_dir/images.json" "$1"; }
# docker_step <step name> <docker arguments>: a setup call. Only a fixed line prints, and the trap cleans up.
docker_step() {
  local step="$1"
  shift
  docker "$@" >/dev/null 2>&1 || { echo "stack-render: docker error: $step"; exit 1; } # handled: names the step and exits 1
}

start_volume() {
  docker_step "volume create" volume create --driver local --opt type=tmpfs --opt device=tmpfs --label "$stack_label" "$volume"
  volume_created=yes
  # the files of a tmpfs volume are gone when the last container that mounts it stops (spike S-a)
  docker_step "holder start" run -d --name "$holder" "${holder_labels[@]}" -v "$volume:/render:ro" \
    --entrypoint sleep "$tools_image" infinity
}

start_static_vault() {
  docker_step "network create" network create --internal --label "$stack_label" "$network"
  network_created=yes
  docker_step "dev Vault start" run -d --name "$vault_name" --label "$stack_label" --label "$run_label" \
    --network "$network" --cap-add IPC_LOCK -e "VAULT_DEV_ROOT_TOKEN_ID=$dev_root_token" \
    -e "VAULT_DEV_LISTEN_ADDRESS=0.0.0.0:8200" "$vault_image" server -dev
  in_container --network "$network" -v "$volume:/render" -v "$work_dir:/in:ro" \
    -e "VAULT_ADDR=http://$vault_name:8200" -e "VAULT_TOKEN=$dev_root_token" --entrypoint sh "$vault_image" -c '
      set -e
      for attempt in $(seq 1 30); do vault status >/dev/null 2>&1 && break; sleep 1; done # expected: not ready yet means retry; seed.sh fails under set -e if Vault never comes up
      sh /in/seed.sh
      mkdir -p -m 1777 /render/.work
      printf %s "$VAULT_TOKEN" > /render/.work/dev-token'
}

env_tree="$(python3 "$stack_dir/stack_render.py" prepare "$state_dir/plan.json" "$work_dir")" || exit 2
render_image="$(local_image render)" || exit 1
tools_image="$(local_image tools "$(name_of tools_image)")" || exit 1
yq_image="$(pinned_image yq)"
vault_image="$(pinned_image vault)"

if [ "$mode" = real ]; then
  # check before the holder goes, so a refused call leaves a running stack as it was
  volume_users="$(docker ps -a --filter "volume=$volume" --format '{{.Names}}' | grep -vx "$holder" || true)" # expected: no other volume user is normal
  [ -z "$volume_users" ] || bad_call "volume $volume is in use: stop the stack first"
  docker rm -f "$holder" >/dev/null 2>&1 || true # expected: cleanup of something that may not exist
  if docker volume inspect "$volume" >/dev/null 2>&1; then # expected: no volume means nothing to remove
    docker volume rm "$volume" >/dev/null 2>&1 || bad_call "volume $volume is in use: stop the stack first" # handled: bad_call names the problem
  fi
fi
rm -f "$state_dir/$keys_file"
start_volume
if [ "$mode" = real ]; then
  vault_args=(-e VAULT_ADDR -v "$token_file:/vault-token:ro")
  container_token_file=/vault-token
  static_keys_args=(/state/keys-static.json) # approved above (R149); a key keeps the vault source it had there
  render_mode_args=()
else
  start_static_vault
  vault_args=(--network "$network" -e "VAULT_ADDR=http://$vault_name:8200")
  container_token_file=/render/.work/dev-token
  static_keys_args=()
  render_mode_args=(static)
fi

step_mounts=(-v "$volume:/render" -v "$work_dir:/in:ro" -v "$stack_dir:/scripts:ro")
in_container "${step_mounts[@]}" -v "$env_tree:/env-repo:ro" "${vault_args[@]}" \
  --entrypoint sh "$render_image" /scripts/render_in_container.sh render "$container_token_file" ${render_mode_args[@]+"${render_mode_args[@]}"}
in_container "${step_mounts[@]}" --network none --entrypoint sh "$yq_image" /scripts/render_in_container.sh json
in_container "${step_mounts[@]}" --network none -v "$state_dir:/state" \
  "$tools_image" python -I /scripts/stack_render.py write /in /render "/state/$keys_file" ${static_keys_args[@]+"${static_keys_args[@]}"}

counts="unknown counts"
if printf '%s\n' "$step_output" | grep -Eqx 'rendered [0-9]+ services, [0-9]+ keys'; then counts="$step_output"; fi
if [ "$mode" = real ]; then
  keep_volume=yes
  echo "stack-render: $counts into volume $volume, kept by container $holder"
else
  echo "stack-render: static: $counts"
fi
echo "stack-render: wrote $state_dir/$keys_file"
