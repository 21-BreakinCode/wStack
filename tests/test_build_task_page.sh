#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_root="$(mktemp -d)"
trap 'rm -rf "$work_root"' EXIT
build="$repo_root/scripts/build-task-page.sh"
page_home="$work_root/home"  # HOME for page builds
page_for() { echo "$page_home/.wstack/pages/$1/task.html"; }  # <case name>

make_task() {  # <name> <work type> <review.md: yes|template|no> <with diagram: yes|no>: prints the work/ folder
  local work="$work_root/$1/task/work"
  mkdir -p "$work"
  sed -e 's/^task_id: demo-task/task_id: 2026-01-01-sample/' -e "s/^work_type: code/work_type: $2/" "$repo_root/tests/fixtures/page-head/spec.md" > "$work/spec.md"
  case "$3" in
    yes) cp "$repo_root/tests/fixtures/review/review.md" "$work/review.md" ;;
    template) sed 's/{{task_id}}/2026-01-01-sample/' "$repo_root/templates/review.md" > "$work/review.md" ;;
  esac
  [ "$4" = no ] || cp "$repo_root/tests/fixtures/review/diagram.excalidraw" "$work/"
  echo "$work"
}
line_of() { grep -n "$2" "$1" | head -n 1 | cut -d: -f1; }
nav_anchors_of() { grep -o '<nav class="wstack-nav".*</nav>' "$1" | grep -o 'href="#[^"]*"' | sed -e 's/^href="#//' -e 's/"$//'; }
ask_count() { grep -c '```ask' "$1" || true; }
in_section() {  # <page> <line> <anchor> <next anchor or "">: the line sits between the two marker headings
  local start end
  start="$(line_of "$1" "<h2 id=\"$3\"")"
  end="$(line_of "$1" "<h2 id=\"$4\"" || true)"
  [ -n "$start" ] && [ "$2" -gt "$start" ] && { [ -z "$4" ] || [ "$2" -lt "$end" ]; }
}

# fake page CLI: one <h2> per "## " line and one <p> per other line, so the page keeps the draft order
fake_cli="$work_root/fake-page.mjs"
cat > "$fake_cli" <<'JS'
import { readFileSync, writeFileSync } from "node:fs";
const draft = readFileSync(process.argv[3], "utf8");
const out = process.argv[process.argv.indexOf("-o") + 1];
const escape = (text) => text.replace(/&/g, "&amp;").replace(/</g, "&lt;");
const title = (draft.match(/^title: (.*)$/m) || [null, ""])[1];
const body = draft.split("\n").filter((line) => line.trim()).map((line) => line.startsWith("## ") ? `<h2>${escape(line.slice(3))}</h2>` : `<p>${escape(line)}</p>`).join("\n");
writeFileSync(out, `<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>${escape(title)}</title>\n</head>\n<body>\n${body}\n</body></html>\n`);
JS
fake_build() {  # <case name> <work dir> <build args...>: build with the fake page CLI; sets build_exit
  local name="$1" work="$2"
  shift 2
  build_exit=0
  HOME="$page_home" WSTACK_PAGE_CLI="$fake_cli" bash "$build" --task-dir "$work" --work-dir "$work_root/$name/tmp" --page "$(page_for "$name")" "$@" >/dev/null 2>&1 || build_exit=$?
}

# bad calls and a broken diagram need no page
broken="$(make_task broken code yes yes)"
echo '{}' > "$broken/diagram.excalidraw"
fake_build broken "$broken" --active develop
assert "broken diagram exits 1" '[ "$build_exit" -eq 1 ]'
assert "broken diagram writes no page" '[ ! -e "$(page_for broken)" ]'
missing_page_exit=0
bash "$build" --task-dir "$broken" --work-dir "$work_root/broken/tmp" --active design >/dev/null 2>&1 || missing_page_exit=$?
assert "missing --page exits 2" '[ "$missing_page_exit" -eq 2 ]'
fake_build badactive "$broken" --active ship
assert "unknown --active exits 2" '[ "$build_exit" -eq 2 ] && [ ! -e "$(page_for badactive)" ]'
nospec="$(make_task nospec code yes no)"
rm "$nospec/spec.md"
fake_build nospec "$nospec" --active design
assert "missing spec.md exits 2" '[ "$build_exit" -eq 2 ] && [ ! -e "$(page_for nospec)" ]'

