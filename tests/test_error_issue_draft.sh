#!/usr/bin/env bash
# error-issue-draft.sh: an issue draft from ~/.wstack/errors.log. It drafts only and never posts.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"; mkdir -p "$HOME/.wstack"
draft() { bash "$repo_root/scripts/error-issue-draft.sh" "$@"; }

rc=0; out="$(draft 2>&1)" || rc=$?
assert "no error log: exit 1 and says there is nothing to report" '[ "$rc" = 1 ] && [[ "$out" == *"no errors"* ]]'

printf '2026-12-05T10:00:00Z sleep_stop.py: let the stop through: KeyError: x\n2026-12-05T10:05:00Z guard.sh: sleep check failed in %s/work/acme-billing: exit 1\n' "$HOME" \
  > "$HOME/.wstack/errors.log"
body="$(draft)"
version="$(jq -r .version "$repo_root/.claude-plugin/plugin.json")"
assert "the draft names the wStack version" '[[ "$body" == *"wStack $version"* ]]'
assert "the draft holds each error line" '[[ "$body" == *"KeyError: x"* && "$body" == *"sleep check failed"* ]]'
assert "the draft replaces the home folder with ~" '[[ "$body" != *"$HOME"* && "$body" == *"~/work/acme-billing"* ]]'
assert "the draft holds no shell comment text" '[[ "$body" != *"exists only on"* ]]'
assert "the draft keeps the scrub checklist" '[[ "$body" == *"Scrub before posting"* ]]'
assert "the draft names the runbook" '[[ "$body" == *"docs/runbook-errors.md"* ]]'
assert "the draft starts with a title line" '[[ "$(head -1 <<<"$body")" == "title: "* ]]'
dashed_home="${HOME//\//-}"
printf '2026-12-05T10:10:00Z sleep_stop.py: in /private/tmp/claude-502/%s-proj/x\n' "$dashed_home" >> "$HOME/.wstack/errors.log"
body="$(draft)"
assert "the draft scrubs the dashed home folder of a scratchpad path" '[[ "$body" != *"$dashed_home"* && "$body" == *"-~-proj"* ]]'
no_jq_rc=0; no_jq_err="$(PATH="/usr/bin/false-only" /bin/bash "$repo_root/scripts/error-issue-draft.sh" 2>&1 >/dev/null)" || no_jq_rc=$?
assert "a missing jq is named with exit 2" '[ "$no_jq_rc" = 2 ] && [[ "$no_jq_err" == *"jq is required"* ]]'
assert "the script never calls gh" '! grep -q "gh issue" "$repo_root/scripts/error-issue-draft.sh"'
assert "the issue template exists with the bug label" 'grep -q "^labels: bug" "$repo_root/.github/ISSUE_TEMPLATE/harness-error.md"'
assert "the runbook names the scrub step and the user approval" 'grep -q "Scrub" "$repo_root/docs/runbook-errors.md" && grep -q "approve" "$repo_root/docs/runbook-errors.md"'

finish
