#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
diagram_dir="$repo_root/docs/diagrams"
readme="$repo_root/README.md"

# Git keeps no file times, so the test renders each source and checks the committed svg holds every label.
render_possible=1
if ! command -v playwright-cli >/dev/null 2>&1; then
  echo "SKIP render cases: playwright-cli not found"; render_possible=0
elif ! curl -fs -m 20 -r 0-0 -o /dev/null "https://cdn.jsdelivr.net/npm/@excalidraw/utils@0.1.8/dist/prod/index.js"; then
  echo "SKIP render cases: cdn.jsdelivr.net not reachable"; render_possible=0
fi

for name in pipeline launcher; do
  source_file="$diagram_dir/$name.excalidraw"
  svg_file="$diagram_dir/$name.svg"
  assert "$name.excalidraw exists" '[ -f "$source_file" ]'
  assert "$name.svg is committed" '[ -f "$svg_file" ]'
  [ -f "$source_file" ] && [ -f "$svg_file" ] || continue
  labels_missing=0
  while IFS= read -r label_line; do
    [ -n "$label_line" ] || continue
    grep -qF -- "$label_line" "$svg_file" || { echo "    missing label: $label_line"; labels_missing=1; }
  done < <(jq -r '.elements[] | select(.type=="text") | .text' "$source_file" | tr -d '\r')
  assert "$name.svg holds every label of its source" '[ "$labels_missing" -eq 0 ]'
  if [ "$render_possible" -eq 1 ]; then
    render_exit=0
    render_output="$(bash "$repo_root/scripts/render-excalidraw.sh" "$source_file" "$work_dir/$name.svg" 2>&1)" || render_exit=$?
    if [ "$render_exit" -eq 2 ]; then echo "SKIP render of $name: $render_output"
    else assert "$name.excalidraw renders (exit 0)" '[ "$render_exit" -eq 0 ]'
    fi
  fi
done

assert "CLAUDE.md lists stack as user-invoked" 'grep -F "disable-model-invocation" "$repo_root/CLAUDE.md" | grep_all -F "\`stack\`"'
bare_script_refs=0
for stack_file in SKILL.md references/build.md references/run.md; do
  # each scripts/ path on its own, so a full path cannot hide a bare one on the same line
  grep -oE '[^[:space:]"`(]*scripts/' "$repo_root/skills/stack/$stack_file" | grep -vxF '${CLAUDE_PLUGIN_ROOT}/scripts/' >/dev/null && bare_script_refs=1
done
assert "stack skills name scripts only as CLAUDE_PLUGIN_ROOT paths" '[ "$bare_script_refs" -eq 0 ]'
build_skill="$repo_root/skills/stack/references/build.md"
run_skill="$repo_root/skills/stack/references/run.md"
assert "R148: build-stack loops on stack-build.sh and names exit codes 0, 4, 3, 1, and 2" \
  'grep -qF "scripts/stack-build.sh\" --vault \"<vault>\" --tree \"<tree>\"" "$build_skill" && grep -qF -- "- 0: " "$build_skill" && grep -qF -- "- 4: " "$build_skill" && grep -qF -- "- 3: " "$build_skill" && grep -qF -- "- 1 or 2: " "$build_skill"'
assert "R148: build-stack runs no build step script itself" \
  '! grep -qE "stack-(plan|render|confirm-tree)\.sh|stack_(table|records)\.py" "$build_skill"'
assert "R148: the build-stack flags take the id from --id, and --forget uninstalls the hooks first (R134)" \
  'grep -qF "stack-build.sh\" --tree \"<tree>\" --id" "$build_skill" && grep -F -- "- \`--forget\`: " "$build_skill" | grep_all -E "uninstall <stack id>.*, then .*<stack id> --forget"'
assert "R155: build-stack and verify.md stop when a next command exits non-zero, and build-stack has no --skip-hooks" \
  'grep -F -- "- 3: " "$build_skill" | grep_all -F "If a command exits non-zero, print its output and stop." && grep -qF "If a command exits non-zero, stop again with the reason \`stack approval needed: <the command>: <its output>\`." "$repo_root/skills/start-task/references/verify.md" && ! grep -qF -- "--skip-hooks" "$build_skill"'
assert "R155: run-stack rebuilds once per call" \
  'grep -F -- "- 5: " "$run_skill" | grep_all -F "If step 2 exits 5 again, print the output and stop."'
assert "R150: run-stack takes the id from --id and runs the build loop on exit 5" \
  'grep -qF "stack-build.sh\" --tree \"<tree>\" --id" "$run_skill" && grep -F -- "- 5: " "$run_skill" | grep_all -F "The build loop"'
verify_md="$repo_root/skills/start-task/references/verify.md"
assert "verify.md names the stack check kind and keeps the no-ask rule" 'grep -qF "kind \`stack\`" "$verify_md" && grep -qF "Never ask the user between tries." "$verify_md"'
assert "R152: verify.md builds the stack with the task flags and stops on each approval" \
  'grep -qF "stack-build.sh\" --vault \"\$vault\" --tree \"<repository folder>\" --task <task_id> --task-dir \"\$task_dir\"" "$verify_md" && grep -qF "stack approval needed: <each next: and choose line>" "$verify_md"'
