#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
source "$repo_root/tests/lib/guard_fixture.sh"

# The kill switch: ~/.wstack/guard-off lets every step through, except a visible step in the morning queue.
touch "$HOME/.wstack/guard-off"
check pass 'gh pr merge 1'
check pass 'git push origin main'
assert "kill switch: Write into confirmed/: pass" '[ "$(decide_in "$feature_repo" Write "" "$HOME/.wstack/stacks/x/confirmed/tree-1")" = "pass" ]'
rm "$HOME/.wstack/guard-off"

# Night with audience team: a step that other people can see is denied and saved in the morning queue.
# A git -C folder counts as the target, so the quoted folders below sit inside the hook cwd's repository.
mkdir -p "$feature_repo/a b"
set_mode night team
for cmd in 'git push' 'git push origin wstack/x' 'git -C . push -u origin wstack/x' 'echo ok && git push' \
  'gh pr create --title x --body y' 'gh pr comment 1 --body x' 'gh pr review 1 --approve' 'gh pr edit 1 --title x' \
  'gh pr merge 1' 'gh pr close 1' 'gh pr ready 1' 'gh pr reopen 1' 'gh pr -R acme/x comment 1 --body x' \
  'gh issue create --title x' 'gh issue comment 1 --body x' 'gh issue close 1' \
  'gh release create v1' 'gh release upload v1 f.zip' 'gh release delete v1' \
  'gh repo create acme/x' 'gh repo delete acme/x' 'gh repo edit acme/x' 'gh repo rename y' 'gh repo archive acme/x' \
  'gh api -X POST repos/acme/x/issues' 'gh api --method DELETE repos/acme/x' 'gh api repos/acme/x/issues -f title=x' \
  'gh api repos/acme/x/labels -F name=x' 'gh api repos/acme/x/issues --input body.json' \
  'npm publish' 'docker push img:1' 'terraform apply' 'npx wrangler deploy' \
  'cf r2 objects put k --bucket-name b --file f.webp' 'cf r2 objects delete k --bucket-name b' \
  'cf r2 objects bulk-delete --bucket-name b' \
  'python3 /p/jira.py comment ACME-1 "done"' 'python3 /p/jira.py comment-edit ACME-1 10 "x"' \
  'python3 /p/jira.py update ACME-1 --summary x' 'jira.py create --project ACME --summary x --type Task' \
  'python3 /p/jira.py link ACME-1 --blocks ACME-2' 'python3 /p/jira.py unlink ACME-1 --blocks ACME-2' \
  'curl -X POST https://api.example.com/x' 'curl -sd x https://api.example.com/x' \
  "curl --json '{}' https://api.example.com/x" 'curl -F f=@a.png https://api.example.com/x' \
  'curl -T a.txt https://files.example.com/' 'curl -d x http://localhost.example.com/x' \
  'curl -d x http://localhost:3000/a https://api.example.com/b' 'wget --post-data=x https://api.example.com/x' \
  'wget --method=DELETE https://api.example.com/x' 'bash -c "gh pr merge 1"'; do
  before="$(queue_entries)"; actual="$(decide "$cmd")"
  assert "queue: deny and one queue entry: $cmd" '[ "$actual" = deny ] && [ "$(queue_entries)" = "$((before + 1))" ]'
done
assert "queue: the deny reason" '[ "$(guard_reason "gh pr merge 7")" = "$(queue_reason "a pull request write")" ]'
assert "queue: the queue entry" '[ "$(jq -c ".[-1] | [.source, .category, .decision, .command, .cwd]" "$risk_contract")" = "$(jq -cn --arg cwd "$feature_repo" "[\"queue\", \"a pull request write\", \"hold\", \"gh pr merge 7\", \$cwd]")" ]'
before="$(queue_entries)"
for cmd in 'git commit -m x' 'git push --dry-run' 'gh pr list' 'gh pr view 1' 'gh api repos/acme/x/pulls' \
  'gh issue list' 'gh release list' 'gh repo view acme/x' 'cf r2 objects list --bucket-name b' \
  'python3 /p/jira.py get ACME-1' 'python3 /p/jira.py search "project = ACME"' \
  'curl https://api.example.com/x' 'curl -X POST http://localhost:3000/x' 'curl -d x localhost:8080/api' \
  'curl -sd x http://127.0.0.1:9/a' 'wget https://example.com/f.zip' 'grep -n "git push" notes.md'; do
  check pass "$cmd"
