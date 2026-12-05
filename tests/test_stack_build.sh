#!/usr/bin/env bash
# stack-build.sh (ruling R148) with the fake docker of tests/fixtures/bin and a temp HOME: each exit code, the
# approval loop (exit 3, run each next line, exit 0, then up to date), the remembered tree choice, and a rebuild after
# a commit. No Docker, no Vault. yq must be on the PATH.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
build_sh="$repo_root/scripts/stack-build.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
work_dir="$(cd "$work_dir" && pwd -P)"
# The fixture Service Mapping names repos as $HOME/ws/<app>, so HOME is the test world.
export HOME="$work_dir/home" DOCKER_CONFIG="$work_dir/docker-config"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export VAULT_ADDR=http://127.0.0.1:9 FAKE_LOG="$work_dir/docker.log"
export FAKE_PS_JSON='{"Service":"api","Publishers":[{"URL":"0.0.0.0","TargetPort":8000,"PublishedPort":32768,"Protocol":"tcp"}]}'
unset FAKE_DOCKER_FAIL FAKE_HOLDER_RUNNING FAKE_RESOLVER_IP FAKE_ENV_LOG FAKE_ENV_NAMES_LOG
mkdir -p "$HOME/ws" "$DOCKER_CONFIG" "$work_dir/bin"
echo '{"auths": {"https://index.docker.io/v1/": {}}}' > "$DOCKER_CONFIG/config.json"
printf 'made-up-token' > "$HOME/.vault-token"
# The same key set for the static and the real render, so one approval covers both tables.
echo '{"example-service": {"files": {}, "env": {"STORAGE_EMULATOR_HOST": {"source": "literal", "ref": null, "markers": ["host"]}}, "short_secret_fields": [], "vault_paths": []}}' \
  > "$HOME/canned-keys.json"

# A docker in front of the shared fake: the write step of stack-render.sh copies the canned key set into its /state
# mount, as the tools container writes keys.json or keys-static.json. canned-keys-real.json, if present, is the key
# set of the real render.
{ echo '#!/usr/bin/env bash'; printf 'shared_fake=%q\n' "$repo_root/tests/fixtures/bin/docker"; cat <<'SH'; } > "$work_dir/bin/docker"
set -euo pipefail
if [ "${1:-}" = run ] && [[ " $* " == *" /scripts/stack_render.py write "* ]]; then
  state_mount="" previous="" keys_path=""
  for arg in "$@"; do
    if [ "$previous" = -v ] && [[ "$arg" == *:/state ]]; then state_mount="${arg%:/state}"; fi
    if [ "$previous" = /render ] && [ -z "$keys_path" ]; then keys_path="$arg"; fi  # write /in /render <keys file>
    previous="$arg"
  done
  canned="$HOME/canned-keys.json"
  if [ "$keys_path" = /state/keys.json ] && [ -f "$HOME/canned-keys-real.json" ]; then canned="$HOME/canned-keys-real.json"; fi
  cp "$canned" "$state_mount/${keys_path#/state/}"
  echo "rendered 1 services, 1 keys"
fi
exec "$shared_fake" "$@"
SH
chmod +x "$work_dir/bin/docker"
export PATH="$work_dir/bin:$PATH"

g() { git -c user.name=t -c user.email=t@example.com "$@"; }
make_repo() {  # <app> <file>...: a main checkout at $HOME/ws/<app> with origin/HEAD on main
  local app="$1" checkout="$HOME/ws/$1" file
  shift
  g init -q --bare -b main "$work_dir/origins/$app.git"
  g clone -q "$work_dir/origins/$app.git" "$checkout" 2>/dev/null
  g -C "$checkout" checkout -q -B main
  for file in README "$@"; do mkdir -p "$(dirname "$checkout/$file")"; echo "$app $file" > "$checkout/$file"; done
  g -C "$checkout" add -A
  g -C "$checkout" commit -q -m init
  g -C "$checkout" push -q -u origin main 2>/dev/null
  g -C "$checkout" remote set-head origin main
}
make_repo example-service
echo "FROM python:3.9-slim@sha256:2d97f6910b16bd338d3060f261f53f144965f755599aab1acda1e13cf1731b1b" \
  > "$HOME/ws/example-service/Dockerfile"
