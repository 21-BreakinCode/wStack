#!/usr/bin/env bash
# contract-verify-draft.sh <repo_dir> <task_dir> <contract_file> <task_id> <evidence_dir>
#   [--check-id <id>] [--local-only-repos <comma list>]
# Run the scripted checks on <task_dir>/contract.draft.yaml. Each check writes check-<name>.txt in
# <evidence_dir> with each command, its output, and its exit code. Prints PASS <name> or FAIL <name>.
#   contract-check     contract-check.sh, then --coverage: both exit 0 with unclaimed_count: 0
#   contract-validate  contract-validate.sh: exit 0
#   contract-refs      contract-refs.sh: exit 0
#   claim-numbers      every number in an item text appears in its cited lines (one `number:` line per miss)
#   edge-refs          every flow edge with a part at one end cites a ref in the folder of a file that the part
#                      cites (one `edge:` line per miss)
#   gotcha-words       every gotcha text has at most 25 words (one `words:` line per long gotcha)
#   undo-rehearsal     contract-deliver.sh rehearse: exit 0
# Before the checks, it writes <task_dir>/docs-archive.txt: the path of each `- <path>: archive` line under
# `## Vault docs` of <task_dir>/spec.md, so the rehearsal and Deliver use the same list.
# After the checks, it writes one line per check under `## Evidence` of <task_dir>/review.md, in place of its old line:
#   - [check:<id>] <name> → check-<name>.txt → pass|fail[ → local only]
# <id> is --check-id, or the id of the check `contract draft checks` in <task_dir>/state.json. With no state.json
# (an old task), the line has no tag. `→ local only` ends each line when repo-is-local-only.sh lists the `repo` of spec.md.
# Exit 0 all pass, 1 a check failed, 2 bad input.
set -euo pipefail

