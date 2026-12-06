#!/usr/bin/env bash
# Usage: preflight.sh base | preflight.sh plan <need>... | preflight.sh plan --spec <spec.md>
# needs: web video webp terminal diagram. Reports only; never installs.
# plan --spec reads the needs from the words of `## Verification plan` (see plan_needs) and prints "needs: <list>|none" first.
set -euo pipefail

failed=0
script_dir="${BASH_SOURCE[0]:-$0}"; script_dir="${script_dir%/*}"; [ "$script_dir" != "${BASH_SOURCE[0]:-$0}" ] || script_dir=.; script_dir="$(cd "$script_dir" && pwd)"

# true when $1 >= $2, comparing dot-separated numbers
version_ge() {
  local found_rest="$1" min_rest="$2" found_part min_part
  while [ -n "$found_rest$min_rest" ]; do
    found_part="${found_rest%%.*}"; min_part="${min_rest%%.*}"
    [ "${found_part:-0}" -gt "${min_part:-0}" ] && return 0
    [ "${found_part:-0}" -lt "${min_part:-0}" ] && return 1
    case "$found_rest" in *.*) found_rest="${found_rest#*.}" ;; *) found_rest="" ;; esac
    case "$min_rest" in *.*) min_rest="${min_rest#*.}" ;; *) min_rest="" ;; esac
  done
  return 0
}

first_version() { grep -oE '[0-9]+\.[0-9]+\.[0-9]+[-.0-9a-z]*' | head -1 || true; }  # expected: no version found is normal

missing() { echo "MISSING $1: $2"; failed=1; }

# check <tool> <version command> <min version or empty> <install command>
check() {
  local tool="$1" version_command="$2" min="$3" install="$4" found version_output version_ran=1
  command -v "$tool" >/dev/null 2>&1 || { missing "$tool" "$install"; return; }  # handled: missing reports the tool
  version_output="$(eval "$version_command" 2>&1)" || version_ran=0
  found="$(printf '%s\n' "$version_output" | first_version)"
  # a printed version wins; a nonzero exit with no version means a broken binary
  [ "$version_ran" = "1" ] || [ -n "$found" ] || { missing "$tool" "$install"; return; }
  if [ -n "$min" ] && ! version_ge "${found:-0}" "$min"; then
    echo "OLD $tool ${found:-unknown} (need $min): $install"; failed=1; return
  fi
  echo "OK $tool ${found:-unknown}"
}

check_playwright_cli() { check playwright-cli 'playwright-cli --version' '' 'npm i -g @playwright/cli@0.1.24'; }

check_yq() {
  local yq_version
  command -v yq >/dev/null 2>&1 || { missing yq 'brew install yq'; return; }  # handled: missing reports yq
  yq_version="$(yq --version 2>&1 || true)"  # expected: the case below reports a bad yq
  case "$yq_version" in
    # yq before 4.30.3 prints "version 4.x" with no "v". 4.30.8 is the oldest yq the full test suite passed on.
    *mikefarah*" version v4."* | *mikefarah*" version 4."*) check yq 'yq --version' 4.30.8 'brew upgrade yq' ;;
    *) missing yq 'brew install yq' ;;  # the contract needs mikefarah yq v4, not the Python yq
  esac
}

check_base() {
  check git 'git --version' '' 'xcode-select --install'
  check gh 'gh --version' 2.99.0 'brew upgrade gh'
  check node 'node --version' 20.0.0 'mise use -g node@26'  # scripts/page/page.mjs needs Node.js 20 or later
  check jq 'jq --version' '' 'brew install jq'
  check_yq
  check claude 'claude --version' 2.1.51 'claude update'
  check_playwright_cli  # every spec render checks the page width with it
  check_plannotator_theme
}

