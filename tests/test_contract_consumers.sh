#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
script="$repo_root/scripts/contract-consumers.sh"
work_dir="$(mktemp -d)"
export HOME="$work_dir/home"; mkdir -p "$HOME"
trap 'rm -rf "$work_dir"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

ws="$work_dir/ws"; org_dir="$work_dir/vault/Northwind"; mkdir -p "$ws" "$org_dir/Services/pier"
make_clone() {  # <clone path> <file text>: a clone of a new bare origin; the text is pushed to origin only, then fetched
  local origin="$work_dir/origins/${1##*/}.git" seed="$work_dir/seeds/${1##*/}"
  git init -q --bare -b main "$origin"; git init -q -b main "$seed"
  echo start >"$seed/readme.txt"; git -C "$seed" add -A; git -C "$seed" commit -q -m one; git -C "$seed" push -q "$origin" main
  git clone -q "$origin" "$1"
  printf '%s\n' "$2" >"$seed/client.py"; git -C "$seed" add -A; git -C "$seed" commit -q -m two; git -C "$seed" push -q "$origin" main
  git -C "$1" fetch -q origin
}
make_clone "$ws/northwind/dock" 'BASE = "https://pier.northwind.test/v2/berths"'
make_clone "$ws/crane" 'nothing here'
make_clone "$work_dir/elsewhere/ferry" 'url = "/v2/berths/42"'
printf -- '---\norg: Northwind\nworkspace_root: %s\n---\n\n## Service Mapping\n\n| app_name | repo_path | lifeos_subpath |\n| --- | --- | --- |\n| ferry | %s | Services/ferry |\n' \
  "$ws" "$work_dir/elsewhere/ferry" >"$org_dir/handover_handler__initiation.md"
contract="$org_dir/Services/pier/pier.contract.yaml"

run() { set +e; out="$(bash "$script" "$@" 2>"$work_dir/err")"; rc=$?; set -e; err="$(cat "$work_dir/err")"; }

run --mapping-from "$contract" pier.northwind.test /v2/berths
assert "P4: contract-consumers.sh finds a host in a fixture clone at origin/HEAD ($out$err)" '[ $rc = 0 ] && printf "%s\n" "$out" | grep_all -xF "hit: $ws/northwind/dock: client.py:1:BASE = \"https://pier.northwind.test/v2/berths\""'
assert "P4: a route prefix is found in a mapped clone outside the workspace root" 'printf "%s\n" "$out" | grep_all -xF "hit: $work_dir/elsewhere/ferry: client.py:1:url = \"/v2/berths/42\""'
assert "P4: the working tree is not searched, only origin/HEAD" '[ ! -e "$ws/northwind/dock/client.py" ]'
assert "P4: every clone is searched once" '[ "$(printf "%s\n" "$out" | tail -1)" = "clones: 3 searched, 0 timeout, 0 error" ]'

# A git stub that hangs on a grep in the crane clone, so that clone runs past the time limit.
stub_dir="$work_dir/bin"; mkdir -p "$stub_dir"
printf '#!/usr/bin/env bash\ncase " $* " in *" -C %s grep "*) exec sleep 5 ;; esac\nexec %q "$@"\n' "$ws/crane" "$(command -v git)" >"$stub_dir/git"
chmod +x "$stub_dir/git"
set +e; out="$(PATH="$stub_dir:$PATH" bash "$script" --mapping-from "$contract" --time-limit 1 pier.northwind.test 2>"$work_dir/err")"; rc=$?; set -e
assert "P4: a clone past the time limit gives a timeout: line and exit 1 ($out)" '[ $rc = 1 ] && printf "%s\n" "$out" | grep_all -xF "timeout: $ws/crane" && printf "%s\n" "$out" | grep_all -F "hit: $ws/northwind/dock: "'

run pier.northwind.test
assert "no --mapping-from exits 2" '[ $rc = 2 ] && [[ "$err" == contract-consumers:* ]]'
run --mapping-from "$contract"
assert "no pattern exits 2" '[ $rc = 2 ]'
run --mapping-from "$contract" --time-limit 0 x
assert "a bad time limit exits 2" '[ $rc = 2 ] && [[ "$err" == *"--time-limit"* ]]'
run --mapping-from "$work_dir/nowhere/x.contract.yaml" x
assert "no initiation file exits 2" '[ $rc = 2 ] && [[ "$err" == *"no initiation file"* ]]'

finish
