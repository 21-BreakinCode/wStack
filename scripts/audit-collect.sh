#!/usr/bin/env bash
# Usage: audit-collect.sh --task-dir <work> --repo-path <path>
# Reads pr and since (audited_head, else shipped_head) from task.md in the task root of <work> (task_root_of).
# Prints one JSON object: state, head, since, since_known, new_commits, base_moved, conflicts, review_decision,
# collected_at, comments, checks. collected_at is the UTC time before the first gh call. review_decision is the
# reviewDecision of the pull request, or "" when the repository has no review rule.
# new_commits holds only commits after since. comments holds only comments at or after audited_at in task.md,
# else at or after the commit time of since. A comment in the same second as the cutoff shows again, never lost.
# A run that pushes nothing keeps since, so audited_at stops old comments from coming back. since_known is false
# when since or the head is not in the local repository: then every commit counts as new, and every comment too
# unless audited_at is set. comments leaves out the comments of the gh login
# (the user's own posted replies) and pending reviews (no submittedAt).
# Every gh call only reads. The gh binary is ${WSTACK_GH:-gh}.
# Exit 0 done, 1 bad input, 2 gh failed.
set -euo pipefail
lib_source_dir="${BASH_SOURCE[0]:-$0}"; lib_source_dir="${lib_source_dir%/*}"; [ "$lib_source_dir" != "${BASH_SOURCE[0]:-$0}" ] || lib_source_dir=.
source "$lib_source_dir/lib/frontmatter.sh"
lib_source_dir="${BASH_SOURCE[0]:-$0}"; lib_source_dir="${lib_source_dir%/*}"; [ "$lib_source_dir" != "${BASH_SOURCE[0]:-$0}" ] || lib_source_dir=.
source "$lib_source_dir/lib/task-dir.sh"

gh_bin="${WSTACK_GH:-gh}"
usage="usage: audit-collect.sh --task-dir <work> --repo-path <path>"
fail() { echo "audit-collect: $1" >&2; exit "${2:-1}"; }

task_dir="" repo_path=""
while [ "$#" -gt 0 ]; do
  [ "$#" -ge 2 ] || fail "$usage"
  case "$1" in
    --task-dir) task_dir="$2" ;;
    --repo-path) repo_path="$2" ;;
    *) fail "$usage" ;;
  esac
  shift 2
done
[ -n "$task_dir" ] && [ -n "$repo_path" ] || fail "$usage"
task_md="$(task_root_of "$task_dir")/task.md"
[ -f "$task_md" ] || fail "no task.md for $task_dir"
git -C "$repo_path" rev-parse --git-dir >/dev/null 2>&1 || fail "not a git repository: $repo_path"  # handled: fail names the folder

pr="$(fm_get "$task_md" pr)"
since="$(fm_get "$task_md" audited_head)"
[ -n "$since" ] || since="$(fm_get "$task_md" shipped_head)"
[[ "$pr" =~ ^[0-9]+$ ]] || fail "task.md has no pull request number: '$pr'"
[[ "$since" =~ ^[0-9a-f]{7,40}$ ]] || fail "task.md has no audited_head or shipped_head sha: '$since'"
audited_at="$(fm_get "$task_md" audited_at)"
[ -z "$audited_at" ] || [[ "$audited_at" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] \
  || fail "audited_at in task.md is not a UTC time like 2026-12-02T10:00:00Z: '$audited_at'"

cd "$repo_path"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
collected_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
login="$("$gh_bin" api user -q .login)" || fail "gh api user failed" 2
"$gh_bin" pr view "$pr" --json state,headRefOid,baseRefName,mergeable,reviewDecision,commits,comments,reviews,statusCheckRollup >"$tmp/pr.json" \
  || fail "gh pr view $pr failed" 2
head="$(jq -r '.headRefOid // ""' "$tmp/pr.json")" || fail "gh pr view gave no JSON" 2
base="$(jq -r '.baseRefName // ""' "$tmp/pr.json")"
[[ "$head" =~ ^[0-9a-f]{40}$ ]] && [ -n "$base" ] || fail "gh pr view gave no head or base" 2
# --paginate prints one JSON array per page.
{ "$gh_bin" api --paginate "repos/{owner}/{repo}/pulls/$pr/comments" | jq -s 'add // []' >"$tmp/inline.json"; } \
  || fail "gh api pulls/$pr/comments failed" 2
{ "$gh_bin" api "repos/{owner}/{repo}/compare/$head...$base" | jq '.ahead_by' >"$tmp/ahead"; } \
  || fail "gh api compare failed" 2

if git cat-file -e "$since^{commit}" 2>/dev/null && git cat-file -e "$head^{commit}" 2>/dev/null; then  # expected: an unknown commit takes the else branch
  since_known=true
  since_time="$(git show -s --format=%ct "$since")"
  git log --format='%H%x09%an%x09%s' "$since..$head" \
    | jq -R -s '[split("\n")[] | select(length > 0) | split("\t") | {sha: .[0], author: .[1], subject: (.[2:] | join("\t"))}]' >"$tmp/commits.json"
else
  since_known=false since_time=0
  jq '[.commits[]? | {sha: .oid, author: (.authors[0].login // .authors[0].name // ""), subject: .messageHeadline}]' "$tmp/pr.json" >"$tmp/commits.json"
fi
[ -z "$audited_at" ] || since_time="$(jq -n --arg t "$audited_at" '$t | fromdateiso8601')"

jq -n --slurpfile pr "$tmp/pr.json" --slurpfile inline "$tmp/inline.json" --slurpfile commits "$tmp/commits.json" \
  --slurpfile ahead "$tmp/ahead" --arg since "$since" --argjson since_known "$since_known" --argjson since_time "$since_time" \
  --arg collected_at "$collected_at" --arg login "$login" '
  $pr[0] as $p
  | def newer: fromdateiso8601 >= $since_time;
  {state: $p.state, head: $p.headRefOid, since: $since, since_known: $since_known,
   new_commits: $commits[0],
   base_moved: (($ahead[0] // 0) > 0),
   conflicts: ($p.mergeable == "CONFLICTING"),
   review_decision: ($p.reviewDecision // ""),
   collected_at: $collected_at,
   comments: ((
       [$inline[0][] | select(.created_at | newer)
        | {id, author: .user.login, path, line: (.line // .original_line), body, url: .html_url}]
     + [$p.comments[]? | select(.createdAt | newer)
        | {id, author: .author.login, path: null, line: null, body, url}]
     + [$p.reviews[]? | select((.body // "") != "" and .submittedAt != null and (.submittedAt | newer))
        | {id, author: .author.login, path: null, line: null, body, url: null}])
     | map(select(.author != $login))),
   checks: [$p.statusCheckRollup[]?
            | {name: (.name // .context), conclusion: (if (.conclusion // "") != "" then .conclusion else (.state // .status) end)}]}'
