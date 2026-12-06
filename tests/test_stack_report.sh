#!/usr/bin/env bash
# stack_report.py (rulings R102, R103) and the checks of stack-run.sh before Docker (R98, R99, R138, R143, R150).
# No Docker, no Vault: the fake docker of tests/fixtures/bin fails docker info, so a run that passes every check
# stops there with exit 1. Uses a temp HOME, made-up names, and made-up git trees. The --fresh-bundle checks use one
# made-up task folder under /tmp/wstack-evidence/, which the test removes.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
evidence_task="/tmp/wstack-evidence/test-stack-report-$$"
trap 'rm -rf "$work_dir" "$evidence_task"' EXIT
work_dir="$(cd "$work_dir" && pwd -P)"
export HOME="$work_dir/home"
export PATH="$repo_root/tests/fixtures/bin:$PATH" FAKE_LOG="$work_dir/docker.log" FAKE_DOCKER_FAIL=info
mkdir -p "$HOME"
stack_dir="$repo_root/scripts/stack"
spec="$repo_root/docs/superpowers/specs/2026-11-28-local-stack-design.md"

echo "== report_md"
report="$(python3 -I - "$stack_dir" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from stack_report import LIMITS, report_md
row = {"file": "orders.py", "given": "worker-a answers", "when": "the runner calls example-service",
       "then": "example-service answers", "edges": [["example-service", "worker-a"]], "duration_s": 0.4,
       "started": "2026-11-29T04:20:31.2Z", "substitutes": ["worker-a: env: STORAGE_HOST (literal) -> gcs:4443"]}
jobs = [{"app": "worker-a", "command": ["yarn", "op:gen", "--day", "a b"], "exit_code": 3, "log": "logs/jobs/abcd1234-1.log"},
        {"app": "worker-a", "command": ["yarn", "op:chk"], "exit_code": None, "log": None}]
results = [dict(row, scenario="order_round_trip", kind="happy", result="pass", injected=False, jobs=jobs),
           dict(row, scenario="order_worker_down", kind="failure", result="pass", injected=True),
           dict(row, scenario="legacy_lookup", kind="happy", result="not runnable", injected=False, started=None,
                edges=[["worker-a", "legacy-d"]], substitutes=[])]
gaps = [{"from": "worker-a", "to": "worker-b", "missing": ["failure"]}]
drift = {"trees": [{"app": "example-service", "branch": "feat/x", "head": "a" * 40, "ahead": 1, "behind": 0,
                    "dirty": False, "mapped_commit": "a" * 12, "verified_commit": "b" * 40}],
         "values_diff": {"values/dev.yaml": "1 file changed, 2 insertions(+)"}}
commits = {"example-service": {"path": "/trees/example-service", "branch": "feat/x", "sha": "a" * 40, "dirty": False}}
table = "| service | remote resource |\n|---|---|\n| worker-a | made-up-table-row |\n"
print(report_md(results, gaps, table, drift, commits, LIMITS, [("worker-b", "legacy-d")], [("client-c", "worker-a")],
                ["/ws/worker-a: core.hooksPath is set to .husky in /ws/worker-a/.git, so git ignores /ws/worker-a/.git/hooks"]),
      end="")
PY
)"
# zero_edge_coverage: the coverage line of a report with no gap and no real edge
zero_edge_coverage="$(python3 -I - "$stack_dir" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from stack_report import LIMITS, report_md
print(report_md([], [], "", {"trees": [], "values_diff": {}}, {}, LIMITS, real_edges=0))
PY
)"
assert "a report with no real edge says the run proved no cross-service call" \
  'grep -qF "None. The stack has no real edge, so the run proved no cross-service call." <<< "$zero_edge_coverage"'
line_no() { grep -nF -- "$1" <<< "$report" | head -n 1 | cut -d: -f1; }
row_of() { grep -F -- "| orders.py::$1 |" <<< "$report"; }
expected_headings='## Result summary
## Coverage gaps
## Scenarios
## Limits
## Drift report
## Commits
## Raw files'
assert "the 7 headings follow the order of spec section 12" '[ "$(grep "^## " <<< "$report")" = "$expected_headings" ]'
# docs/superpowers is local only (git ignores it), so a fresh clone skips the checks against the design.
if [ -f "$spec" ]; then
  spec_limits="$(awk '/^Fixed limits, in every report:/ { on = 1; next } on && /^#/ { exit } on && /^- / { sub(/^- /, ""); print }' "$spec")"
  assert "the spec lists 5 fixed limits" '[ "$(grep -c . <<< "$spec_limits")" = 5 ]'
  while IFS= read -r limit; do
    assert "the report holds the spec limit word for word: $limit" 'grep -qxF -- "- $limit" <<< "$report"'
  done <<< "$spec_limits"
  assert "the limits hold the spec section 13 line on ignored files" \
    'grep -qiF "an ignored file can change a build without a change to the tree id" "$spec" && grep -qxF -- "- An ignored file can change a build without a change to the tree id." <<< "$report"'
