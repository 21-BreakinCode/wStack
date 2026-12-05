#!/usr/bin/env bash
set -euo pipefail
set +B  # bash 3.2 brace-expands a quoted "{"a": 1, "b": 2}" inside "$(...)", which splits the JSON of check_job
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
runner_dir="$repo_root/scripts/stack/runner"
feature_dir="$repo_root/tests/fixtures/stack/features"

headers() {
  PYTHONPATH="$runner_dir" python3 -c 'import json,sys; from stack_runner import parse_headers; print(json.dumps(parse_headers(sys.argv[1])))' "$feature_dir/$1"
}
query() { python3 -c "import json,sys; d=json.load(sys.stdin); print(json.dumps($1))"; }

good="$(headers good-scope.py)"
assert "good scope has 2 scenarios" '[ "$(echo "$good" | query "len(d)")" = "2" ]'
assert "good scope scenarios are complete" '[ "$(echo "$good" | query "all(s[\"complete\"] for s in d)")" = "true" ]'
assert "good scope edges" '[ "$(echo "$good" | query "d[0][\"edges\"]")" = "[[\"example-service\", \"worker-a\"]]" ]'

no_edges="$(headers no-edges.py)"
assert "Edges: none is a complete header with no edge" \
  '[ "$(echo "$no_edges" | query "[d[0][\"complete\"], d[0][\"edges\"]]")" = "[true, []]" ]'
assert "Edges: none with more text is not complete" '[ "$(echo "$no_edges" | query "d[1][\"complete\"]")" = "false" ]'

partial="$(headers partial-header.py)"
assert "partial header is not complete" '[ "$(echo "$partial" | query "d[0][\"complete\"]")" = "false" ]'

import_error="$(headers import-error.py)"
assert "import-error file still lists its scenarios" '[ "$(echo "$import_error" | query "[s[\"name\"] for s in d]")" = "[\"never_runs\"]" ]'

run_dir="$(mktemp -d)"
trap 'rm -rf "$run_dir"' EXIT
export WSTACK_HELPER_FILE="$repo_root/tests/fixtures/stack/stub/wstack_stack.py"
run_feature_dir="$repo_root/tests/fixtures/stack/features-run"
run_cli() {  # <services> <feature dirs...>
  local services="$1"; shift
  python3 "$runner_dir/stack_runner.py" run --services "$services" --out "$run_dir/results.json" "$@"
}
row() { python3 -c "import json; d=json.load(open('$run_dir/results.json')); r=[x for x in d if x['scenario']=='$1'][0]; print(json.dumps($2))"; }

set +e
output="$(run_cli example-service,worker-a "$run_feature_dir" 2>&1)"; exit_code=$?
set -e
assert "outcome: pass" '[ "$(row passes "r[\"result\"]")" = "\"pass\"" ]'
assert "outcome: AssertionError is fail" '[ "$(row fails "r[\"result\"]")" = "\"fail\"" ]'
assert "outcome: other exception is error" '[ "$(row breaks "r[\"result\"]")" = "\"error\"" ]'
assert "outcome: edge outside services is not runnable" '[ "$(row reaches_legacy "r[\"result\"]")" = "\"not runnable\"" ]'
assert "not runnable has null started" '[ "$(row reaches_legacy "r[\"started\"]")" = "null" ]'
assert "inject sets injected true" '[ "$(row injects "r[\"injected\"]")" = "true" ]'
assert "injected is reset for the next scenario" '[ "$(row passes_after_inject "r[\"injected\"]")" = "false" ]'
assert "started is UTC ISO with tenths" 'row passes "r[\"started\"]" | grep_all -E "^\"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]Z\"$"'
assert "row has substitutes list and file name" '[ "$(row passes "[r[\"substitutes\"], r[\"file\"], r[\"kind\"]]")" = "[[], \"a_outcomes.py\", \"happy\"]" ]'
assert "exit code is 1 on fail or error" '[ "$exit_code" = "1" ]'
assert "output line per scenario" 'echo "$output" | grep_all -E "^pass a_outcomes.py::passes \([0-9.]+ s\)$"'
assert "output names exception type and first line only" 'echo "$output" | grep_all "AssertionError: secret-value-123 is wrong$"'
assert "output has no traceback" '! echo "$output" | grep_all "Traceback"'
assert "output drops message second line" '! echo "$output" | grep_all "second line"'