g -C "$HOME/ws/example-service" add Dockerfile
g -C "$HOME/ws/example-service" commit -q -m dockerfile
make_repo env-repo packages/example-service/values-development.yml.tpl
printf 'apiVersion: v2\nname: example-service\nversion: 0.1.0\n' > "$HOME/ws/env-repo/packages/example-service/Chart.yaml"
g -C "$HOME/ws/env-repo" add -A
g -C "$HOME/ws/env-repo" commit -q -m chart
root_tree="$HOME/worktrees/example-service/feature tree"
mkdir -p "$(dirname "$root_tree")"
g -C "$HOME/ws/example-service" worktree add -q -b feat/x "$root_tree" main
env_second_tree="$HOME/worktrees/env-repo/second"
g -C "$HOME/ws/env-repo" worktree add -q -b feat/env "$env_second_tree" main
vault="$HOME/vault"
cp -R "$repo_root/tests/fixtures/stack/vault" "$vault"
stack_id="$(python3 "$repo_root/scripts/stack/stack_state.py" stack-id example-service "$root_tree")"
state_dir="$HOME/.wstack/stacks/$stack_id"

run_build() {  # <stack-build.sh arguments>: sets out, err, status, with a fresh fake docker log
  : > "$FAKE_LOG"
  # stack-up.sh runs compose under env -i (ruling R119), so the shared fake reads the FAKE_* values from HOME.
  printf 'FAKE_LOG=%q\nFAKE_PS_JSON=%q\n' "$FAKE_LOG" "$FAKE_PS_JSON" > "$HOME/.fake-docker.env"
  if [ -n "${FAKE_DOCKER_FAIL:-}" ]; then printf 'FAKE_DOCKER_FAIL=%q\n' "$FAKE_DOCKER_FAIL" >> "$HOME/.fake-docker.env"; fi
  status=0
  out="$("$BASH" "$build_sh" "$@" 2>"$work_dir/err")" || status=$?
  err="$(cat "$work_dir/err")"
}
build() { run_build --vault "$vault" --tree "$root_tree" --depth 0 "$@"; }
next_lines() { printf '%s\n' "$out" | sed -n 's/^next: //p'; }
run_next_lines() {
  local line
  while IFS= read -r line; do bash -c "$line" >/dev/null; done <<< "$(next_lines)"
}
plan_status() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["status"])' "$state_dir/plan.json"; }

echo "== exit 2: bad calls and missing prerequisites"
run_build --tree "$root_tree"
assert "no --vault exits 2" '[ "$status" = 2 ] && [[ "$err" == *"usage: stack-build.sh"* ]]'
build --depth x
assert "a bad --depth exits 2" '[ "$status" = 2 ]'
run_build --vault "$vault" --tree "$root_tree" --task only-the-id
assert "--task without --task-dir exits 2" '[ "$status" = 2 ]'
run_build --vault "$vault" --tree "$root_tree" --task 2000-01-02-demo --task-dir "$work_dir/a \$(x)"
assert "a task dir that would change a next line exits 2" '[ "$status" = 2 ] && [[ "$err" == *"in the task dir"* ]]'
run_build --vault "$vault" --tree "$root_tree" --task "a b" --task-dir "$work_dir"
assert "a task id with a space exits 2" '[ "$status" = 2 ] && [[ "$err" == *"not a task id: a b"* ]]'
run_build --vault "$vault" --tree "$work_dir"
assert "a folder outside git exits 2" '[ "$status" = 2 ] && [ "$err" = "stack-build: $work_dir is not in a git tree" ]'
run_build --tree "$root_tree" --id
assert "--id before any plan exits 2 and names the tree" '[ "$status" = 2 ] && [[ "$err" == *"no stack has the root tree $root_tree"* ]]'
FAKE_DOCKER_FAIL=info build
assert "Docker not running exits 2 before any plan" '[ "$status" = 2 ] && [ "$err" = "stack-build: Docker is not running" ] && [ ! -e "$state_dir" ]'

echo "== exit 1: a plan lint error"
slice_compose="$vault/01Project/Acme/Services/example-service/stack/compose.yml"
cp "$slice_compose" "$work_dir/compose.yml.good"
printf '    container_name: fixed\n' >> "$slice_compose"
build
assert "a lint error exits 1 and prints the lint line" \
  '[ "$status" = 1 ] && [ "$out" = "example-service: compose.yml: container_name: service api sets container_name" ]'
