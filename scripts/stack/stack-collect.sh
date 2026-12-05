#!/usr/bin/env bash
# Usage: stack-collect.sh <stack id> <bundle dir> <results.json>
# Writes the evidence bundle of one run (spec section 12, rulings R87-R92). It first stops the recorder gracefully and
# starts it again, because mitmproxy writes the HAR only on a graceful stop (spike S-b). Each file then goes through
# the redact step in the tools container: logs/<app>.log, logs/<file stem>.<scenario>/<app>.log for each scenario
# window, http.har, pubsub.jsonl, storage.json, resolver.log, commits.json, and versions.json. http.har and
# pubsub.jsonl are redacted as JSON, string by string, so they always parse (ruling R95). The last step scans the
# bundle for every secret form. A scan hit or any failure deletes the bundle folder, so nothing uploads. The bundle
# folder must be new or empty. The output holds step names, counts, and bundle file paths only.
# Exit 0 a clean bundle, 1 a Docker error, a failed step, or a scan hit (the bundle is deleted), 2 bad call.
set -euo pipefail

usage() { echo "usage: stack-collect.sh <stack id> <bundle dir> <results.json>" >&2; exit 2; }
fail() { echo "stack-collect: $1" >&2; exit 2; }
step_failed() { echo "stack-collect: $1 failed"; exit 1; }

[ $# -eq 3 ] || usage
[[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || fail "bad stack id: $1"
bundle_dir="$2" results="$3"
[ -f "$results" ] || fail "no results file: $results"
[ ! -e "$bundle_dir" ] || { [ -d "$bundle_dir" ] && [ -z "$(ls -A "$bundle_dir")" ]; } \
  || fail "the bundle folder is not empty: $bundle_dir"
script_dir="${BASH_SOURCE[0]}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
collect_py="$script_dir/stack_collect.py"
source "$script_dir/../lib/stack-evidence.sh"
evidence_init "$1"
windows="$(python3 "$collect_py" windows "$results")" || fail "cannot read the start times in $results"

mkdir -p "$bundle_dir"
bundle_dir="$(cd "$bundle_dir" && pwd -P)"
is_clean=no
trap '[ "$is_clean" = yes ] || rm -rf "$bundle_dir"' EXIT
trap 'exit 130' INT TERM
step_args=(-v "$bundle_dir:/bundle")
# Ruling R90: only the test mode can switch the redact step off, so a test can prove that the scan catches a leak.
if [ "${WSTACK_TEST:-}" = 1 ] && [ "${WSTACK_TEST_SKIP_REDACT:-}" = 1 ]; then step_args+=(-e WSTACK_SKIP_REDACT=1); fi

evidence_compose stop recorder >/dev/null 2>&1 || step_failed "recorder stop" # handled: step_failed names the step
evidence_compose start recorder >/dev/null 2>&1 || step_failed "recorder start" # handled: step_failed names the step
# Docker gives a restarted container new host ports, so ports.json is written again.
ps_json="$(evidence_compose ps --format json 2>/dev/null)" || step_failed "recorder ports" # expected: stderr dropped on purpose (it can quote a value), the handler names the step
printf '%s\n' "$ps_json" | python3 "$script_dir/stack_up.py" ports "$stack_id" >/dev/null || step_failed "ports.json"
echo "stack-collect: restarted the recorder, so it wrote the HAR"

apps=()
for file in "$compose_dir"/*.json; do
  [ "$file" = "$compose_dir/infra.json" ] || apps+=("$(basename "$file" .json)")
done
for app in "${apps[@]}"; do app_logs "$app" "logs/$app.log" || step_failed "logs/$app.log"; done
window_count=0
while IFS=$'\t' read -r folder since until; do
  [ -n "$folder" ] || continue
  for app in "${apps[@]}"; do
    app_logs "$app" "logs/$folder/$app.log" "--since=$since" "--until=$until" || step_failed "logs/$folder/$app.log"
  done
  window_count=$((window_count + 1))
done <<< "$windows"
echo "stack-collect: wrote the logs of ${#apps[@]} apps and $window_count scenario windows"

# http.har and pubsub.jsonl: stack_collect.py redacts them as JSON (ruling R95)
redact_step http.har none json python -I /scripts/stack/stack_collect.py har /render/recorder/http.har </dev/null \
  || step_failed http.har
redact_step pubsub.jsonl none json python -I /scripts/stack/stack_collect.py taps /render/taps/messages.jsonl \
  </dev/null || step_failed pubsub.jsonl
gcs_host="$(sed -n 's/^WSTACK_GCS_HOST=//p' "$compose_dir/env")"
redact_step storage.json "$network" text python -I /scripts/stack/stack_collect.py storage "$gcs_host" </dev/null \
  || step_failed storage.json
evidence_compose logs --no-color resolver </dev/null 2>&1 | redact_step resolver.log none text cat \
  || step_failed resolver.log
python3 "$collect_py" commits "$state_dir/plan.json" | redact_step commits.json none text cat \
  || step_failed commits.json
docker_version="$(docker version --format '{{.Server.Version}}' 2>/dev/null)" || step_failed "docker version" # expected: stderr dropped on purpose (it can quote a value), the handler names the step
compose_version="$(docker compose version --short 2>/dev/null)" || step_failed "compose version" # expected: stderr dropped on purpose (it can quote a value), the handler names the step
python3 "$collect_py" versions "$script_dir/images.json" "$docker_version" "$compose_version" \
  | redact_step versions.json none text cat || step_failed versions.json
echo "stack-collect: wrote http.har, pubsub.jsonl, storage.json, resolver.log, commits.json, and versions.json"

# The scan prints file names and a count, never a form. Any exit but 0 is not clean (Task 23: 2 is an error).
status=0
evidence_run none python -I /scripts/stack/stack_redact.py scan /bundle </dev/null || status=$?
if [ "$status" -ne 0 ]; then
  echo "stack-collect: the scan exited $status: the bundle is deleted"
  exit 1
fi
is_clean=yes
echo "stack-collect: the scan is clean: $bundle_dir"