set +e
run_cli example-service,worker-a,legacy-d "$feature_dir/import-error.py" >"$run_dir/ie.out" 2>&1
import_error_exit=$?
set -e
assert "import error scenario is error" '[ "$(row never_runs "r[\"result\"]")" = "\"error\"" ]'
assert "import error row has started" '[ "$(row never_runs "r[\"started\"] is not None")" = "true" ]'
assert "import error exits 1" '[ "$import_error_exit" = "1" ]'

set +e
run_cli example-service,worker-a,legacy-d "$feature_dir/good-scope.py" >/dev/null 2>&1
good_exit=$?
python3 "$runner_dir/stack_runner.py" run --out "$run_dir/x.json" "$feature_dir" >/dev/null 2>&1
bad_args_exit=$?
set -e
assert "all pass exits 0" '[ "$good_exit" = "0" ]'
assert "bad arguments exit 2" '[ "$bad_args_exit" = "2" ]'
shadow_dir="$run_dir/shadow"
mkdir "$shadow_dir"
printf 'class _S:\n    injected = False\n    def http(self, *a, **k): raise RuntimeError("shadow helper used")\nstack = _S()\n' > "$shadow_dir/wstack_stack.py"
cp "$feature_dir/good-scope.py" "$shadow_dir/good-scope.py"
set +e
(cd "$shadow_dir" && PYTHONPATH="$shadow_dir" python3 "$runner_dir/stack_runner.py" run --services example-service,worker-a --out "$run_dir/shadow.json" "$shadow_dir" >/dev/null 2>&1)
shadow_exit=$?
set -e
assert "a feature folder helper never shadows the chosen helper" '[ "$shadow_exit" = "0" ]'
run_cli example-service,worker-a "$run_feature_dir" >/dev/null 2>&1 || true
assert "SystemExit is an error row" '[ "$(row exits "r[\"result\"]")" = "\"error\"" ]'
assert "run goes on after SystemExit" '[ "$(row passes_after_inject "r[\"result\"]")" = "\"pass\"" ]'
set +e
missing_output="$(WSTACK_HELPER_FILE="$run_dir/no-such-helper.py" python3 "$runner_dir/stack_runner.py" run --services example-service --out "$run_dir/m.json" "$run_feature_dir" 2>&1)"
missing_exit=$?
set -e
assert "missing helper exits 2" '[ "$missing_exit" = "2" ]'
assert "missing helper prints one line naming the file" '[ "$(echo "$missing_output" | wc -l | tr -d " ")" = "1" ] && echo "$missing_output" | grep_all "no-such-helper.py"'
scenario_exit=0
python3 "$runner_dir/stack_runner.py" run --services example-service,worker-a --out "$run_dir/one.json" \
  --scenario passes "$run_feature_dir" >/dev/null 2>&1 || scenario_exit=$?
scenario_names() { python3 -c 'import json, sys; print(" ".join(r["scenario"] for r in json.load(open(sys.argv[1]))))' "$1"; }
assert "--scenario runs only that scenario (stack-run.sh --scenario)" \
  '[ "$scenario_exit" = 0 ] && [ "$(scenario_names "$run_dir/one.json")" = passes ]'
python3 "$runner_dir/stack_runner.py" run --services example-service,worker-a --out "$run_dir/two.json" \
  "$run_feature_dir" "$feature_dir/good-scope.py" >/dev/null 2>&1 || true
assert "without --scenario, the scenarios of a second feature file run too" \
  '[[ "$(scenario_names "$run_dir/two.json")" == *" round_trip_completes worker_rejects_bad_folder" ]]'
python3 "$runner_dir/stack_runner.py" run --services example-service,worker-a --out "$run_dir/one-of-two.json" \
  --scenario worker_rejects_bad_folder "$run_feature_dir" "$feature_dir/good-scope.py" >/dev/null 2>&1 || true
assert "--scenario finds its scenario in the second feature file" \
  '[ "$(scenario_names "$run_dir/one-of-two.json")" = worker_rejects_bad_folder ]'

