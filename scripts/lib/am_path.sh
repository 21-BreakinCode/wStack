#!/usr/bin/env bash
# Sourced, not run. Provides find_amjs and am_install_hint.
set -euo pipefail

am_install_hint="install: claude plugin marketplace add QingYunA/answer-me-with-html && claude plugin install answer-me-with-html@answer-me-with-html"

# find_amjs: set amjs to the am.mjs path of answer-me-with-html. The caller defines fail <message>, which exits.
# WSTACK_AMJS (or EVAL_WSTACK_AMJS, the only name an eval case can set) overrides the path, else `claude plugin list --json` finds it.
find_amjs() {
  local plugin_list install_path
  amjs="${WSTACK_AMJS:-${EVAL_WSTACK_AMJS:-}}"
  if [ -z "$amjs" ]; then
    plugin_list="$(claude plugin list --json 2>/dev/null)" || fail "claude plugin list failed. $am_install_hint"
    install_path="$(jq -r '[.[] | select(.id == "answer-me-with-html@answer-me-with-html" and .enabled == true)] | first | .installPath // empty' <<<"$plugin_list")" || fail "unreadable plugin list"
    [ -n "$install_path" ] || fail "answer-me-with-html is not installed and enabled. $am_install_hint"
    amjs="$install_path/answer-me-with-html/scripts/am.mjs"
  fi
  [ -f "$amjs" ] || fail "am.mjs not found: $amjs. $am_install_hint"
}
