#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
plan_sh="$repo_root/scripts/stack-plan.sh"
fixture_vault="$repo_root/tests/fixtures/stack/vault"

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
work_dir="$(cd "$work_dir" && pwd -P)"
# The fixture Service Mapping names repos as $HOME/ws/<app>, so HOME is the test world.
export HOME="$work_dir/home"; mkdir -p "$HOME/ws"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
g() { git -c user.name=t -c user.email=t@example.com "$@"; }

# make_repo <app> <file>...: a main checkout at $HOME/ws/<app> with origin/HEAD on main.
make_repo() {
  local app="$1" checkout="$HOME/ws/$1" file; shift
  g init -q --bare -b main "$work_dir/origins/$app.git"
  g clone -q "$work_dir/origins/$app.git" "$checkout" 2>/dev/null
  g -C "$checkout" checkout -q -B main
  for file in README "$@"; do mkdir -p "$(dirname "$checkout/$file")"; echo "$app $file" > "$checkout/$file"; done
  g -C "$checkout" add -A
  g -C "$checkout" commit -q -m init
  g -C "$checkout" push -q -u origin main 2>/dev/null
  g -C "$checkout" remote set-head origin main
}
for app in example-service worker-a worker-b client-c; do make_repo "$app"; done
make_repo env-repo packages/{example-service,worker-a,worker-b,client-c}/values-development.yml.tpl
g -C "$HOME/ws/env-repo" push -q origin main:development 2>/dev/null
echo "extra: 1" >> "$HOME/ws/env-repo/packages/worker-a/values-development.yml.tpl"

root_tree="$HOME/worktrees/example-service/my branch"
mkdir -p "$(dirname "$root_tree")"
g -C "$HOME/ws/example-service" worktree add -q -b feat/x "$root_tree" main
vault="$HOME/vault"
cp -R "$fixture_vault" "$vault"
slices="$vault/01Project/Acme/Services"

run_plan() {  # sets out, err, status
  status=0
  out="$(bash "$plan_sh" "$@" 2>"$work_dir/err")" || status=$?
  err="$(cat "$work_dir/err")"
}
# pj <python expression over p>: prints a str as is, anything else as JSON.
pj() {
  python3 -c '
import json, sys
p = json.load(open(sys.argv[1]))
value = eval(sys.argv[2])
print(value if isinstance(value, str) else json.dumps(value))' "$plan_file" "$1"
}

run_plan --vault "$vault" --tree "$root_tree"
assert "plan from a root tree with a space exits 0" '[ "$status" = 0 ]'
expected_id="$(python3 "$repo_root/scripts/stack/stack_state.py" stack-id example-service "$root_tree")"
assert "stdout is only the stack id" '[ "$out" = "$expected_id" ]'
plan_file="$HOME/.wstack/stacks/$expected_id/plan.json"
assert "plan.json written in the state folder" '[ -f "$plan_file" ]'
assert "status planned, org, root, depth" '[ "$(pj "[p[\"status\"], p[\"org\"], p[\"root\"], p[\"depth\"]]")" = "[\"planned\", \"Acme\", \"example-service\", 1]" ]'
assert "plan names 4 services" '[ "$(pj "\" \".join(sorted(p[\"services\"]))")" = "client-c example-service worker-a worker-b" ]'
assert "real edges match the Task 7 graph at depth 1" '[ "$(pj "\" \".join(e[\"from\"] + \">\" + e[\"to\"] for e in p[\"edges\"] if e[\"class\"] == \"real\")")" = "client-c>example-service example-service>worker-a example-service>worker-b worker-a>example-service" ]'
assert "a call out of the stack is a stub edge" '[ "$(pj "\" \".join(e[\"from\"] + \">\" + e[\"to\"] for e in p[\"edges\"] if e[\"class\"] == \"stub\")")" = "client-c>legacy-d" ]'
assert "root chosen_tree is the worktree" '[ "$(pj "p[\"services\"][\"example-service\"][\"chosen_tree\"]")" = "$root_tree" ]'
assert "root on a feature branch needs approval" '[ "$(pj "p[\"services\"][\"example-service\"][\"needs_approval\"]")" = true ]'
assert "worker-b on main with one tree needs no approval" '[ "$(pj "p[\"services\"][\"worker-b\"][\"needs_approval\"]")" = false ]'
assert "worker-b repo_path, common_dir, slice_dir" '[ "$(pj "[p[\"services\"][\"worker-b\"][k] for k in (\"repo_path\", \"common_dir\", \"slice_dir\")]")" = "[\"$HOME/ws/worker-b\", \"$HOME/ws/worker-b/.git\", \"$slices/worker-b/stack\"]" ]'
assert "worker-a drift values" '[ "$(pj "p[\"services\"][\"worker-a\"][\"drift\"]")" = "{\"mapped_commit\": \"aaaa1111\", \"verified_commit\": \"2222222222222222222222222222222222222222\"}" ]'
assert "client-c drift values are null" '[ "$(pj "p[\"services\"][\"client-c\"][\"drift\"]")" = "{\"mapped_commit\": null, \"verified_commit\": null}" ]'
assert "env_repo app, tree, approval" '[ "$(pj "[p[\"env_repo\"][k] for k in (\"app\", \"chosen_tree\", \"needs_approval\")]")" = "[\"env-repo\", \"$HOME/ws/env-repo\", false]" ]'
assert "compare_diff shows the changed template" '[ "$(pj "p[\"env_repo\"][\"compare_diff\"][\"packages/worker-a/values-development.yml.tpl\"]")" = "1 file changed, 1 insertion(+)" ]'
assert "compare_diff is empty for an unchanged template" '[ "$(pj "p[\"env_repo\"][\"compare_diff\"][\"packages/worker-b/values-development.yml.tpl\"]")" = "" ]'
assert "compare_diff has one line per slice" '[ "$(pj "len(p[\"env_repo\"][\"compare_diff\"])")" = 4 ]'
assert "index.json is not written" '[ ! -e "$HOME/.wstack/stacks/index.json" ]'
assert "no unreadable contracts" '[ "$(pj "p[\"unreadable_contracts\"]")" = "[]" ]'