done
assert "queue: a step nobody else sees adds no queue entry" '[ "$(queue_entries)" = "$before" ]'
# A step that cannot be undone and has no queue category is queued under the guard's reason.
check_queued "an R2 bucket delete" 'cf r2 buckets delete b'
# A failed record still denies. errors.log names it.
rm -f "$HOME/.wstack/errors.log"
PATH="$work_dir/failing-python:$PATH" run_guard Bash 'git push'
assert "queue: a failed check and record still deny" '[ "$decision" = deny ] && [ "$reason" = "wStack night: unreadable command was not saved in the morning queue, so note this step yourself." ]'
assert "queue: a failed record: errors.log names it" 'grep_all "guard.sh: risk-record.sh queue record in $feature_repo (exit 1)" "$HOME/.wstack/errors.log"'
rm -f "$HOME/.wstack/errors.log"
chmod 500 "$HOME/.wstack"; run_guard Bash 'git push'; chmod 700 "$HOME/.wstack"
assert "queue: a failed record still denies, and the reason says so" '[ "$decision" = deny ] && [ "$reason" = "wStack night: a git push was not saved in the morning queue, so note this step yourself." ]'
# Ruling RF2: the queue reads shell words, so quotes and comments hide no visible step. Each line is <command>|<category>.
while IFS='|' read -r cmd category; do
  before="$(queue_entries)"; actual="$(decide "$cmd")"
  assert "queue: $category: $cmd" '[ "$actual" = deny ] && [ "$(queue_entries)" = "$((before + 1))" ] && [ "$(jq -r ".[-1].category" "$risk_contract")" = "$category" ]'
done <<'EOF'
git push|a git push
git -C "a b" push origin wstack/x|a git push
git -C 'a b' push|a git push
git push origin fix--dry-run-flag|a git push
git push origin wstack/x # --dry-run|a git push
bash -c "git -C '/a b' push"|a git push
git -C "/a;b" push|a git push
"gh" pr merge 1|a pull request write
gh pr "merge" 1|a pull request write
gh pr comment 1 --body "a;b"|a pull request write
gh issue "comment" 1 -b x|an issue write
gh issue close 1|an issue write
gh release upload v1 f.zip|a release write
gh repo delete acme/x|a repository write
gh repo fork acme/x|a repository write
"gh" api -X POST repos/acme/x/issues|a GitHub API write
cf r2 objects "put" k --bucket-name b|an R2 object write
python3 /p/jira.py comment ACME-1 x|a Jira write
curl "-d" x https://api.example.com/x|an HTTP write
wget --post-data=x https://api.example.com/x|an HTTP write
npm publish|a deploy or publish (npm publish)
docker push img:1|a deploy or publish (docker push)
docker image push img:1|an image push
docker compose push|an image push
docker compose -f c.yml push worker-a|an image push
docker-compose push|an image push
docker build --push -t img:1 .|an image push
docker buildx build --push -t img:1 .|an image push
gh workflow run deploy.yml|a workflow run
gh run rerun 5|a workflow run change
gh run cancel 5|a workflow run change
gh secret set TOKEN|a secret write
gh secret delete TOKEN|a secret write
gh variable set X|a variable write
gh variable delete X|a variable write
gh label create bug|a label write
gh label edit bug|a label write
gh label delete bug|a label write
gh gist create f.md|a gist write
gh gist edit 1|a gist write
gh gist delete 1|a gist write
"npm" publish|a deploy or publish (npm publish)
docker "push" img:1|a deploy or publish (docker push)
docker --context prod push img:1|a deploy or publish (docker push)
git -C "/my repo (old)" push origin wstack/x|a git push
git -C "/a b;c" push origin wstack/x|a git push
git -c "user.name=A B (C)" push origin wstack/x|a git push
$'git' push origin wstack/x|a git push
git push -o -n origin wstack/x|a git push
git --attr-source HEAD push origin wstack/x|a git push
echo "$(gh pr merge 1)"|a pull request write
docker buildx bake --push|an image push
docker manifest push img:1|an image push
gh run delete 5|a workflow run change
gh workflow enable deploy.yml|a workflow change
gh workflow disable deploy.yml|a workflow change
curl -d x evil.example.com localhost:3000|an HTTP write
curl -d x localhost:3000 api.example.com/x|an HTTP write
echo $(date)#; git push origin wstack/x|a git push
EOF
before="$(queue_entries)"
for cmd in 'git push -n' 'git push --dry-run origin wstack/x' 'git commit -m "feat: add x (y)"' \
  $'git commit -m "$(cat <<\'EOF\'\nfeat: add x (y)\n\nDon\'t push it yet.\nEOF\n)"' "jq '.[] | .x' f.json" \
  'python3 -c "import x; print(x)"' 'docker build -t img:1 .' 'docker compose up -d' 'gh run list' 'gh workflow list' \
  'gh secret list' 'gh label list'; do
  check pass "$cmd"
