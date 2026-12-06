#!/usr/bin/env bash
# contract-ref-shift.sh <repo_dir|owner/repo> <contract.yaml> <old_commit> <new_commit>
#   [--mapping-from <path>] [--write <draft.yaml>] [--patch <contract.patch.yaml>] [--auto-same-lines]
# List the refs of the contract whose file changed.
# Reads the same refs as contract-refs.sh: all sections, planned, and diagrams.
# The first argument is the repository folder, or `owner/repo`, which resolves to its local clone as a cross-repo ref does.
# A local ref is compared between <old_commit> and <new_commit> in repo_dir.
# A cross-repo ref `<owner>/<repo>@<commit>:path:lines` is compared between its commit and the tip of the local clone,
# which is found as contract-refs.sh finds it, with the same --mapping-from. Without --mapping-from, the grandparent of
# the repository folder is also tried as the workspace root, so a clone at <root>/<owner>/<repo> resolves.
# The tip is origin/HEAD, which a fetch moves, or HEAD when the clone has no origin/HEAD. This script does not fetch.
# --auto-same-lines: a ref whose file changed but whose cited lines keep the same text counts as unchanged (local)
# or shifts (cross-repo).
# --write <draft.yaml> and --patch <contract.patch.yaml>: write each shift's new ref in place of the old ref in that file.
# Output: `changed: <ref>` when the file changed, `shift: <ref> -> <owner>/<repo>@<tip>:path:lines` when a
# cross-repo ref can move, `unchecked: <ref>: <reason>`, then a `refs:` count line, then a `wrote:` line per file.
# Exit: 0 done, 2 error.
set -euo pipefail
plugin_root="${BASH_SOURCE[0]}"; plugin_root="${plugin_root%/*}"; [ "$plugin_root" != "${BASH_SOURCE[0]}" ] || plugin_root=.; plugin_root="$(cd "$plugin_root/.." && pwd)"
source "$plugin_root/scripts/lib/contract-refs-read.sh"

fail() { echo "contract-ref-shift: $1" >&2; exit 2; }
usage="usage: contract-ref-shift.sh <repo_dir|owner/repo> <contract.yaml> <old_commit> <new_commit> [--mapping-from <path>] [--write <draft.yaml>] [--patch <contract.patch.yaml>] [--auto-same-lines]"
[ $# -ge 4 ] && [ -n "$1" ] && [ -n "$2" ] && [ -n "$3" ] && [ -n "$4" ] || fail "$usage"
repo_arg="$1"; contract_file="$2"; old_commit="$3"; new_commit="$4"; shift 4
mapping_from=""; write_file=""; patch_file=""; auto_same_lines=0
while [ $# -gt 0 ]; do
  case "$1" in
    --mapping-from|--write|--patch)
      [ $# -ge 2 ] && [ -n "$2" ] || fail "$1 needs a path. $usage"
      case "$1" in --mapping-from) mapping_from="$2" ;; --write) write_file="$2" ;; --patch) patch_file="$2" ;; esac
      shift 2 ;;
    --auto-same-lines) auto_same_lines=1; shift ;;
    *) fail "unknown argument: $1. $usage" ;;
  esac
done
command -v jq >/dev/null 2>&1 || fail "jq is required but not installed"  # handled: fail names the tool
command -v yq >/dev/null 2>&1 || fail "yq is required but not installed"  # handled: fail names the tool
[ -f "$contract_file" ] || fail "no contract file: $contract_file"
for target in "$write_file" "$patch_file"; do
  [ -z "$target" ] || [ -f "$target" ] || fail "no file to write: $target"
done
load_clone_mapping "${mapping_from:-$contract_file}"
repo_dir="$repo_arg"
if [ ! -d "$repo_dir" ] && [[ "$repo_arg" =~ ^[^/@:]+/[^/@:]+$ ]]; then
  repo_dir="$(clone_for "$repo_arg")"
  [ -n "$repo_dir" ] || fail "no local clone of $repo_arg. Pass the repository folder, or --mapping-from a contract path in its org folder"
fi
git -C "$repo_dir" rev-parse --git-dir >/dev/null 2>&1 || fail "not a git repository: $repo_dir"  # handled: fail names the folder
if [ -z "$mapping_from" ]; then
  fallback_root="$(dirname "$(dirname "$(git -C "$repo_dir" rev-parse --show-toplevel)")")"
