#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
upload="$repo_root/scripts/evidence-upload.sh"
delete="$repo_root/scripts/evidence-delete.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"; mkdir -p "$HOME/.wstack"
export PATH="$repo_root/tests/fixtures/bin:$PATH"
export FAKE_LOG="$work_dir/cf.log"
export FAKE_PR_STATE=MERGED
task_id="2000-01-02-demo"
evidence_dir="$work_dir/my evidence"
mkdir "$evidence_dir"
echo a > "$evidence_dir/a.webp"; echo b > "$evidence_dir/b.mp4"; echo c > "$evidence_dir/with space.txt"

fresh_log() { rm -f "$FAKE_LOG" "$FAKE_LOG.listed"; : > "$FAKE_LOG"; }
up() { bash "$upload" --task-id "$task_id" --dir "$evidence_dir" --bucket bkt --domain ev.example.com --repo o/r --local-only-repos "x/y" "$@"; }

fresh_log
out="$(up)"
assert "put a.webp key" 'grep -q "^cf r2 objects put evidence/$task_id/a.webp --bucket-name bkt --file $evidence_dir/a.webp --content-type" "$FAKE_LOG"'
assert "put b.mp4 key" 'grep -q "^cf r2 objects put evidence/$task_id/b.mp4 " "$FAKE_LOG"'
assert "put file name with space" 'grep -q "^cf r2 objects put evidence/$task_id/with space.txt " "$FAKE_LOG"'
assert "three put calls" '[ "$(grep -c "^cf r2 objects put" "$FAKE_LOG")" = 3 ]'
assert "url a" '[[ "$out" == *"https://ev.example.com/evidence/$task_id/a.webp"* ]]'
assert "url b" '[[ "$out" == *"https://ev.example.com/evidence/$task_id/b.mp4"* ]]'
assert "url space is encoded" '[[ "$out" == *"/with%20space.txt"* ]]'
assert "no presigned url" '[[ "$out" != *"X-Amz"* && "$out" != *"presign"* ]]'

fresh_log
out="$(up --dry-run)"
assert "upload dry-run logs no call" '[ ! -s "$FAKE_LOG" ]'
assert "upload dry-run prints cf command" '[[ "$out" == *"cf r2 objects put evidence/$task_id/a.webp"* ]]'

fresh_log
touch "$HOME/.wstack/quiet"
quiet_status=0
out="$(up)" || quiet_status=$?
assert "quiet: exit 0" '[ "$quiet_status" = 0 ]'
assert "quiet: no cf call" '[ ! -s "$FAKE_LOG" ]'
assert "quiet: local only line" '[[ "$out" == *"local only: $evidence_dir"* ]]'
assert "quiet: says nothing was uploaded" '[[ "$out" == *"quiet mode: nothing was uploaded."* ]]'
assert "quiet: one quiet entry, category r2 upload" '[ "$(jq -r "[.[] | select(.source == \"quiet\" and .category == \"r2 upload\")] | length" "$HOME/.wstack/risk-contract.json")" = 1 ]'
bad_status=0
bash "$upload" --task-id bad --dir "$evidence_dir" >/dev/null 2>&1 || bad_status=$?
assert "quiet: bad input still exits 1" '[ "$bad_status" = 1 ]'
rm -f "$HOME/.wstack/quiet" "$HOME/.wstack/risk-contract.json"

fresh_log
out="$(bash "$upload" --task-id "$task_id" --dir "$evidence_dir" --bucket "" --domain ev.example.com --repo o/r --local-only-repos "")"
assert "empty bucket: local only" '[[ "$out" == *"local only: $evidence_dir"* ]]'
assert "empty bucket: no cf call" '[ ! -s "$FAKE_LOG" ]'

fresh_log
out="$(bash "$upload" --task-id "$task_id" --dir "$evidence_dir" --bucket bkt --domain ev.example.com --repo o/r --local-only-repos "a/b,o/r")"
assert "listed repo: local only" '[[ "$out" == *"local only: $evidence_dir"* ]]'
assert "listed repo: no cf call" '[ ! -s "$FAKE_LOG" ]'