# design only
design="$(make_task design code no no)"
printf '\n## Decisions\n\n- Keep the old route.\n' >> "$design/spec.md"
fake_build design "$design" --active design
page="$(page_for design)"
assert "page title is the task id" 'grep -q "<title>2026-01-01-sample</title>" "$page"'
assert "design only: nav has one link" '[ "$(nav_anchors_of "$page")" = "design" ]'
assert "design page holds no ask: the Inbox asks the approve question" '[ "$(ask_count "$page")" -eq 0 ] && ! grep -qF "$(bash "$repo_root/scripts/page-head.sh" question spec "$design")" "$page"'
assert "spec.md Decisions heading renamed in the page" 'grep -q "<h2>Spec choices</h2>" "$page" && ! grep -q "<h2[^>]*>Decisions</h2>" "$page"'
assert "no plan-review.md: no Plan review block" '! grep -qF "Plan review" "$page"'
planned="$(make_task planned code no no)"
printf '\n## Verification plan\n\n- `unit tests`: exit 0. Evidence: check-unit.txt\n\n## Decisions\n\n- Keep the old route.\n' >> "$planned/spec.md"
printf -- '---\nweak_checks: 1\n---\n\n- cannot-fail: `unit tests`: the rule exit 0 holds for an empty suite\n' > "$planned/plan-review.md"
fake_build planned "$planned" --active design
page="$(page_for planned)"
plan_item_line="$(line_of "$page" "cannot-fail: ")"
assert "plan-review.md: its count and items sit under the Verification plan" '[ -n "$plan_item_line" ] && [ "$plan_item_line" -gt "$(line_of "$page" "<h2>Verification plan</h2>")" ] && [ "$plan_item_line" -lt "$(line_of "$page" "<h2>Spec choices</h2>")" ] && grep -qF "Weak checks: 1" "$page"'
assert "plan-review.md: no extra nav link" '[ "$(nav_anchors_of "$page")" = "design" ]'
printf '\n## Verification plan\n\n- `lint`: exit 0. Evidence: check-lint.txt\n' >> "$design/spec.md"
cp "$planned/plan-review.md" "$design/"
fake_build plan-last "$design" --active design
plan_item_line="$(line_of "$(page_for plan-last)" "cannot-fail: ")"
assert "plan-review.md: a plan that ends the spec still gets the items" '[ -n "$plan_item_line" ] && [ "$plan_item_line" -gt "$(line_of "$(page_for plan-last)" "<h2>Verification plan</h2>")" ]'
template="$(make_task template code template no)"
fake_build template "$template" --active design
assert "review.md with no result and no finding: no Develop details" '[ "$(nav_anchors_of "$(page_for template)")" = "design" ]'

# develop: review.md with a result, a diagram that cannot load, sleep rows
develop="$(make_task develop code yes yes)"
cat > "$develop/sleep-decisions.md" <<'EOF'
| Topic | Decision | Options with pros and cons | Impact scope |
|---|---|---|---|
| Log level | info | info: quiet. debug: noisy | low: logs only, undo by config |
| Retry limit | 5 | 3: old code. 5: contract | high: every client call, undo by config |
| Cache time | 60 s | 30 s: fresh. 60 s: cheap | medium: one endpoint, undo by config |
| Timeout | 10 s | 5 s: fast fail. 10 s: fewer errors | high: every call, undo by config |
EOF
develop_output="$(HOME="$page_home" WSTACK_PAGE_CLI="$fake_cli" WSTACK_EXCALIDRAW_BUNDLE_URL="http://127.0.0.1:1/none.js" bash "$build" --task-dir "$develop" --work-dir "$work_root/develop/tmp" --page "$(page_for develop)" --active develop 2>&1)" || true
page="$(page_for develop)"
assert "review.md with a result adds Develop details" '[ "$(nav_anchors_of "$page" | tr "\n" " ")" = "design develop-details decisions " ]'
assert "review.md Decisions heading renamed in the page" 'grep -q "<h2>Choices and undo</h2>" "$page" && [ "$(grep -c "<h2[^>]*>Decisions</h2>" "$page")" -eq 1 ]'
assert "sleep rows sort high before medium before low" '[ "$(line_of "$page" "| Retry limit")" -lt "$(line_of "$page" "| Timeout")" ] && [ "$(line_of "$page" "| Timeout")" -lt "$(line_of "$page" "| Cache time")" ] && [ "$(line_of "$page" "| Cache time")" -lt "$(line_of "$page" "| Log level")" ]'
ship_question="$(bash "$repo_root/scripts/page-head.sh" question ship "$develop")"
assert "develop page holds no ask: the Inbox asks the ship question" '[ "$(ask_count "$page")" -eq 0 ] && ! grep -qF "$ship_question" "$page"'
assert "develop page has the Result panel and the ship table" 'grep -qF "Ready to deliver" "$page" && grep -qF "open a pull request" "$page"'
assert "offline diagram says it was not rendered and warns" 'grep -q "Diagram not rendered:" "$page" && [[ "$develop_output" == *"warning: diagram not rendered"* ]]'
assert "vault folder has no svg" '[ -z "$(find "$develop" -name "*.svg")" ]'

