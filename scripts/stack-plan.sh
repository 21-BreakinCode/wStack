#!/usr/bin/env bash
# Usage: stack-plan.sh --vault <vault> --tree <path> [--depth N] [--choose <app>=<tree path>]...
# Writes ~/.wstack/stacks/<id>/plan.json and prints the stack id as the last line. A line before it says which env
# repo tree the plan picked as the default (spec section 5).
# Exit 0 planned, 1 lint errors (printed), 2 bad call, 4 a choice is needed (choose lines printed).
set -euo pipefail

usage() {
  echo "usage: stack-plan.sh --vault <vault> --tree <path> [--depth N] [--choose <app>=<tree path>]..." >&2
  exit 2
}
fail() { echo "stack-plan: $1" >&2; exit 2; }

vault="" tree="" depth=1 choices=()
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || usage
  case "$1" in
    --vault) vault="$2" ;;
    --tree) tree="$2" ;;
    --depth) depth="$2" ;;
    --choose) choices+=("$2") ;;
    *) usage ;;
  esac
  shift 2
done
[ -n "$vault" ] && [ -n "$tree" ] || usage
[[ "$depth" =~ ^[0-9]+$ ]] || usage
[ -d "$vault/01Project" ] || fail "no folder $vault/01Project"
[ -d "$tree" ] || fail "no folder $tree"
command -v yq >/dev/null || fail "yq not found"

script_dir="${BASH_SOURCE[0]}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
export LIFEOS_ROOT="$vault"
tree_top="$(git -C "$tree" rev-parse --show-toplevel 2>/dev/null)" || fail "$tree is not in a mapped repository" # expected: not in a mapped repository is a normal outcome, fail names it
org="$(cd "$tree_top" && bash "$script_dir/handover/resolve-org.sh" 2>/dev/null)" || fail "$tree is not in a mapped repository" # expected: not in a mapped repository is a normal outcome, fail names it
org_dir="$vault/01Project/$org"
mapping="$(bash "$script_dir/handover/parse-mapping.sh" "$org_dir/handover_handler__initiation.md")"
[ -n "$mapping" ] || fail "no Service Mapping in $org_dir/handover_handler__initiation.md"
root="$(bash "$script_dir/handover/resolve-service.sh" "$tree_top" "$org" 2>/dev/null)" || fail "$tree is not in a mapped repository" # expected: not in a mapped repository is a normal outcome, fail names it

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
mkdir "$work_dir/contracts"
while IFS='|' read -r app repo_path lifeos_subpath; do
  [ -n "$app" ] || continue
  # Same expansion as resolve-service.sh.
  repo_path="${repo_path//\$HOME/$HOME}"
  repo_path="${repo_path//\$LifeOS/$vault}"
  printf '%s\t%s\t%s\n' "$app" "$repo_path" "$org_dir/$lifeos_subpath/stack" >> "$work_dir/mapping.tsv"
  contract="$org_dir/$lifeos_subpath/$app.contract.yaml"
  [ -f "$contract" ] || continue
  yq_error="$(yq -o=json "$contract" 2>&1 > "$work_dir/contracts/$app.json")" && continue
  rm -f "$work_dir/contracts/$app.json"
  # R13: the root needs its own contract. Any other unreadable contract only leaves the walk.
  [ "$app" != "${root%%|*}" ] || { echo "stack-plan: cannot read contract $contract: ${yq_error//$'\n'/ }"; exit 1; }
  echo "stack-plan: cannot read contract $contract: ${yq_error//$'\n'/ }" >&2
  echo "$contract" >> "$work_dir/unreadable_contracts.txt"
done <<< "$mapping"

python3 "$script_dir/stack/stack_plan.py" "$org" "${root%%|*}" "$tree_top" "$depth" "$work_dir" ${choices[@]+"${choices[@]}"}