cp "$work_dir/compose.yml.good" "$slice_compose"

echo "== exit 4: a tree choice"
build
assert "two trees of the env repo exit 4 with the choose block" \
  '[ "$status" = 4 ] && [ "$(printf "%s\n" "$out" | sed -n 1p)" = "choose env-repo" ] && [[ "$out" == *"  $env_second_tree	feat/env"* ]]'
assert "exit 4 writes no plan and runs no render" '[ ! -e "$state_dir/plan.json" ] && ! grep -q "^docker run" "$FAKE_LOG"'

echo "== exit 3: every approval of the first run, no Vault read"
choose=(--choose "env-repo=$HOME/ws/env-repo")
build "${choose[@]}"
table_sha="$(shasum -a 256 "$state_dir/substitutions.md" | cut -d' ' -f1)"
scripts="$repo_root/scripts"
assert "the first line is the stack id" '[ "$(printf "%s\n" "$out" | sed -n 1p)" = "stack id: $stack_id" ]'
assert "a first build exits 3" '[ "$status" = 3 ]'
assert "a next line approves the root tree" \
  'next_lines | grep_all -xF "bash \"$scripts/stack-confirm-tree.sh\" $stack_id \"$root_tree\""'
assert "a next line approves the env repo tree, which has a second tree" \
  'next_lines | grep_all -xF "bash \"$scripts/stack-confirm-tree.sh\" $stack_id \"$HOME/ws/env-repo\""'
assert "a next line approves the static table by the hash of substitutions.md" \
  'next_lines | grep_all -xF "bash \"$scripts/stack-confirm-subs.sh\" $stack_id $table_sha"'
assert "a next line installs the hook of the root repository" \
  'next_lines | grep_all -xF "bash \"$scripts/stack-hooks.sh\" install $stack_id"'
assert "four next lines" '[ "$(next_lines | wc -l | tr -d " ")" = 4 ]'
assert "the tree lines name the reason" '[[ "$out" == *"stack-build: tree approval needed: $root_tree: missing"* ]]'
assert "no real render before the approvals: no keys.json and no Vault token mount" \
  '[ ! -e "$state_dir/keys.json" ] && [ -e "$state_dir/keys-static.json" ] && ! grep -q "vault-token" "$FAKE_LOG"'
assert "exit 3 runs no compose call and writes no record" \
  '! grep -q "^docker compose" "$FAKE_LOG" && [ -z "$(ls "$state_dir/confirmed" 2>/dev/null)" ]'

echo "== exit 0: run each next line, then the second run ends with the stack up, and the tree choice stays"
build "${choose[@]}"
run_next_lines
build
assert "the second run, with no --choose, exits 0 with the stack up" \
  '[ "$status" = 0 ] && [[ "$out" == *"stack-up: stack $stack_id is up"* ]] && [ "$(plan_status)" = up ]'
assert "the real render read the Vault token after the approvals" 'grep -q "/vault-token:ro" "$FAKE_LOG"'
assert "the env repo keeps its last tree" \
  '[ "$(python3 -c "import json, sys; print(json.load(open(sys.argv[1]))[\"env_repo\"][\"chosen_tree\"])" "$state_dir/plan.json")" = "$HOME/ws/env-repo" ]'
assert "the run printed no next line" '[ -z "$(next_lines)" ]'
build
assert "a third run exits 0, up to date, with no render and no compose call" \
  '[ "$status" = 0 ] && [[ "$out" == *"stack-build: stack $stack_id is up to date"* ]] && ! grep -qE "^docker (run|compose)" "$FAKE_LOG"'
plan_before="$(cat "$state_dir/plan.json")"
run_build --tree "$root_tree" --id
assert "--id prints the stack id and writes nothing" \
  '[ "$status" = 0 ] && [ "$out" = "$stack_id" ] && [ "$(cat "$state_dir/plan.json")" = "$plan_before" ] && [ ! -s "$FAKE_LOG" ]'