echo "== stack.run: the helper side (request file, result file, jobs list)"
jobs_dir="$run_dir/jobs"
mkdir -p "$jobs_dir"
helper_checks="$(WSTACK_JOBS_DIR="$jobs_dir" WSTACK_RUN_ID=abcd1234 python3 -I - "$runner_dir/wstack_stack.py" <<'PY'
import importlib.util, json, os, sys, threading, time
spec = importlib.util.spec_from_file_location("wstack_stack", sys.argv[1])
helper = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helper)
jobs_dir = os.environ["WSTACK_JOBS_DIR"]
seen = {}


def fake_host(answer):
    """Answers the next request file like stack_jobs.py: the result file, then the request file goes."""
    def serve():
        for _ in range(100):
            names = [name for name in os.listdir(jobs_dir) if name.endswith(".request.json")]
            if names:
                path = os.path.join(jobs_dir, names[0])
                seen["name"], seen["request"] = names[0], json.load(open(path))
                with open(path[:-len(".request.json")] + ".result.json", "w") as handle:
                    json.dump(answer, handle)
                os.remove(path)
                return
            time.sleep(0.05)
    thread = threading.Thread(target=serve)
    thread.start()
    return thread


stack = helper.stack
stack._start_scenario()
thread = fake_host({"exit_code": 3, "output": "made-up job line\n", "log": "logs/jobs/abcd1234-1.log"})
result = stack.run("worker-a", ["yarn", "op:gen"], timeout=30)
thread.join()
print("result:", json.dumps(result, sort_keys=True))
print("request name:", seen["name"])
print("request:", json.dumps(seen["request"], sort_keys=True))
print("jobs:", json.dumps(stack.jobs, sort_keys=True))
print("no temp file left:", sorted(os.listdir(jobs_dir)) == ["abcd1234-1.result.json"])
thread = fake_host({"exit_code": None, "output": "stack.run refused: made-up reason"})
second = stack.run("worker-a", ["yarn", "op:chk"], service="worker-api", env={"OP_DAY": "made-up-day"})
thread.join()
print("second name:", seen["name"], json.dumps(seen["request"]["service"]), json.dumps(seen["request"]["env"]))
print("jobs keep env names, not values:", json.dumps(stack.jobs[-1]["env"]), "made-up-day" not in json.dumps(stack.jobs))
print("stack.run alone is not injected:", stack.injected)
print("second:", json.dumps(second, sort_keys=True))
stack._start_scenario()
print("jobs after a new scenario:", stack.jobs)
helper.JOB_RESULT_MARGIN_S = 0.3
begin = time.monotonic()
try:
    stack.run("worker-a", ["yarn", "op:gen"], timeout="bad")
    print("no result: returned")
except TimeoutError as error:
    print("no result:", type(error).__name__, time.monotonic() - begin < 2, str(error))
PY
)"
assert "stack.run returns exit_code and output, without the log key" \
  'grep -qxF "result: {\"exit_code\": 3, \"output\": \"made-up job line\\n\"}" <<< "$helper_checks"'
assert "the request file is /jobs/<run id>-<n>.request.json" \
  'grep -qxF "request name: abcd1234-1.request.json" <<< "$helper_checks"'
assert "the request holds app, service null, command, env null, and timeout" \
  'grep -qxF "request: {\"app\": \"worker-a\", \"command\": [\"yarn\", \"op:gen\"], \"env\": null, \"service\": null, \"timeout\": 30}" <<< "$helper_checks"'
assert "stack.jobs lists app, command, exit code, and log of each job of the scenario" \
  'grep -qxF "jobs: [{\"app\": \"worker-a\", \"command\": [\"yarn\", \"op:gen\"], \"env\": [], \"exit_code\": 3, \"log\": \"logs/jobs/abcd1234-1.log\"}]" <<< "$helper_checks"'
assert "the helper leaves no temp file in the jobs folder" 'grep -qxF "no temp file left: True" <<< "$helper_checks"'
assert "the next request is number 2 and passes the service and env" \
  'grep -qxF "second name: abcd1234-2.request.json \"worker-api\" {\"OP_DAY\": \"made-up-day\"}" <<< "$helper_checks"'
assert "stack.jobs keeps the env names only, never a value" \
  'grep -qxF "jobs keep env names, not values: [\"OP_DAY\"] True" <<< "$helper_checks"'
