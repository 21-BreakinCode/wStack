#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
script="$repo_root/scripts/pr-attach.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"; mkdir -p "$HOME/.wstack"
export PATH="$repo_root/tests/fixtures/bin:$PATH"
export WSTACK_EVIDENCE_ROOT="$work_dir/evidence"
export FAKE_LOG="$work_dir/gh.log"
export WSTACK_CLOCK="1 12 0"  # day: a settings file in the folder that runs this test never queues the pull request
cd "$work_dir"
echo "body" > "$work_dir/body.md"
ffmpeg -loglevel error -f lavfi -i testsrc=duration=1:size=320x180:rate=1 -frames:v 1 "$work_dir/shot.png"
cwebp -quiet "$work_dir/shot.png" -o "$work_dir/shot.webp"
ffmpeg -loglevel error -f lavfi -i testsrc=duration=2:size=320x180:rate=10 -c:v libvpx "$work_dir/clip.webm"

run() { bash "$script" --task-id 2026-01-01-t1 --title "My PR" --body-file "$work_dir/body.md" --max-mb "${MAX_MB:-5}" "$@" "$work_dir/shot.webp" "$work_dir/clip.webm"; }
cp "$work_dir/shot.png" "$work_dir/issue#12.png"

: > "$FAKE_LOG"
out="$(run --base main)"
assert "jpg attached" 'grep -qE -- "--attach [^ ]+/gh/01-shot\.jpg" "$FAKE_LOG"'
assert "mp4 attached" 'grep -qE -- "--attach [^ ]+/gh/02-clip\.mp4" "$FAKE_LOG"'
assert "base passed" 'grep -q -- "--base main" "$FAKE_LOG"'
assert "gh copies exist" '[ -f "$WSTACK_EVIDENCE_ROOT/2026-01-01-t1/gh/01-shot.jpg" ] && [ -f "$WSTACK_EVIDENCE_ROOT/2026-01-01-t1/gh/02-clip.mp4" ]'
assert "pr url printed" '[[ "$out" == *"/pull/1"* ]]'

: > "$FAKE_LOG"
out="$(FAKE_REPO_URL=https://ghe.example.com/o/r run)"
assert "ghes skipped message" '[[ "$out" == *"attachments skipped: not github.com"* ]]'
assert "ghes no attach" '! grep -q -- "--attach" "$FAKE_LOG"'
assert "ghes still creates pr" 'grep -q "pr create" "$FAKE_LOG"'

: > "$FAKE_LOG"
FAKE_REPO_URL=https://ghe.example.com/o/r run --allow-ghes >/dev/null
assert "allow-ghes attaches" 'grep -q -- "--attach" "$FAKE_LOG"'

status=0
out="$(FAKE_PR_FAIL=1 run)" || status=$?
assert "upload failure exits 0" '[ "$status" -eq 0 ]'
assert "upload failure message" '[[ "$out" == *"attachment upload failed"* ]]'
assert "upload failure prints url" '[[ "$out" == *"/pull/1"* ]]'

: > "$FAKE_LOG"
out="$(MAX_MB=0.0001 run)"
assert "unfit file still creates pr" 'grep -q "pr create" "$FAKE_LOG"'
assert "unfit image and video are both skipped" '! grep -q -- "--attach" "$FAKE_LOG" && [[ "$out" == *"attachment upload failed: $work_dir/shot.webp"* && "$out" == *"attachment upload failed: $work_dir/clip.webm"* ]]'
assert "unfit file named" '[[ "$out" == *"attachment upload failed: $work_dir/clip.webm"* ]]'
assert "unfit reason printed" '[[ "$out" == *"/pull/1"* ]]'

: > "$FAKE_LOG"
bash "$script" --task-id 2026-01-01-t2 --title T --body-file "$work_dir/body.md" --max-mb 5 "$work_dir/issue#12.png" >/dev/null
attach_arg="$(grep -o -- '--attach [^ ]*' "$FAKE_LOG")"
assert "hash name attached" '[[ "$attach_arg" == *"issue_12.jpg" ]]'
assert "no hash in attach path" '[[ "$attach_arg" != *"#"* ]]'

status=0
err="$(FAKE_PR_FAIL=nourl run 2>&1 >/dev/null)" || status=$?
assert "no-url failure exits 3" '[ "$status" -eq 3 ]'
assert "no-url failure message" '[[ "$err" == *"pull request not created: fatal: branch not pushed"* ]]'

