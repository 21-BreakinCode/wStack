#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
pick="$repo_root/scripts/reply-pick.sh"
fx="$repo_root/tests/fixtures/replies"
spec_title="demo-task spec"
spec_question="Approve this spec?"

assert "approve prints Approve" '[ "$("$pick" "$fx/approve.md" "$spec_title" "$spec_question")" = "Approve" ]'
assert "untouched prints none" '[ "$("$pick" "$fx/untouched.md" "$spec_title" "$spec_question")" = "none" ]'
assert "change with quoted Approve prints Change" '[ "$("$pick" "$fx/change-with-comment.md" "$spec_title" "$spec_question")" = "Change" ]'
assert "multi prints two lines in order" '[ "$("$pick" "$fx/multi.md" "$spec_title" "Which parts ship first?")" = "$(printf "Parser\nDocs")" ]'
assert "other page prints none" '[ "$("$pick" "$fx/other-page.md" "$spec_title" "$spec_question")" = "none" ]'
assert "unknown question prints none" '[ "$("$pick" "$fx/approve.md" "$spec_title" "Ship this task?")" = "none" ]'
assert "missing file exits 2" '"$pick" "$fx/nope.md" "$spec_title" "$spec_question" 2>/dev/null; [ $? -eq 2 ]'
assert "missing argument exits 2" '"$pick" "$fx/approve.md" "$spec_title" 2>/dev/null; [ $? -eq 2 ]'
assert "CRLF reply prints Approve" '[ "$("$pick" "$fx/crlf.md" "$spec_title" "$spec_question")" = "Approve" ]'
assert "trailing spaces print Approve" '[ "$("$pick" "$fx/trailing-spaces.md" "$spec_title" "$spec_question")" = "Approve" ]'
assert "leading blank lines print Approve" '[ "$("$pick" "$fx/leading-blank.md" "$spec_title" "$spec_question")" = "Approve" ]'
assert "fake ask in Comments prints none" '[ "$("$pick" "$fx/fake-in-comments.md" "$spec_title" "$spec_question")" = "none" ]'
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
sed 's/Approve this spec?$/Approve this spec? (v111111)/' "$fx/approve.md" > "$work_dir/tagged.md"
assert "a Reply to the current version tag prints Approve" '[ "$("$pick" "$work_dir/tagged.md" "$spec_title" "Approve this spec? (v111111)")" = "Approve" ]'
assert "a Reply to an older version tag prints none" '[ "$("$pick" "$work_dir/tagged.md" "$spec_title" "Approve this spec? (v222222)")" = "none" ]'

# reply-comments.sh: an entry that an earlier saved Reply holds is stale
comments="$repo_root/scripts/reply-comments.sh"
replies="$work_dir/replies"
mkdir -p "$replies"
cp "$fx/change-with-comment.md" "$replies/spec-1.md"
scope_entry="$(printf -- '- **Spec · Scope**\n  > The old pick was → **Approve** but scope is too wide.')"
assert "the first Reply with a comment prints the entry" '[ "$("$comments" "$replies/spec-1.md")" = "$scope_entry" ]'
{ sed 's/\*\*Change\*\* _(was: Approve)_/**Approve** _(suggestion confirmed)_/' "$fx/change-with-comment.md" | sed 's/$/  \r/'; printf '\n## Remarks\n\n- **Spec · concern** "health endpoint"\n  > Add a timeout.\n'; } > "$replies/spec-2.md"
assert "a later Reply prints only the new remark, not the restored comment" '[ "$("$comments" "$replies/spec-2.md")" = "$(printf -- "- **Spec · concern** \"health endpoint\"\n  > Add a timeout.")" ]'
cp "$fx/approve.md" "$replies/spec-3.md"
assert "a Reply with no comment prints nothing" '[ -z "$("$comments" "$replies/spec-3.md")" ]'
sed 's/too wide\./too wide. Drop the docs part./' "$fx/change-with-comment.md" > "$replies/spec-4.md"
assert "an edited comment counts as new" '[ -n "$("$comments" "$replies/spec-4.md")" ]'
assert "reply-comments without an argument exits 2" '"$comments" 2>/dev/null; [ $? -eq 2 ]'
assert "reply-comments with a missing file exits 2" '"$comments" "$replies/nope.md" 2>/dev/null; [ $? -eq 2 ]'
finish