# review points: audit.md, a head-only sleep file
review="$(make_task review code yes no)"
printf -- '---\ntask_id: 2026-01-01-sample\n---\n\n## Review points\n\nHead abc1234: 0 mismatches, 0 comments, 0 failed checks.\n\n## Alignment\n\nThe pull request matches the spec.\n\n## Mismatches\n\nNone.\n' > "$review/audit.md"
printf '| Topic | Decision | Options with pros and cons | Impact scope |\n|---|---|---|---|\n' > "$review/sleep-decisions.md"
fake_build review "$review" --active review
page="$(page_for review)"
assert "audit.md adds Review points" '[ "$(nav_anchors_of "$page" | tr "\n" " ")" = "design develop-details review-points " ] && grep -q "The pull request matches the spec." "$page"'
assert "audit.md keeps its Alignment and Mismatches labels under the Review points marker" '[ "$(grep -c "<h2[^>]*>Review points</h2>" "$page")" -eq 1 ] && in_section "$page" "$(line_of "$page" "<h2>Alignment</h2>")" review-points "" && grep -q "<h2>Mismatches</h2>" "$page"'
assert "empty sleep-decisions.md: no Decisions link" '! grep -q "href=\"#decisions\"" "$page" && ! grep -q "<h2[^>]*>Decisions</h2>" "$page"'
assert "review page holds no ask" '[ "$(ask_count "$page")" -eq 0 ]'
fake_build review-ask "$review" --active review --ask "$work_root/ask.md"
assert "--ask is gone: the build exits 2" '[ "$build_exit" -eq 2 ]'
# away: away-decisions.md, Timeline, Queue (held names, contract entries), old file fallback, unreadable contract
night_workspace="$work_root/night-workspace"
mkdir -p "$night_workspace"
night="$(make_task night code yes no)"
sed -i.bak "s|^workspace_cwd:.*|workspace_cwd: $night_workspace|" "$night/spec.md"
rm "$night/spec.md.bak"
cp "$develop/sleep-decisions.md" "$night/away-decisions.md"
printf -- '---\ntask_id: 2026-01-01-sample\nstarted_at: 2026-12-06T22:10:00+08:00\n---\n\n## Steps\n\n- 2026-12-06T22:11:00+08:00 step wrote the parser\n- 2026-12-06T22:30:00+08:00 retry test failed once | rerun\n- 2026-12-06T22:40:00+08:00 stop needs a human\n' > "$night/run-log.md"
printf -- '---\ntask_id: 2026-01-01-sample\ntargets: [{"target":"api","url":"u"},"web"]\nheld: ["open a pull request","docs","api"]\n---\n\n## What shipped\n\nx\n' > "$night/report.md"
night_home="$work_root/night-home"
mkdir -p "$night_home/.wstack"
cat > "$night_home/.wstack/risk-contract.json" <<EOF
[
 {"time":"2026-12-06T21:00:00+08:00","level":1,"category":"push","source":"night","command":"git push before start","cwd":"$night_workspace","decision":"proceed","reason":"r"},
 {"time":"2026-12-06T23:00:00+08:00","level":2,"category":"push","source":"queue","command":"git push origin main","cwd":"$night_workspace","decision":"hold","reason":"r"},
 {"time":"2026-12-06T23:10:00+08:00","level":3,"category":"merge","source":"judge","command":"gh pr merge 5","cwd":"$night_workspace","decision":"stop","reason":"r"},
 {"time":"2026-12-06T23:20:00+08:00","level":1,"category":"stack","source":"night","command":"stack approve api","cwd":"$night_workspace","decision":"proceed","reason":"r"},
 {"time":"2026-12-06T23:30:00+08:00","level":1,"category":"edit","source":"judge","command":"touch plain-step","cwd":"$night_workspace","decision":"proceed","reason":"r"},
 {"time":"2026-12-06T23:50:00+08:00","level":2,"category":"push","source":"queue","command":"echo \`date\`\\nls | wc","cwd":"$night_workspace","decision":"hold","reason":"r"},
 {"time":"2026-12-06T23:40:00+08:00","level":2,"category":"push","source":"queue","command":"git push other","cwd":"$work_root/elsewhere","decision":"hold","reason":"r"}
]
EOF
night_build_exit=0
HOME="$night_home" WSTACK_PAGE_CLI="$fake_cli" bash "$build" --task-dir "$night" --work-dir "$work_root/night/tmp" --page "$(page_for night)" --active review >/dev/null 2>&1 || night_build_exit=$?
page="$(page_for night)"
assert "night build exits 0" '[ "$night_build_exit" -eq 0 ]'
assert "nav order: decisions, timeline, queue" '[ "$(nav_anchors_of "$page" | tr "\n" " ")" = "design develop-details review-points decisions timeline queue " ]'
assert "away-decisions.md rows fill Decisions" 'grep -q "| Retry limit" "$page"'
assert "timeline has one row per step line, pipes in a step become slashes" '[ "$(grep -c "^<p>| 2026-12-06T22:[0-9:+]* | \(step\|retry\|stop\) |" "$page")" -eq 3 ] && grep -qF "failed once / rerun" "$page"'
assert "queue lists held names first, multi-word names whole, shipped targets dropped" '! grep -qF "Waiting for your Ship | api" "$page" && [ "$(line_of "$page" "Waiting for your Ship | open a pull request")" -lt "$(line_of "$page" "| Held |")" ] && grep -qF "Waiting for your Ship | docs" "$page"'
assert "queue lists contract Held, Stopped, and night Went on of this workspace since the start" 'grep -qF "| Held | \`git push origin main\` | level 2 |" "$page" && grep -qF "| Stopped | \`gh pr merge 5\` | level 3 |" "$page" && grep -qF "| Ran while away | \`stack approve api\` | level 1 |" "$page"'
assert "queue order: held names, Held and Stopped, then Ran while away" '[ "$(line_of "$page" "Waiting for your Ship | docs")" -lt "$(line_of "$page" "| Held |")" ] && [ "$(line_of "$page" "| Stopped |")" -lt "$(line_of "$page" "| Ran while away |")" ] && [ "$(line_of "$page" "| Held |")" -lt "$(line_of "$page" "| Ran while away |")" ]'
assert "queue cell: backticks become quotes, newline and pipe cannot break the row" 'grep -qF "| Held | \`echo '"'"'date'"'"' ls / wc\` | level 2 |" "$page"'
assert "queue skips old entries, judge Went on, and other workspaces" '! grep -qF "git push before start" "$page" && ! grep -qF "touch plain-step" "$page" && ! grep -qF "git push other" "$page"'
in_night_queue="$(awk '/^## Queue$/ { q = 1 } q' "$work_root/night/tmp/task-draft.md")"
assert "queue draft keeps the 3 column table" '[ "$(grep -c "^| Group | Step | Level |$" <<<"$in_night_queue")" -eq 1 ]'

