#!/usr/bin/env bash
# The top rule of CLAUDE.md: errors speak out loud. Each place in scripts/ and hooks/ that can hide an error
# carries a same-line comment that says why: "# expected:" (a normal outcome), "# handled:" (it re-raises,
# prints, or returns the error), "# fail open:" (a hook logs it to errors.log), or "# logging must not block".
# Quoted text is removed before the check, so a tag inside a string does not count. A line that ends with a
# backslash can carry the comment on the next line, if that next line has no site of its own.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

# The patterns reach awk through the environment: awk -v would turn \| into |. [|] stands for a literal |.
export SITE_PATTERN='2>[[:space:]]*/dev/null|&>[[:space:]]*/dev/null|>&[[:space:]]*/dev/null|>[[:space:]]*/dev/null[[:space:]]+2>&1|[|][|][[:space:]]*(true|:|exit 0|return 0)([[:space:];)]|$)|^[[:space:]]*except([[:space:](][^:]*)?:|suppress[(]|stderr=[a-z.]*DEVNULL'
export REASON_PATTERN='# (expected:|handled:|fail open:|logging must not block)'

unexplained_in() {  # <file>...: each site with no reason, as file:line: text
  local file
  for file in "$@"; do
    awk -v file="$file" '
      BEGIN { sites = ENVIRON["SITE_PATTERN"]; reasons = ENVIRON["REASON_PATTERN"] }
      { raw[NR] = $0; t = $0; gsub(/"[^"]*"/, "\"\"", t); gsub(/'"'"'[^'"'"']*'"'"'/, "'"'"''"'"'", t); code[NR] = t }
      END {
        for (n = 1; n <= NR; n++) {
          if (code[n] ~ /^[[:space:]]*#/) continue                     # a comment line is not code
          if (code[n] !~ sites) continue
          if (code[n] ~ reasons) continue
          if (code[n] ~ /\\[[:space:]]*$/ && code[n + 1] ~ reasons && code[n + 1] !~ sites) continue
          printf "%s:%d: %s\n", file, n, raw[n]
        }
      }' "$file" || { echo "test_error_sites.sh: awk failed on $file" >&2; exit 2; }
  done
}

# The check itself: each of these fixture lines must be reported.
fixture="$work_dir/fixture.sh"
cat > "$fixture" <<'FIXTURE'
echo "# expected: inside a string" 2>/dev/null
cmd_one 2>/dev/null \
  && cmd_two 2>/dev/null  # expected: only for cmd_two
cmd_three >& /dev/null
    except(ValueError):
with suppress(OSError):
run(cmd, stderr=subprocess.DEVNULL)
cmd_four 2>/dev/null  # expected: a fine site that must not be reported
FIXTURE
fixture_hits="$(unexplained_in "$fixture" | cut -d: -f2 | tr '\n' ' ')"
assert "the check reports a tag inside a string, a borrowed next-line tag, and the new forms" '[ "$fixture_hits" = "1 2 4 5 6 7 " ]'

unexplained="$(cd "$repo_root" && find scripts hooks -type f \( -name '*.sh' -o -name '*.py' -o -name '*.tsx' \) -not -path 'scripts/page/*' \
  | sort | while IFS= read -r file; do unexplained_in "$file"; done)"
if [ -n "$unexplained" ]; then
  printf 'Unexplained error-hiding sites (add "# expected: <why>", "# handled: <how>", or log the error; see CLAUDE.md):\n%s\n' "$unexplained" >&2
fi
assert "every error-hiding site in scripts/ and hooks/ says why on the same line" '[ -z "$unexplained" ]'

finish
