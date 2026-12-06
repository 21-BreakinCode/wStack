#!/usr/bin/env bash
# Usage: plannotator-theme.sh status | install
# The Plannotator theme wstack-night-shift (themes/plannotator-night-shift.json) colors the Inbox,
# plan review, code review, and annotate pages like the wStack task page.
# status: exit 0 when both halves use the theme, 4 when not (prints the install line), 3 when plannotator is missing.
# install: plannotator theme add, then theme use. Undo: plannotator theme remove wstack-night-shift.
# WSTACK_PLANNOTATOR names the plannotator binary (tests use a fake). Else plannotator on PATH.
set -euo pipefail

script_dir="${BASH_SOURCE[0]:-$0}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]:-$0}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"
theme_file="$(cd "$script_dir/.." && pwd)/themes/plannotator-night-shift.json"
theme_id="$(jq -r .id "$theme_file")"
plannotator="${WSTACK_PLANNOTATOR:-plannotator}"
install_line="bash \"$script_dir/plannotator-theme.sh\" install"

command -v "$plannotator" >/dev/null || { echo "plannotator-theme: plannotator is not installed. Install it: curl -fsSL https://plannotator.ai/install.sh | bash" >&2; exit 3; }  # handled: names the fix and exits 3

case "${1:-}" in
  status)
    in_use="$("$plannotator" theme list --json | jq -r '.in_use | "\(.light) \(.dark)"')"
    if [ "$in_use" = "$theme_id $theme_id" ]; then
      echo "OK plannotator theme $theme_id"
      exit 0
    fi
    echo "THEME plannotator uses \"$in_use\" (light dark), not $theme_id: $install_line"
    exit 4 ;;
  install)
    "$plannotator" theme add "$theme_file"
    "$plannotator" theme use "$theme_id"
    echo "Undo: plannotator theme remove $theme_id" ;;
  *) echo "usage: plannotator-theme.sh status | install" >&2; exit 2 ;;
esac
