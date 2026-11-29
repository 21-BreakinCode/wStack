#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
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
assert "started is UTC ISO with tenths" 'row passes "r[\"started\"]" | grep -Eq "^\"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]Z\"$"'
assert "row has substitutes list and file name" '[ "$(row passes "[r[\"substitutes\"], r[\"file\"], r[\"kind\"]]")" = "[[], \"a_outcomes.py\", \"happy\"]" ]'
assert "exit code is 1 on fail or error" '[ "$exit_code" = "1" ]'
assert "output line per scenario" 'echo "$output" | grep -Eq "^pass a_outcomes.py::passes \([0-9.]+ s\)$"'
assert "output names exception type and first line only" 'echo "$output" | grep -q "AssertionError: secret-value-123 is wrong$"'
assert "output has no traceback" '! echo "$output" | grep -q "Traceback"'
assert "output drops message second line" '! echo "$output" | grep -q "second line"'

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
assert "missing helper prints one line naming the file" '[ "$(echo "$missing_output" | wc -l | tr -d " ")" = "1" ] && echo "$missing_output" | grep -q "no-such-helper.py"'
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
finish