# R13: an unreadable contract outside the stack leaves the walk. The root's own contract is required.
legacy_contract="$slices/legacy-d/legacy-d.contract.yaml"
cp "$legacy_contract" "$work_dir/legacy-d.contract.good"
printf 'app_name: [unclosed\n' > "$legacy_contract"
run_plan --vault "$vault" --tree "$root_tree"
assert "broken contract outside the stack still exits 0" '[ "$status" = 0 ] && [ "$out" = "$expected_id" ]'
assert "broken contract outside the stack goes to stderr" '[[ "$err" == "stack-plan: cannot read contract $legacy_contract: "?* ]]'
assert "broken contract outside the stack stderr names the yq reason" '[[ "$err" == *yaml* ]]'
assert "plan.json lists the unreadable contract" '[ "$(pj "p[\"unreadable_contracts\"]")" = "[\"$legacy_contract\"]" ]'
cp "$work_dir/legacy-d.contract.good" "$legacy_contract"
root_contract="$slices/example-service/example-service.contract.yaml"
cp "$root_contract" "$work_dir/root.contract.good"
printf 'app_name: [unclosed\n' > "$root_contract"
run_plan --vault "$vault" --tree "$root_tree"
assert "broken root contract exits 1" '[ "$status" = 1 ]'
assert "broken root contract prints the line on stdout" '[[ "$out" == "stack-plan: cannot read contract $root_contract: "?* ]]'
assert "broken root contract stdout names the yq reason" '[[ "$out" == *yaml* ]]'
cp "$work_dir/root.contract.good" "$root_contract"

run_plan --tree "$root_tree"
assert "no --vault exits 2" '[ "$status" = 2 ]'
run_plan --vault "$vault" --tree "$root_tree" --depth x
assert "bad --depth exits 2" '[ "$status" = 2 ]'
g init -q "$HOME/ws/unmapped"
run_plan --vault "$vault" --tree "$HOME/ws/unmapped"
assert "unmapped tree exits 2" '[ "$status" = 2 ]'
assert "unmapped tree names the path" '[ "$err" = "stack-plan: $HOME/ws/unmapped is not in a mapped repository" ]'
mkdir -p "$work_dir/no-mapping/01Project/Acme"
sed '/^## Service Mapping/,$d' "$vault/01Project/Acme/handover_handler__initiation.md" > "$work_dir/no-mapping/01Project/Acme/handover_handler__initiation.md"
run_plan --vault "$work_dir/no-mapping" --tree "$root_tree"
assert "vault without a Service Mapping exits 2" '[ "$status" = 2 ] && echo "$err" | grep_all "no Service Mapping"'

cp "$slices/worker-b/stack/compose.yml" "$work_dir/compose.yml.good"
printf '    container_name: fixed\n' >> "$slices/worker-b/stack/compose.yml"
run_plan --vault "$vault" --tree "$root_tree"
assert "bad slice exits 1" '[ "$status" = 1 ]'
assert "bad slice prints the lint line" '[ "$out" = "worker-b: compose.yml: container_name: service worker sets container_name" ]'
cp "$work_dir/compose.yml.good" "$slices/worker-b/stack/compose.yml"