# old file name still read; a task with no log, no report, and no contract has no Timeline or Queue
oldname="$(make_task oldname code yes no)"
cp "$develop/sleep-decisions.md" "$oldname/sleep-decisions.md"
fake_build oldname "$oldname" --active review
assert "old sleep-decisions.md still fills Decisions; no Timeline, no Queue" '[ "$(nav_anchors_of "$(page_for oldname)" | tr "\n" " ")" = "design develop-details review-points decisions " ]'
nightname="$(make_task nightname code yes no)"
cp "$develop/sleep-decisions.md" "$nightname/night-decisions.md"
fake_build nightname "$nightname" --active review
assert "old night-decisions.md (before 0.29.0) still fills Decisions" '[ "$(nav_anchors_of "$(page_for nightname)" | tr "\n" " ")" = "design develop-details review-points decisions " ]'

# an unreadable contract: the page still builds, with a one-line note
bad_home="$work_root/bad-home"
mkdir -p "$bad_home/.wstack"
echo '{not json' > "$bad_home/.wstack/risk-contract.json"
bad_exit=0
HOME="$bad_home" WSTACK_PAGE_CLI="$fake_cli" bash "$build" --task-dir "$night" --work-dir "$work_root/badcontract/tmp" --page "$work_root/badcontract.html" --active review >/dev/null 2>"$work_root/badcontract.err" || bad_exit=$?
assert "unreadable contract: page builds with the note and held names, and the warning is printed" '[ "$bad_exit" -eq 0 ] && grep -qF "queue: could not read the risk contract: " "$work_root/badcontract.html" && grep -qF "Waiting for your Ship | open a pull request" "$work_root/badcontract.html" && grep -q "could not read the risk contract" "$work_root/badcontract.err"'