mkdir -p "$work_dir/c"
cp "$work_dir/shot.png" "$work_dir/c/a#1.png"
ffmpeg -loglevel error -f lavfi -i testsrc2=duration=1:size=320x180:rate=1 -frames:v 1 "$work_dir/c/a_1.png"
cwebp -quiet "$work_dir/shot.png" -o "$work_dir/c/a.webp"
cp "$work_dir/c/a_1.png" "$work_dir/c/a.png"
attach_paths() { grep -o -- '--attach [^ ]*' "$FAKE_LOG" | sed 's/--attach //'; }

: > "$FAKE_LOG"
bash "$script" --task-id 2026-01-01-t3 --title T --body-file "$work_dir/body.md" --max-mb 5 "$work_dir/c/a#1.png" "$work_dir/c/a_1.png" >/dev/null
first_copy="$(attach_paths | sed -n 1p)"; second_copy="$(attach_paths | sed -n 2p)"
assert "a#1 and a_1 copies have different paths" '[ -n "$first_copy" ] && [ "$first_copy" != "$second_copy" ]'
assert "a#1 and a_1 copies hold different bytes" '! cmp -s "$first_copy" "$second_copy"'

: > "$FAKE_LOG"
bash "$script" --task-id 2026-01-01-t4 --title T --body-file "$work_dir/body.md" --max-mb 5 "$work_dir/c/a.png" "$work_dir/c/a.webp" >/dev/null
first_copy="$(attach_paths | sed -n 1p)"; second_copy="$(attach_paths | sed -n 2p)"
assert "a.png and a.webp copies have different paths" '[ -n "$first_copy" ] && [ "$first_copy" != "$second_copy" ]'
assert "a.png and a.webp copies both exist" '[ -f "$first_copy" ] && [ -f "$second_copy" ]'

# I8: an input inside the gh/ output folder is rejected before the folder is deleted
own_gh_dir="$WSTACK_EVIDENCE_ROOT/2026-01-01-t5/gh"
mkdir -p "$own_gh_dir"; cp "$work_dir/shot.png" "$own_gh_dir/old copy.png"
: > "$FAKE_LOG"; status=0
err="$(bash "$script" --task-id 2026-01-01-t5 --title T --body-file "$work_dir/body.md" --max-mb 5 "$own_gh_dir/old copy.png" 2>&1 >/dev/null)" || status=$?
assert "gh/ input exits 1" '[ "$status" -eq 1 ]'
assert "gh/ input message names the top-level files" '[[ "$err" == *"inside the gh/ folder"* && "$err" == *"top-level"* ]]'
assert "gh/ input is kept and no pr is created" '[ -f "$own_gh_dir/old copy.png" ] && ! grep -q "pr create" "$FAKE_LOG"'

# local_evidence_only_repos: a listed repo gets a pull request with no attachment
: > "$FAKE_LOG"
out="$(run --repo o/r --local-only-repos "a/b,o/r")"
assert "listed repo: nothing attached" '! grep -q -- "--attach" "$FAKE_LOG"'
assert "listed repo: says why" '[[ "$out" == *"attachments skipped: repo o/r is in local_evidence_only_repos"* ]]'
assert "listed repo: pr still created" 'grep -q "pr create" "$FAKE_LOG"'
: > "$FAKE_LOG"
run --repo o/r --local-only-repos "x/y" >/dev/null
assert "unlisted repo: attaches" 'grep -q -- "--attach" "$FAKE_LOG"'
: > "$FAKE_LOG"
run --repo "" --local-only-repos "" >/dev/null
assert "no repo and empty list: attaches" 'grep -q -- "--attach" "$FAKE_LOG"'

deliver="$repo_root/skills/deliver-task/SKILL.md"
assert "deliver calls repo-is-local-only.sh to leave logs out of the body, with no prose check beside it" 'grep -qF "repo-is-local-only.sh\" \"<repo>\" \"<local_evidence_only_repos>\"\`. Exit 0 means the repository is listed: leave the text logs out of the body" "$deliver" && ! grep -qF "If the repository is in \`local_evidence_only_repos\`" "$deliver"'
assert "deliver calls pr-attach with --head and no gh pr list before it" 'grep -F "pr-attach.sh\" --task-id" "$deliver" | grep_all -F -- "--head <task branch>" && ! sed -n "/^### Pull request/,/^### Obsidian note/p" "$deliver" | grep_all -F "gh pr list"'
assert "deliver gates on review-check.sh --check-only" 'grep -qF "review-check.sh\" gate \"\$task_dir\" --check-only" "$deliver"'
assert "verify gates on review-check.sh and reviewer counts through it" 'grep -qF "review-check.sh\" gate \"\$task_dir\"" "$repo_root/skills/start-task/references/verify.md" && grep -qF "review-check.sh\" counts" "$repo_root/agents/reviewer.md" && grep -qF "redact-log.sh\" --check" "$repo_root/skills/capture-evidence/SKILL.md"'
assert "deliver relays the attachments skipped line" 'grep -qF "If the output says \`attachments skipped\`, say why in the report." "$deliver"'
assert "deliver passes the repo to pr-attach" 'grep -F "pr-attach.sh" "$deliver" | grep_all -F -- "--local-only-repos"'

