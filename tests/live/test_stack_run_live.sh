#!/usr/bin/env bash
# Live test of stack-run.sh (spec sections 11 to 13, rulings R98-R103) on a real stack from stack-up.sh. Not run by
# run-all. Needs Docker, no Vault: the render volume gets a made-up secrets.list. Two made-up services: example-service
# calls worker-a through the recorder, and worker-a answers a made-up secret. One feature file has a happy and a
# failure scenario for that edge, and a scenario on the stub edge worker-a -> legacy-d that is not runnable. The
# runs: one failing scenario added (exit 1, no stamp), the feature file alone (exit 0, stamp, report.html), and one
# scenario through --feature and --scenario (exit 1 on the coverage gap, stamp unchanged), and stack.run jobs of
# worker-a (one exits 3, one times out, one is refused), and a secret in a scenario header (redacted in report.md and
# results.json, the bundle kept). The deny list holds googleapis.com, which secrets.list also holds as a made-up
# universe_domain: the deny row stays as written. No output line and no bundle file may hold the secret. Uses a temp HOME and made-up git trees. Every name starts with wstack-test-run-.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$repo_root/tests/_assert.sh"
docker info >/dev/null 2>&1 || { echo "SKIP: Docker is not running"; exit 0; }

up_sh="$repo_root/scripts/stack-up.sh"
run_sh="$repo_root/scripts/stack-run.sh"
stack_dir="$repo_root/scripts/stack"
run_id="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
stack_id="test-run-$run_id"
project="wstack-$stack_id"
volume="$project-render" holder="$project-holder" network="$project-net"
labels=(--label "wstack.test=$run_id" --label "wstack.stack=$stack_id")
python_image="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["python"])' "$stack_dir/images.json")"
secret="made-up-R4n-value-77"
label="[vault:secret/worker-a#token]"

work_dir="$(mktemp -d)"
work_dir="$(cd "$work_dir" && pwd -P)"
# render-page.sh finds am.mjs through the plugin list of the real HOME, so find it before HOME changes
if [ -z "${WSTACK_AMJS:-}" ]; then
  amjs_dir="$(claude plugin list --json 2>/dev/null | jq -r '[.[] | select(.id == "answer-me-with-html@answer-me-with-html" and .enabled == true)] | first | .installPath // empty' 2>/dev/null || true)"
  [ -z "$amjs_dir" ] || export WSTACK_AMJS="$amjs_dir/answer-me-with-html/scripts/am.mjs"
fi
export DOCKER_CONFIG="${DOCKER_CONFIG:-$HOME/.docker}"
export HOME="$work_dir/home"
leftovers() {
  docker ps -aq --filter "label=com.docker.compose.project=$project"
  docker ps -aq --filter "label=wstack.stack=$stack_id"
  docker ps -aq --filter "name=$project"
  docker volume ls -q --filter "name=$project"
  docker network ls -q --filter "name=$project"
  docker images -q --filter "reference=$project-*"
}
cleanup() {
  local ids images
  ids="$(docker ps -aq --filter "label=com.docker.compose.project=$project"; docker ps -aq --filter "label=wstack.stack=$stack_id")"
  [ -z "$ids" ] || docker rm -f $ids >/dev/null 2>&1 || true
  docker volume rm "$volume" >/dev/null 2>&1 || true
  docker network rm "$network" >/dev/null 2>&1 || true
  images="$(docker images -q --filter "reference=$project-*")"
  [ -z "$images" ] || docker image rm -f $images >/dev/null 2>&1 || true
  rm -rf "$work_dir"
}
trap cleanup EXIT

tools_dockerfile="$stack_dir/images/tools.Dockerfile"
tools_image="wstack-tools:$(shasum -a 256 "$tools_dockerfile" | cut -c1-12)" # the stack-render.sh rule
docker image inspect "$tools_image" >/dev/null 2>&1 \
  || docker build -q -t "$tools_image" -f "$tools_dockerfile" "$stack_dir/images" >/dev/null

