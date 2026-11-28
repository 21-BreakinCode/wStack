#!/usr/bin/env bash
# Usage: stack-logs.sh <stack id> <app> [--since <time>]
# Prints the logs of every compose service of one app, redacted (spec section 12, ruling R89). The raw text goes from
# the Docker CLI through a pipe into the redact step in the tools container, so it never reaches the disk or this
# output. The skills use this script for every diagnosis, in place of a raw docker logs (guard rule 6).
# Exit 0 printed, 1 a Docker error, 2 bad call.
set -euo pipefail

usage() { echo "usage: stack-logs.sh <stack id> <app> [--since <time>]" >&2; exit 2; }
fail() { echo "stack-logs: $1" >&2; exit 2; }

{ [ $# -eq 2 ] || { [ $# -eq 4 ] && [ "$3" = --since ]; }; } || usage
name_pattern='^[A-Za-z0-9][A-Za-z0-9_.-]*$'
[[ "$1" =~ $name_pattern ]] || fail "bad stack id: $1"
[[ "$2" =~ $name_pattern ]] && [ "$2" != infra ] || fail "bad app: $2"
since=()
if [ $# -eq 4 ]; then
  [[ "$4" =~ ^[0-9A-Za-z:.+-]+$ ]] || fail "bad --since value: $4"
  since=("--since=$4")
fi

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/stack-evidence.sh"
evidence_init "$1"
[ -f "$compose_dir/$2.json" ] || fail "no app $2 in stack $1"
app_logs "$2" - ${since[@]+"${since[@]}"} || { echo "stack-logs: docker error: logs" >&2; exit 1; }
