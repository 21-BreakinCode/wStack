#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
source "$repo_root/scripts/lib/frontmatter.sh"
script="$repo_root/scripts/list-open-tasks.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
unset HERDR_ENV  # never ask the live herdr session
vault="$work_dir/My Vault"; mkdir -p "$vault"
for entry in "b-two:executing" "a-one:delivered" "c-three:waiting-user" "d-four:paused"; do
  slug="${entry%%:*}"
  folder="$(bash "$repo_root/scripts/new-task-folder.sh" --vault "$vault" --tasks-dir T --slug "$slug" --date 2026-11-18 | tail -n 1)"
  fm_set "$folder/spec.md" status "${entry#*:}"
  fm_set "$folder/spec.md" workspace_cwd "/w/$slug"
done
mkdir -p "$vault/T/_archive/2026-W45/2026-11-01-old"
printf -- '---\ntask_id: 2026-11-01-old\nstatus: executing\n---\n' > "$vault/T/_archive/2026-W45/2026-11-01-old/spec.md"
out="$(bash "$script" --vault "$vault" --tasks-dir T)"
assert "an archived task is not listed" '! grep -q 2026-11-01-old <<<"$out"'
assert "three lines" '[ "$(wc -l <<<"$out" | tr -d " ")" = 3 ]'
assert "sorted, tsv" '[ "$(sed -n 1p <<<"$out")" = "$(printf "2026-11-18-b-two\texecuting\t/w/b-two\t%s" "$vault/T/2026-11-18-b-two")" ]'
second_line="$(sed -n 2p <<<"$out")"
assert "second line" '[ "${second_line%%$(printf "\t")*}" = 2026-11-18-c-three ]'
assert "paused task is listed as open" '[ "$(sed -n 3p <<<"$out" | cut -f1,2)" = "$(printf "2026-11-18-d-four\tpaused")" ]'
mkdir -p "$vault/T/2026-11-19-oldlayout"
printf -- '---\ntask_id: 2026-11-19-oldlayout\nstatus: executing\n---\n' > "$vault/T/2026-11-19-oldlayout/spec.md"
out2="$(bash "$script" --vault "$vault" --tasks-dir T)"
assert "both are listed" 'grep -q "^2026-11-18-b-two" <<<"$out2" && grep -q "^2026-11-19-oldlayout" <<<"$out2"'
assert "folder column is the task root, not work/" '[ "$(grep "^2026-11-18-b-two" <<<"$out2" | cut -f4)" = "$vault/T/2026-11-18-b-two" ] && [ "$(grep "^2026-11-19-oldlayout" <<<"$out2" | cut -f4)" = "$vault/T/2026-11-19-oldlayout" ]'
# One awk reads every spec.md, with the rules of fm_get: CRLF, a key below the closing ---, no front matter, an empty file.
edge="$work_dir/Edge"; mkdir -p "$edge/T/2026-12-01-crlf/work" "$edge/T/2026-12-02-below/work" "$edge/T/2026-12-03-none" "$edge/T/2026-12-04-empty/work"
printf -- '---\r\ntask_id: 2026-12-01-crlf\r\nstatus: delivered\r\n---\r\n' > "$edge/T/2026-12-01-crlf/work/spec.md"
printf -- '---\ntask_id: 2026-12-02-below\nstatus: executing\n---\nworkspace_cwd: /not/this\nstatus: delivered\n' > "$edge/T/2026-12-02-below/work/spec.md"
printf 'no front matter\nstatus: executing\n' > "$edge/T/2026-12-03-none/spec.md"
: > "$edge/T/2026-12-04-empty/work/spec.md"
edge_out="$(bash "$script" --vault "$edge" --tasks-dir T)"
expected_edge="$(printf '\t\t\t%s\n\t\t\t%s\n2026-12-02-below\texecuting\t\t%s' "$edge/T/2026-12-03-none" "$edge/T/2026-12-04-empty" "$edge/T/2026-12-02-below")"
assert "edge specs read as fm_get reads them" '[ "$edge_out" = "$expected_edge" ]'
finish