echo "== the made-up render: volume, holder, env files, and secrets.list"
src="$work_dir/src"
mkdir -p "$src/example-service" "$src/worker-a"
printf 'export LOG_LEVEL=info\n' > "$src/example-service/env"
printf 'export LOG_LEVEL=info\n' > "$src/worker-a/env"
python3 -I - "$stack_dir" "$secret" > "$src/secrets.list" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from stack_render import secret_forms
print("".join(f"vault:secret/worker-a#token\t{form}\n" for form in sorted(secret_forms(sys.argv[2]))), end="")
# the universe_domain of a service-account key, as a render made before GCP_PUBLIC_FIELDS listed it
print("".join(f"vault:secret/worker-a#universe_domain\t{form}\n" for form in sorted(secret_forms("googleapis.com"))),
      end="")
PY
docker volume create --driver local --opt type=tmpfs --opt device=tmpfs "${labels[@]}" "$volume" >/dev/null
docker run -d --name "$holder" "${labels[@]}" -v "$volume:/render:ro" --entrypoint sleep "$tools_image" infinity >/dev/null
docker run --rm "${labels[@]}" -v "$volume:/render" -v "$src:/src:ro" "$tools_image" \
  sh -c 'cp -R /src/. /render/ && find /render -type f -exec chmod 0644 {} + && chmod 0600 /render/secrets.list'
rm -f "$src/secrets.list"

echo "== the made-up git trees, slices, features, plan, and keys"
org_dir="$work_dir/vault/01Project/Acme"
state_dir="$HOME/.wstack/stacks/$stack_id"
features="$org_dir/Services/example-service/stack/features"
mkdir -p "$state_dir" "$features"
echo googleapis.com > "$org_dir/stack-deny.txt"  # a deny row that equals a Vault value: public text
for app in example-service worker-a; do
  tree="$work_dir/trees/$app"
  mkdir -p "$tree" "$org_dir/Services/$app/stack"
  printf '%s\n' "FROM $python_image" 'COPY app.py /app/app.py' 'CMD ["python", "/app/app.py"]' > "$tree/Dockerfile"
  cat > "$tree/app.py" <<'PY'
"""A made-up service. GET /item answers the made-up secret. GET /order calls worker-a /item through the recorder and
answers its body, or 502 when worker-a fails."""
import http.server
import json
import os
import urllib.error
import urllib.request


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        status, body = 200, json.dumps({"item": 1, "detail": os.environ["MADE_UP_SECRET"]}).encode()
        if self.path == "/order":
            try:
                with urllib.request.urlopen(os.environ["WSTACK_URL_WORKER_A"] + "/item", timeout=10) as reply:
                    body = reply.read()
            except urllib.error.HTTPError as error:
                status, body = 502, json.dumps({"error": f"worker-a answered {error.code}"}).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


http.server.ThreadingHTTPServer(("", 8000), Handler).serve_forever()
PY
  git -C "$tree" init -q -b main
  git -C "$tree" add Dockerfile app.py
  git -C "$tree" -c user.name=t -c user.email=t@example.invalid commit -q -m "made-up service"
  printf '%s\n' 'services:' "  ${app%%-*}-api:" "    build: \${WSTACK_TREE_$(echo "$app" | tr 'a-z-' 'A-Z_')}" \
    "    labels: { wstack.app: $app }" '    ports: ["8000"]' "    environment: { MADE_UP_SECRET: $secret }" \
    > "$org_dir/Services/$app/stack/compose.yml"
  printf '%s\n' 'keys:' '  env:' '    LOG_LEVEL: { allow: a level name }' > "$org_dir/Services/$app/stack/stack.yaml"
done
cat > "$features/orders.py" <<'PY'
from wstack_stack import stack


def order_round_trip():
    """
    Given: worker-a holds one item
    When:  the runner gets /order from example-service
    Then:  example-service answers 200 with the item of worker-a
    Edges: example-service -> worker-a
    Kind:  happy
    """
    response = stack.http("example-service", "GET", "/order")
    print("example-service answered " + response.text)  # holds the made-up secret: stack-run.sh must print the label
    assert response.status == 200, response.status
    assert stack.calls("example-service->worker-a"), "no call on the edge"


def order_worker_down():
    """
    Given: worker-a answers 503 once
    When:  the runner gets /order from example-service
    Then:  example-service answers 502
    Edges: example-service -> worker-a
    Kind:  failure
    """
    stack.inject("example-service->worker-a", {"status": 503}, 1)
    assert stack.http("example-service", "GET", "/order").status == 502