cp "$slices/worker-b/stack/stack.yaml" "$work_dir/stack.yaml.good"
sed -i '' 's/^  app: env-repo$/  app: legacy-d/' "$slices/worker-b/stack/stack.yaml"
run_plan --vault "$vault" --tree "$root_tree"
assert "two env repos exit 1" '[ "$status" = 1 ] && echo "$out" | grep_all "env_source apps differ"'
sed -i '' 's|^  compare_ref: origin/development$|  compare_ref: origin/no-such-branch|' "$work_dir/stack.yaml.good"
cp "$work_dir/stack.yaml.good" "$slices/worker-b/stack/stack.yaml"

g -C "$HOME/ws/worker-b" checkout -q -b feat/b
run_plan --vault "$vault" --tree "$root_tree"
assert "plan with worker-b on a feature branch exits 0" '[ "$status" = 0 ]'
assert "single tree on a feature branch needs approval" '[ "$(pj "p[\"services\"][\"worker-b\"][\"needs_approval\"]")" = true ]'
assert "compare_ref that does not exist reads ref missing" '[ "$(pj "p[\"env_repo\"][\"compare_diff\"][\"packages/worker-b/values-development.yml.tpl\"]")" = "ref missing" ]'

second_tree="$HOME/worktrees/worker-a/second tree"
g -C "$HOME/ws/worker-a" worktree add -q -b feat/a "$second_tree" main
run_plan --vault "$vault" --tree "$root_tree"
assert "two trees of worker-a exit 4" '[ "$status" = 4 ]'
assert "exit 4 prints choose worker-a first" '[ "$(echo "$out" | sed -n 1p)" = "choose worker-a" ]'
assert "exit 4 prints one line per tree and nothing else" '[ "$(echo "$out" | wc -l | tr -d " ")" = 3 ]'
assert "exit 4 tree line has path, branch, counts, dirty" 'echo "$out" | grep_all -F "  $second_tree	feat/a	ahead 0	behind 0	clean"'
run_plan --vault "$vault" --tree "$root_tree" --choose "worker-a=$second_tree"
assert "--choose exits 0" '[ "$status" = 0 ]'
assert "--choose sets chosen_tree" '[ "$(pj "p[\"services\"][\"worker-a\"][\"chosen_tree\"]")" = "$second_tree" ]'
assert "a service with two trees needs approval" '[ "$(pj "p[\"services\"][\"worker-a\"][\"needs_approval\"]")" = true ]'
run_plan --vault "$vault" --tree "$root_tree" --choose "worker-a=$work_dir"
assert "--choose of a path that is not a tree exits 2" '[ "$status" = 2 ]'
run_plan --vault "$vault" --tree "$root_tree" --choose "legacy-d=$second_tree"
assert "--choose of an app outside the stack exits 2" '[ "$status" = 2 ]'
assert "index.json is still not written" '[ ! -e "$HOME/.wstack/stacks/index.json" ]'

# R145: at depth 0 the stack is the root only, and client-c and worker-a call it from outside the stack.
run_plan --vault "$vault" --tree "$root_tree" --depth 0
edges_of() { pj "\" \".join(e[\"from\"] + \">\" + e[\"to\"] for e in p[\"edges\"] if e[\"class\"] == \"$1\")"; }
assert "R145: a call from a mapped app outside the stack into it is an outside edge; calls out stay stub edges" \
  '[ "$status" = 0 ] && [ "$(edges_of outside)" = "client-c>example-service worker-a>example-service" ] && [ "$(edges_of stub)" = "example-service>worker-a example-service>worker-b" ] && [ -z "$(edges_of real)" ]'

# outside: in the root slice keeps worker-a out of the stack. Its slice may be missing.
root_stack="$slices/example-service/stack/stack.yaml"
cp "$root_stack" "$work_dir/root-stack.yaml.good"
cp "$slices/worker-b/stack/stack.yaml" "$work_dir/worker-b-stack.yaml.good"
mv "$slices/worker-a/stack" "$work_dir/worker-a-stack"
printf 'outside:\n  - worker-a\n' >> "$root_stack"
printf 'outside:\n  - client-c\n' >> "$slices/worker-b/stack/stack.yaml"
run_plan --vault "$vault" --tree "$root_tree"
assert "outside: plan without the outside app's slice exits 0" '[ "$status" = 0 ] && [ "$out" = "$expected_id" ]'
assert "outside: the outside app is not a service; outside: of a slice that is not the root does not count" \
  '[ "$(pj "\" \".join(sorted(p[\"services\"]))")" = "client-c example-service worker-b" ]'