assert "a scenario that calls only stack.run is not marked injected" \
  'grep -qxF "stack.run alone is not injected: False" <<< "$helper_checks"'
assert "a refused request returns exit_code None and the reason" \
  'grep -qxF "second: {\"exit_code\": null, \"output\": \"stack.run refused: made-up reason\"}" <<< "$helper_checks"'
assert "a new scenario empties stack.jobs" 'grep -qxF "jobs after a new scenario: []" <<< "$helper_checks"'
assert "no result within the margin raises TimeoutError" \
  'grep -q "^no result: TimeoutError True stack.run: no result from the host within" <<< "$helper_checks"'

echo "== stack.run: the runner lists the jobs of each scenario"
jobs_helper="$run_dir/jobs_helper.py"
printf '%s\n' 'class _S:' '    injected = False' '    jobs = []' '    def _start_scenario(self):' \
  '        self.jobs = []' '    def run(self, app, command):' \
  '        self.jobs = self.jobs + [{"app": app, "command": command, "exit_code": 0, "log": None}]' \
  'stack = _S()' > "$jobs_helper"
mkdir -p "$run_dir/jobs-features"
printf '%s\n' 'from wstack_stack import stack' '' '' 'def runs_a_job():' '    """' '    Given: g' '    When:  w' \
  '    Then:  t' '    Edges: none' '    Kind:  happy' '    """' '    stack.run("worker-a", ["yarn", "op:gen"])' '' '' \
  'def runs_none():' '    """' '    Given: g' '    When:  w' '    Then:  t' '    Edges: none' '    Kind:  happy' \
  '    """' > "$run_dir/jobs-features/jobs.py"
WSTACK_HELPER_FILE="$jobs_helper" python3 "$runner_dir/stack_runner.py" run --services worker-a \
  --out "$run_dir/jobs.json" "$run_dir/jobs-features" >/dev/null 2>&1 || true
assert "a scenario that called stack.run has its jobs in results.json" \
  '[ "$(python3 -c "import json; print(json.dumps([r.get(\"jobs\") for r in json.load(open(\"$run_dir/jobs.json\"))]))")" = "[[{\"app\": \"worker-a\", \"command\": [\"yarn\", \"op:gen\"], \"exit_code\": 0, \"log\": null}], null]" ]'

echo "== stack.run: the host checks of a request (stack_jobs.py)"
jobs_home="$run_dir/home"
jobs_state="$jobs_home/.wstack/stacks/acme-1a2b3c4d"
mkdir -p "$jobs_state/compose"
echo '{"status": "up", "services": {"worker-a": {}, "example-service": {}}}' > "$jobs_state/plan.json"
echo '{"services": {"worker-api": {"labels": {"wstack.app": "worker-a"}}}}' > "$jobs_state/compose/worker-a.json"
echo '{"services": {"example-api": {"labels": ["wstack.app=example-service"]}, "example-cron": {"labels": ["wstack.app=example-service"]}, "example-init": {}}}' \
  > "$jobs_state/compose/example-service.json"
check_job() {  # <request JSON>: "ok <service> <timeout> <command JSON>[ <env args JSON>]" or "refused <reason>"
  HOME="$jobs_home" python3 -I - "$repo_root/scripts/stack" "$1" <<'PY'
import json, sys
sys.path.insert(0, sys.argv[1])
from stack_jobs import check_request
try:
    service, command, timeout, env_args = check_request(json.loads(sys.argv[2]), "acme-1a2b3c4d")
    print("ok", service, timeout, json.dumps(command) + (" " + json.dumps(env_args) if env_args else ""))
except ValueError as error:
    print("refused", error)
PY
}
assert "a valid request with no service gets the only service of the slice, and the timeout rounds up" \
  '[ "$(check_job "{\"app\": \"worker-a\", \"service\": null, \"command\": [\"yarn\", \"op:gen\"], \"timeout\": 2.5}")" = "ok worker-api 3 [\"yarn\", \"op:gen\"]" ]'
assert "an app with two slice services needs service" \
  '[[ "$(check_job "{\"app\": \"example-service\", \"service\": null, \"command\": [\"x\"], \"timeout\": 5}")" == "refused "*"service="* ]]'