run_build --tree "$root_tree/" --id
assert "--id finds the stack from another spelling of the tree" '[ "$status" = 0 ] && [ "$out" = "$stack_id" ]'
echo "== exit 1 from a step, and a stopped holder"
# The fake reports the holder as stopped for the whole run, so the hard check of stack-up.sh stops this build too.
FAKE_HOLDER_RUNNING=false build
assert "a stopped holder container takes the stack down first" '[[ "$out" == *"stack-up: stack $stack_id is down"* ]]'
assert "a failed hard check of stack-up.sh exits 1 and shows its line" \
  '[ "$status" = 1 ] && [[ "$out" == *"no render for stack $stack_id: run stack-render.sh $stack_id first"* ]]'
build
assert "the next run builds it again" '[ "$status" = 0 ] && [ "$(plan_status)" = up ]'

echo "== a commit after the build: down, then a task-scoped approval, then rebuilds with no approval"
task_dir="$work_dir/task folder"
mkdir -p "$task_dir"
printf -- '---\nstatus: verifying\n---\n' > "$task_dir/spec.md"
task_flags=(--task 2000-01-02-demo --task-dir "$task_dir")
echo one > "$root_tree/change.txt"
g -C "$root_tree" add change.txt
g -C "$root_tree" commit -q -m one
build "${task_flags[@]}"
assert "a new commit on an up stack takes it down first" '[[ "$out" == *"stack-up: stack $stack_id is down"* ]]'
assert "the commit-scoped record ended: one tree line with the task flags, and exit 3" \
  '[ "$status" = 3 ] && [ "$(next_lines)" = "bash \"$scripts/stack-confirm-tree.sh\" $stack_id \"$root_tree\" --task 2000-01-02-demo --task-dir \"$task_dir\"" ]'
run_next_lines
build "${task_flags[@]}"
assert "after the task-scoped approval the stack is up" '[ "$status" = 0 ] && [ "$(plan_status)" = up ]'
echo two > "$root_tree/change.txt"
g -C "$root_tree" commit -q -am two
build "${task_flags[@]}"
assert "a fast-forward commit in the task rebuilds with no approval" \
  '[ "$status" = 0 ] && [[ "$out" == *"stack-up: stack $stack_id is down"* ]] && [[ "$out" == *"stack-up: stack $stack_id is up"* ]] && [ -z "$(next_lines)" ]'

echo "== R155: a repository whose hook install refuses gets no next line"
"$BASH" "$repo_root/scripts/stack-up.sh" "$stack_id" --down >/dev/null
"$BASH" "$repo_root/scripts/stack-hooks.sh" uninstall "$stack_id" >/dev/null
g -C "$HOME/ws/example-service" config core.hooksPath .husky
build "${task_flags[@]}"
root_common="$HOME/ws/example-service/.git"
no_hook_line="$HOME/ws/example-service: core.hooksPath is set to .husky in $root_common, so git ignores $root_common/hooks"
assert "R155: core.hooksPath (husky) prints a no hook line, writes no-hook.txt, and the build goes on to up" \
  '[ "$status" = 0 ] && [ -z "$(next_lines)" ] && [[ "$out" == *"stack-build: no hook: $no_hook_line"* ]] && [ "$(cat "$state_dir/no-hook.txt")" = "$no_hook_line" ] && [ "$(plan_status)" = up ]'
g -C "$HOME/ws/example-service" config --unset core.hooksPath

echo "== R155: a tree that git cannot read stops the build"
printf 'x' > "$root_tree/unreadable.txt"
chmod 000 "$root_tree/unreadable.txt"
build "${task_flags[@]}"
assert "R155: exit 1 names the tree, and built.json holds no null" \
  '[ "$status" = 1 ] && [[ "$out" == *"stack-build: git cannot compute the tree id of $root_tree (example-service)"* ]] && ! grep -q null "$state_dir/built.json"'
chmod 600 "$root_tree/unreadable.txt"

echo "== R156: a husky neighbor at depth 1 gets no hook, and the root still gets its hook"
for app in worker-a worker-b client-c; do
  make_repo "$app"
  mkdir -p "$HOME/ws/env-repo/packages/$app"
  echo "$app tpl" > "$HOME/ws/env-repo/packages/$app/values-development.yml.tpl"
  printf 'apiVersion: v2\nname: %s\nversion: 0.1.0\n' "$app" > "$HOME/ws/env-repo/packages/$app/Chart.yaml"
