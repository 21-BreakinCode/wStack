#!/usr/bin/env bash
# Sourced, not run. Provides find_page_cli.
set -euo pipefail

# find_page_cli: set page_cli to the wStack page CLI (scripts/page/page.mjs). WSTACK_PAGE_CLI overrides the path, for tests.
# The caller defines fail <message>, which exits.
find_page_cli() {
  page_cli="${WSTACK_PAGE_CLI:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/page/page.mjs}"
  command -v node >/dev/null 2>&1 || fail "node not found: install Node.js 20 or later"  # handled: fail names the missing tool and exits
  [ -f "$page_cli" ] || fail "page CLI not found: $page_cli"
}