missing_anchors=0
for case_name in design develop review; do
  for anchor in $(nav_anchors_of "$(page_for "$case_name")"); do
    grep -qF "<h2 id=\"$anchor\">" "$(page_for "$case_name")" || missing_anchors=$((missing_anchors + 1))
  done
done
assert "each nav link has a matching heading id" '[ "$missing_anchors" -eq 0 ]'
empty_markers=0
for case_name in design develop review; do
  # the next non-blank line after a marker heading is another "## " heading: an empty card
  empty_markers=$((empty_markers + $(awk '/^## (Design|Develop details|Review points|Decisions)$/ { marker = 1; next } marker && /^[ \t]*$/ { next } marker { if (/^## /) n++; marker = 0 } END { print n + 0 }' "$work_root/$case_name/tmp/task-draft.md")))
done
assert "no empty marker card" '[ "$empty_markers" -eq 0 ]'
assert "inactive design section has no Approve the spec heading" '! grep -q "Approve the spec" "$(page_for develop)" && ! grep -q "Approve the spec" "$(page_for review)"'
assert "css has position: sticky for the navbar" 'grep -q "position: sticky" "$page"'

# after Deliver: the status is in-review or delivered, so the rebuilt page has no ship ask and a current status line
for shipped_status in in-review delivered; do
  shipped="$(make_task "shipped-$shipped_status" code yes no)"
  bash "$repo_root/scripts/frontmatter-set.sh" "$shipped/spec.md" status "$shipped_status"
  fake_build "shipped-$shipped_status" "$shipped" --active develop
  page="$(page_for "shipped-$shipped_status")"
  assert "status $shipped_status: develop build has no ship ask and shows the status" '[ "$build_exit" -eq 0 ] && [ "$(ask_count "$page")" -eq 0 ] && ! grep -q "Ship this task?" "$page" && grep -qF "Status: $shipped_status" "$page" && grep -qF "Ready to deliver" "$page"'
done

# an open interact question goes to the Inbox, never onto the page
asked="$(make_task asked code yes no)"
printf ':::question\nWhich path does the retry take?\n\n- [ ] Worker\n- [ ] API\n:::\n' > "$asked/ask-2.md"
fake_build asked "$asked" --active develop
assert "an open ask-<n>.md is not on the page" '[ "$build_exit" -eq 0 ] && ! grep -q "Which path does the retry take?" "$(page_for asked)"'

# the bundled page CLI: the heading ids it makes, the diagram, and the layout at 375 and 1280 px
if ! command -v playwright-cli >/dev/null 2>&1 || ! command -v node >/dev/null 2>&1; then
  echo "SKIP real page cases: playwright-cli or node not found"
  finish; exit
fi
if ! curl -fs -m 20 -r 0-0 -o /dev/null "https://cdn.jsdelivr.net/npm/@excalidraw/utils@0.1.8/dist/prod/index.js"; then
  echo "SKIP real page cases: cdn.jsdelivr.net not reachable"
  finish; exit
fi
export HOME="$page_home"