assert "outside: a call to the outside app is a stub edge" '[ "$(edges_of stub)" = "client-c>legacy-d example-service>worker-a" ]'
assert "outside: a call from the outside app is an outside edge" '[ "$(edges_of outside)" = "worker-a>example-service" ]'
cp "$work_dir/root-stack.yaml.good" "$root_stack"
printf 'outside:\n  - ghost-e\n' >> "$root_stack"
run_plan --vault "$vault" --tree "$root_tree"
assert "outside: an app that is not mapped exits 1 with one line" \
  '[ "$status" = 1 ] && [ "$out" = "example-service: stack.yaml: outside: ghost-e is not in the Service Mapping" ]'
cp "$work_dir/root-stack.yaml.good" "$root_stack"
printf 'outside:\n  - example-service\n' >> "$root_stack"
run_plan --vault "$vault" --tree "$root_tree"
assert "outside: the root exits 1 with one line" \
  '[ "$status" = 1 ] && [ "$out" = "example-service: stack.yaml: outside: example-service is the root" ]'
cp "$work_dir/root-stack.yaml.good" "$root_stack"
mkdir "$slices/worker-a/stack" && echo "notes" > "$slices/worker-a/stack/notes.md"
run_plan --vault "$vault" --tree "$root_tree"
assert "a slice folder with neither stack.yaml nor compose.yml is no slice: one line" \
  '[ "$status" = 1 ] && [ "$out" = "worker-a: stack: no slice: $slices/worker-a/stack has no stack.yaml or compose.yml" ]'
rm -rf "$slices/worker-a/stack"
cp "$work_dir/worker-b-stack.yaml.good" "$slices/worker-b/stack/stack.yaml"
mv "$work_dir/worker-a-stack" "$slices/worker-a/stack"

# R149: the plan of a stack that is up stays as it is.
python3 -c 'import json, sys; p = json.load(open(sys.argv[1])); p["status"] = "up"; json.dump(p, open(sys.argv[1], "w"))' "$plan_file"
plan_before="$(cat "$plan_file")"
run_plan --vault "$vault" --tree "$root_tree" --depth 0
assert "R149: a plan over a stack that is up exits 2 and names the down command" \
  '[ "$status" = 2 ] && [ "$err" = "stack-plan: stack $expected_id is up: run stack-up.sh $expected_id --down first" ]'
assert "R149: the plan of the stack that is up is unchanged" '[ "$(cat "$plan_file")" = "$plan_before" ]'
printf 'not json' > "$plan_file"
run_plan --vault "$vault" --tree "$root_tree" --choose "worker-a=$second_tree"
assert "R149: an unreadable plan.json is not up, so a new plan replaces it" '[ "$status" = 0 ] && [ "$(pj "p[\"status\"]")" = planned ]'

# The env repo default tree: the one tree on the origin/HEAD branch, clean, and at origin/<branch>.
env_main="$HOME/ws/env-repo"
g -C "$env_main" worktree add -q -b feat/env "$HOME/worktrees/env-repo/second" main
run_plan --vault "$vault" --tree "$root_tree" --choose "worker-a=$second_tree"
assert "env default: a dirty main tree is no default, so two env trees exit 4" \
  '[ "$status" = 4 ] && [ "$(echo "$out" | sed -n 1p)" = "choose env-repo" ]'
g -C "$env_main" checkout -q -- packages/worker-a/values-development.yml.tpl
run_plan --vault "$vault" --tree "$root_tree" --choose "worker-a=$second_tree"
assert "env default: a clean main tree at origin/main is picked with one line, then the stack id" \
  '[ "$status" = 0 ] && [ "$out" = "stack-plan: env-repo: default tree $env_main: on main, clean, at origin/main
$expected_id" ]'
assert "env default: the default tree needs no tree approval" \
  '[ "$(pj "[p[\"env_repo\"][k] for k in (\"chosen_tree\", \"needs_approval\")]")" = "[\"$env_main\", false]" ]'
assert "env default: a running service with two trees keeps its approval" '[ "$(pj "p[\"services\"][\"worker-a\"][\"needs_approval\"]")" = true ]'
g -C "$env_main" commit -q --allow-empty -m local
run_plan --vault "$vault" --tree "$root_tree" --choose "worker-a=$second_tree"
assert "env default: a main tree ahead of origin/main is no default, so exit 4" \
  '[ "$status" = 4 ] && [ "$(echo "$out" | sed -n 1p)" = "choose env-repo" ]'
run_plan --vault "$vault" --tree "$root_tree" --choose "worker-a=$second_tree" --choose "env-repo=$env_main"
assert "env default: a chosen env tree that is no default needs approval" '[ "$status" = 0 ] && [ "$(pj "p[\"env_repo\"][\"needs_approval\"]")" = true ]'
finish
