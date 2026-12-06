#!/usr/bin/env bash
# Usage: tests/run-evals.sh <claude plugin eval args...>
# Runs the plugin evals from a staged copy of the plugin, so the stubs below never touch the repository.
# It replaces preflight.sh with a stub that prints OK: the sandbox hides git and claude, so the real
# base check can never pass there (preflight has its own test). It fills the placeholders
# __WEEK_FIXTURE__ (the staged tests/fixtures/week), __FIXTURES__ (the staged tests/fixtures), and __PLUGIN_ROOT__ (the staged plugin root). The eval vault is the sandbox working directory (case env sets it to "."):
# the sandbox lets a run write only there.
set -euo pipefail
repo_root="${BASH_SOURCE[0]:-$0}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]:-$0}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
# Retro P9: the eval sandbox refuses to start while ~/.ssh holds a symbolic link (docs/roadmap.md). Say so in a line
# that an "- allowed skip:" spec line can match, and never point HOME at a temp folder to get past the check.
ssh_links="$(find "$HOME/.ssh/" -mindepth 1 -type l 2>/dev/null || true)"  # expected: no ~/.ssh folder, or an unreadable part, keeps the links found
if [ -n "$ssh_links" ]; then
  echo "SKIP plugin evals (~/.ssh holds a symbolic link): the claude plugin eval sandbox cannot start. First link: ${ssh_links%%$'\n'*} (see docs/roadmap.md)"
  exit 0
fi
stage_dir="$(mktemp -d)"
trap 'rm -rf "$stage_dir"' EXIT

mkdir -p "$stage_dir/plugin"
tar -C "$repo_root" --exclude=.git --exclude=evals/results --exclude=tests/tmp --exclude=tests/spikes -cf - . | tar -C "$stage_dir/plugin" -xf -
# The sandbox also blocks binding a local port, so check-page-width.sh gets a stub. It prints 375, unless the
# case env sets EVAL_WSTACK_STUB_WIDTH_FIRST: then the first call per page prints that width and exits 1.
cat > "$stage_dir/plugin/scripts/check-page-width.sh" <<'STUB'
#!/usr/bin/env bash
call_marker="$(dirname "$1")/.width-check-called"
if [ -n "${EVAL_WSTACK_STUB_WIDTH_FIRST:-}" ] && [ ! -e "$call_marker" ]; then
  touch "$call_marker"; echo "$EVAL_WSTACK_STUB_WIDTH_FIRST"; exit 1
fi
echo 375
STUB
# preflight.sh stub: base prints OK. With EVAL_WSTACK_STUB_PLAN_MISSING set, plan reports a missing tool.
cat > "$stage_dir/plugin/scripts/preflight.sh" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = plan ] && [ -n "${EVAL_WSTACK_STUB_PLAN_MISSING:-}" ]; then
  echo "MISSING playwright-cli: npm i -g @playwright/cli@0.1.24"; exit 1
fi
echo "OK preflight stubbed for evals"
STUB
for prompt_file in "$stage_dir"/plugin/evals/*/prompt.md; do
  sed -i '' -e "s|__WEEK_FIXTURE__|$stage_dir/plugin/tests/fixtures/week|g" -e "s|__FIXTURES__|$stage_dir/plugin/tests/fixtures|g" -e "s|__PLUGIN_ROOT__|$stage_dir/plugin|g" "$prompt_file"
done

# Pass --json <file> to keep the results: the staged copy is deleted on exit.
env -u HERDR_ENV -u HERDR_WORKSPACE_ID -u HERDR_TAB_ID -u HERDR_PANE_ID \
  claude plugin eval "$stage_dir/plugin" --runs 1 --trust-plugin --no-publish --ablation none \
  --allow-tools Bash Write Edit "$@"
