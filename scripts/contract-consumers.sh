#!/usr/bin/env bash
# contract-consumers.sh --mapping-from <path> [--time-limit <seconds>] <host or route prefix>...
# Find the consumers of a service: run `git grep -F` for each given host and route prefix at origin/HEAD
# (HEAD when there is no origin/HEAD) of each local clone. This script does not fetch.
# The clones are the repo_path of each Service Mapping row and each clone at <workspace_root>/<repo> or
# <workspace_root>/<owner>/<repo>, from the initiation file found up from --mapping-from, as contract-refs.sh finds it.
# Each clone has its own time limit (default 30 seconds).
# Output: `hit: <clone>: <path>:<line>:<text>` for each match, `timeout: <clone>` for a clone past the time limit,
# `error: <clone>: <stderr>` for a failed search, then `clones: <n> searched, <n> timeout, <n> error`.
# Exit: 0 every clone searched, 1 a clone timed out or failed, so the list is not complete, 2 bad input.
set -euo pipefail
scripts="${BASH_SOURCE[0]}"; scripts="${scripts%/*}"; [ "$scripts" != "${BASH_SOURCE[0]}" ] || scripts=.; scripts="$(cd "$scripts" && pwd)"
fail() { echo "contract-consumers: $1" >&2; exit 2; }
source "$scripts/lib/contract-refs-read.sh"

usage="usage: contract-consumers.sh --mapping-from <path> [--time-limit <seconds>] <host or route prefix>..."
mapping_from=""; time_limit=30; patterns=()
while [ $# -gt 0 ]; do
  case "$1" in
    --mapping-from|--time-limit)
      [ $# -ge 2 ] && [ -n "$2" ] || fail "$1 needs a value. $usage"
      if [ "$1" = --mapping-from ]; then mapping_from="$2"; else time_limit="$2"; fi
      shift 2 ;;
    -*) fail "unknown option: $1. $usage" ;;
    *) patterns[${#patterns[@]}]="$1"; shift ;;
  esac
done
[ -n "$mapping_from" ] && [ ${#patterns[@]} -gt 0 ] || fail "$usage"
[[ "$time_limit" =~ ^[1-9][0-9]*$ ]] || fail "--time-limit must be a whole number of seconds: $time_limit"
command -v perl >/dev/null 2>&1 || fail "perl is required for the time limit but not installed"  # handled: fail names the tool
load_clone_mapping "$mapping_from"
[ -n "$mapping_rows$workspace_root" ] || fail "no initiation file with a Service Mapping or workspace_root above $mapping_from"

clone_list() {  # one clone path per line, each once
  local mapped_repo_path candidate
  while IFS='|' read -r _ mapped_repo_path _; do
    [ -n "$mapped_repo_path" ] && expand_home "$mapped_repo_path"
  done <<<"$mapping_rows"
  if [ -n "$workspace_root" ]; then
    for candidate in "$workspace_root"/*/.git "$workspace_root"/*/*/.git; do
      [ -e "$candidate" ] && echo "${candidate%/.git}"
    done
  fi
  return 0
}

grep_args=()
for pattern in "${patterns[@]}"; do grep_args[${#grep_args[@]}]=-e; grep_args[${#grep_args[@]}]="$pattern"; done
searched=0; timeouts=0; errors=0
err_file="$(mktemp)"; trap 'rm -f "$err_file"' EXIT
while IFS= read -r clone; do
  [ -n "$clone" ] || continue
  git -C "$clone" rev-parse --git-dir >/dev/null 2>&1 || continue  # expected: a mapped path that is not a clone has nothing to search
  tip="$(git -C "$clone" rev-parse --verify --quiet refs/remotes/origin/HEAD || git -C "$clone" rev-parse HEAD)"
  grep_rc=0
  # perl alarm is the time limit, because macOS has no timeout command. SIGALRM ends the search with exit 142.
  hits="$(perl -e 'alarm shift; exec @ARGV or die "exec: $!"' "$time_limit" \
    git -C "$clone" grep -n -I -F "${grep_args[@]}" "$tip" -- 2>"$err_file")" || grep_rc=$?
  case "$grep_rc" in
    0) searched=$((searched + 1))
       while IFS= read -r hit; do echo "hit: $clone: ${hit#"$tip":}"; done <<<"$hits" ;;
    1) searched=$((searched + 1)) ;;
    142) echo "timeout: $clone"; timeouts=$((timeouts + 1)) ;;
    *) echo "error: $clone: $(tr '\n' ' ' <"$err_file")"; errors=$((errors + 1)) ;;
  esac
done < <(clone_list | awk '!seen[$0]++')

echo "clones: $searched searched, $timeouts timeout, $errors error"
[ "$timeouts" = 0 ] && [ "$errors" = 0 ] || exit 1