done
g -C "$HOME/ws/env-repo" add -A
g -C "$HOME/ws/env-repo" commit -q -m neighbors
g -C "$HOME/ws/worker-a" checkout -q -b feat/a
g -C "$HOME/ws/worker-a" config core.hooksPath .husky
python3 -c 'import json, sys; keys = json.load(open(sys.argv[1])); json.dump({app: keys["example-service"] for app in ("example-service", "worker-a", "worker-b", "client-c")}, open(sys.argv[1], "w"))' \
  "$HOME/canned-keys.json"
run_build --vault "$vault" --tree "$root_tree" --depth 1
assert "R156: the root gets an install line, the husky neighbor only a no hook line" \
  '[ "$status" = 3 ] && next_lines | grep_all -xF "bash \"$scripts/stack-hooks.sh\" install $stack_id" && [[ "$out" == *"stack-build: no hook: $HOME/ws/worker-a: core.hooksPath is set to .husky"* ]] && ! grep -q "no hook: $HOME/ws/example-service" <<< "$out"'
run_next_lines
assert "R156: after the install line, the root has the hook and a hooks.json entry, and the neighbor has neither" \
  'cmp -s "$repo_root/scripts/stack/pre-push.sh" "$HOME/ws/example-service/.git/hooks/pre-push" && [ "$(bash "$repo_root/scripts/stack-hooks.sh" list uninstall "$stack_id")" = "$HOME/ws/example-service/.git" ] && [ ! -e "$HOME/ws/worker-a/.git/hooks/pre-push" ] && [ ! -e "$HOME/ws/worker-a/.husky" ]'

echo "== the env repo default tree: no choice and no tree approval, and built.json holds its tree id"
# Depth 0: the depth 1 neighbors of this test world have no Dockerfile, so their up fails.
g -C "$HOME/ws/env-repo" push -q origin main 2>/dev/null
build
assert "env default: the build prints why it picked the env tree, and no next line approves it" \
  '[[ "$out" == *"stack-plan: env-repo: default tree $HOME/ws/env-repo: on main, clean, at origin/main"* ]] && ! next_lines | grep_all -F "\"$HOME/ws/env-repo\""'
run_next_lines
build
assert "env default: the stack comes up and built.json holds the env tree id" \
  '[ "$status" = 0 ] && [ "$(plan_status)" = up ] && python3 -c "import json, sys; sys.exit(not json.load(open(sys.argv[1])).get(\"env-repo\"))" "$state_dir/built.json"'

echo "== a slice edit on an up stack: down, and the table asks again"
slice_stack_yaml="$vault/01Project/Acme/Services/example-service/stack/stack.yaml"
cp "$slice_stack_yaml" "$work_dir/slice-stack.yaml.before"
sed -i.bak 's/14\.x/15.x/' "$slice_stack_yaml" && rm -f "$slice_stack_yaml.bak"
build
assert "slice edit: the up stack goes down, and the static table asks again with exit 3" \
  '[ "$status" = 3 ] && [[ "$out" == *"stack-up: stack $stack_id is down"* ]] && [[ "$out" != *"up to date"* ]] && next_lines | grep_all -F "stack-confirm-subs.sh\" $stack_id "'
run_next_lines
build
assert "slice edit: after the approval the stack is up again" '[ "$status" = 0 ] && [ "$(plan_status)" = up ]'
build
assert "slice edit: with no further edit the next run is up to date" \
  '[ "$status" = 0 ] && [[ "$out" == *"stack $stack_id is up to date"* ]]'
cp "$work_dir/slice-stack.yaml.before" "$slice_stack_yaml"

echo "== a compose.yml edit on an up stack: down and rebuild, with no table ask"
slice_compose_yml="$vault/01Project/Acme/Services/example-service/stack/compose.yml"
cp "$slice_compose_yml" "$work_dir/slice-compose.yml.before"
printf '%s\n' '    environment:' '      LOG_LEVEL: info' >> "$slice_compose_yml"
build
assert "compose edit: a new environment entry takes the up stack down, and it comes up again" \
  '[ "$status" = 0 ] && [[ "$out" == *"stack-up: stack $stack_id is down"* ]] && [[ "$out" == *"stack-up: stack $stack_id is up"* ]] && [ -z "$(next_lines)" ]'