assert "a named slice service of a list-labelled app is accepted" \
  '[ "$(check_job "{\"app\": \"example-service\", \"service\": \"example-cron\", \"command\": [\"x\"], \"timeout\": 5}")" = "ok example-cron 5 [\"x\"]" ]'
assert "a service with no wstack.app label of the app is refused" \
  '[[ "$(check_job "{\"app\": \"example-service\", \"service\": \"example-init\", \"command\": [\"x\"], \"timeout\": 5}")" == refused* ]]'
assert "a service of another app is refused" \
  '[[ "$(check_job "{\"app\": \"worker-a\", \"service\": \"example-api\", \"command\": [\"x\"], \"timeout\": 5}")" == refused* ]]'
assert "an app that is not a service of the stack is refused" \
  '[[ "$(check_job "{\"app\": \"legacy-d\", \"service\": null, \"command\": [\"x\"], \"timeout\": 5}")" == refused* ]]'
assert "an app name with a path part is refused" \
  '[[ "$(check_job "{\"app\": \"../worker-a\", \"service\": null, \"command\": [\"x\"], \"timeout\": 5}")" == refused* ]]'
for bad_command in '"yarn op:gen"' '[]' '["yarn", 3]' 'null' '["a\u0000b"]'; do
  assert "a command that is not a non-empty list of strings is refused: $bad_command" \
    '[[ "$(check_job "{\"app\": \"worker-a\", \"service\": null, \"command\": $bad_command, \"timeout\": 5}")" == "refused "*"command"* ]]'
done
for bad_timeout in 0 -1 3601 true '"60"' NaN Infinity; do
  assert "a timeout that is not a positive number of at most 3600 is refused: $bad_timeout" \
    '[[ "$(check_job "{\"app\": \"worker-a\", \"service\": null, \"command\": [\"x\"], \"timeout\": $bad_timeout}")" == "refused "*"timeout"* ]]'
done
assert "a timeout of 3600 is accepted" \
  '[ "$(check_job "{\"app\": \"worker-a\", \"service\": null, \"command\": [\"x\"], \"timeout\": 3600}")" = "ok worker-api 3600 [\"x\"]" ]'
env_job() {  # <env JSON>
  check_job "{\"app\": \"worker-a\", \"service\": null, \"command\": [\"x\"], \"timeout\": 5, \"env\": $1}"
}
assert "env becomes NAME=value arguments in name order" \
  '[ "$(env_job "{\"OP_MODE\": \"full run\", \"A_1\": \"\"}")" = "ok worker-api 5 [\"x\"] [\"A_1=\", \"OP_MODE=full run\"]" ]'
assert "env null or empty adds no argument" \
  '[ "$(env_job null)" = "ok worker-api 5 [\"x\"]" ] && [ "$(env_job "{}")" = "ok worker-api 5 [\"x\"]" ]'
for bad_env in '["A=1"]' '{"lower": "1"}' '{"1A": "1"}' '{"A-B": "1"}' '{"WSTACK_URL_X": "1"}' '{"A": 1}' \
  '{"A": "two\nlines"}' '{"A": "cr\rhere"}' '{"A": "a\u0000b"}'; do
  assert "a bad env is refused: $bad_env" '[[ "$(env_job "$bad_env")" == "refused "*"env"* ]]'
done
many_env="{$(for i in $(seq 1 21); do printf '"N_%s": "v",' "$i"; done | sed 's/,$//')}"
twenty_env="{$(for i in $(seq 1 20); do printf '"N_%s": "v",' "$i"; done | sed 's/,$//')}"
assert "env with 21 entries is refused, and 20 are accepted" \
  '[[ "$(env_job "$many_env")" == "refused "*"env"* ]] && [[ "$(env_job "$twenty_env")" == ok* ]]'
assert "a request that is not an object is refused" '[[ "$(check_job "[1]")" == refused* ]]'
echo '{"status": "down", "services": {"worker-a": {}}}' > "$jobs_state/plan.json"
assert "a stack that is not up is refused" \
  '[[ "$(check_job "{\"app\": \"worker-a\", \"service\": null, \"command\": [\"x\"], \"timeout\": 5}")" == "refused "*"not up"* ]]'
finish
