#!/usr/bin/env bash
# Usage: error-issue-draft.sh
# Prints a GitHub issue draft from ~/.wstack/errors.log: a "title: " line, then the body.
# It only drafts. docs/runbook-errors.md says how to scrub it, get the user's yes, and post it.
# Exit 0 drafted, 1 no errors to report, 2 a tool is missing.
set -euo pipefail

command -v jq >/dev/null || { echo "error-issue-draft.sh: jq is required: brew install jq" >&2; exit 2; }
error_log="$HOME/.wstack/errors.log"
plugin_root="${BASH_SOURCE[0]}"; plugin_root="${plugin_root%/*}"; [ "$plugin_root" != "${BASH_SOURCE[0]}" ] || plugin_root=.; plugin_root="$(cd "$plugin_root/.." && pwd)"
[ -s "$error_log" ] || { echo "error-issue-draft.sh: no errors in $error_log, nothing to report" >&2; exit 1; }

version="$(jq -r '.version // "unknown"' "$plugin_root/.claude-plugin/plugin.json")"
first_source="$(head -1 "$error_log" | awk '{print $2}')"
error_count="$(wc -l < "$error_log" | tr -d ' ')"
home_pattern="$(printf '%s' "$HOME" | sed 's/[][\.*^$/]/\\&/g')"
dashed_home_pattern="$(printf '%s' "${HOME//\//-}" | sed 's/[][\.*^$/]/\\&/g')"  # a Claude scratchpad path holds the home folder with - for /
os_version="$(sw_vers -productVersion 2>/dev/null || uname -r)"  # expected: sw_vers exists only on macOS, uname is the fallback

printf 'title: harness error: %s (%s lines in errors.log)\n\n' "${first_source%:}" "$error_count"
cat <<EOF
## What failed

<one sentence: what you were doing, and what went wrong>

## Error log

\`\`\`
$(sed -e "s/$home_pattern/~/g" -e "s/$dashed_home_pattern/-~/g" "$error_log")
\`\`\`

## Environment

- wStack $version
- macOS $os_version
- bash $BASH_VERSION, $(python3 --version 2>&1), $(yq --version 2>&1 | head -1)

## Scrub before posting

The wStack repository is public. Before you post, remove every company name, service name, ticket key, private repository path, email address, and token from this draft. Replace each with a neutral word such as \`<service>\`. Follow docs/runbook-errors.md.
EOF