fi
for commit in "$old_commit" "$new_commit"; do
  git -C "$repo_dir" cat-file -e "$commit^{commit}" 2>/dev/null || fail "unknown commit: $commit"  # expected: an unknown commit is the handled outcome
done
contract_json="$(yq -o=json '.' "$contract_file")" || fail "contract is not valid YAML: $contract_file"

# A badly shaped contract stops here with each broken part named, so no ref is skipped in silence.
shape_errors="$(python3 "$plugin_root/scripts/contract_shape.py" <<<"$contract_json")" \
  || fail "the contract has shape errors. Run contract-validate.sh on it, and fix each error:
$shape_errors"
changed_files="$(git -C "$repo_dir" -c core.quotepath=off diff --name-only --no-renames "$old_commit" "$new_commit")"

cited_text() {  # <git dir> <commit> <path> <lines>: print the cited lines; fails when the file is missing at <commit>
  local sed_script="" part
  for part in ${4//,/ }; do sed_script="$sed_script${part/-/,}p;"; done
  git -C "$1" show "$2:$3" 2>/dev/null | sed -n "$sed_script"  # handled: a missing file fails the pipe, so the ref stays changed
}
same_lines() {  # <git dir> <from commit> <to commit> <path:lines>: true when --auto-same-lines is on and the cited text is the same
  local old_text new_text
  [ "$auto_same_lines" = 1 ] || return 1
  old_text="$(cited_text "$1" "$2" "${4%:*}" "${4##*:}")" || return 1
  new_text="$(cited_text "$1" "$3" "${4%:*}" "${4##*:}")" || return 1
  [ -n "$old_text" ] && [ "$old_text" = "$new_text" ]
}

changed=0; shifted=0; unchanged=0; unchecked=0; shift_pairs=""
while IFS= read -r ref; do
  [ -n "$ref" ] || continue
  if [[ "$ref" =~ $cross_form ]]; then
    slug="${ref%%@*}"; rest="${ref#*@}"; ref_commit="${rest%%:*}"; rest="${rest#*:}"
    clone="$(clone_for "$slug")"
    if [ -z "$clone" ]; then echo "unchecked: $ref: no local clone of $slug"; unchecked=$((unchecked + 1)); continue; fi
    if ! full_commit="$(git -C "$clone" rev-parse --verify -q "$ref_commit^{commit}")"; then
      echo "unchecked: $ref: unknown commit"; unchecked=$((unchecked + 1)); continue
    fi
    clone_tip="$(git -C "$clone" rev-parse --verify --quiet refs/remotes/origin/HEAD || git -C "$clone" rev-parse HEAD)"
    if [ "$full_commit" = "$clone_tip" ]; then
      unchanged=$((unchanged + 1))
    elif git -C "$clone" --literal-pathspecs diff --quiet "$full_commit" "$clone_tip" -- "${rest%:*}" \
      || same_lines "$clone" "$full_commit" "$clone_tip" "$rest"; then
      echo "shift: $ref -> $slug@$clone_tip:$rest"; shifted=$((shifted + 1))
      shift_pairs="$shift_pairs$ref"$'\t'"$slug@$clone_tip:$rest"$'\n'
    else
      echo "changed: $ref"; changed=$((changed + 1))
    fi
  elif grep -qxF -- "${ref%:*}" <<<"$changed_files" && ! same_lines "$repo_dir" "$old_commit" "$new_commit" "$ref"; then
    echo "changed: $ref"; changed=$((changed + 1))
  else
    unchanged=$((unchanged + 1))
  fi
done < <(contract_ref_lines "$contract_json")

echo "refs: $changed changed, $shifted shifted, $unchanged unchanged, $unchecked unchecked"
for target in "$write_file" "$patch_file"; do
  [ -n "$target" ] || continue
  while IFS=$'\t' read -r old_ref new_ref; do
    [ -n "$old_ref" ] || continue
    OLD_REF="$old_ref" NEW_REF="$new_ref" yq -i '(.. | select(tag == "!!str" and . == strenv(OLD_REF))) |= strenv(NEW_REF)' "$target" \
      || fail "cannot write the shifts into $target"
  done <<<"$shift_pairs"
  echo "wrote: $shifted shifts to $target"
done