else
  echo "SKIP design checks: $spec is not here (docs/superpowers is local only)"
fi
assert "the substitution table sits in the limits section, before the fixed limits" \
  '[ "$(line_no "## Limits")" -lt "$(line_no made-up-table-row)" ] && [ "$(line_no made-up-table-row)" -lt "$(line_no "- Local evidence")" ]'
assert "R145: the limits list an edge from a caller outside the stack" \
  '[ "$(line_no "- client-c -> worker-a: a caller outside the stack, not proved")" -gt "$(line_no "- Injected faults")" ] && [ "$(line_no "- client-c -> worker-a: a caller")" -lt "$(line_no "## Drift report")" ]'
assert "R155: the limits list each repository with no pre-push hook, with the reason" \
  '[ "$(line_no "- no pre-push hook, so no push from it is checked: /ws/worker-a: core.hooksPath is set to .husky")" -gt "$(line_no "## Limits")" ] && [ "$(line_no "- no pre-push hook, so no push")" -lt "$(line_no "## Drift report")" ]'
assert "stack.run: each job of a scenario is listed after the table with its command, exit code, and log link" \
  'grep -qxF -- "- orders.py::order_round_trip: stack.run worker-a: yarn op:gen --day '"'"'a b'"'"', exit 3, [logs/jobs/abcd1234-1.log](logs/jobs/abcd1234-1.log)" <<< "$report" && grep -qxF -- "- orders.py::order_round_trip: stack.run worker-a: yarn op:chk, no exit code" <<< "$report" && [ "$(line_no "- orders.py::order_round_trip: stack.run")" -lt "$(line_no "## Limits")" ]'
assert "stack.run: the limits say that jobs ran in place of their schedule" \
  '[ "$(line_no "- Jobs were started by stack.run in place of their schedule, for example a CronJob schedule.")" -gt "$(line_no "## Limits")" ] && [ "$(line_no "- Jobs were started by stack.run")" -lt "$(line_no "## Drift report")" ]'
assert "stack.run: a report with no job has no job line and no job limit" '! grep -qF "stack.run" <<< "$zero_edge_coverage"'
assert "an injected row shows injected" '[[ "$(row_of order_worker_down)" == *"| injected |" ]]'
assert "a row that is not injected does not show injected" '[[ "$(row_of order_round_trip)" == *"| - |" ]]'
assert "a scenario row holds given, when, then, result, edges, and substitutes" \
  '[[ "$(row_of order_round_trip)" == *"| worker-a answers | the runner calls example-service | example-service answers | ok pass | example-service -> worker-a | worker-a: env: STORAGE_HOST (literal) -> gcs:4443 |"* ]]'
assert "a not runnable row says not runnable in this stack" \
  '[[ "$(row_of legacy_lookup)" == *"| warn not runnable in this stack | worker-a -> legacy-d | none |"* ]]'
bad_report="$(python3 -I - "$stack_dir" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from stack_report import LIMITS, report_md
row = {"file": "bad.py", "given": "g", "when": "w", "then": "t", "edges": [["a", "b"]], "kind": "happy",
       "injected": False, "substitutes": []}
jobs = [{"app": "a", "command": ["x"], "exit_code": 1, "log": "logs/jobs/j-1.log"}]
results = [dict(row, scenario="s_ok", result="pass"), dict(row, scenario="s_fail", result="fail", jobs=jobs),
           dict(row, scenario="s_err", result="error"), dict(row, scenario="s_skip", result="not runnable")]
print(report_md(results, [], "", {"trees": [], "values_diff": {}}, {}, LIMITS))
PY
)"
good_report="$(python3 -I - "$stack_dir" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from stack_report import LIMITS, report_md
row = {"file": "f.py", "scenario": "s", "kind": "happy", "given": "g", "when": "w", "then": "t", "edges": [["a", "b"]],
       "result": "pass"}
print(report_md([row], [], "", {"trees": [], "values_diff": {}}, {}, LIMITS))
PY
)"
callout_fence='```callout'
assert "the summary opens with an err callout that counts the pass rows over every row" \
  'grep -qxF "$callout_fence err 2 of 3 scenarios pass" <<< "$report" && grep -qxF "$callout_fence err 1 of 4 scenarios pass" <<< "$bad_report"'