usage_line="usage: contract-verify-draft.sh <repo_dir> <task_dir> <contract_file> <task_id> <evidence_dir> [--check-id <id>] [--local-only-repos <comma list>]"
bad_input() { echo "contract-verify-draft.sh: $1" >&2; exit 2; }
[ $# -ge 5 ] && [ -n "$3" ] && [ -n "$4" ] && [ -n "$5" ] || { echo "$usage_line" >&2; exit 2; }
repo_dir="$1"; task_dir="$2"; contract_file="$3"; task_id="$4"; evidence_dir="$5"; shift 5
check_id=""; local_only_repos=""
while [ $# -gt 0 ]; do
  case "$1" in
    --check-id|--local-only-repos)
      [ $# -ge 2 ] || bad_input "$1 needs a value. $usage_line"
      if [ "$1" = --check-id ]; then check_id="$2"; else local_only_repos="$2"; fi
      shift 2 ;;
    *) bad_input "unknown argument: $1. $usage_line" ;;
  esac
done
scripts="${BASH_SOURCE[0]}"; scripts="${scripts%/*}"; [ "$scripts" != "${BASH_SOURCE[0]}" ] || scripts=.; scripts="$(cd "$scripts" && pwd)"
source "$scripts/lib/frontmatter.sh"
fail() { bad_input "$1"; }  # the refs library calls fail
source "$scripts/lib/contract-refs-read.sh"
draft_file="$task_dir/contract.draft.yaml"
spec_file="$task_dir/spec.md"
review_file="$task_dir/review.md"
state_file="$task_dir/state.json"
[ -d "$repo_dir" ] || bad_input "no repo folder: $repo_dir"
[ -f "$draft_file" ] || bad_input "no draft: $draft_file"
[ -f "$spec_file" ] || bad_input "no spec: $spec_file"
[ -f "$review_file" ] || bad_input "no review.md: $review_file. Copy it from templates/review.md first"
if [ -z "$check_id" ] && [ -f "$state_file" ]; then
  check_id="$(jq -r '[.checks[] | select(.name == "contract draft checks") | .id][0] // empty' "$state_file")" \
    || bad_input "cannot read $state_file"
  [ -n "$check_id" ] || bad_input "no check named \"contract draft checks\" in $state_file. Pass --check-id <id>"
fi
check_tag=""; [ -z "$check_id" ] || check_tag="[check:$check_id] "
local_suffix=""
if bash "$scripts/repo-is-local-only.sh" "$(fm_get "$spec_file" repo)" "$local_only_repos"; then local_suffix=" → local only"; fi
mkdir -p "$evidence_dir" || bad_input "cannot create $evidence_dir"
load_clone_mapping "$contract_file"  # for the cross-repo refs of the claim-numbers check, as contract-refs.sh finds them

awk '{ sub(/\r$/, "") } $0 == "## Vault docs" { inside = 1; next } /^## / { inside = 0 }
  inside && /^- .*: archive[ \t]*$/ { line = $0; sub(/^- /, "", line); sub(/: archive[ \t]*$/, "", line); gsub(/`/, "", line); print line }' \
  "$spec_file" >"$task_dir/docs-archive.txt" || bad_input "cannot write $task_dir/docs-archive.txt"

run_logged() {  # <evidence file> <command>...: append the command, its output, and its exit code; return the exit code
  local evidence_file="$1" command_rc=0
  shift
  { echo "\$ $*"; "$@" 2>&1 || command_rc=$?; echo "exit: $command_rc"; echo; } >>"$evidence_file"
  return "$command_rc"
}
evidence_lines=""; check_names=""
report() {  # <name> <passed 0|1>
  local result=pass
  if [ "$2" = 0 ]; then echo "PASS $1"; else echo "FAIL $1"; failed=1; result=fail; fi
  evidence_lines="$evidence_lines- $check_tag$1 → check-$1.txt → $result$local_suffix"$'\n'
  check_names="$check_names $1"
}

failed=0
check_file="$evidence_dir/check-contract-check.txt"; : >"$check_file"
check_rc=0
run_logged "$check_file" bash "$scripts/contract-check.sh" "$repo_dir" "$draft_file" --mapping-from "$contract_file" || check_rc=1
run_logged "$check_file" bash "$scripts/contract-check.sh" "$repo_dir" "$draft_file" --coverage --mapping-from "$contract_file" || check_rc=1
[ "$(grep -c '^unclaimed_count: 0$' "$check_file")" = 2 ] || check_rc=1
report contract-check "$check_rc"

single_check() {  # <name> <command>...: pass on exit 0
  local name="$1" check_rc=0
  shift
  : >"$evidence_dir/check-$name.txt"
  run_logged "$evidence_dir/check-$name.txt" "$@" || check_rc=1
  report "$name" "$check_rc"
}
draft_json() { yq -o=json '.' "$draft_file" || { echo "the draft is not valid YAML: $draft_file"; return 1; }; }
claim_numbers() {  # every number in an item text appears in its cited lines; an unreadable ref is left to contract-refs
  local json verified where text ref cited all_cited readable number misses=0 fields slug rest ref_commit clone
  json="$(draft_json)" || return 1
  verified="$(jq -r '.verified_commit // ""' <<<"$json")"
  while IFS=$'\t' read -r -a fields; do
    where="${fields[0]}"; text="${fields[1]}"
    grep -qE '[0-9]' <<<"$text" || continue  # expected: a text with no number has nothing to check
    all_cited=""; readable=1
    for ref in "${fields[@]:2}"; do
      if [[ "$ref" =~ $cross_form ]]; then
        slug="${ref%%@*}"; rest="${ref#*@}"; ref_commit="${rest%%:*}"; rest="${rest#*:}"
        clone="$(clone_for "$slug")"
        [ -n "$clone" ] && cited="$(cited_text "$clone" "$ref_commit" "${rest%:*}" "${rest##*:}")" || readable=0
      else
        cited="$(cited_text "$repo_dir" "$verified" "${ref%:*}" "${ref##*:}")" || readable=0
      fi
      all_cited="$all_cited$cited"$'\n'
    done
    [ "$readable" = 1 ] || continue
    for number in $(grep -oE '[0-9]+(\.[0-9]+)?' <<<"$text" | sort -u); do
      grep -qE "(^|[^0-9.])${number//./\\.}([^0-9]|$)" <<<"$all_cited" && continue
      echo "number: $where: $number is not in its cited lines"; misses=$((misses + 1))
    done
  done < <(jq -r '.sections // {} | to_entries[] | .key as $section | .value | objects | .items // [] | to_entries[]
    | select(.value | type == "object" and (.text | type) == "string" and (.refs | type) == "array" and (.refs | length) > 0)
    | ["sections.\($section).items[\(.key)]", (.value.text | gsub("\t"; " ")), (.value.refs[] | strings)] | join("\t")' <<<"$json")
  [ "$misses" = 0 ]
}
edge_refs() {  # every flow edge with a part at one end cites a ref in the folder of a file that such a part cites
  local json lines
  json="$(draft_json)" || return 1
  lines="$(jq -r '
    def ref_file: sub("^(?<slug>[^/@:]+/[^/@:]+)@[0-9a-fA-F]+:"; "\(.slug)//") | sub(":[^:]*$"; "");
    def folder: if index("/") then .[0:rindex("/")] else "" end;
    def in_folder($dir): if $dir == "" then (index("/") | not) else startswith($dir + "/") end;
    (.diagrams // {} | .flow // {}) as $flow
    | ([$flow.parts // [] | .[] | objects | {key: (.id | tostring), value: [.refs // [] | .[] | strings | ref_file | folder]}] | from_entries) as $part_folders
    | $flow.edges // [] | to_entries[] | .key as $index | .value | objects
    | select([.from, .to] | any(. as $end | $part_folders | has($end | tostring)))
    | ([.from, .to] | map($part_folders[. | tostring] // []) | add) as $folders
    | select([.refs // [] | .[] | strings | ref_file] | any(. as $file | $folders | any(. as $dir | $file | in_folder($dir))) | not)
    | "edge: diagrams.flow.edges[\($index)] (\(.from) -> \(.to)): no ref in the folder of a part at either end"' <<<"$json")" \
    || { echo "cannot read diagrams.flow of the draft"; return 1; }
  [ -z "$lines" ] || { printf '%s\n' "$lines"; return 1; }
}
gotcha_words() {  # each gotcha text has at most 25 words, the item limit that contract-validate.sh only warns about
  local json lines
  json="$(draft_json)" || return 1
  lines="$(jq -r '.sections.gotchas // {} | objects | .items // [] | to_entries[] | select(.value | type == "object")
    | ([.value.text // "" | strings | scan("\\S+")] | length) as $words | select($words > 25)
    | "words: sections.gotchas.items[\(.key)] has \($words) words, the limit is 25"' <<<"$json")" \
    || { echo "cannot read sections.gotchas of the draft"; return 1; }
  [ -z "$lines" ] || { printf '%s\n' "$lines"; return 1; }
}
single_check contract-validate bash "$scripts/contract-validate.sh" "$draft_file"
single_check contract-refs bash "$scripts/contract-refs.sh" "$repo_dir" "$draft_file" --mapping-from "$contract_file"
single_check claim-numbers claim_numbers
single_check edge-refs edge_refs
single_check gotcha-words gotcha_words
single_check undo-rehearsal bash "$scripts/contract-deliver.sh" rehearse "$task_dir" "$contract_file" "$task_id"

# Each check keeps one line: drop its old line, keep the other lines, and add the new lines at the end of ## Evidence.
review_temp="$review_file.tmp.$$"
NEW_LINES="$evidence_lines" awk -v names="$check_names" '
  BEGIN { split(names, list, " "); for (i in list) mine[list[i]] = 1 }
  function flush() { print ""; printf "%s", kept; printf "%s", ENVIRON["NEW_LINES"]; print ""; inside = 0; done = 1 }
  /^## / { if (inside) flush(); print; if ($0 == "## Evidence") { inside = 1; kept = "" }; next }
  inside { if ($0 ~ /^[ \t]*$/) next; line = $0; sub(/^- (\[check:[^]]*\] )?/, "", line); split(line, field, " → ")
           if (field[1] in mine) next; kept = kept $0 "\n"; next }
  { print }
  END { if (inside) flush(); if (!done) exit 3 }
' "$review_file" >"$review_temp" || { rm -f "$review_temp"; bad_input "review.md has no ## Evidence heading: $review_file"; }
mv "$review_temp" "$review_file"
exit "$failed"