fresh_log
out="$(bash "$upload" --task-id "$task_id" --dir "$evidence_dir" --bucket bkt --domain "" --repo o/r --local-only-repos "")"
assert "empty domain: local only" '[[ "$out" == *"local only: $evidence_dir"* ]]'
assert "empty domain: names evidence_domain" '[[ "$out" == *"evidence_domain"* ]]'
assert "empty domain: no cf call" '[ ! -s "$FAKE_LOG" ]'

# I7: a task with no repository and an empty local-only list still uploads
fresh_log
out="$(bash "$upload" --task-id "$task_id" --dir "$evidence_dir" --bucket bkt --domain ev.example.com --repo "" --local-only-repos "")"
assert "no repo: uploads every file" '[ "$(grep -c "^cf r2 objects put" "$FAKE_LOG")" = 3 ]'
assert "no repo: prints urls, not local only" '[[ "$out" == *"https://ev.example.com/evidence/$task_id/a.webp"* && "$out" != *"local only"* ]]'

# plain text evidence is redacted before upload
fresh_log
secret_dir="$work_dir/secret evidence"; mkdir "$secret_dir"
printf 'run ok\nAuthorization: Bearer sk-live-777\n{"accessToken":"sk-live-888"}\n' > "$secret_dir/out.txt"
bash "$upload" --task-id "$task_id" --dir "$secret_dir" --bucket bkt --domain ev.example.com --repo o/r --local-only-repos "" >/dev/null
assert "text evidence: token redacted" '! grep -q "sk-live" "$secret_dir/out.txt"'
assert "text evidence: other lines kept" 'grep -q "^run ok$" "$secret_dir/out.txt"'
assert "text evidence: still uploaded" 'grep -q "^cf r2 objects put evidence/$task_id/out.txt " "$FAKE_LOG"'

# invalid UTF-8 in one text file does not stop the upload
fresh_log
bad_dir="$work_dir/bad bytes"; mkdir "$bad_dir"
printf 'caf\xe9 api_key=sk-bad-5\n' > "$bad_dir/cut.txt"
echo ok > "$bad_dir/z.txt"
bad_status=0
bash "$upload" --task-id "$task_id" --dir "$bad_dir" --bucket bkt --domain ev.example.com --repo o/r --local-only-repos "" >/dev/null || bad_status=$?
assert "invalid UTF-8: upload exits 0" '[ "$bad_status" -eq 0 ]'
assert "invalid UTF-8: secret redacted" '! LC_ALL=C grep -q "sk-bad" "$bad_dir/cut.txt"'
assert "invalid UTF-8: both files uploaded" '[ "$(grep -c "^cf r2 objects put" "$FAKE_LOG")" = 2 ]'

# R151: the stack bundle uploads one folder deep, under evidence/<task_id>/stack/
fresh_log
bundle_parent="$work_dir/stack evidence"; mkdir -p "$bundle_parent/stack/logs"
echo top > "$bundle_parent/top.txt"
echo '<p>report</p>' > "$bundle_parent/stack/report.html"
printf 'Authorization: Bearer sk-live-999\n' > "$bundle_parent/stack/my report.md"
echo log > "$bundle_parent/stack/logs/worker-a.log"
out="$(bash "$upload" --task-id "$task_id" --dir "$bundle_parent" --bucket bkt --domain ev.example.com --repo o/r --local-only-repos "")"
assert "R151: a bundle file uploads under evidence/<task_id>/stack/" 'grep -q "^cf r2 objects put evidence/$task_id/stack/report.html --bucket-name bkt --file $bundle_parent/stack/report.html " "$FAKE_LOG"'
assert "R151: its URL keeps the slash and encodes the name" '[[ "$out" == *"https://ev.example.com/evidence/$task_id/stack/report.html"* && "$out" == *"/evidence/$task_id/stack/my%20report.md"* ]]'
assert "R151: top-level files still upload, and a deeper folder stays local" '[ "$(grep -c "^cf r2 objects put" "$FAKE_LOG")" = 3 ] && grep -q "^cf r2 objects put evidence/$task_id/top.txt " "$FAKE_LOG" && ! grep -q "logs/" "$FAKE_LOG"'
assert "R151: a bundle text file is redacted before the upload" '! grep -q "sk-live" "$bundle_parent/stack/my report.md"'