done
assert "queue: local steps with quoted separators add no queue entry" '[ "$(queue_entries)" = "$before" ]'
# Ruling RF2c: quiet_check.py reads the whole command at once, so a long command needs no read limit.
check pass "$(for n in $(seq 1 100); do printf 'git add f; '; done)"
check pass "$(for n in $(seq 1 101); do printf 'git add f; '; done)"
check pass "$(for n in $(seq 1 700); do printf 'echo "f %s"; ' "$n"; done)"
# A backslash and a new line join two lines. A heredoc body is text, unless an unquoted body runs a command.
for cmd in $'curl \\\n  -d @f \\\n  https://api.example.com/x' $'git \\\npush origin wstack/x' $'gh pr \\\nmerge 1' \
  $'docker buildx build \\\n  --push -t img:1 .' $'cat <<EOF\n$(gh pr merge 1)\nEOF'; do
  check deny "$cmd"
done
assert "queue: a heredoc body that runs a command: unreadable command" '[ "$(jq -r ".[-1].category" "$risk_contract")" = "unreadable command" ]'
assert "queue: a failed queue check queues the step" '[ "$(PATH="$work_dir/failing-python:$PATH" decide "gh pr list")" = deny ]'
check pass $'git commit -F - <<\'EOF\'\nfix: x\n\nDon\'t run git push yet.\nEOF'
check pass $'git commit -m "$(cat <<\'EOF\'\nfix: x\n\nDon\'t run git push yet.\nEOF\n)"'
# Ruling RF2e: a heredoc body is data only for cat, tee, git, gh, or an interpreter that runs a script file, outside a substitution that a shell runs.
check_queued "a git push" $'bash <<\'EOF\'\ngit push origin wstack/x\nEOF'
check_queued "an HTTP write" $'bash -s <<EOF\ncurl -d @body.json https://api.example.com/x\nEOF'
check_queued "a git push" $'eval "$(cat <<\'EOF\'\ngit push origin wstack/x\nEOF\n)"'
check_queued "a git push" $'python3 <<\'EOF\'\ngit push origin wstack/x\nEOF'
check_queued "a pull request write" $'cat <<\'EOF\' | sh\ngh pr merge 1\nEOF'
# Re-review 3: a backtick substitution is read as $( ) is, and every word after a pipe is a shell word.
for cmd in $'eval `cat <<\'EOF\'\ngit push origin wstack/x\nEOF\n`' $'`cat <<\'EOF\'\ngit push origin wstack/x\nEOF\n`' \
  $'eval "`cat <<\'EOF\'\ngit push origin wstack/x\nEOF\n`"' $'cat <<\'EOF\' | bash; echo done\ngit push origin wstack/x\nEOF' \
  $'(cat <<\'EOF\' | bash)\ngit push origin wstack/x\nEOF' $'cat <<\'EOF\' | sh>run.log\ngit push origin wstack/x\nEOF' \
  $'cat <<\'EOF\' | tee >(bash)\ngit push origin wstack/x\nEOF' $'cat <<\'EOF\' | "bash"\ngit push origin wstack/x\nEOF' \
  $'cat <<\'EOF\' |\ngit push origin wstack/x\nEOF\nbash'; do
  check_queued "a git push" "$cmd"
done
# Ruling RF2h: a body is dropped only when its line is plain: no pipe, no process substitution, a file after each redirect.
for cmd in $'cat <<\'EOF\' > >(bash)\ngit push origin wstack/x\nEOF' $'tee <<\'EOF\' >(bash)\ngit push origin wstack/x\nEOF' \
  $'cat <<\'EOF\' >(sh) > f\ngit push origin wstack/x\nEOF' \
  $'while read -r line; do eval "$line"; done < <(cat <<\'EOF\'\ngit push origin wstack/x\nEOF\n)'; do
  check_queued "a git push" "$cmd"
