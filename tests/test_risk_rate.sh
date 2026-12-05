#!/usr/bin/env bash
# risk_rate.py: the undo rating of a task from the risk section of its service contract.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
rate() { python3 "$repo_root/scripts/risk_rate.py" "$@"; }

contract="$work_dir/svc.contract.yaml"
cat > "$contract" <<'YAML'
app_name: svc
sections:
  risk:
    items:
      - text: Migrations change the data shape.
        refs: [db/migrations/0001.sql:1]
        paths: [db/migrations/**]
        level: high
        undo: write and run a down migration
      - text: The auth middleware guards every route.
        refs: [app/auth.py:1]
        paths: [app/auth.py, app/auth/*]
        level: medium
        undo: revert the commit and redeploy
YAML
no_risk="$work_dir/plain.contract.yaml"
printf 'app_name: plain\nsections:\n  gotchas:\n    items: []\n' > "$no_risk"

assert "a migration path rates high" '[ "$(rate "$contract" db/migrations/0002_add.sql | head -1)" = "rating: high" ]'
assert "the highest match wins" '[ "$(rate "$contract" app/auth.py db/migrations/x.sql README.md | head -1)" = "rating: high" ]'
assert "an auth path rates medium" '[ "$(rate "$contract" ./app/auth/session.py | head -1)" = "rating: medium" ]'
assert "a path with no match rates low" '[ "$(rate "$contract" README.md)" = "rating: low" ]'
assert "no paths rates low" '[ "$(rate "$contract")" = "rating: low" ]'
assert "a match line names the path, level, glob, reason, and undo" \
  '[ "$(rate "$contract" app/auth.py | sed -n 2p)" = "match: app/auth.py medium app/auth.py: The auth middleware guards every route. Undo: revert the commit and redeploy" ]'
assert "a contract with no risk items rates unknown" '[ "$(rate "$no_risk" app/auth.py)" = "rating: unknown" ]'
missing_rc=0; rate "$work_dir/none.yaml" a 2>/dev/null || missing_rc=$?
assert "a missing contract exits 2" '[ "$missing_rc" = 2 ]'
assert "stdin: NUL-separated paths with a space and non-ASCII letters" \
  '[ "$(printf "my docs/x.md\0café/db/migrations/1.sql\0db/migrations/2 add.sql\0" | rate "$contract" - | head -1)" = "rating: high" ]'
assert "stdin: an empty input rates low" '[ "$(printf "" | rate "$contract" -)" = "rating: low" ]'
patch="$work_dir/gate-patch.yaml"
printf 'sections:\n  risk:\n    items:\n      - text: Docs are public.\n        refs: [README.md:1]\n        paths: [docs/**]\n        level: medium\n        undo: revert\n' > "$patch"
assert "patch: its risk items replace the contract items" '[ "$(rate --patch "$patch" "$contract" docs/a.md db/migrations/1.sql | head -1)" = "rating: medium" ]'
assert "patch: a patch without risk keeps the contract items" \
  '[ "$(printf "sections:\n  gotchas:\n    items: []\n" > "$work_dir/p2.yaml"; rate --patch "$work_dir/p2.yaml" "$contract" db/migrations/1.sql | head -1)" = "rating: high" ]'
assert "patch: risk items make a plain contract rated" '[ "$(rate --patch "$patch" "$no_risk" docs/a.md | head -1)" = "rating: medium" ]'
bad="$work_dir/bad.contract.yaml"
printf 'sections:\n  risk:\n    items:\n      - x\n      - text: Auth.\n        paths: [app/auth.py]\n        level: medium\n        undo: revert\n' > "$bad"
bad_rc=0; bad_err="$(rate "$bad" app/auth.py 2>&1 >/dev/null)" || bad_rc=$?
assert "shape: a string item stops with a named error" '[ "$bad_rc" = 2 ] && [[ "$bad_err" == *"sections.risk.items[0]"* && "$bad_err" == *contract-validate.sh* ]]'
printf 'sections:\n  risk:\n    items:\n      - text: Odd.\n        paths: db/**\n        level: 3\n        undo: x\n' > "$bad"
bad_rc=0; bad_err="$(rate "$bad" db/a.sql 2>&1 >/dev/null)" || bad_rc=$?
assert "shape: odd paths and level stop with named errors" '[ "$bad_rc" = 2 ] && [[ "$bad_err" == *"paths"* && "$bad_err" == *"level"* && "$bad_err" != *Traceback* ]]'
assert "Python 3.9 syntax" 'python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read(), feature_version=(3,9))" "$repo_root/scripts/risk_rate.py"'

finish
