#!/usr/bin/env bash
# The top rule of CLAUDE.md: errors speak out loud. Each place in scripts/ and hooks/ that can hide an error
# carries a same-line comment that says why: "# expected:" (a normal outcome), "# handled:" (it re-raises,
# prints, or returns the error), "# fail open:" (a hook logs it to errors.log), or "# logging must not block".
# A line that ends with a backslash can carry the comment on the next line.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$repo_root/tests/_assert.sh"

# The patterns reach awk through the environment: awk -v would turn \| into |. [|] stands for a literal |.
export SITE_PATTERN='2>[[:space:]]*/dev/null|&>[[:space:]]*/dev/null|>[[:space:]]*/dev/null[[:space:]]+2>&1|[|][|][[:space:]]*(true|:|exit 0|return 0)([[:space:];)]|$)|^[[:space:]]*except([[:space:]][^:]*)?:'
export REASON_PATTERN='# (expected:|handled:|fail open:|logging must not block)'

unexplained="$(cd "$repo_root" && find scripts hooks -type f \( -name '*.sh' -o -name '*.py' -o -name '*.tsx' \) -not -path 'scripts/page/*' \
  | sort | while IFS= read -r file; do
      awk -v file="$file" '
        BEGIN { sites = ENVIRON["SITE_PATTERN"]; reasons = ENVIRON["REASON_PATTERN"] }
        { line[NR] = $0 }
        END {
          for (n = 1; n <= NR; n++) {
            text = line[n]
            if (text ~ /^[[:space:]]*#/) continue                     # a comment line is not code
            if (text !~ sites) continue
            if (text ~ reasons) continue
            if (text ~ /\\[[:space:]]*$/ && line[n + 1] ~ reasons) continue
            printf "%s:%d: %s\n", file, n, text
          }
        }' "$file" || { echo "test_error_sites.sh: awk failed on $file" >&2; exit 2; }
    done)"
if [ -n "$unexplained" ]; then
  printf 'Unexplained error-hiding sites (add "# expected: <why>", "# handled: <how>", or log the error; see CLAUDE.md):\n%s\n' "$unexplained" >&2
fi
assert "every error-hiding site in scripts/ and hooks/ says why on the same line" '[ -z "$unexplained" ]'

finish