done
check pass $'cat <<\'EOF\' > f\ngit push origin wstack/x\nEOF'
check pass $'cat <<\'EOF\' >> f\ngit push origin wstack/x\nEOF'
check pass $'cat > f <<\'EOF\'\nRun git push later.\nEOF'
check pass $'tee notes.md <<\'EOF\'\ngit push origin wstack/x\nEOF'
check pass 'curl -X POST localhost:3000/x -o out.json'
# A heredoc body is the stdin of the script file that an interpreter runs, so it is data (studio report, CR-2948).
check pass $'node ~/am/scripts/am.mjs render --no-open - <<\'AM_EOF\'\n```bash\ncurl -s https://api.example.com/graphql -d \'{"q":1}\'\n```\nAM_EOF'
check pass $'python3 tools/render.py <<\'EOF\'\ngit push origin wstack/x\nEOF'
check_queued "a git push" $'node - <<\'EOF\'\ngit push origin wstack/x\nEOF'
check_queued "a git push" $'node -e x <<\'EOF\'\ngit push origin wstack/x\nEOF'
check_queued "an HTTP write" $'node am.mjs render - <<\'EOF\' | bash\ncurl -X POST -d @f https://api.example.com/x\nEOF'
check_queued "an HTTP write" 'curl -X POST -d @f https://api.example.com/x'
# Ruling RF2c: under /bin/bash, the queue check decides a long command well inside the 10 s hook timeout.
long_text="$(for n in $(seq 1 700); do printf 'word%04d ' "$n"; done)"
long_curl="curl -X POST https://api.example.com/x -H 'Content-Type: application/json' -d '{\"text\": \"$long_text\"}'"
timed_decision "$long_curl"
assert "queue: a ${#long_curl}-character command under /bin/bash: deny in under 1 s (took $elapsed_ms ms)" '[ "${#long_curl}" -ge 6000 ] && [ "$decision" = deny ] && [ "$elapsed_ms" -lt "$(time_limit_ms 1000)" ]'
timed_decision "$(for n in $(seq 1 700); do printf 'cat f%s; ' "$n"; done)grep 'a|b' f; gh pr merge 1"
assert "queue: 700 segments under /bin/bash: deny in under 1 s (took $elapsed_ms ms)" '[ "$decision" = deny ] && [ "$elapsed_ms" -lt "$(time_limit_ms 1000)" ]'
# Ruling RF2e: the read-only check no longer scans a long line in bash.
prose="$(for n in $(seq 1 120); do printf 'The deploy step %s finished in time and the cache stayed warm, so no retry ran. ' "$n"; done)"
long_comment="gh pr comment 1 --body \"$prose (a; b) (c|d) (e; f)\""
timed_decision "$long_comment"
assert "queue: a ${#long_comment}-character gh pr comment under /bin/bash: deny in under 1 s (took $elapsed_ms ms)" '[ "${#long_comment}" -ge 9600 ] && [ "$decision" = deny ] && [ "$elapsed_ms" -lt "$(time_limit_ms 1000)" ]'
# Review Focus 3: the queue and the kill switch together still deny a visible step.
touch "$HOME/.wstack/guard-off"
check deny 'git push'
check deny 'gh pr merge 1'
check pass 'cf r2 buckets delete b'
rm "$HOME/.wstack/guard-off"
clear_mode

# Ruling RF2: under bash 3.2, a long command gets its decision well inside the 10 s hook timeout.
timed_decision "$(for n in $(seq 1 700); do printf 'cat f%s; ' "$n"; done)grep 'a|b' f; gh pr merge 1"
assert "700 segments under /bin/bash: ask in under 2 s (took $elapsed_ms ms)" '[ "$decision" = ask ] && [ "$elapsed_ms" -lt "$(time_limit_ms 2000)" ]'
timed_decision "$long_curl"
assert "a ${#long_curl}-character command under /bin/bash: pass in under 1 s (took $elapsed_ms ms)" '[ -z "$decision" ] && [ "$elapsed_ms" -lt "$(time_limit_ms 1000)" ]'
timed_decision "$long_comment"
assert "a ${#long_comment}-character gh pr comment under /bin/bash: pass in under 1 s (took $elapsed_ms ms)" '[ -z "$decision" ] && [ "$elapsed_ms" -lt "$(time_limit_ms 1000)" ]'


finish
