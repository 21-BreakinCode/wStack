#!/usr/bin/env bash
# Usage: stack-confirm-subs.sh <stack id> <sha256 of substitutions.md>
# Writes the substitution approval record ~/.wstack/stacks/<id>/confirmed/subs-<sha256>, which holds the approval time.
# The guard asks the user before this script runs, with the table rows in the reason. The user's yes is the approval.
# This script is the only writer of subs records, so each record passes that ask. It prints no table row.
# Exit 0 written, 2 bad call (bad stack id or sha256, no table file, the file hash differs from the argument).
set -euo pipefail

fail() { echo "stack-confirm-subs: $1" >&2; exit 2; }

[ $# -eq 2 ] || { echo "usage: stack-confirm-subs.sh <stack id> <sha256>" >&2; exit 2; }
stack_id="$1" approved_sha="$2"
script_dir="${BASH_SOURCE[0]}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
# the pattern of stack_state.STACK_ID
[[ "$stack_id" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || fail "not a stack id: $stack_id"
[[ "$approved_sha" =~ ^[0-9a-f]{64}$ ]] || fail "not a sha256 (64 lower case hex characters): $approved_sha"
state_dir="$(python3 "$script_dir/stack/stack_state.py" state-dir "$stack_id")"
table_file="$state_dir/substitutions.md"
[ -f "$table_file" ] || fail "no substitutions.md for stack $stack_id"
file_sha="$(shasum -a 256 "$table_file")"
file_sha="${file_sha%% *}"
[ "$file_sha" = "$approved_sha" ] || fail "the table file hash $file_sha does not match the approved hash $approved_sha"

record="$state_dir/confirmed/subs-$approved_sha"
mkdir -p "$state_dir/confirmed"
temp_record="$(mktemp "$record.XXXXXX")"
trap 'rm -f "$temp_record"' EXIT
date -u +%Y-%m-%dT%H:%M:%SZ > "$temp_record"
mv -f "$temp_record" "$record"
echo "$record"