def legacy_lookup():
    """
    Given: legacy-d holds one record
    When:  worker-a looks it up
    Then:  worker-a gets the record
    Edges: worker-a -> legacy-d
    Kind:  happy
    """
    raise AssertionError("a scenario that is not runnable never runs")
PY
python3 -I - "$state_dir" "$stack_id" "$work_dir" <<'PY'
import json, subprocess, sys
state, stack_id, work = sys.argv[1:4]
def service(app):
    tree = f"{work}/trees/{app}"
    sha = subprocess.run(["git", "-C", tree, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
    return {"repo_path": tree, "common_dir": f"{tree}/.git", "slice_dir": f"{work}/vault/01Project/Acme/Services/{app}/stack",
            "trees": [{"path": tree, "branch": "main", "sha": sha}], "chosen_tree": tree, "needs_approval": False}
json.dump({"stack_id": stack_id, "status": "planned", "org": "Acme", "root": "example-service", "depth": 1,
           "services": {app: service(app) for app in ("example-service", "worker-a")},
           "edges": [{"from": "example-service", "to": "worker-a", "class": "real"},
                     {"from": "worker-a", "to": "legacy-d", "class": "stub"},
                     {"from": "client-c", "to": "worker-a", "class": "outside"}]}, open(f"{state}/plan.json", "w"))
literal = {"source": "literal", "ref": None, "markers": []}
json.dump({app: {"files": {}, "env": {"LOG_LEVEL": literal}, "short_secret_fields": [], "vault_paths": []}
           for app in ("example-service", "worker-a")}, open(f"{state}/keys.json", "w"))
PY
table_line="$(python3 "$stack_dir/stack_table.py" write "$stack_id")"
bash "$repo_root/scripts/stack-confirm-subs.sh" "$stack_id" "${table_line%% *}" >/dev/null

outputs="$work_dir/outputs.log"
run() {  # sets out and status, and keeps every output line for the leak check
  status=0
  out="$("$@" 2>&1)" || status=$?
  printf '%s\n' "$out" >> "$outputs"
  echo "$out" | sed 's/^/    | /'
}
host_port() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))[sys.argv[2]][sys.argv[3]])' "$state_dir/ports.json" "$1" "$2"; }
wait_for_recorder() {  # stack-collect.sh restarts the recorder; the next run needs its listeners
  local port
  port="$(host_port recorder 18002)"
  for _ in $(seq 1 40); do
    [ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/item" || true)" = 200 ] && return 0
    sleep 0.5
  done
  return 1
}
row_of() { grep -F -- ".py::$2 |" "$1/report.md"; }
results_value() {  # <bundle> <scenario> <python expression of r>
  python3 -c 'import json, sys
r = [r for r in json.load(open(sys.argv[1])) if r["scenario"] == sys.argv[2]][0]
print(eval(sys.argv[3]))' "$1/results.json" "$2" "$3"
}
stamp_text() { cat "$state_dir/stamp.json" 2>/dev/null || true; }
scope_of() { python3 -c 'import json, sys
repos = json.load(open(sys.argv[1]))["repos"]
print(" ".join(e["app"] + "=" + e["scope"] + ":" + ",".join("->".join(x) for x in e["stub_edges"])
               for _d, e in sorted(repos.items())))' "$state_dir/stamp.json"; }
bundle_has_files() {
  local file
  for file in results.json report.md report.html http.har pubsub.jsonl storage.json resolver.log commits.json \
    versions.json logs/worker-a.log; do [ -e "$bundle/$file" ] || return 1; done
}

echo "== up"
run bash "$up_sh" "$stack_id"
assert "stack-up.sh exits 0" '[ "$status" = 0 ]'
assert "R143: stack-up wrote built.json with the tree id of worker-a" \
  '[[ "$(cat "$state_dir/built.json")" == *"$(git -C "$work_dir/trees/worker-a" rev-parse "HEAD^{tree}")"* ]]'

echo "== run 1: one failing scenario"
cat > "$features/zz_fail.py" <<'PY'
from wstack_stack import stack


def order_answers_teapot():
    """
    Given: worker-a holds one item
    When:  the runner gets /order from example-service
    Then:  example-service answers 418, which it never does
    Edges: example-service -> worker-a
    Kind:  happy
    """
    assert stack.http("example-service", "GET", "/order").status == 418, "made-up failing check"
PY
fail_bundle="$work_dir/bundle-fail"
run bash "$run_sh" "$stack_id" --bundle "$fail_bundle"
assert "a failing scenario exits 1 and writes no stamp" '[ "$status" = 1 ] && [ ! -e "$state_dir/stamp.json" ]'
assert "the runner output shows the failing scenario and its first message line" \
  '[[ "$out" == *"fail zz_fail.py::order_answers_teapot"* ]] && [[ "$out" == *"AssertionError: made-up failing check"* ]]'
assert "R101: the runner output shows the label in place of the secret" \
  '[[ "$out" == *"example-service answered {\"item\": 1, \"detail\": \"$label\"}"* ]]'
assert "the failing run still writes the bundle, report.md, and report.html" \
  '[ -s "$fail_bundle/report.md" ] && [ -s "$fail_bundle/report.html" ] && [ -s "$fail_bundle/http.har" ]'
assert "report.md says fail and shows the failed row" \
  'grep -qxF -- "- Result: fail" "$fail_bundle/report.md" && [[ "$(row_of "$fail_bundle" order_answers_teapot)" == *"| no fail |"* ]]'
rm "$features/zz_fail.py"
assert "the recorder listens again after the collect" wait_for_recorder

echo "== run 2: every scenario passes"
run bash "$run_sh" "$stack_id"
bundle="$(find "$state_dir/runs" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -n 1 || true)"
assert "every runnable scenario passes: exit 0, stamp.json, report.html in runs/<timestamp>" \
  '[ "$status" = 0 ] && [ -s "$state_dir/stamp.json" ] && [ -s "$bundle/report.html" ] && [[ "$out" == *"stack-run: pass: $bundle"* ]]'
assert "the stamp: example-service full, worker-a partial with its stub edge and its outside edge (R145)" \
  '[ "$(scope_of)" = "example-service=full: worker-a=partial:client-c->worker-a,worker-a->legacy-d" ]'
assert "R145: report.md lists the outside edge with the limits" \
  'grep -qxF -- "- client-c -> worker-a: a caller outside the stack, not proved" "$bundle/report.md"'
assert "the stamp tree id is the git tree of the clean tree" \
  '[[ "$(stamp_text)" == *"$(git -C "$work_dir/trees/worker-a" rev-parse "HEAD^{tree}")"* ]]'
assert "report.md: pass, the injected failure row, and the not runnable row" \
  'grep -qxF -- "- Result: pass" "$bundle/report.md" && [[ "$(row_of "$bundle" order_worker_down)" == *"| injected |" ]] && [[ "$(row_of "$bundle" legacy_lookup)" == *"| warn not runnable in this stack |"* ]]'
assert "results.json: injected and the substitutes on the path (the worker-a stub row)" \
  '[ "$(results_value "$bundle" order_worker_down "r[\"injected\"]")" = True ] && [[ "$(results_value "$bundle" order_round_trip "r[\"substitutes\"]")" == *"worker-a: http: legacy-d -> stubs:"* ]]'
assert "the bundle has the collector files and the report" bundle_has_files
assert "the call log reached the scenario: the round trip passed with its calls check" \
  '[ "$(results_value "$bundle" order_round_trip "r[\"result\"]")" = pass ]'
assert "the recorder listens again after the collect" wait_for_recorder

echo "== run 3: --feature, then --scenario (ruling R144)"
stamp_before="$(stamp_text)"
feature_bundle="$work_dir/bundle-feature"
run bash "$run_sh" "$stack_id" --feature "$features/orders.py" --bundle "$feature_bundle"
assert "R144: --feature with no coverage gap still writes no stamp: exit 1 and partial run" \
  '[ "$status" = 1 ] && [ "$(stamp_text)" = "$stamp_before" ] && [[ "$out" == *"stack-run: partial run: no stamp"* ]] && [[ "$out" == *"Coverage gaps: 0."* ]]'
assert "the recorder listens again after the collect" wait_for_recorder
one_bundle="$work_dir/bundle-one"
run bash "$run_sh" "$stack_id" --scenario order_round_trip --bundle "$one_bundle"
assert "R144: --scenario runs one scenario and writes no stamp" \
  '[ "$status" = 1 ] && [ "$(stamp_text)" = "$stamp_before" ] && [[ "$out" == *"stack-run: partial run: no stamp"* ]] && [ "$(python3 -c "import json, sys; print(len(json.load(open(sys.argv[1]))))" "$one_bundle/results.json")" = 1 ]'
assert "the recorder listens again after the collect" wait_for_recorder

echo "== run 3b: stack.run starts one-shot jobs of worker-a on the host"
cat > "$features/zz_jobs.py" <<'PY'
from wstack_stack import stack


def worker_jobs_run():
    """
    Given: worker-a has one-shot jobs
    When:  the runner starts them with stack.run: one to its end, one past its timeout, one bad call
    Then:  the first exits 3 with its redacted line, the second times out, the third is refused
    Edges: example-service -> worker-a
    Kind:  happy
    """
    done = stack.run("worker-a", ["python", "-c", "import os; print('made-up job line ' + os.environ['MADE_UP_SECRET'])"
                                  "; raise SystemExit(3)"])
    assert done["exit_code"] == 3, done
    assert "made-up job line [vault:secret/worker-a#token]" in done["output"], done["output"]
    slow = stack.run("worker-a", ["sleep", "60"], timeout=3)
    assert slow["exit_code"] is None and "timed out after 3 s" in slow["output"], slow
    refused = stack.run("worker-a", "sleep 1")
    assert refused["exit_code"] is None and refused["output"].startswith("stack.run refused:"), refused
    with_env = stack.run("worker-a", ["sh", "-c", "echo \"mode=$OP_MODE\""], env={"OP_MODE": "made-up-mode"})
    assert with_env["exit_code"] == 0 and "mode=made-up-mode" in with_env["output"], with_env


def legacy_stub_and_storage():
    """
    Given: a runtime stub for legacy-d and an object put into storage
    When:  the runner reads the stub through the recorder and lists the bucket
    Then:  the recorder answers the runtime stub, and the bucket holds the object
    Edges: example-service -> worker-a
    Kind:  happy
    """
    import urllib.request
    stack.stub("legacy-d", "orders/1", {"id": 1}, status=201)
    with urllib.request.urlopen("http://recorder:18000/stub/worker-a/legacy-d/orders/1", timeout=10) as reply:
        assert reply.status == 201 and reply.read() == b'{"id": 1}', reply.status
    stack.storage_put("made-up-bucket", "in/one.bin", b"made-up bytes")
    assert stack.storage_list("made-up-bucket") == ["in/one.bin"], stack.storage_list("made-up-bucket")


def legacy_stub_is_gone():
    """
    Given: the scenario before set a runtime stub
    When:  the runner reads the same stub path
    Then:  the recorder answers 404, so the stub did not leak
    Edges: example-service -> worker-a
    Kind:  happy
    """
    import urllib.error
    import urllib.request
    try:
        urllib.request.urlopen("http://recorder:18000/stub/worker-a/legacy-d/orders/1", timeout=10)
        raise AssertionError("the runtime stub of the scenario before still answers")
    except urllib.error.HTTPError as error:
        assert error.code == 404, error.code
PY
jobs_bundle="$work_dir/bundle-jobs"
jobs_started=$SECONDS
run bash "$run_sh" "$stack_id" --feature "$features/zz_jobs.py" --bundle "$jobs_bundle"
job_log() { find "$jobs_bundle/logs/jobs" -name "*-$1.log" 2>/dev/null | head -n 1; }
assert "the jobs scenario passes, as a partial run with exit 1, within 120 s" \
  '[ "$status" = 1 ] && [ "$(results_value "$jobs_bundle" worker_jobs_run "r[\"result\"]")" = pass ] && [ $((SECONDS - jobs_started)) -lt 120 ]'
assert "a scenario that calls only stack.run is not marked injected" \
  '[ "$(results_value "$jobs_bundle" worker_jobs_run "r[\"injected\"]")" = False ]'
assert "stack.stub and storage_put work across the runner, the recorder, and the storage emulator" \
  '[ "$(results_value "$jobs_bundle" legacy_stub_and_storage "r[\"result\"] + str(r[\"injected\"])")" = passFalse ]'
assert "a runtime stub does not reach the next scenario" \
  '[ "$(results_value "$jobs_bundle" legacy_stub_is_gone "r[\"result\"]")" = pass ]'
assert "the report shows the env names of a job, never the value" \
  'grep -qF -- "stack.run worker-a: sh -c" "$jobs_bundle/report.md" && grep -qF ", env OP_MODE, exit 0" "$jobs_bundle/report.md" && ! grep -rqF made-up-mode "$jobs_bundle/report.md" "$jobs_bundle/results.json"'
assert "the watcher printed one line per job" \
  '[[ "$out" == *": worker-a exit 3"* ]] && [[ "$out" == *": worker-a no exit code"* ]] && [[ "$out" == *": refused"* ]]'
assert "the bundle keeps a redacted log of each job that ran, with the label in place of the secret" \
  'grep -qF "made-up job line $label" "$(job_log 1)" && [ -f "$(job_log 2)" ] && [ -z "$(job_log 3)" ]'
assert "report.md lists the job commands of the scenario and the schedule limit" \
  'grep -qF -- "- zz_jobs.py::worker_jobs_run: stack.run worker-a: python -c" "$jobs_bundle/report.md" && grep -qF -- "- zz_jobs.py::worker_jobs_run: stack.run worker-a: sleep 60, no exit code" "$jobs_bundle/report.md" && grep -qxF -- "- Jobs were started by stack.run in place of their schedule, for example a CronJob schedule." "$jobs_bundle/report.md"'
assert "no job container is left, also after the timeout" '[ -z "$(docker ps -aq --filter "name=$project-job")" ]'
assert "the worker-a service still runs after its jobs" \
  '[ -n "$(docker ps -q --filter "label=com.docker.compose.project=$project" --filter "label=com.docker.compose.service=worker-api")" ]'
rm "$features/zz_jobs.py"
assert "the recorder listens again after the collect" wait_for_recorder

assert "a deny row that equals a Vault value stays in report.md as written, and the bundle is kept" \
  'grep -qF "googleapis.com" "$bundle/report.md" && ! grep -qF "#universe_domain]" "$bundle/report.md"'

echo "== run 4: a secret in a scenario header is redacted in the report files (ruling R140)"
# printf: the secret goes into the file text, not into this test's command lines
printf '%s\n' 'def leaky_header():' '    """' "    Given: the made-up value $secret" '    When:  nothing happens' \
  '    Then:  nothing changes' '    Edges: example-service -> worker-a' '    Kind:  happy' '    """' > "$features/zz_leak.py"
leak_bundle="$work_dir/bundle-leak"
run bash "$run_sh" "$stack_id" --bundle "$leak_bundle"
assert "R140: report.md and results.json went through the redact step: the label in place of the secret, a clean scan, and the bundle kept" \
  '[ "$status" = 0 ] && [ -s "$leak_bundle/report.html" ] && grep -qF "the made-up value $label" "$leak_bundle/report.md" && grep -qF "the made-up value $label" "$leak_bundle/results.json" && ! grep -rqF "$secret" "$leak_bundle"'
rm "$features/zz_leak.py"

echo "== run 5: an edit after up (rulings R138, R143, R150)"
echo "# made-up edit" >> "$work_dir/trees/worker-a/app.py"
run bash "$run_sh" "$stack_id" --bundle "$work_dir/bundle-stale"
assert "R143: an uncommitted edit after up exits 5, names the app, and runs nothing" \
  '[ "$status" = 5 ] && [ "$out" = "stack-run: worker-a changed since the build: run stack-build.sh again" ] && [ ! -e "$work_dir/bundle-stale" ]'
git -C "$work_dir/trees/worker-a" checkout -q -- app.py

echo "== leaks"
assert "no output line holds the made-up secret" '! grep -qF "$secret" "$outputs"'
assert "no bundle file holds the made-up secret" \
  '! grep -rqF "$secret" "$fail_bundle" "$bundle" "$feature_bundle" "$one_bundle" "$jobs_bundle"'
assert "no runner container is left" '[ -z "$(docker ps -aq --filter "name=$project-runner")" ]'

echo "== down"
run bash "$up_sh" "$stack_id" --down
assert "--down exits 0" '[ "$status" = 0 ]'
images="$(docker images -q --filter "reference=$project-*")"
[ -z "$images" ] || docker image rm -f $images >/dev/null
assert "nothing named $project is left after --down and the image removal" '[ -z "$(leftovers)" ]'
finish