# R25(a): bad task ids stop before any cf call
for bad_id in "" ".." "2000-01-02-a/b" "2000-01-02-a b" "../x" "2000-01-02-Demo" "demo"; do
  fresh_log
  assert "upload rejects id '$bad_id'" '! bash "$upload" --task-id "$bad_id" --dir "$evidence_dir" --bucket bkt --domain d --repo o/r --local-only-repos "" >/dev/null 2>&1'
  assert "delete rejects id '$bad_id'" '! bash "$delete" --pr 5 --task-id "$bad_id" --bucket bkt >/dev/null 2>&1'
  assert "bad id '$bad_id' logs no cf call" '[ ! -s "$FAKE_LOG" ]'
done

# delete: list the prefix, then bulk-delete by key list
fresh_log
FAKE_CF_LIST="[{\"key\":\"evidence/$task_id/a.webp\"},{\"key\":\"evidence/$task_id/b.mp4\"},{\"key\":\"evidence/other/x\"}]" \
  bash "$delete" --pr 5 --task-id "$task_id" --bucket bkt > "$work_dir/delete.out"
assert "delete lists the prefix" 'grep -q "^cf r2 objects list --bucket-name bkt --prefix evidence/$task_id/ " "$FAKE_LOG"'
assert "delete sends a key list" 'grep -q "^cf r2 objects bulk-delete --bucket-name bkt --body \[\"evidence/$task_id/a.webp\",\"evidence/$task_id/b.mp4\"\] --force$" "$FAKE_LOG"'
assert "delete skips keys outside the prefix" '! grep -q "evidence/other" <(grep bulk-delete "$FAKE_LOG")'
assert "delete never uses --prefix on bulk-delete" '! grep "bulk-delete" "$FAKE_LOG" | grep_all -- "--prefix"'
assert "delete never makes a job" '! grep -q "jobs" "$FAKE_LOG"'

fresh_log
out="$(bash "$delete" --pr 5 --task-id "$task_id" --bucket bkt)"
assert "empty listing: says nothing found" '[[ "$out" == *"nothing found"* ]]'
assert "empty listing: no bulk-delete" '! grep -q "bulk-delete" "$FAKE_LOG"'

fresh_log
bash "$delete" --pr 5 --task-id "$task_id" --bucket bkt --dry-run >/dev/null
assert "delete dry-run logs no call" '[ ! -s "$FAKE_LOG" ]'

# delete safety branches
one_key_listing="[{\"key\":\"evidence/$task_id/a.webp\"}]"
fresh_log
assert "delete fails when bulk-delete fails" '! FAKE_CF_LIST="$one_key_listing" FAKE_CF_BULK_FAIL=1 bash "$delete" --pr 5 --task-id "$task_id" --bucket bkt >/dev/null 2>&1'

fresh_log
assert "delete exits 1 when the same keys stay listed" '! FAKE_CF_LIST="$one_key_listing" FAKE_CF_LIST_EVERY_TIME=1 bash "$delete" --pr 5 --task-id "$task_id" --bucket bkt >/dev/null 2>&1'
assert "same-keys case stops after one bulk-delete" '[ "$(grep -c "bulk-delete" "$FAKE_LOG")" = 1 ]'

fresh_log
assert "delete exits 1 when list output is not an array" '! FAKE_CF_LIST="{\"error\":1}" bash "$delete" --pr 5 --task-id "$task_id" --bucket bkt >/dev/null 2>&1'
assert "non-array list: no bulk-delete" '! grep -q "bulk-delete" "$FAKE_LOG"'

