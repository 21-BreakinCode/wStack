#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
graph_py="$repo_root/scripts/stack/stack_graph.py"
fixture_dir="$repo_root/tests/fixtures/stack/contracts"

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
contracts_json="$work_dir/contracts.json"
python3 - "$fixture_dir" "$contracts_json" <<'PY'
import json, sys, pathlib
fixtures = pathlib.Path(sys.argv[1])
merged = {p.stem: json.loads(p.read_text()) for p in sorted(fixtures.glob("*.json"))}
pathlib.Path(sys.argv[2]).write_text(json.dumps(merged))
PY

walk() { python3 "$graph_py" "$@" "$contracts_json"; }
field() { python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin)[sys.argv[1]]))' "$1"; }

depth1="$(walk example-service 1)"
assert "depth 1 services" '[ "$(echo "$depth1" | field services)" = "[\"example-service\", \"client-c\", \"worker-a\", \"worker-b\"]" ]'
assert "depth 1 edges" '[ "$(echo "$depth1" | field edges)" = "[[\"client-c\", \"example-service\"], [\"example-service\", \"worker-a\"], [\"example-service\", \"worker-b\"], [\"worker-a\", \"example-service\"]]" ]'
assert "depth 1 no unknown apps" '[ "$(echo "$depth1" | field unknown_apps)" = "[]" ]'

depth2="$(walk example-service 2)"
assert "depth 2 adds legacy-d" '[ "$(echo "$depth2" | field services)" = "[\"example-service\", \"client-c\", \"legacy-d\", \"worker-a\", \"worker-b\"]" ]'
assert "depth 2 adds client-c to legacy-d" 'echo "$depth2" | field edges | grep_all "\[\"client-c\", \"legacy-d\"\]"'

from_b="$(walk worker-b 1)"
assert "depth 1 from worker-b" '[ "$(echo "$from_b" | field services)" = "[\"worker-b\", \"example-service\"]" ]'

python3 - "$contracts_json" "$work_dir/unknown.json" <<'PY'
import json, sys
contracts = json.load(open(sys.argv[1]))
contracts["worker-b"]["sections"]["depends_on"]["items"].append({"text": "calls ghost", "refs": ["x:1"], "app": "ghost-e", "mapped_commit": "abcd1234"})
json.dump(contracts, open(sys.argv[2], "w"))
PY
unknown="$(python3 "$graph_py" worker-b 1 "$work_dir/unknown.json")"
assert "unknown app listed" '[ "$(echo "$unknown" | field unknown_apps)" = "[\"ghost-e\"]" ]'
assert "unknown app not a service" '[ "$(echo "$unknown" | field services)" = "[\"worker-b\", \"example-service\"]" ]'

python3 - "$contracts_json" "$work_dir/neighbors.json" <<'PY'
import json, sys
contracts = json.load(open(sys.argv[1]))
contracts["worker-a"]["sections"]["depends_on"]["items"] += [
    {"text": "calls worker-b", "refs": ["x:1"], "app": "worker-b", "mapped_commit": "abcd1234"},
    {"text": "calls legacy-d", "refs": ["x:2"], "app": "legacy-d", "mapped_commit": "abcd1234"},
]
json.dump(contracts, open(sys.argv[2], "w"))
PY
neighbors="$(python3 "$graph_py" example-service 1 "$work_dir/neighbors.json")"
assert "depth 1 keeps edge between two neighbors" 'echo "$neighbors" | field edges | grep_all "\[\"worker-a\", \"worker-b\"\]"'
assert "depth 1 drops edge to app outside services" '! echo "$neighbors" | field edges | grep_all "legacy-d"'

outside_walk="$(PYTHONPATH="$repo_root/scripts/stack" python3 -c '
import json, sys
from stack_graph import walk
print(json.dumps(walk("example-service", json.load(open(sys.argv[1])), 2, outside={"client-c"})))' "$contracts_json")"
assert "an outside app never joins, and the walk does not pass through it" '[ "$(echo "$outside_walk" | field services)" = "[\"example-service\", \"worker-a\", \"worker-b\"]" ]'
assert "no real edge touches an outside app" '! echo "$outside_walk" | field edges | grep_all "client-c"'

assert "bad call exits 2" '[ "$(python3 "$graph_py" worker-b >/dev/null 2>&1; echo $?)" = 2 ]'
finish
