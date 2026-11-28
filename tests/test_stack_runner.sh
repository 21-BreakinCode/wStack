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

partial="$(headers partial-header.py)"
assert "partial header is not complete" '[ "$(echo "$partial" | query "d[0][\"complete\"]")" = "false" ]'

import_error="$(headers import-error.py)"
assert "import-error file still lists its scenarios" '[ "$(echo "$import_error" | query "[s[\"name\"] for s in d]")" = "[\"never_runs\"]" ]'
finish