fresh_log
page_one="$(jq -nc --arg p "evidence/$task_id/" '[range(1500) | {key: ($p + "f\(.).txt")}]')"
page_two="$(jq -nc --arg p "evidence/$task_id/" '[range(1000; 1500) | {key: ($p + "f\(.).txt")}]')"
multi_out="$(FAKE_CF_LISTS="$page_one"$'\n'"$page_two" bash "$delete" --pr 5 --task-id "$task_id" --bucket bkt)"
assert "multi-round: two bulk-deletes" '[ "$(grep -c "bulk-delete" "$FAKE_LOG")" = 2 ]'
assert "multi-round: every body holds at most 1000 keys" '[ "$(grep "bulk-delete" "$FAKE_LOG" | sed "s/.*--body \(.*\) --force$/\1/" | jq -s "map(length) | max")" = 1000 ]'
assert "multi-round: first body is 1000 keys, second is 500" '[ "$(grep "bulk-delete" "$FAKE_LOG" | sed "s/.*--body \(.*\) --force$/\1/" | jq -sc "map(length)")" = "[1000,500]" ]'
assert "multi-round: reports 1500 deleted" '[[ "$multi_out" == *"deleted 1500 objects"* ]]'

fresh_log
many_listings="$(jq -nr --arg p "evidence/$task_id/" 'range(1001) | [{key: ($p + "f\(.).txt")}] | tojson')"
cap_status=0
cap_out="$(FAKE_CF_LISTS="$many_listings" bash "$delete" --pr 5 --task-id "$task_id" --bucket bkt 2>&1)" || cap_status=$?
assert "round cap: exit 1" '[ "$cap_status" = 1 ]'
assert "round cap: says too many delete rounds" '[[ "$cap_out" == *"too many delete rounds"* ]]'
assert "round cap: exactly 1000 bulk-deletes" '[ "$(grep -c "bulk-delete" "$FAKE_LOG")" = 1000 ]'


# delete: --repo, --local-only-repos, --pr
fresh_log
out="$(FAKE_CF_LIST="$one_key_listing" bash "$delete" --task-id "$task_id" --bucket bkt --repo o/r --local-only-repos "a/b,o/r" --pr 5)"
assert "delete: a local-only repo is skipped, no cf and no gh call" '[ "$(grep -c "^cf " "$FAKE_LOG")" = 0 ] && ! grep -q "^gh " "$FAKE_LOG" && [[ "$out" == *"skipped"* ]]'

fresh_log
status=0
err="$(FAKE_PR_STATE=OPEN FAKE_CF_LIST="$one_key_listing" bash "$delete" --task-id "$task_id" --bucket bkt --repo o/r --local-only-repos "x/y" --pr 5 2>&1 >/dev/null)" || status=$?
assert "delete: an OPEN pull request is refused with exit 1, no cf call" '[ "$status" = 1 ] && [[ "$err" == *"OPEN"* ]] && ! grep -q "^cf " "$FAKE_LOG"'
for refused_state in CLOSED ""; do
  fresh_log
  status=0
  FAKE_PR_STATE="$refused_state" FAKE_CF_LIST="$one_key_listing" bash "$delete" --task-id "$task_id" --bucket bkt --repo o/r --local-only-repos "" --pr 5 >/dev/null 2>&1 || status=$?
  assert "delete: pull request state '$refused_state' is refused" '[ "$status" = 1 ] && ! grep -q "^cf r2 objects bulk-delete" "$FAKE_LOG"'
done

fresh_log
FAKE_PR_STATE=MERGED FAKE_CF_LIST="$one_key_listing" bash "$delete" --task-id "$task_id" --bucket bkt --repo o/r --local-only-repos "x/y" --pr 5 >/dev/null
assert "delete: a MERGED pull request deletes, after asking gh for that number" 'grep -q "^gh pr view 5 " "$FAKE_LOG" && grep -q "^cf r2 objects bulk-delete" "$FAKE_LOG"'

status=0
bash "$delete" --task-id "$task_id" --bucket bkt --pr abc >/dev/null 2>&1 || status=$?
assert "delete: a non-numeric --pr exits 2" '[ "$status" = 2 ]'

fresh_log
status=0
FAKE_CF_LIST="$one_key_listing" bash "$delete" --task-id "$task_id" --bucket bkt --repo o/r --local-only-repos "x/y" >/dev/null 2>&1 || status=$?
assert "delete: a call without --pr exits 2 and deletes nothing" '[ "$status" = 2 ] && ! grep -q "^cf " "$FAKE_LOG"'

finish