# Opens a built page at a width and prints the result of each JS function, one per line, in order, in one browser
# session (a browser start takes seconds). A function that changes the page goes last. Test-only server and session.
source "$repo_root/scripts/lib/static_server.sh"
page_probe() {  # <page> <width> <js arrow function>...
  local page="$1" width="$2" js port session server_pid probe_origin="$PWD" probe_dir
  shift 2
  session="wstack-test-probe-$$-$width"
  probe_dir="$(mktemp -d)"
  static_server_start "$(dirname "$page")" "$probe_dir/server.log" || { echo "probe server failed: $(cat "$probe_dir/server.log")"; return 0; }
  server_pid="$static_server_pid" port="$static_server_port"
  cd "$probe_dir"  # playwright-cli writes .playwright-cli/ into its folder
  playwright-cli -s "$session" open "http://127.0.0.1:$port/$(basename "$page")" >/dev/null 2>&1 || true
  playwright-cli -s "$session" resize "$width" 500 >/dev/null 2>&1 || true
  for js in "$@"; do
    playwright-cli -s "$session" --raw eval "$js" 2>&1 | tr '\n' ' ' || true
    echo
  done
  playwright-cli -s "$session" close >/dev/null 2>&1 || true
  cd "$probe_origin"; rm -rf "$probe_dir"
  kill "$server_pid" 2>/dev/null || true
}
# JS: count nav links that are cut off at the right edge or whose target id is missing.
nav_problems_js='() => [...document.querySelectorAll(".wstack-nav a")].filter(a => a.getBoundingClientRect().right > innerWidth || !document.getElementById(a.getAttribute("href").slice(1))).length'
# JS: count toolbar buttons in view whose center point is covered by another layer.
covered_js='() => { const inView = (r) => r.left >= 0 && r.right <= innerWidth; const topAt = (el) => { const r = el.getBoundingClientRect(); const hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2); return hit === el || el.contains(hit); }; return [...document.querySelectorAll(".am-toolbar > *")].filter(el => { const r = el.getBoundingClientRect(); return r.width >= 4 && inView(r) && !topAt(el); }).length; }'
# JS: count visible Reply buttons. A page with no ask has none, because the Inbox carries the answer.
reply_js='() => [...document.querySelectorAll("[data-am=reply]")].filter(el => el.getBoundingClientRect().width > 0).length'
# JS: after each nav jump, count headings that sit above the toolbar's bottom edge or under another layer.
jump_problems_js='() => { document.documentElement.style.scrollBehavior = "auto"; const toolbar = document.querySelector(".am-toolbar"); return [...document.querySelectorAll(".wstack-nav a")].filter(a => { location.hash = a.getAttribute("href"); const heading = document.getElementById(a.getAttribute("href").slice(1)); const r = heading.getBoundingClientRect(); const hit = document.elementFromPoint(r.left + 4, r.top + r.height / 2); return r.top < toolbar.getBoundingClientRect().bottom || !(hit && (hit === heading || heading.contains(hit))); }).length; }'

real="$(make_task real code yes yes)"
cp "$develop/sleep-decisions.md" "$real/"
cp "$review/audit.md" "$real/"
real_exit=0
bash "$build" --task-dir "$real" --work-dir "$work_root/real/tmp" --page "$(page_for real)" --active review >/dev/null 2>"$work_root/real-build.err" || real_exit=$?
real_build_warnings="$(tr '\n' ' ' < "$work_root/real-build.err")"  # a failed diagram render prints its reason here
page="$(page_for real)"
assert "real build exits 0 and fits at 375 px" '[ "$real_exit" -eq 0 ] && [ -s "$page" ]'
assert "real page has all four nav links" '[ "$(nav_anchors_of "$page" | wc -l | tr -d " ")" -eq 4 ]'
assert "diagram holds a full-width inline svg in Develop details" '[ "$(line_of "$page" "<svg style=\"width:100%")" -gt "$(line_of "$page" "<h2 id=\"develop-details\"")" ] && [ "$(line_of "$page" "<svg style=\"width:100%")" -lt "$(line_of "$page" "<h2 id=\"review-points\"")" ]'
assert "work dir has diagram.svg (build stderr: ${real_build_warnings:-none})" '[ -s "$work_root/real/tmp/diagram.svg" ]'
for width in 375 1280; do
  probe_results="$(page_probe "$page" "$width" "$nav_problems_js" "$covered_js" "$reply_js" "$jump_problems_js")"
  nav_result="$(sed -n 1p <<<"$probe_results" | tr -d ' ')"
  covered_result="$(sed -n 2p <<<"$probe_results" | tr -d ' ')"
  reply_result="$(sed -n 3p <<<"$probe_results" | tr -d ' ')"
  jump_result="$(sed -n 4p <<<"$probe_results" | tr -d ' ')"
  assert "no layer covers a toolbar button at $width px ($covered_result)" '[ "$covered_result" = "0" ]'
  assert "the page shows no Reply button at $width px ($reply_result)" '[ "$reply_result" = "0" ]'
  assert "nav jumps land below the toolbar at $width px ($jump_result)" '[ "$jump_result" = "0" ]'
  [ "$width" != 375 ] || assert "every nav link fits at 375 px and has a target id in the installed am ($nav_result)" '[ "$nav_result" = "0" ]'
done

blog="$(make_task blog blog yes no)"
bash "$build" --task-dir "$blog" --work-dir "$work_root/blog/tmp" --page "$(page_for blog)" --active develop >/dev/null 2>&1 || true
assert "blog task has Before and after instead of Guided diff" 'grep -q "<h2[^>]*>Before and after" "$(page_for blog)" && ! grep -q "<h2[^>]*>Guided diff" "$(page_for blog)"'
finish
