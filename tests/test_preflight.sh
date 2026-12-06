#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
stub_bin="$work_dir/bin"
preflight="$repo_root/scripts/preflight.sh"

make_stub() {  # <name> <script body>
  rm -f "$stub_bin/$1"  # never write through a symlink
  printf '#!/bin/bash\n%s\n' "$2" > "$stub_bin/$1"
  chmod +x "$stub_bin/$1"
}

fresh_bin() {  # system utilities the script needs, plus stubs for every tool
  rm -rf "$stub_bin"; mkdir -p "$stub_bin"
  for util in dirname basename sed grep head tr cut sort cat yes env bash jq; do
    ln -s "$(command -v "$util")" "$stub_bin/$util"
  done
  make_stub git 'echo "git version 2.50.1"'
  make_stub gh 'echo "gh version 2.104.0 (2026-01-01)"'
  make_stub node 'echo "v26.13.1"'
  make_stub claude 'echo "2.1.327 (Claude Code)"'
  make_stub yq 'echo "yq (https://github.com/mikefarah/yq/) version v4.54.3"'
  make_stub playwright-cli 'if [ "$1" = "install-browser" ]; then printf "FFmpeg (playwright ffmpeg v1013)\n  Install location:    %s\n  Download url:        https://example.invalid/x.zip\n" "$FAKE_FFMPEG_DIR"; else echo "0.1.24"; fi'
  make_stub ffmpeg 'if [ "$1" = "-encoders" ]; then echo " V....D libx264"; echo " V....D libx265"; else echo "ffmpeg version 7.1"; fi'
  make_stub cwebp 'echo "1.5.0"'
  make_stub vhs 'echo "vhs version 0.9.0"'
  mkdir -p "$work_dir/ffmpeg-1013"; export FAKE_FFMPEG_DIR="$work_dir/ffmpeg-1013"
}

run_preflight() {  # sets output and rc
  rc=0; output="$(PATH="$stub_bin" "$BASH" "$preflight" "$@" 2>&1)" || rc=$?
}

fresh_bin
run_preflight base
assert "base all present exits 0" '[ "$rc" = "0" ]'
assert "base prints OK gh" 'echo "$output" | grep_all "^OK gh 2.104.0"'

fresh_bin; make_stub yq 'echo "yq 3.4.1"'
run_preflight base
assert "python yq exits 1" '[ "$rc" = "1" ]'
assert "python yq line" 'echo "$output" | grep_all -x "MISSING yq: brew install yq"'

# yq before 4.30.3 prints its version with no "v"; it must get the upgrade line, not MISSING.
fresh_bin; make_stub yq 'echo "yq (https://github.com/mikefarah/yq/) version 4.22.1"'
run_preflight base
assert "yq 4.22.1 exits 1" '[ "$rc" = "1" ]'
assert "yq 4.22.1 (no v) line asks for the upgrade" 'echo "$output" | grep_all -x "OLD yq 4.22.1 (need 4.30.8): brew upgrade yq"'

fresh_bin; make_stub yq 'echo "yq (https://github.com/mikefarah/yq/) version v4.30.7"'
run_preflight base
assert "yq 4.30.7 exits 1" '[ "$rc" = "1" ]'
assert "yq 4.30.7 line asks for the upgrade" 'echo "$output" | grep_all -x "OLD yq 4.30.7 (need 4.30.8): brew upgrade yq"'

fresh_bin; make_stub yq 'echo "yq (https://github.com/mikefarah/yq/) version v4.30.8"'
run_preflight base
assert "yq 4.30.8 exits 0" '[ "$rc" = "0" ]'
assert "yq 4.30.8 line" 'echo "$output" | grep_all -x "OK yq 4.30.8"'

fresh_bin; make_stub yq 'echo "yq (https://github.com/mikefarah/yq/) version v5.0.0"'
run_preflight base
assert "mikefarah yq 5 is not taken for v4" 'echo "$output" | grep_all -x "MISSING yq: brew install yq"'

fresh_bin; rm "$stub_bin/yq"
run_preflight base
assert "missing yq line" 'echo "$output" | grep_all -x "MISSING yq: brew install yq"'

fresh_bin; rm "$stub_bin/jq"
run_preflight base
assert "missing jq exits 1" '[ "$rc" = "1" ]'
assert "missing jq line" 'echo "$output" | grep_all -x "MISSING jq: brew install jq"'

fresh_bin; make_stub gh 'echo "gh version 2.98.0 (2026-01-01)"'
run_preflight base
assert "old gh exits 1" '[ "$rc" = "1" ]'
assert "old gh line" 'echo "$output" | grep_all "^OLD gh 2.98.0 (need 2.99.0): brew upgrade gh"'

fresh_bin; make_stub node 'echo "v18.19.0"'
run_preflight base
assert "node older than 20 exits 1" '[ "$rc" = "1" ]'
assert "old node line names the page CLI minimum" 'echo "$output" | grep_all "^OLD node 18.19.0 (need 20.0.0): mise use -g node@26"'

fresh_bin
run_preflight base
assert "base asks for no plugin" '[ "$rc" = "0" ] && ! echo "$output" | grep_all "plugin"'

