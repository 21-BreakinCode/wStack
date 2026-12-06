#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
render="$repo_root/scripts/render-page.sh"
export HOME="$work_dir/home"; mkdir -p "$HOME"; unset AM_HOME  # the default theme must not come from this Mac's answer-me-with-html
printf '# Title\n\n## Goal\n\nShort text.\n' > "$work_dir/draft.md"

# fake page CLI that fails
echo 'process.exit(3)' > "$work_dir/fail.mjs"
fail_exit=0
fail_output="$(WSTACK_PAGE_CLI="$work_dir/fail.mjs" bash "$render" "$work_dir/draft.md" "$work_dir/out.html" 2>&1)" || fail_exit=$?
assert "render failure exits 2" '[ "$fail_exit" -eq 2 ]'
assert "render failure points at the errors above" '[[ "$fail_output" == *"render failed: read the errors above"* ]]'

# page CLI path that does not exist
missing_exit=0
WSTACK_PAGE_CLI="$work_dir/none.mjs" bash "$render" "$work_dir/draft.md" "$work_dir/out.html" >/dev/null 2>&1 || missing_exit=$?
assert "missing page CLI exits 2" '[ "$missing_exit" -eq 2 ]'

# missing draft
nodraft_exit=0
WSTACK_PAGE_CLI="$work_dir/fail.mjs" bash "$render" "$work_dir/none.md" "$work_dir/out.html" >/dev/null 2>&1 || nodraft_exit=$?
assert "missing draft exits 2" '[ "$nodraft_exit" -eq 2 ]'

# a draft error: the bundled CLI names the line, and no page is written
printf -- '---\ntemplate: doc\n---\n## Pick\n\n```ask\nWhich one?\n* Alpha\n* Beta\n```\n' > "$work_dir/bad.md"
bad_exit=0
bad_output="$(bash "$render" "$work_dir/bad.md" "$work_dir/bad.html" 2>&1)" || bad_exit=$?
assert "a draft error exits 2, names the line, and writes no page" '[ "$bad_exit" -eq 2 ] && [[ "$bad_output" == *"✗ L"* ]] && [ ! -e "$work_dir/bad.html" ]'

# fake page CLI that writes a page; the width check decides the exit code
cat > "$work_dir/fake.mjs" <<'JS'
import { writeFileSync } from "node:fs";
const out = process.argv[process.argv.indexOf("-o") + 1];
const wide = process.env.FAKE_WIDE === "1";
writeFileSync(out, `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><body>${wide ? '<table style="width:900px"><tr><td>x</td></tr></table>' : "<p>ok</p>"}`);
JS
if command -v playwright-cli >/dev/null 2>&1 && command -v node >/dev/null 2>&1; then
  fit_exit=0
  WSTACK_PAGE_CLI="$work_dir/fake.mjs" bash "$render" "$work_dir/draft.md" "$work_dir/fit.html" >/dev/null 2>&1 || fit_exit=$?
  assert "fake render that fits exits 0" '[ "$fit_exit" -eq 0 ] && [ -f "$work_dir/fit.html" ]'
  wide_exit=0
  wide_output="$(FAKE_WIDE=1 WSTACK_PAGE_CLI="$work_dir/fake.mjs" bash "$render" "$work_dir/draft.md" "$work_dir/wide.html" 2>&1)" || wide_exit=$?
  assert "fake render that is too wide exits 1 and prints the width" '[ "$wide_exit" -eq 1 ] && [[ "$wide_output" == *9* ]]'
  real_exit=0
  bash "$render" "$work_dir/draft.md" "$work_dir/real/spec.html" >/dev/null 2>&1 || real_exit=$?
  assert "real render fits at 375 and creates the folder" '[ "$real_exit" -eq 0 ] && [ -s "$work_dir/real/spec.html" ]'
else
  echo "SKIP width-check cases: playwright-cli or node missing"
fi

missing_theme_exit=0
WSTACK_PAGE_CLI="$work_dir/fail.mjs" bash "$render" "$work_dir/draft.md" "$work_dir/x.html" --theme-file "$work_dir/none.json" >/dev/null 2>&1 || missing_theme_exit=$?
assert "missing theme file exits 2" '[ "$missing_theme_exit" -eq 2 ]'
mkdir -p "$work_dir/no-theme/scripts"
cp "$render" "$work_dir/no-theme/scripts/"
no_default_exit=0
no_default_output="$(WSTACK_PAGE_CLI="$work_dir/fail.mjs" bash "$work_dir/no-theme/scripts/render-page.sh" "$work_dir/draft.md" "$work_dir/x.html" 2>&1)" || no_default_exit=$?
assert "missing default night-shift.json exits 2 and names it" '[ "$no_default_exit" -eq 2 ] && [[ "$no_default_output" == *"night-shift.json"* ]]'
unknown_arg_exit=0
WSTACK_PAGE_CLI="$work_dir/fail.mjs" bash "$render" "$work_dir/draft.md" "$work_dir/x.html" --bogus >/dev/null 2>&1 || unknown_arg_exit=$?
assert "unknown third argument exits 2" '[ "$unknown_arg_exit" -eq 2 ]'

theme_exit=0
bash "$render" "$work_dir/draft.md" "$work_dir/themed.html" --theme-file "$repo_root/themes/night-shift.json" >/dev/null 2>&1 || theme_exit=$?
assert "render with --theme-file carries the theme name" '[ "$theme_exit" -le 1 ] && [ -s "$work_dir/themed.html" ] && grep -q "data-theme=\"night-shift\"" "$work_dir/themed.html"'
printf '# Pick\n\n## Choice\n\n```ask\nWhich one?\n* Alpha\n- Beta\n```\n' > "$work_dir/ask.md"
bash "$render" "$work_dir/ask.md" "$work_dir/default.html" >/dev/null 2>&1 || true
assert "a render with no theme file uses Night Shift" 'grep -q "data-theme=\"night-shift\"" "$work_dir/default.html"'
mkdir -p "$HOME/.answer-me-with-html/themes"; cp "$repo_root/themes/night-shift.json" "$HOME/.answer-me-with-html/themes/cr-nightshift.json"
bash "$render" "$work_dir/draft.md" "$work_dir/am.html" >/dev/null 2>&1 || true
assert "with answer-me-with-html installed, the default is its cr-nightshift theme" 'grep -q "data-theme=\"cr-nightshift\"" "$work_dir/am.html"'
mkdir -p "$work_dir/am-home/themes"; mv "$HOME/.answer-me-with-html/themes/cr-nightshift.json" "$work_dir/am-home/themes/"
AM_HOME="$work_dir/am-home" bash "$render" "$work_dir/draft.md" "$work_dir/am-home.html" >/dev/null 2>&1 || true
assert "AM_HOME picks the theme folder, as answer-me-with-html does" 'grep -q "data-theme=\"cr-nightshift\"" "$work_dir/am-home.html"'
finish