for bad_id in "" ".." "a/b" "2026-01-01-a b" "../2026-01-01-x"; do
  mkdir -p "$WSTACK_EVIDENCE_ROOT/keep"; : > "$FAKE_LOG"
  status=0
  bash "$script" --task-id "$bad_id" --title T --body-file "$work_dir/body.md" --max-mb 5 "$work_dir/shot.webp" >/dev/null 2>&1 || status=$?
  expected=1
  assert "bad task id '$bad_id' exits $expected" '[ "$status" -eq "$expected" ]'
  assert "bad task id '$bad_id' runs no gh and keeps files" '[ ! -s "$FAKE_LOG" ] && [ -d "$WSTACK_EVIDENCE_ROOT/keep" ]'
done
# work_mode away with scope team: the pull request waits in the morning queue.
night_repo="$work_dir/night repo"; git init -q -b main "$night_repo"
printf 'away_window: 22:00-08:00\nscope: team\n' > "$night_repo/wStack.yaml"
: > "$FAKE_LOG"
queue_status=0
out="$(cd "$night_repo" && WSTACK_CLOCK="1 23 30" run)" || queue_status=$?
assert "queue: exit 4" '[ "$queue_status" -eq 4 ]'
assert "queue: queued line" '[ "$out" = "queued: away" ]'
assert "queue: no gh call" '[ ! -s "$FAKE_LOG" ]'
assert "queue: one queue entry, category pull request" '[ "$(jq -r "[.[] | select(.source == \"queue\" and .category == \"pull request\")] | length" "$HOME/.wstack/risk-contract.json")" = 1 ]'
bad_status=0
(cd "$night_repo" && WSTACK_CLOCK="1 23 30" bash "$script" --task-id bad --title T --body-file "$work_dir/body.md" --max-mb 5 >/dev/null 2>&1) || bad_status=$?
assert "queue: bad input still exits 1" '[ "$bad_status" -eq 1 ]'
rm -f "$HOME/.wstack/risk-contract.json"
: > "$FAKE_LOG"
printf 'away_window: 22:00-08:00\nscope: solo\n' > "$night_repo/wStack.yaml"
out="$(cd "$night_repo" && WSTACK_CLOCK="1 23 30" run)"
assert "away, scope solo: the pull request is made" 'grep -q "pr create" "$FAKE_LOG" && [[ "$out" == *"/pull/1"* ]]'
printf 'away_window: 22:00-08:00\nscope: team\n' > "$night_repo/wStack.yaml"

# --head: an open pull request on the branch is reused, and no second one is made
: > "$FAKE_LOG"
status=0
out="$(FAKE_PR_LIST='[{"number":7,"url":"https://github.com/o/r/pull/7"}]' run --head wstack/demo)" || status=$?
assert "head: open pr exits 0 and prints its url" '[ "$status" -eq 0 ] && [[ "$out" == *"https://github.com/o/r/pull/7"* ]]'
assert "head: lists open prs of that branch" 'grep -q "pr list --head wstack/demo --state open" "$FAKE_LOG"'
assert "head: no pr create and no attach" '! grep -q "pr create" "$FAKE_LOG" && ! grep -q -- "--attach" "$FAKE_LOG"'
: > "$FAKE_LOG"
out="$(run --head wstack/demo)"
assert "head: no open pr creates one" 'grep -q "pr create" "$FAKE_LOG" && [[ "$out" == *"/pull/1"* ]]'
: > "$FAKE_LOG"
queue_status=0
out="$(cd "$night_repo" && WSTACK_CLOCK="1 23 30" FAKE_PR_LIST='[{"number":7,"url":"https://github.com/o/r/pull/7"}]' run --head wstack/demo)" || queue_status=$?
assert "head: the queue still exits 4 and looks up nothing" '[ "$queue_status" -eq 4 ] && [ ! -s "$FAKE_LOG" ]'
rm -f "$HOME/.wstack/risk-contract.json"

finish