fresh_bin; rm "$stub_bin/playwright-cli"
run_preflight base
assert "base without playwright-cli exits 1" '[ "$rc" = "1" ]'
assert "base names the playwright-cli install" 'echo "$output" | grep_all -x "MISSING playwright-cli: npm i -g @playwright/cli@0.1.24"'

fresh_bin; make_stub ffmpeg 'if [ "$1" = "-encoders" ]; then echo " V....D libx264"; else echo "ffmpeg version 7.1"; fi'
run_preflight plan video
assert "video without libx265 exits 1" '[ "$rc" = "1" ]'

fresh_bin; rm "$stub_bin/playwright-cli"
run_preflight plan diagram
assert "diagram needs playwright-cli" '[ "$rc" = "1" ] && echo "$output" | grep_all "^MISSING playwright-cli: npm i -g @playwright/cli@0.1.24"'

fresh_bin
run_preflight plan web
assert "web with ffmpeg installed exits 0" '[ "$rc" = "0" ]'
assert "web prints OK playwright ffmpeg" 'echo "$output" | grep_all -x "OK playwright ffmpeg"'

fresh_bin; export FAKE_FFMPEG_DIR="$work_dir/not-installed"
run_preflight plan web
assert "web without ffmpeg dir exits 1" '[ "$rc" = "1" ]'
assert "web without ffmpeg dir names the install command" 'echo "$output" | grep_all -x "MISSING playwright ffmpeg: playwright-cli install-browser ffmpeg"'
run_preflight plan diagram
assert "diagram needs no playwright ffmpeg" '[ "$rc" = "0" ] && ! echo "$output" | grep_all "playwright ffmpeg"'

fresh_bin; make_stub playwright-cli 'if [ "$1" = "install-browser" ]; then echo "no location here"; else echo "0.1.24"; fi'
run_preflight plan web
assert "dry run without Install location line is MISSING" '[ "$rc" = "1" ] && echo "$output" | grep_all "^MISSING playwright ffmpeg"'

fresh_bin; make_stub playwright-cli 'if [ "$1" = "install-browser" ]; then exit 1; else echo "0.1.24"; fi'
run_preflight plan web
assert "failing dry run is MISSING" '[ "$rc" = "1" ] && echo "$output" | grep_all "^MISSING playwright ffmpeg"'

fresh_bin
run_preflight plan web video webp terminal diagram
assert "all needs satisfied exits 0" '[ "$rc" = "0" ]'

fresh_bin; make_stub playwright-cli 'echo "0.1.24"; exit 1'
run_preflight plan web terminal
assert "failing version command still gives OK" 'echo "$output" | grep_all "^OK playwright-cli 0.1.24"'
assert "checks after a failing version command still run" 'echo "$output" | grep_all "^OK vhs"'

fresh_bin
make_stub ffmpeg 'if [ "$1" = "-encoders" ]; then echo " V....D libx264"; echo " V....D libx265"; yes " V....D filler" | head -c 300000; else echo "ffmpeg version 7.1"; fi'
for repeat in 1 2 3; do
  run_preflight plan video
  assert "large encoder list still OK (run $repeat)" '[ "$rc" = "0" ]'
done

fresh_bin; make_stub jq 'exit 1'
run_preflight base
assert "broken jq exits 1" '[ "$rc" = "1" ]'
assert "broken jq reported as MISSING" 'echo "$output" | grep_all -x "MISSING jq: brew install jq"'

run_preflight plan bogus
assert "unknown need exits 2" '[ "$rc" = "2" ]'

# plan --spec reads the needs from ## Verification plan. Other sections never add a need.
fresh_bin; ln -s "$(command -v awk)" "$stub_bin/awk"; rm -f "$stub_bin/vhs"
printf '%s\n' '## Goal' 'Record a terminal recording with vhs later.' '## Verification plan' \
  '1. `unit tests`: run the tests. Evidence: a log.' '2. `page`: a screenshot of the web page at 375 px.' '## Decisions' 'None' >"$work_dir/web-spec.md"
run_preflight plan --spec "$work_dir/web-spec.md"
assert "P7: with no vhs on PATH, plan --spec passes for a plan without a terminal step" '[ "$rc" = "0" ] && echo "$output" | grep_all -x "needs: web"'
printf '%s\n' '## Verification plan' '1. `cli`: a terminal recording of the run.' >"$work_dir/terminal-spec.md"
run_preflight plan --spec "$work_dir/terminal-spec.md"
assert "P7: a terminal step with no vhs exits 1" '[ "$rc" = "1" ] && echo "$output" | grep_all -x "MISSING vhs: brew install vhs"'
printf '%s\n' '## Verification plan' '1. `tests`: run them.' >"$work_dir/plain-spec.md"
rc=0; output="$(PATH="$stub_bin" /bin/bash "$preflight" plan --spec "$work_dir/plain-spec.md" 2>&1)" || rc=$?
assert "P7: a plan with no tool word needs none, on bash 3.2" '[ "$rc" = "0" ] && [ "$output" = "needs: none" ]'
printf '%s\n' '## Goal' 'x' >"$work_dir/no-plan.md"
run_preflight plan --spec "$work_dir/no-plan.md"
assert "P7: a spec with no verification plan exits 2" '[ "$rc" = "2" ] && echo "$output" | grep_all "no ## Verification plan"'
finish
