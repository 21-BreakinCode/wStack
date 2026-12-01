#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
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
finish
