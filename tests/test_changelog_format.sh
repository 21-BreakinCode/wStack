#!/usr/bin/env bash
# Usage: tests/test_changelog_format.sh [<changelog file>]: checks CHANGELOG.md, or the given file.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
changelog="${1:-$repo_root/CHANGELOG.md}"
types="feat|fix|docs|change|breaking"

bad_headings="$(grep '^## ' "$changelog" | grep -Ev '^## [0-9]+\.[0-9]+\.[0-9]+ - [0-9]{4}-[0-9]{2}-[0-9]{2}$' || true)"
assert "every version heading reads '## <x.y.z> - <date>'" '[ -z "$bad_headings" ]'

bad_bullets="$(awk '/^## /{in_versions=1} in_versions && /^- /' "$changelog" | grep -Ev "^- \*\*($types):\*\* " || true)"
[ -z "$bad_bullets" ] || printf '    untyped bullet: %s\n    allowed types: %s\n' "$bad_bullets" "${types//|/, }"
assert "every bullet reads '- **<type>:** <text>'" '[ -z "$bad_bullets" ]'

empty_versions="$(awk -v typed="^- \\\\*\\\\*($types):\\\\*\\\\* " '/^## /{if(v!=""&&n==0)print v; v=$2; n=0} $0 ~ typed {n++} END{if(v!=""&&n==0)print v}' "$changelog")"
assert "every version has at least one typed bullet" '[ -z "$empty_versions" ]'

if [ "$#" -eq 0 ]; then  # retro P9: a bad type names the allowed types
  bad_file="$(mktemp)"
  trap 'rm -f "$bad_file"' EXIT
  printf '## 9.9.9 - 2026-12-06\n\n- **note:** a made-up bullet\n' > "$bad_file"
  bad_output="$(bash "$0" "$bad_file" 2>&1 || true)"  # expected: the bad file fails; the output is the check
  assert "P9: on a bad type, the changelog test prints the allowed types" '[[ "$bad_output" == *"allowed types: feat, fix, docs, change, breaking"* ]]'
fi
finish