# Prints the install line when the Plannotator pages do not use the wStack theme. Never changes the theme.
check_plannotator_theme() {
  local theme_rc=0
  command -v plannotator >/dev/null 2>&1 || return 0  # expected: without plannotator the asks fall back to the chat
  bash "$script_dir/plannotator-theme.sh" status || theme_rc=$?
  case "$theme_rc" in 0|4) ;; *) failed=1 ;; esac
}

check_video() {
  check ffmpeg 'ffmpeg -version' '' 'brew install ffmpeg'
  command -v ffmpeg >/dev/null 2>&1 || return 0  # expected: check above already reported ffmpeg as MISSING
  local encoders encoder
  encoders="$(ffmpeg -encoders 2>/dev/null || true)"  # expected: no encoder list is reported as MISSING below
  for encoder in libx264 libx265; do
    case "$encoders" in
      *"$encoder"*) ;;
      *) missing "ffmpeg $encoder" 'brew install ffmpeg' ;;
    esac
  done
}

check_playwright() {
  local check_output ffmpeg_dry_run ffmpeg_dir
  check_output="$(check_playwright_cli)"
  printf '%s\n' "$check_output"
  case "$check_output" in OK*) ;; *) failed=1; return 0 ;; esac
  # S2: video needs Playwright's own ffmpeg, which the dry run locates without downloading
  ffmpeg_dry_run="$(playwright-cli install-browser ffmpeg --dry-run 2>/dev/null || true)"  # expected: no location is reported as MISSING below
  ffmpeg_dir="$(printf '%s\n' "$ffmpeg_dry_run" | sed -n 's/^ *Install location: *//p' | head -1)"
  if [ -n "$ffmpeg_dir" ] && [ -d "$ffmpeg_dir" ]; then echo "OK playwright ffmpeg"
  else missing 'playwright ffmpeg' 'playwright-cli install-browser ffmpeg'
  fi
}

check_need() {
  case "$1" in
    web) check_playwright ;;
    diagram) check_playwright_cli ;;
    video) check_video ;;
    webp) check cwebp 'cwebp -version' '' 'brew install webp' ;;
    terminal) check vhs 'vhs --version' '' 'brew install vhs' ;;
    *) echo "unknown need: $1" >&2; exit 2 ;;
  esac
}

# plan_needs <spec.md>: print the needs that the words of `## Verification plan` name, one per line, case-insensitive.
# shortcut: a keyword match, so the plan must name the kind in words; upgrade to a kind field per check if it misses one.
plan_needs() {
  local plan_text
  [ -f "$1" ] || { echo "preflight: no such spec: $1" >&2; exit 2; }
  plan_text="$(awk '/^## /{in_plan=($0=="## Verification plan")} in_plan' "$1")"
  [ -n "$plan_text" ] || { echo "preflight: no ## Verification plan in $1" >&2; exit 2; }
  if grep -qiE 'screenshot|browser|playwright|web (page|check)|rubric: ui|[0-9]+ ?px' <<<"$plan_text"; then echo web; fi
  if grep -qiE 'diagram' <<<"$plan_text"; then echo diagram; fi
  if grep -qiE 'video|\.mp4|\.webm' <<<"$plan_text"; then echo video; fi
  if grep -qiE 'webp' <<<"$plan_text"; then echo webp; fi
  if grep -qiE 'terminal (recording|check|session)|vhs|\.tape' <<<"$plan_text"; then echo terminal; fi
  return 0
}

mode="${1:-}"
case "$mode" in
  base) check_base ;;
  plan)
    shift
    if [ "${1:-}" = --spec ]; then
      [ "$#" -eq 2 ] || { echo "usage: preflight.sh plan --spec <spec.md>" >&2; exit 2; }
      spec_needs="$(plan_needs "$2")"
      echo "needs: $(printf '%s' "${spec_needs:-none}" | tr '\n' ' ')"
      set -- $spec_needs  # the needs are single words
    fi
    for need in "$@"; do check_need "$need"; done ;;
  *) echo "usage: preflight.sh base | plan <need>... | plan --spec <spec.md>" >&2; exit 2 ;;
esac
exit "$failed"