assert "a passing report opens with an ok callout" 'grep -qxF "$callout_fence ok 1 of 1 scenarios pass" <<< "$good_report"'
assert "a failed scenario gets a bullet with its result and the log link of each job, an error row gets no log link" \
  'grep -qxF -- "- bad.py::s_fail: fail, [logs/jobs/j-1.log](logs/jobs/j-1.log)" <<< "$bad_report" && grep -qxF -- "- bad.py::s_err: error" <<< "$bad_report" && ! grep -qxF -- "- bad.py::s_ok: pass" <<< "$bad_report"'
assert "result cells use the status words ok, no, and warn" \
  'grep -qF "| no fail |" <<< "$bad_report" && grep -qF "| warn error |" <<< "$bad_report" && grep -qF "| warn not runnable in this stack |" <<< "$bad_report"'
assert "a gap row names the edge and the missing kind" 'grep -qxF "| worker-a -> worker-b | failure |" <<< "$report"'
assert "a stub edge shows stubbed, not proved" 'grep -qxF -- "- worker-b -> legacy-d: stubbed, not proved" <<< "$report"'
assert "the summary says fail with a gap, and counts the rows" \
  'grep -qxF -- "- Result: fail" <<< "$report" && grep -qxF -- "- Scenarios: 2 pass, 0 fail, 0 error, 1 not runnable. 1 injected." <<< "$report"'
assert "the drift row compares HEAD with mapped_commit and verified_commit" \
  'grep -qF "| same | differs (bbbbbbbbbbbb) |" <<< "$report" && grep -qF "values template values/dev.yaml against its compare_ref: 1 file changed" <<< "$report"'
assert "the commits row and the raw file links" \
  'grep -qF "| example-service | /trees/example-service | feat/x |" <<< "$report" && grep -qxF -- "- [http.har](http.har)" <<< "$report"'

echo "== stamp_ready and with_substitutes"
checks="$(python3 -I - "$stack_dir" <<'PY'
import json, sys
sys.path.insert(0, sys.argv[1])
from stack_report import stamp_ready, with_substitutes
def row(result):
    return {"result": result, "edges": [["example-service", "worker-a"]]}
gap = {"from": "example-service", "to": "worker-a", "missing": ["failure"]}
print("not runnable does not block:", stamp_ready([row("pass"), row("not runnable")], []))
print("a fail blocks:", stamp_ready([row("pass"), row("fail")], []))
print("an error blocks:", stamp_ready([row("error")], []))
print("a gap blocks:", stamp_ready([row("pass")], [gap]))
print("no row blocks:", stamp_ready([], []))
print("only not runnable rows block:", stamp_ready([row("not runnable")], []))
table = [{"service": "worker-a", "resource": "env: X (literal)", "status": "replaced", "substitute": "s1"},
         {"service": "worker-b", "resource": "env: Y (literal)", "status": "replaced", "substitute": "s2"},
         {"service": "worker-a", "resource": "image registry: docker.io", "status": "real", "substitute": "none"},
         {"service": "(all)", "resource": "internet egress", "status": "real", "substitute": "none"}]
rows = [dict(row("pass"), substitutes=[])]
print("substitutes:", json.dumps(with_substitutes(rows, table)[0]["substitutes"]), json.dumps(rows[0]["substitutes"]))
PY
)"
mkdir -p "$work_dir/slice/features" "$work_dir/elsewhere"
touch "$work_dir/slice/features/orders.py" "$work_dir/elsewhere/orders.py"
feature_target() {  # <feature file>: the runner path, or the error text
  python3 -I - "$stack_dir" "$work_dir/slice/features" "$1" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from stack_report import BadCall, _feature_target
try:
    print(_feature_target(sys.argv[3], {"example-service": sys.argv[2]}))
except BadCall as error:
    print(error)
PY
}
assert "a not runnable row does not block the stamp" 'grep -qxF "not runnable does not block: True" <<< "$checks"'
assert "a fail, an error, or a gap blocks the stamp" \
  'grep -qxF "a fail blocks: False" <<< "$checks" && grep -qxF "an error blocks: False" <<< "$checks" && grep -qxF "a gap blocks: False" <<< "$checks"'
assert "R144: a run in which no scenario ran writes no stamp" \
  'grep -qxF "no row blocks: False" <<< "$checks" && grep -qxF "only not runnable rows block: False" <<< "$checks"'
assert "the substitutes on a path are the replaced rows of its apps, and the input row is not changed" \
  'grep -qxF "substitutes: [\"worker-a: env: X (literal) -> s1\"] []" <<< "$checks"'
assert "--feature maps a file in a slice features/ folder to its runner path" \
  '[ "$(feature_target "$work_dir/slice/features/orders.py")" = /features/example-service/orders.py ]'
