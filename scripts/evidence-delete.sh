#!/usr/bin/env bash
# Deletes every object under evidence/<task_id>/ with cf: list the prefix, then bulk-delete by key list (at most 1000 keys per call).
# Never uses bulk-delete --prefix, which starts a prefix-delete job.
# --repo and --local-only-repos: a repo in the list is skipped (exit 0). --pr <n> is required (exit 2 without it): exit 1 unless that pull request is MERGED.
set -euo pipefail

task_id="" bucket="" dry_run=0 repo="" local_only_repos="" pr_number=""
while [ $# -gt 0 ]; do
  case "$1" in
    --task-id) task_id="${2:-}"; shift 2 ;;
    --bucket) bucket="${2:-}"; shift 2 ;;
    --dry-run) dry_run=1; shift ;;
    --repo) repo="${2:-}"; shift 2 ;;
    --local-only-repos) local_only_repos="${2:-}"; shift 2 ;;
    --pr) pr_number="${2:-}"; shift 2 ;;
    *) echo "evidence-delete: unknown argument: $1" >&2; exit 1 ;;
  esac
done

lib_source_dir="${BASH_SOURCE[0]}"; lib_source_dir="${lib_source_dir%/*}"; [ "$lib_source_dir" != "${BASH_SOURCE[0]}" ] || lib_source_dir=.
source "$lib_source_dir/lib/task-dir.sh"
if ! task_id_ok "$task_id"; then
  echo "evidence-delete: invalid task id '$task_id' (expected YYYY-MM-DD-slug)" >&2
  exit 1
fi
[ -n "$bucket" ] || { echo "evidence-delete: --bucket is required" >&2; exit 1; }

script_dir="${BASH_SOURCE[0]}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
if bash "$script_dir/repo-is-local-only.sh" "$repo" "$local_only_repos"; then
  echo "skipped: repo $repo is in local_evidence_only_repos"
  exit 0
fi
[[ "$pr_number" =~ ^[0-9]+$ ]] || { echo "usage: evidence-delete.sh --task-id <id> --bucket <b> --pr <number> [--repo <r> --local-only-repos <list>] [--dry-run]" >&2; exit 2; }
if [ "$dry_run" = 0 ]; then
  pr_state="$(gh pr view "$pr_number" --json state -q .state)" || pr_state=""
  [ "$pr_state" = MERGED ] || { echo "evidence-delete: pull request $pr_number is '${pr_state:-unknown}', not MERGED" >&2; exit 1; }
fi

prefix="evidence/$task_id/"
if [ "$dry_run" = 1 ]; then
  printf 'cf r2 objects list --bucket-name %q --prefix %q --per-page 1000\n' "$bucket" "$prefix"
  printf 'cf r2 objects bulk-delete --bucket-name %q --body <JSON array of the listed keys, at most 1000> --force\n' "$bucket"
  exit 0
fi

# A listing page holds at most 1000 keys. Delete it and list again until the prefix is empty.
previous_listing="" deleted_count=0
for _round in $(seq 1 1000); do
  # One jq start prints the key count, a space, and the keys.
  listing="$(cf r2 objects list --bucket-name "$bucket" --prefix "$prefix" --per-page 1000 | jq -r --arg prefix "$prefix" 'if type == "array" then [.[].key | select(startswith($prefix))] | .[:1000] | "\(length) \(tojson)" else error("cf list output is not a JSON array") end')"
  keys_count="${listing%% *}" keys_json="${listing#* }"
  if [ "$keys_json" = "[]" ]; then
    if [ "$deleted_count" = 0 ]; then echo "nothing found under $prefix"; else echo "deleted $deleted_count objects under $prefix"; fi
    exit 0
  fi
  if [ "$keys_json" = "$previous_listing" ]; then
    echo "evidence-delete: the same keys are still listed after a delete under $prefix" >&2
    exit 1
  fi
  cf r2 objects bulk-delete --bucket-name "$bucket" --body "$keys_json" --force >/dev/null
  deleted_count=$((deleted_count + keys_count))
  previous_listing="$keys_json"
done
echo "evidence-delete: too many delete rounds under $prefix" >&2
exit 1