assert "R150: verify.md runs stack-build.sh again on stack-run exit 3 or 5, and never rebuilds with stack-up.sh" \
  'grep -F -- "- 3 or 5: " "$verify_md" | grep_all -F "Run \`stack-build.sh\` again" && ! grep -qF "stack-up.sh" "$verify_md"'
assert "capture-evidence has a Stack check section with the bundle path" 'grep -qx "### Stack check" "$repo_root/skills/capture-evidence/SKILL.md" && grep -qF "/tmp/wstack-evidence/<task_id>/stack" "$repo_root/skills/capture-evidence/SKILL.md"'
assert "R150: the stack check empties the bundle of an earlier try" \
  'grep -qF -- "--bundle \"/tmp/wstack-evidence/<task_id>/stack\" --fresh-bundle" "$repo_root/skills/capture-evidence/SKILL.md"'
assert "README.md exists" '[ -f "$readme" ]'
assert "README names the continue-work hand-off, the retro drift check, and the init-service contract offer" 'grep -qF "it prints \`cd \"<workspace_cwd>\" && claude \"/wstack:start-task --task <task_id>\"\`" "$readme" && grep -qF "drift check of the service contract" "$readme" && grep -qF "<retro>.contract-before.yaml" "$readme" && grep -qF "asks whether to launch a contract task" "$readme"'
assert "spec.md names pause.md, pause-<time>.md, paused_from, and the retro drift walk" 'spec="$repo_root/docs/spec.md"; grep -qF "  pause.md " "$spec" && grep -qF "  pause-<time>.md " "$spec" && grep -qF "paused_from: " "$spec" && grep -qF -- "- Drift walk:" "$spec" && grep -qF -- "- Contract write:" "$spec"'
design="$repo_root/docs/superpowers/specs/2026-11-26-phone-first-diagrams-design.md"
assert "spec.md keeps the diagram figure in the text column" 'grep -qF "Only the box that holds the SVG can grow" "$repo_root/docs/spec.md" && ! grep -qF "A figure can grow" "$repo_root/docs/spec.md"'
if [ -f "$design" ]; then
  assert "the phone-first design keeps the figure in the column and names the card grid" 'grep -qF "Only the box that holds the SVG can grow" "$design" && grep -qF "minmax(min(340px, 100%), 1fr)" "$design" && ! grep -qF "minmax(320px, 1fr)" "$design" && ! grep -qF "figure can grow past" "$design"'
else
  echo "SKIP design check: $design is not here (docs/superpowers is local only)"
fi
assert "CHANGELOG has a 0.1.0 entry dated today or earlier" 'grep -qE "^## 0\.1\.0 - [0-9]{4}-[0-9]{2}-[0-9]{2}$" "$repo_root/CHANGELOG.md"'
for name in pipeline launcher; do
  assert "README embeds docs/diagrams/$name.svg" 'grep -qF "](docs/diagrams/$name.svg)" "$readme"'
done

# every install line in the README must come from preflight.sh
install_missing=0
while IFS= read -r install_line; do
  grep -qF -- "$install_line" "$repo_root/scripts/preflight.sh" || { echo "    not in preflight.sh: $install_line"; install_missing=1; }
done < <(grep -E '^(brew |npm i |mise |xcode-select|claude update|playwright-cli install-browser|cf auth login)' "$readme" || true)
assert "README install lines all appear in preflight.sh" '[ "$install_missing" -eq 0 ]'
assert "README has install lines to check" 'grep -qE "^brew " "$readme"'
assert "README needs no plugin but wstack, names plannotator as optional, and credits answer-me-with-html" \
  '[ "$(grep -cE "^claude plugin install " "$readme")" = "2" ] && grep -qF "claude plugin install wstack@wstack" "$readme" && grep -qF "claude plugin install plannotator@plannotator" "$readme" && grep -qF "The plannotator plugin is optional" "$readme" && grep -qF "inspired by [answer-me-with-html]" "$readme"'
# one task page: no shipped text names the removed pages or a merge in Deliver (templates/wStack.yaml is the user's to edit)
assert "README, spec, skills, agents, and evals name no review page, spec.html, review.html, or a merge in Deliver" \
  '! grep -rnE "review page|review\.html|spec\.html|a merge included" "$readme" "$repo_root/docs/spec.md" "$repo_root/skills" "$repo_root/agents" "$repo_root/evals"'
assert "spec.md describes task.md, work/, and the task page sections with their anchors" \
  'spec="$repo_root/docs/spec.md"; grep -qF "  task.md " "$spec" && grep -qF "  work/" "$spec" && grep -qF "#develop-details" "$spec" && grep -qF "#review-points" "$spec" && grep -qF "### 7.7 Audit: /wstack:start-task --task <task_id>" "$spec"'

finish