assert "--feature refuses a file outside every features/ folder, also through .." \
  '[[ "$(feature_target "$work_dir/elsewhere/orders.py")" == *"not a file in a slice features/ folder" ]] && [[ "$(feature_target "$work_dir/slice/features/../../elsewhere/orders.py")" == *"not a file in a slice features/ folder" ]]'

echo "== stack-run.sh checks before Docker"
stack_id="example-service-5e6f7a8b"
state_dir="$HOME/.wstack/stacks/$stack_id"
tree_of() { echo "$work_dir/trees/$1"; }
for app in example-service worker-a; do
  tree="$(tree_of "$app")"
  mkdir -p "$tree"
  echo "$app" > "$tree/README"
  git -C "$tree" init -q -b "feat/$app"
  git -C "$tree" add README
  git -C "$tree" -c user.name=t -c user.email=t@example.invalid commit -q -m "made-up commit"
done
write_plan() {  # <status> <needs_approval of worker-a>
  mkdir -p "$state_dir"
  python3 -I - "$state_dir/plan.json" "$stack_id" "$work_dir" "$1" "$2" <<'PY'
import json, subprocess, sys
path, stack_id, work, status, worker_needs = sys.argv[1:6]
def service(app, needs):
    tree = f"{work}/trees/{app}"
    sha = subprocess.run(["git", "-C", tree, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
    return {"repo_path": tree, "common_dir": f"{tree}/.git", "slice_dir": f"{work}/slices/{app}",
            "trees": [{"path": tree, "branch": f"feat/{app}", "sha": sha}], "chosen_tree": tree, "needs_approval": needs}
json.dump({"stack_id": stack_id, "status": status, "org": "Acme", "root": "example-service", "depth": 1,
           "services": {"example-service": service("example-service", False),
                        "worker-a": service("worker-a", worker_needs == "true")},
           "edges": [{"from": "example-service", "to": "worker-a", "class": "real"}]}, open(path, "w"))
PY
}
write_built() {  # built.json as stack_up.py files writes it: the current tree id of each app (ruling R143), and the
  # sha256 of each slice compose.yml
  python3 -I - "$stack_dir" "$state_dir" <<'PY'
import json, sys
sys.path.insert(0, sys.argv[1])
from stack_coverage import COMPOSE_KEY, compose_hashes, current_tree_ids
plan = json.load(open(f"{sys.argv[2]}/plan.json"))
json.dump({**current_tree_ids(plan), COMPOSE_KEY: compose_hashes(plan)}, open(f"{sys.argv[2]}/built.json", "w"))
PY
}
commit_in() {  # <app> <git commit arguments>...
  local tree
  tree="$(tree_of "$1")"
  shift
  git -C "$tree" -c user.name=t -c user.email=t@example.invalid commit -q "$@"
}
run_stack() {  # <arguments>: sets out and status
  status=0
  out="$("$BASH" "$repo_root/scripts/stack-run.sh" "$@" 2>&1)" || status=$?
}
run_stack
assert "no argument exits 2" '[ "$status" = 2 ]'
run_stack "../$stack_id"
assert "a stack id with a path part exits 2" '[ "$status" = 2 ]'
run_stack "$stack_id" --task 2026-11-29-x
assert "--task without --task-dir exits 2" '[ "$status" = 2 ]'
run_stack "$stack_id" --scenario "bad name"
assert "a scenario name that is not a function name exits 2" '[ "$status" = 2 ]'
run_stack "$stack_id" --feature "$work_dir/none.py"
assert "a feature file that does not exist exits 2" '[ "$status" = 2 ]'
run_stack "$stack_id"
assert "no plan.json exits 3 and says to run /wstack:stack" '[ "$status" = 3 ] && [[ "$out" == *"run /wstack:stack"* ]]'

write_plan up false
mkdir -p "$work_dir/full-bundle"
echo kept > "$work_dir/full-bundle/old.txt"
run_stack "$stack_id" --bundle "$work_dir/full-bundle"
assert "R98: a bundle folder that is not empty exits 2 and keeps its files" \
  '[ "$status" = 2 ] && [[ "$out" == *"not empty"* ]] && [ "$(cat "$work_dir/full-bundle/old.txt")" = kept ]'

write_plan planned false
run_stack "$stack_id"
assert "check 1: status planned exits 3 and says to run /wstack:stack" \
  '[ "$status" = 3 ] && [[ "$out" == *"is not up"* ]] && [[ "$out" == *"run /wstack:stack"* ]]'

write_plan up true
run_stack "$stack_id"
assert "R99: a missing tree record exits 3 with the tree line" \
  '[ "$status" = 3 ] && grep -qxF "$(tree_of worker-a): missing" <<< "$out" && [[ "$out" == *"run /wstack:stack"* ]]'
task_dir="$work_dir/task"
mkdir -p "$task_dir"
printf -- '---\nstatus: executing\n---\n' > "$task_dir/spec.md"
"$BASH" "$repo_root/scripts/stack-confirm-tree.sh" "$stack_id" "$(tree_of worker-a)" --task 2026-11-29-x \
  --task-dir "$task_dir" >/dev/null
run_stack "$stack_id"
assert "R99: a task record does not count without the task flags" \
  '[ "$status" = 3 ] && grep -qxF "$(tree_of worker-a): missing" <<< "$out"'
write_built
: > "$FAKE_LOG"
run_stack "$stack_id" --task 2026-11-29-x --task-dir "$task_dir"
assert "R99: with the task flags the record counts, and the run goes on to Docker" \
  '[ "$status" = 1 ] && [[ "$out" == *"Docker is not running"* ]] && grep -qxF "docker info" "$FAKE_LOG"'
assert "no bundle folder is made when a check stops the run" '[ ! -e "$state_dir/runs" ]'

echo "== rulings R138 and R143: a change since the build exits 5"
write_plan up false
write_built
commit_in example-service --allow-empty -m "made-up commit of the built content"
run_stack "$stack_id"
assert "R143: a commit of exactly the built content is no change: the run goes on to Docker" \
  '[ "$status" = 1 ] && [[ "$out" == *"Docker is not running"* ]]'
echo "made-up edit" >> "$(tree_of worker-a)/README"
run_stack "$stack_id"
assert "R143: an uncommitted edit after up exits 5 and names the app" \
  '[ "$status" = 5 ] && [ "$out" = "stack-run: worker-a changed since the build: run stack-build.sh again" ]'
git -C "$(tree_of worker-a)" add README
commit_in worker-a -m "made-up fix"
run_stack "$stack_id"
assert "R138: a commit with new content since the build exits 5" \
  '[ "$status" = 5 ] && [ "$out" = "stack-run: worker-a changed since the build: run stack-build.sh again" ]'
python3 -c 'import os, sys; os.remove(sys.argv[1])' "$state_dir/built.json"
run_stack "$stack_id"
assert "R143: a stack built before built.json existed exits 5" \
  '[ "$status" = 5 ] && [ "$out" = "stack-run: no built.json for stack $stack_id: run stack-build.sh again" ]'

echo "== ruling R143: the stamp holds the tree ids of built.json"
printf '{"example-service": "%s", "worker-a": "%s"}\n' "$(printf '1%.0s' {1..40})" "$(printf '2%.0s' {1..40})" \
  > "$state_dir/built.json"
printf '%s\n' '[{"file": "orders.py", "scenario": "s1", "edges": [["example-service", "worker-a"]], "kind": "happy",' \
  '"result": "pass"}, {"file": "orders.py", "scenario": "s2", "edges": [["example-service", "worker-a"]],' \
  '"kind": "failure", "result": "pass"}]' > "$work_dir/results.json"
stamp_status=0
stamp_out="$(python3 "$stack_dir/stack_report.py" stamp "$stack_id" "$work_dir/results.json")" || stamp_status=$?
stamp_ids() { python3 -c 'import json, sys; print(" ".join(e["tree_id"] for _d, e in sorted(json.load(open(sys.argv[1]))["repos"].items())))' "$state_dir/stamp.json"; }
assert "R143: the stamp tree ids come from built.json, not from the trees now" \
  '[ "$stamp_status" = 0 ] && [ "$(stamp_ids)" = "$(printf "1%.0s" {1..40}) $(printf "2%.0s" {1..40})" ]'
python3 -c 'import os, sys; os.remove(sys.argv[1])' "$state_dir/stamp.json"
echo '{"example-service": "made-up-tree-id"}' > "$state_dir/built.json"
stamp_status=0
stamp_out="$(python3 "$stack_dir/stack_report.py" stamp "$stack_id" "$work_dir/results.json")" || stamp_status=$?
assert "R143: an app without a built tree id gets no stamp and one line" \
  '[ "$stamp_status" = 1 ] && [ ! -e "$state_dir/stamp.json" ] && [ "$stamp_out" = "stack-run: no pass stamp: write_stamp: worker-a: no tree id from the build" ]'

echo "== rulings R157 and R159: the run empties the recorder files, and a failed full run removes the stamp"
write_plan up false
write_built
mkdir -p "$state_dir/compose" "$work_dir/slices/example-service/features"
echo 'def made_up(): pass' > "$work_dir/slices/example-service/features/orders.py"
echo '{"services": {"tools": {"image": "made-up-tools"}}}' > "$state_dir/compose/infra.json"
: > "$state_dir/compose/env"
echo '{"repos": {}}' > "$state_dir/stamp.json"
: > "$FAKE_LOG"
FAKE_DOCKER_FAIL='' run_stack "$stack_id" --scenario made_up
assert "R159: a partial run that does not pass keeps the stamp" \
  '[ "$status" = 1 ] && [[ "$out" == *"wrote no results.json"* ]] && [ -e "$state_dir/stamp.json" ] && [[ "$out" != *"stamp removed"* ]]'
: > "$FAKE_LOG"
FAKE_DOCKER_FAIL='' run_stack "$stack_id"
assert "R159: a full run that does not pass removes the stamp and says so" \
  '[ "$status" = 1 ] && [ ! -e "$state_dir/stamp.json" ] && [[ "$out" == *"stamp removed: the last full run did not pass"* ]]'
empty_line="$(grep -n "made-up-tools sh -c .*calls.jsonl.*messages.jsonl" "$FAKE_LOG" | cut -d: -f1 | head -1 || true)"
runner_line="$(grep -n "runner-" "$FAKE_LOG" | cut -d: -f1 | head -1 || true)"
assert "R157: the run empties calls.jsonl, messages.jsonl, and fault.json before the runner starts" \
  '[ -n "$empty_line" ] && [ -n "$runner_line" ] && [ "$empty_line" -lt "$runner_line" ] && grep -q "fault.json" "$FAKE_LOG"'
assert "stack.run: the runner mounts the jobs folder of the run at /jobs" \
  'grep "runner-" "$FAKE_LOG" | grep_all -- "-v [^ ]*/jobs:/jobs "'

echo "== stack.run: the host side (stack_jobs.py watch and stack-job.sh)"
echo '{"services": {"worker-api": {"labels": {"wstack.app": "worker-a"}}}}' > "$state_dir/compose/worker-a.json"
jobs_dir="$work_dir/jobs" job_logs="$work_dir/job-logs"
mkdir -p "$jobs_dir" "$job_logs"
env_log="$work_dir/env.log" names_log="$work_dir/names.log" pid_file="$work_dir/job.pid"
fake_settings() {  # <FAKE_* assignments>...: the values that reach the fake docker also under env -i
  printf '%s\n' "FAKE_LOG=$FAKE_LOG" "FAKE_ENV_LOG=$env_log" "FAKE_ENV_NAMES_LOG=$names_log" \
    "FAKE_JOB_PID_FILE=$pid_file" "$@" > "$HOME/.fake-docker.env"
}
wait_result() {  # <request id>: waits up to 20 s for its result file
  for _ in $(seq 1 200); do [ -f "$jobs_dir/$1.result.json" ] && return 0; sleep 0.1; done
  return 1
}
request() {  # <request id> <request JSON>: writes the request file in one step, as the helper does, and waits
  printf '%s\n' "$2" > "$jobs_dir/$1.request.json.tmp"
  mv "$jobs_dir/$1.request.json.tmp" "$jobs_dir/$1.request.json"
  wait_result "$1"
}
result_of() { python3 -c 'import json, sys; print(json.dumps(json.load(open(sys.argv[1])), sort_keys=True))' "$jobs_dir/$1.result.json"; }
fake_settings FAKE_JOB_EXIT=3
: > "$FAKE_LOG"
MADE_UP_HOST_TOKEN=made-up-token python3 "$stack_dir/stack_jobs.py" watch "$stack_id" abcd1234 "$jobs_dir" \
  "$job_logs" > "$work_dir/watch.out" 2>&1 &
watch_pid=$!
request abcd1234-1 '{"app": "worker-a", "service": null, "command": ["yarn", "op:gen"], "timeout": 30}' || true
assert "a valid request gets the exit code, the redacted output, and the log path" \
  '[ "$(result_of abcd1234-1)" = "{\"exit_code\": 3, \"log\": \"logs/jobs/abcd1234-1.log\", \"output\": \"[fake redacted] made-up job line\\n\"}" ]'
assert "the job log went through the redact step into the job log folder" \
  '[ "$(cat "$job_logs/abcd1234-1.log")" = "[fake redacted] made-up job line" ]'
assert "the host removes the request file after it writes the result" '[ ! -e "$jobs_dir/abcd1234-1.request.json" ]'
assert "the job is docker compose run --rm --no-deps -T of the slice service, with the stack compose files" \
  'grep -q "^docker compose -p wstack-$stack_id --project-directory $state_dir/compose -f $state_dir/compose/infra.json -f $state_dir/compose/worker-a.json run --rm --no-deps -T --name wstack-$stack_id-job-abcd1234-1 worker-api yarn op:gen$" "$FAKE_LOG"'
assert "R119: the job compose call gets the resolver IP and no host variable" \
  'grep -q "^run: .*WSTACK_RESOLVER_IP=172.18.0.53" "$env_log" && grep "^run: " "$names_log" | grep_all -v MADE_UP_HOST_TOKEN'
assert "the watcher prints one line per job, with no command text" \
  'grep -qxF "stack-run: job abcd1234-1: worker-a exit 3" "$work_dir/watch.out" && ! grep -q "op:gen" "$work_dir/watch.out"'
: > "$FAKE_LOG"
request abcd1234-10 '{"app": "worker-a", "service": null, "command": ["yarn", "op:gen"], "timeout": 30, "env": {"OP_MODE": "made-up-mode", "OP_DAY": "1"}}' || true
assert "stack.run env: each entry is one -e NAME=value before the service, in name order" \
  'grep -q " run --rm --no-deps -T --name wstack-$stack_id-job-abcd1234-10 -e OP_DAY=1 -e OP_MODE=made-up-mode worker-api yarn op:gen$" "$FAKE_LOG" && ! grep -q made-up-mode "$work_dir/watch.out"'
: > "$FAKE_LOG"
request abcd1234-2 '{"app": "worker-a", "service": null, "command": "yarn op:gen", "timeout": 30}' || true
assert "a refused request gets exit_code None and a one-line reason, and starts no job" \
  '[[ "$(result_of abcd1234-2)" == "{\"exit_code\": null, \"output\": \"stack.run refused: "*"command"* ]] && ! grep -q " run " "$FAKE_LOG"'
request zzzz-1 '{"app": "worker-a", "service": null, "command": ["x"], "timeout": 30}' || true
assert "a request file name of another run is refused" \
  '[[ "$(result_of zzzz-1)" == *"stack.run refused: "* ]] && [ ! -e "$jobs_dir/zzzz-1.request.json" ]'
echo '{"app": "worker-a", "service": null, "command": ["x"], "timeout": 30}' > "$work_dir/outside.json"
ln -s "$work_dir/outside.json" "$jobs_dir/abcd1234-3.request.json"
wait_result abcd1234-3 || true
assert "a request file that is a link is refused, and its target stays" \
  '[[ "$(result_of abcd1234-3)" == *"stack.run refused: "*"plain file"* ]] && [ -f "$work_dir/outside.json" ]'
echo 'not json' > "$jobs_dir/abcd1234-4.request.json"
wait_result abcd1234-4 || true
assert "a request that is not JSON is refused, and the watcher goes on" \
  '[[ "$(result_of abcd1234-4)" == *"stack.run refused: "* ]] && kill -0 "$watch_pid"'
fake_settings FAKE_JOB_SLEEP=30
: > "$FAKE_LOG"
request abcd1234-5 '{"app": "worker-a", "service": "worker-api", "command": ["sleep", "30"], "timeout": 1}' || true
assert "a job past its timeout gets exit_code None, says timed out, and its container is removed" \
  '[[ "$(result_of abcd1234-5)" == *"\"exit_code\": null"*"timed out after 1 s"* ]] && grep -qxF "docker rm -f wstack-$stack_id-job-abcd1234-5" "$FAKE_LOG"'
# Retro P9: a call count, not a wall clock, so a busy machine cannot fail it.
assert "P9: the timed-out job gets exactly one docker rm -f call" \
  '[ "$(grep -cxF "docker rm -f wstack-$stack_id-job-abcd1234-5" "$FAKE_LOG")" = 1 ]'
kill "$watch_pid"
wait "$watch_pid" || true
assert "the watcher stops on SIGTERM" '! kill -0 "$watch_pid" 2>/dev/null'
rm -f "$HOME/.fake-docker.env"

echo "== the public texts of a stack: text a person wrote is no secret form in the final scan"
public_id="acme-public-1a2b"
public_state="$HOME/.wstack/stacks/$public_id"
public_org="$work_dir/public-org"
mkdir -p "$public_state" "$public_org/Services/worker-a/stack" "$work_dir/env-repo/packages/worker-a"
printf '%s\n' '# made-up deny list' 'googleapis.com' 'example-dev.invalid' > "$public_org/stack-deny.txt"
printf '%s\n' 'env_source:' '  values: packages/worker-a/values.yml.tpl' 'keys:' '  env:' \
  '    BUCKET_NAME: { swap: example-local-bucket }' '    LOG_LEVEL: { allow: "a level name, no resource" }' \
  > "$public_org/Services/worker-a/stack/stack.yaml"
printf '%s\n' 'bucket: "made-up-literal-bucket"' '{{ with secret "secret/worker-a" }}' \
  'token: {{ .Data.data.token }}' 'url: https://{{ .Data.data.host }}/v1' '{{ end }}' \
  'admin: {{ with secret "secret/worker-a/users/example-admin" }}{{ .Data.data.username }}{{ end }}' \
  'reader: {{- with secret (print "secret/worker-a/users/example-reader") }}{{ .Data.data.username }}{{ end }}' \
  > "$work_dir/env-repo/packages/worker-a/values.yml.tpl"
printf '%s\n' 'services:' '  worker-a-api:' '    image: example/worker-a' '  example-cache:' '    image: example/cache' \
  > "$public_org/Services/worker-a/stack/compose.yml"
mkdir -p "$public_org/Services/worker-a/stack/stubs/example-service"
echo '{}' > "$public_org/Services/worker-a/stack/stubs/example-service/search.json"
python3 -I - "$public_state/plan.json" "$public_org" "$work_dir/env-repo" <<'PY'
import json, sys
path, org, env_tree = sys.argv[1:4]
json.dump({"status": "up", "root": "worker-a", "services": {"worker-a": {"slice_dir": f"{org}/Services/worker-a/stack"}},
           "edges": [{"from": "worker-a", "to": "example-billing", "class": "stub"}],
           "env_repo": {"app": "env-repo", "chosen_tree": env_tree}}, open(path, "w"))
PY
public_out="$(python3 "$stack_dir/stack_report.py" public-texts "$public_id")"
assert "public texts: the deny list hosts" \
  'grep -qxF googleapis.com <<< "$public_out" && grep -qxF example-dev.invalid <<< "$public_out"'
assert "public texts: the stack.yaml swap values and reasons" \
  'grep -qxF example-local-bucket <<< "$public_out" && grep -qxF "a level name, no resource" <<< "$public_out"'
assert "public texts: a values template literal, with its quotes removed" 'grep -qxF made-up-literal-bucket <<< "$public_out"'
assert "public texts: no template action text, so a Vault read stays secret" '! grep -q "Data.data" <<< "$public_out"'
assert "public texts: a Vault path of a template action and each path segment, so a username equal to a segment stays in the path" \
  'grep -qxF secret/worker-a/users/example-admin <<< "$public_out" && grep -qxF example-admin <<< "$public_out" && grep -qxF example-reader <<< "$public_out"'
assert "public texts: no comment line and no text under 8 characters" \
  '! grep -q "made-up deny list" <<< "$public_out" && ! grep -qxF swap <<< "$public_out"'
assert "public texts: each app name of the plan, with the edge ends" \
  'grep -qxF worker-a <<< "$public_out" && grep -qxF example-billing <<< "$public_out"'
assert "public texts: each compose service name of the slices" \
  'grep -qxF worker-a-api <<< "$public_out" && grep -qxF example-cache <<< "$public_out"'
assert "public texts: each stub file path under stubs/" 'grep -qxF example-service/search.json <<< "$public_out"'

echo "== ruling R150: --fresh-bundle"
write_plan planned false  # each run stops at check 1 with exit 3, after the bundle step
mkdir -p "$evidence_task/stack" "$state_dir/runs/old-run"
echo old > "$evidence_task/stack/report.md"
echo old > "$state_dir/runs/old-run/report.md"
run_stack "$stack_id" --bundle "$evidence_task/stack" --fresh-bundle
assert "R150: --fresh-bundle deletes an old bundle under /tmp/wstack-evidence/" \
  '[ "$status" = 3 ] && [ ! -e "$evidence_task/stack/report.md" ]'
run_stack "$stack_id" --fresh-bundle --bundle "$state_dir/runs/old-run"
assert "R150: --fresh-bundle deletes an old bundle in the stack runs folder" \
  '[ "$status" = 3 ] && [ ! -e "$state_dir/runs/old-run/report.md" ]'
ln -s "$work_dir/full-bundle" "$state_dir/runs/link-out"
run_stack "$stack_id" --bundle "$work_dir/full-bundle" --fresh-bundle
status_outside="$status"
run_stack "$stack_id" --bundle "$state_dir/runs/link-out" --fresh-bundle
assert "R150: --fresh-bundle refuses another folder, also through a link, with exit 2, and deletes nothing" \
  '[ "$status_outside" = 2 ] && [ "$status" = 2 ] && [[ "$out" == *"is not inside /tmp/wstack-evidence/"* ]] && [ "$(cat "$work_dir/full-bundle/old.txt")" = kept ]'
finish