assert "compose edit: built.json keeps the tree ids and adds the compose.yml sha256" \
  'python3 -c "import hashlib, json, sys; b = json.load(open(sys.argv[1])); sys.exit(not (b.get(\"example-service\") and b[\"compose_sha256\"][\"example-service\"] == hashlib.sha256(open(sys.argv[2], \"rb\").read()).hexdigest()))" "$state_dir/built.json" "$slice_compose_yml"'
sed -i.bak 's/LOG_LEVEL: info/LOG_LEVEL: debug/' "$slice_compose_yml" && rm -f "$slice_compose_yml.bak"
build
assert "compose edit: an edited environment value takes the up stack down" \
  '[ "$status" = 0 ] && [[ "$out" == *"stack-up: stack $stack_id is down"* ]] && [[ "$out" != *"up to date"* ]]'
build
assert "compose edit: with no further edit the next run is up to date" \
  '[ "$status" = 0 ] && [[ "$out" == *"stack $stack_id is up to date"* ]]'
cp "$work_dir/slice-compose.yml.before" "$slice_compose_yml"

echo "== the key gate runs after each render, before its table"
"$BASH" "$repo_root/scripts/stack-up.sh" "$stack_id" --down >/dev/null
# The real render splits a whole-file Vault value into leaf keys: private_key has no stack.yaml entry, and the
# marked client_email has only allow. STALE_KEY matches no rendered key.
python3 -c '
import json, sys
keys = json.load(open(sys.argv[1]))
leaf = {"source": "vault", "ref": "vault:secret/acme/sa#*"}
keys["example-service"]["files"] = {"example-sa/sa.json": {"private_key": dict(leaf, markers=["vault"]),
                                                           "client_email": dict(leaf, markers=["vault", "email"])}}
json.dump(keys, open(sys.argv[2], "w"))' "$HOME/canned-keys.json" "$HOME/canned-keys-real.json"
stack_yaml="$vault/01Project/Acme/Services/example-service/stack/stack.yaml"
cp "$stack_yaml" "$work_dir/stack.yaml.good"
python3 -c '
import sys
anchor = "    STORAGE_EMULATOR_HOST: { swap: \"${WSTACK_GCS_HOST}\" }\n"
text = open(sys.argv[1]).read()
added = "    STALE_KEY: { allow: a key the render no longer has }\n  \"example-sa/*\":\n    client_email: { allow: a plain address }\n"
open(sys.argv[1], "w").write(text.replace(anchor, anchor + added, 1))' "$stack_yaml"
build
run_next_lines
build
assert "real gate: an unclassified key exits 1 and names the key path and the reason" \
  '[ "$status" = 1 ] && [[ "$out" == *"example-service: unclassified key: example-sa/sa.json: private_key"* ]]'
assert "real gate: a marked key under allow names its reason" \
  '[[ "$out" == *"example-service: a marked key needs swap or allow_real: example-sa/sa.json: client_email"* ]]'
assert "real gate: a stale entry prints as a note" \
  '[[ "$out" == *"example-service: note: stack.yaml entry matches no rendered key: env: STALE_KEY"* ]]'
assert "real gate: no full table, no next line, and no compose call" \
  '[[ "$out" == *"static table is approved"* ]] && [[ "$out" != *"full table"* ]] && [ -z "$(next_lines)" ] && ! grep -q "^docker compose" "$FAKE_LOG"'
cp "$HOME/canned-keys-real.json" "$HOME/canned-keys.json"
build
assert "static gate: an unclassified key exits 1 before the static table and before any Vault read" \
  '[ "$status" = 1 ] && [[ "$out" == *"example-service: unclassified key: example-sa/sa.json: private_key"* ]] && [[ "$out" != *"static table"* ]] && ! grep -q "vault-token" "$FAKE_LOG"'
assert "static gate: a stale entry prints as a note there too" \
  '[[ "$out" == *"example-service: note: stack.yaml entry matches no rendered key: env: STALE_KEY"* ]]'
cp "$work_dir/stack.yaml.good" "$stack_yaml"
finish
