# Local Stack Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Two user-invoked skills, `/build-stack` and `/run-stack`. They start a root service and its contract neighbors locally, with free substitutes and real development configuration. They run every cross-service scenario and guard the push with the result.

**Architecture:** Bash entry scripts call small stdlib Python modules under `scripts/stack/`. YAML becomes JSON through `yq -o=json`, as in `scripts/contract-check.sh`. Everything that touches a secret runs in a container that mounts a per-stack tmpfs volume. The guard hook enforces every approval.

**Tech Stack:** bash 3.2, Python 3.9 stdlib, yq 4.30.8, jq, git, Docker Compose, consul-template, helm, mitmproxy, the Pub/Sub emulator, fake-gcs-server.

**Spec:** `docs/superpowers/specs/2026-11-28-local-stack-design.md`. Read it before any task. Section numbers below refer to it.

## Global Constraints

- Scripts start with `#!/usr/bin/env bash` and `set -euo pipefail`, run on `/bin/bash` 3.2, and quote every path variable.
- Python scripts use only the standard library and run on Python 3.9.
- Functions stay under 50 lines. Files stay under 800 lines.
- Tests never write into `$HOME/Projects/LifeOS/`. Tests that touch `~/.wstack` set `HOME` to a temp folder.
- Test fixtures and docs in this repository use made-up names only: `example-service` (root), `worker-a`, `worker-b`, `client-c`, `legacy-d`, `env-repo`, org `Acme`. Grep for real service names before each commit.
- Tests that need Docker, Vault, or the network live in `tests/live/`. Top-level `tests/test_*.sh` files need none of them.
- Every image that wStack starts is pinned by tag and digest.
- No secret value is ever written under `~/.wstack/`, to the Mac disk, or to command output.
- Both skills are user-invoked (`disable-model-invocation: true`).
- Docs and skill text follow simple English.
- The rollout to real services (slices, features, and a contract for one unmapped legacy service) is not in this plan. It is in the private rollout note `Services/<root>/stack/rollout.md` in the vault.
- Open decision 1 of the spec (feature file format) stays open, and this plan builds option A. Task 21 names the change for option B. Decision 2 is decided: task-scoped tree approval (spec section 5).

## Review Focus

1. Two stacks from two worktrees of one repository run at the same time. Expected: disjoint compose projects, networks, volumes, image tags, and host ports. Test: Task 17.
2. A tree path with a space in it, for example `~/Projects/worktrees/repo/my branch`. Expected: plan, approval, render, and up all work. Tests: Tasks 6 and 9.
3. A secret that contains regex characters (`a+b.c*`), or that shows up JSON-escaped or base64-encoded in a HAR. Expected: each form is replaced, and the bundle scan finds none. Test: Task 23.
4. Docker is not running, or the Vault token expired, during `/build-stack`. Expected: a clear error, the tmpfs volume removed, and `plan.json` not marked `up`. Tests: Tasks 13 and 18.
5. One push carries two refs: an unrelated branch and a stack branch with no passing run. Expected: the stack ref is a miss, so the whole push asks or blocks. A push of the unrelated ref alone passes. Test: Task 27.

## Shared data shapes

Every task uses these shapes. A task that changes one updates this section.

`~/.wstack/stacks/<id>/plan.json`:

```json
{
  "stack_id": "example-service-1a2b3c4d",
  "status": "planned|up|down",
  "org": "Acme",
  "root": "example-service",
  "depth": 1,
  "services": {
    "worker-a": {
      "repo_path": "/abs/path", "common_dir": "/abs/path/.git",
      "slice_dir": "/vault/01Project/Acme/Services/worker-a/stack",
      "trees": [{"path": "/abs/path", "branch": "main", "sha": "<40>", "default_branch": "main",
                 "ahead": 0, "behind": 2, "dirty": false}],
      "chosen_tree": "/abs/path",
      "needs_approval": false,
      "drift": {"mapped_commit": "<sha or null>", "verified_commit": "<sha or null>"}
    }
  },
  "env_repo": {"app": "env-repo", "repo_path": "/abs/path", "common_dir": "/abs/path/.git",
               "trees": ["<same shape as services.*.trees>"], "chosen_tree": "/abs/path", "needs_approval": true,
               "compare_diff": {"<values template path>": "<git diff --stat summary line>|ref missing|no compare_ref|diff failed|"}},
  "edges": [{"from": "example-service", "to": "worker-a", "class": "real|stub"}],
  "unreadable_contracts": ["<sorted contract paths that yq cannot parse; left out of the walk>"]
}
```

Approval records in `confirmed/`: `tree-<sha1 of tree path>` holds one line `<tree path>\t<branch>\t<sha>\t<scope>`. The scope is `commit`, or `task:<task_id>:<task dir>`. `subs-<sha256>` holds the approval time.

`keys.json` (written by the render and the static scan, never holds values):

```json
{"worker-a": {"files": {"worker-config/config.yaml": {"storage.bucket": {"source": "vault", "ref": "secret/a#bucket", "markers": ["bucket"]}}},
              "env": {"STORAGE_HOST": {"source": "literal", "ref": null, "markers": ["host"]}}}}
```

Substitution row: `{"service", "resource", "status": "replaced|real|blocked|not reproduced", "substitute", "gaps"}`.

`results.json` row: `{"file", "scenario", "given", "when", "then", "edges": [[from, to]], "kind", "result": "pass|fail|error|not runnable", "injected", "duration_s", "substitutes"}`.

`stamp.json`: `{"run": "<timestamp>", "repos": {"<common dir>": {"app", "tree_id", "branch", "scope": "full|partial", "stub_edges": [[from, to]]}}}`.

`index.json`: `{"<common dir>": {"<stack id>": "<branch>"}}`.

---

## Phase 0: Spikes

Each spike writes a probe under `tests/spikes/<name>/`, runs it, and records the result in `docs/decisions.md` in the existing S1 format: command, output, result, effect on plan. Real service names go only into the private rollout note. Spikes S-c, S-d, S-f, and S-g need the real services, so the private rollout note holds them.

### Task 1: Spike S-h, long guard reason

**Files:**
- Create: `tests/spikes/guard-long-reason/hooks/hooks.json`, `tests/spikes/guard-long-reason/ask.sh`
- Modify: `docs/decisions.md`

- [ ] **Step 1:** Write `ask.sh`. It emits `permissionDecision: ask` with a 40-row, 5-column table as the reason, rows numbered 01 to 40.
- [ ] **Step 2:** Run `claude --plugin-dir tests/spikes/guard-long-reason --permission-mode bypassPermissions` in a tmux pane (socket `-L wstack-test`, without the HERDR variables), prompt `run: echo WSTACK_SPIKE`, and capture the pane.
- [ ] **Step 3:** Record in `docs/decisions.md` as "S-h". Pass: rows 01 and 40 are both visible. If the prompt cuts the reason, record the last visible row. Tasks 15 and 16 then use the fallback of spec section 8, gate step 7.
- [ ] **Step 4:** Commit: `git add tests/spikes/guard-long-reason docs/decisions.md && git commit -m "docs: spike S-h, long guard reason"`

### Task 2: Spike S-e, resolver behind Docker's embedded DNS

**Files:**
- Create: `tests/spikes/stack-dns/compose.yml`, `tests/spikes/stack-dns/run.sh`
- Modify: `docs/decisions.md`

- [ ] **Step 1:** Write a compose file with a CoreDNS container and a probe container on one user-defined network. CoreDNS is pinned by digest. Its Corefile has `log`, a `template` block that answers NXDOMAIN for `deny.example`, and `forward . 1.1.1.1`. The probe has `dns: <resolver ip>`.
- [ ] **Step 2:** `run.sh` starts the resolver, reads its IP with `docker inspect`, starts the probe, and runs three lookups from the probe: the resolver's container name, `deny.example`, and `example.com`.
- [ ] **Step 3:** Run it. Pass: the container name resolves, `deny.example` gets NXDOMAIN, `example.com` resolves, and the resolver log shows the last two queries.
- [ ] **Step 4:** Record "S-e" with the CoreDNS image digest. If CoreDNS fails, repeat with dnsmasq and record which one passed.
- [ ] **Step 5:** Commit: `git commit -m "docs: spike S-e, stack resolver"` with the spike files and `docs/decisions.md`.

### Task 3: Spike S-b, recorder

**Files:**
- Create: `tests/spikes/stack-recorder/compose.yml`, `tests/spikes/stack-recorder/run.sh`, `tests/spikes/stack-recorder/addon.py`
- Modify: `docs/decisions.md`

- [ ] **Step 1:** Write three tiny `python:3.9-slim` HTTP servers (`a`, `b`, `c`) and one pinned mitmproxy container. The mitmproxy flags are `--mode reverse:http://a:8000@9001 --mode reverse:http://b:8000@9002 --mode reverse:http://c:8000@9003`, the addon, and `--set hardump=/out/http.har`.
- [ ] **Step 2:** The addon answers `/stub/<name>` from a mounted folder. If `/control/fault.json` says `{"9002": {"status": 503, "count": 1}}`, it returns 503 on the next request to port 9002.
- [ ] **Step 3:** `run.sh` calls each port twice and one stub route, then stops mitmproxy.
- [ ] **Step 4:** Pass: the HAR holds 7 entries, the first call to 9002 is 503 and the second is 200, and the stub body matches the file.
- [ ] **Step 5:** Record "S-b" with the image digest and the exact flags. Commit: `git commit -m "docs: spike S-b, stack recorder"`.

### Task 4: Spike S-a, render with the real Vault

**Files:**
- Create: `tests/spikes/stack-render/run.sh`
- Modify: `docs/decisions.md`

This spike reads real development secrets. The probe prints key paths only and never a value.

- [ ] **Step 1:** Write `run.sh <env repo tree> <chart> <values template>`. It creates a tmpfs volume. A container from the pinned consul-template image renders the template into the volume. That container mounts `~/.vault-token` read-only at `/vault-token` and gets `VAULT_ADDR`. A second container from the pinned helm image runs `helm template` on the chart with the rendered values, into the volume. A third container prints the sorted key paths of every ConfigMap data file and the env var names.
- [ ] **Step 2:** Run it on the first rollout service (names in the private note). Compare the key list with the development ConfigMap's key list. The person fetches that list read-only and compares keys only.
- [ ] **Step 3:** Remove the volume. Pass: same key set, and `grep` of the terminal log for 5 known secret prefixes finds nothing.
- [ ] **Step 4:** A container that cannot reach Vault needs the fallback of spec section 6. Rerun with the host binaries in a pipe, and record the fallback in the result.
- [ ] **Step 5:** Record "S-a" with made-up names. Commit: `git commit -m "docs: spike S-a, stack render"`.

## Phase 1: Plan step

### Task 5: Stack state module

**Files:**
- Create: `scripts/stack/stack_state.py`
- Test: `tests/test_stack_state.sh`

**Interfaces:**
- Produces: `stack_id(root_app: str, tree_path: str) -> str`, `state_dir(stack_id: str) -> pathlib.Path` (under `$HOME/.wstack/stacks/`), `load_json(path, default)`, `write_json_atomic(path, data) -> None`, `index_add(common_dir: str, stack_id: str, branch: str) -> None`, `index_remove(stack_id: str) -> None`, `index_stacks_for(common_dir: str, branch: str) -> list[str]`, `tree_record_name(tree_path: str) -> str`.

- [ ] **Step 1: Write the failing test.** With `HOME` set to a temp folder, assert:
  - `stack_id("example-service", "/w/example service")` equals `example-service-` plus the first 8 hex of `sha1("/w/example service")`.
  - `state_dir(...)` is under the temp `HOME`.
  - `index_add` then `index_stacks_for` returns the id for the same branch, and `[]` for another branch.
  - After `index_remove`, the index has no entry for that id.
  - `write_json_atomic` leaves no temp file behind.
- [ ] **Step 2:** Run `bash tests/test_stack_state.sh`. Expected: FAIL (module missing).
- [ ] **Step 3:** Implement the functions in `scripts/stack/stack_state.py`, plus a `python3 stack_state.py <command> ...` CLI for bash callers. `write_json_atomic` writes a temp file in the same folder, then calls `os.replace`.
- [ ] **Step 4:** Run the test. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: stack state module"`.

### Task 6: Tree listing

**Files:**
- Create: `scripts/stack/stack_trees.py`
- Test: `tests/test_stack_trees.sh`

**Interfaces:**
- Produces: `list_trees(repo_path: str) -> list[dict]`, each dict with `path, branch, sha, default_branch, ahead, behind, dirty` as in plan.json. `default_branch` comes from `git symbolic-ref --short refs/remotes/origin/HEAD` with `origin/` removed. If origin has no HEAD, it is `null`.

- [ ] **Step 1: Write the failing test.** Build a bare `origin` with branch `main` and a clone. Add a worktree at a path with a space, on a feature branch one commit ahead. Add one untracked file in the main checkout. Assert:
  - `list_trees` returns 2 trees.
  - The main checkout has `branch=main`, `ahead=0`, and `dirty=true`.
  - The worktree has `branch=feat/x`, `ahead=1`, and `dirty=false`.
  - Both have `default_branch=main`.
  - A detached HEAD gives `branch=null`.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement with `git worktree list --porcelain`, `git rev-list --left-right --count origin/<default>...HEAD`, and `git status --porcelain`. Every git call uses `-C <path>`.
- [ ] **Step 4:** Run it. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: list the trees of a stack repository"`.

### Task 7: Contract graph walk

**Files:**
- Create: `scripts/stack/stack_graph.py`
- Create: `tests/fixtures/stack/contracts/{example-service,worker-a,worker-b,client-c,legacy-d}.json`
- Test: `tests/test_stack_graph.sh`

**Interfaces:**
- Produces: `walk(root: str, contracts: dict[str, dict], depth: int) -> dict` with `services: list[str]` (root first, then sorted) and `edges: list[tuple[str, str]]` (caller, callee), both deduplicated. `contracts` maps an app to its contract as JSON.

Fixture shape (copies the shape of the first rollout, made-up names):
- `example-service` depends_on `worker-a` and `worker-b`.
- `worker-a` depends_on `example-service`.
- `client-c` depends_on `example-service` and `legacy-d`.
- `worker-b` and `legacy-d` have no `app` edges.
- One `depends_on` item without `app` in each contract.

- [ ] **Step 1: Write the failing test.** Assert:
  - At depth 1 from `example-service`: services `[example-service, client-c, worker-a, worker-b]`, and edges `{(example-service, worker-a), (example-service, worker-b), (worker-a, example-service), (client-c, example-service)}`.
  - At depth 2: `legacy-d` and the edge `(client-c, legacy-d)` are added.
  - At depth 1 from `worker-b`: services `[worker-b, example-service]`.
  - A contract with an `app` that is not in `contracts` is ignored and listed in `unknown_apps`.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement as a breadth-first walk over both directions with a visited set.
- [ ] **Step 4:** Run it. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: walk the contract graph for a stack"`.

### Task 8: Slice lint

**Files:**
- Create: `scripts/stack/stack_slice.py`
- Create: `tests/fixtures/stack/vault/01Project/Acme/Services/<app>/stack/` for each fixture app: `stack.yaml`, `compose.yml`, `stubs/`, `features/`
- Create: `tests/fixtures/stack/bad-slices/` with one slice per lint rule
- Test: `tests/test_stack_slice.sh`

**Interfaces:**
- Consumes: the feature header parser `parse_headers(path) -> list[dict]` from Task 21. Build `parse_headers` of Task 21 before this task. The rest of Task 21 can wait.
- Produces: `lint(slice_dir: str, compose: dict, stack_yaml: dict, mapped_apps: set[str]) -> list[str]`. It returns one error line per problem: `<file>: <rule>: <detail>`.

- [ ] **Step 1: Write the failing test.** Every good fixture slice returns `[]`. Each bad slice returns exactly one error that names its rule:
  - `container_name`
  - `fixed host port` (`"8080:8000"` fails, `"8000"` passes)
  - `image not pinned` (a tag without `@sha256:` fails)
  - `env_source app not mapped`
  - `partial feature header`
  - `missing stub path`
  - `platform: linux/amd64` is allowed and returns no error.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement `lint`. The bash caller converts `compose.yml` and `stack.yaml` with `yq -o=json`.
- [ ] **Step 4:** Run it. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: lint stack slices"`.

### Task 9: stack-plan.sh

**Files:**
- Create: `scripts/stack-plan.sh`, `scripts/stack/stack_plan.py`
- Create: `tests/fixtures/stack/vault/01Project/Acme/handover_handler__initiation.md` (a Service Mapping for the fixture apps and `env-repo`)
- Test: `tests/test_stack_plan.sh`

**Interfaces:**
- Consumes: `scripts/handover/resolve-org.sh` and `scripts/handover/resolve-service.sh`, which already map a worktree through `main_checkout` in `scripts/lib/repo.sh`. Also `parse-mapping.sh`, and Tasks 5 to 8.
- Produces: `stack-plan.sh --vault <vault> --tree <path> [--depth N] [--choose <app>=<tree path>]...`. It writes `plan.json` (shape above) and prints the stack id. Exit codes: 0 planned, 1 lint errors (printed), 2 bad call, 4 a choice is needed. For exit 4 it prints one `choose <app>` line per app, followed by its trees.

`needs_approval` is true for a tree off its `default_branch`. It is also true for any service with more than one tree. `chosen_tree` rules:
- the root's chosen tree is `--tree`
- a service with one tree gets that tree
- a service with several trees needs `--choose`

- [ ] **Step 1: Write the failing test.** A setup script like `tests/fixtures/contract/setup.sh` builds the fixture git repos at temp paths. It writes those paths into the fixture Service Mapping. `HOME` is a temp folder. Assert:
  - Exit 0 from a root worktree whose path has a space.
  - `plan.json` names 4 services, and the root's `chosen_tree` is the worktree.
  - With a second tree of `worker-a`, the run exits 4 and prints `choose worker-a`. With `--choose worker-a=<path>`, it exits 0.
  - A bad slice exits 1 and prints the lint line.
  - The root on a feature branch has `needs_approval: true`.
  - `plan.json` `env_repo.compare_diff` holds the `git diff --stat <compare_ref> -- <values path>` line of each slice's values template. A fixture change to one template shows in its line.
  - `index.json` is not written yet. The up step writes it.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement. Bash resolves the org and the root app, converts the contracts with `yq -o=json`, and calls `stack_plan.py`. The Python side walks, lists trees, applies choices, lints, and writes `plan.json`.
- [ ] **Step 4:** Run it. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: stack-plan.sh writes the stack plan"`.

## Phase 2: Approvals and guard

### Task 10: Tree approval

**Files:**
- Create: `scripts/stack-confirm-tree.sh`, `scripts/stack/stack_records.py`
- Modify: `scripts/guard.sh`
- Test: `tests/test_stack_confirm.sh`, `tests/test_guard.sh`

**Interfaces:**
- Produces: `stack-confirm-tree.sh <stack id> <tree path> [--task <task_id> --task-dir <dir>]`. It writes `confirmed/tree-<sha1>` with path, branch, HEAD sha, and scope (`commit` without `--task`). If the tree is not in `plan.json`, it exits 2.
- Produces: `stack_records.missing_trees(plan: dict, task_id: str | None, task_dir: str | None) -> list[tuple[str, str]]`. It lists each tree whose record is missing or not valid, with the reason: `missing`, `new commit`, `task ended`, `tree changed`, `branch changed`, or `not a fast forward`. The validity rules are in spec section 5.
- Guard rule 1: on a Bash command that runs `stack-confirm-tree.sh`, emit `ask` with the reason `wStack stack <id>: approve tree <path> of <app>: branch <b>, sha <short>, <n> ahead / <m> behind origin/<default>, dirty|clean`. The guard computes the reason with git. Unknown tree: `ask` with the reason `unknown tree`.

- [ ] **Step 1: Write the failing tests.**
  - `test_stack_confirm.sh`, commit scope: after the script, `missing_trees` is `[]`. After a new commit in that tree, it lists the tree with `new commit`.
  - Task scope, with a fixture task folder whose `spec.md` has `status: verifying`: after two new commits, `missing_trees` is `[]`. After `git commit --amend`, the reason is `not a fast forward`. After `git switch -c other`, it is `branch changed`. With `status: delivered`, it is `task ended`. With the task folder removed, it is `task ended`. A record for another tree path of the same app gives `tree changed`.
  - A task-scoped record checked without `--task` counts as `missing`, so a task approval never leaks outside its task.
  - `test_guard.sh`: `check ask 'bash scripts/stack-confirm-tree.sh example-service-1a2b3c4d "/w/t"'`. Also assert that the reason contains the branch and `ahead`.
- [ ] **Step 2:** Run both. Expected: FAIL.
- [ ] **Step 3:** Implement the script, `missing_trees`, and the guard rule. The rule reads `plan.json` for the app name and runs `git -C` for the counts. With `--task`, the reason adds `task-scoped for task <id>: covers later fast-forward commits on <branch> until the task ends`. Keep the rule under the 10 s timeout: no network and no fetch. Read the task status with `fm_get` from `scripts/lib/frontmatter.sh`.
- [ ] **Step 4:** Run both. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: tree approval for a stack"`.

### Task 11: Guard rules for records and raw Docker output

**Files:**
- Modify: `scripts/guard.sh`, `hooks/hooks.json`
- Test: `tests/test_guard.sh`

**Interfaces:**
- Guard rule 5 asks with the reason `wStack: approval records change only through the approval scripts`. It covers two cases:
  - a Write or Edit tool call whose `file_path` is under `*/.wstack/stacks/*/confirmed/`
  - a Bash command that names `/.wstack/stacks/` and `/confirmed/`, and is not `stack-confirm-tree.sh` or `stack-confirm-subs.sh`
- Guard rule 6: while any `plan.json` under `$HOME/.wstack/stacks/` has `"status": "up"`, a Bash command with `docker logs|exec|cp|inspect` or `docker compose ... logs|exec|cp`: `ask`, reason `wStack: a stack is up; use scripts/stack-logs.sh for redacted logs`.
- `hooks/hooks.json`: add a PreToolUse entry with matcher `Write|Edit` that runs `guard.sh`.

- [ ] **Step 1: Write the failing tests.** Extend `decide_in` to send `tool_input.file_path`. Assert:
  - `ask` for a Write to `$HOME/.wstack/stacks/x/confirmed/tree-1`, and `pass` for a Write elsewhere.
  - `ask` for `echo ok > ~/.wstack/stacks/x/confirmed/subs-1`.
  - `pass` for `bash scripts/stack-confirm-tree.sh x /w`, because rule 1 covers it.
  - With an `up` plan in the temp `HOME`: `ask` for `docker logs abc` and for `docker compose -p p logs`.
  - With no `up` plan: `pass` for `docker logs abc`.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement both rules. The guard skips non-Bash tools today, so let Write and Edit reach rule 5 only.
- [ ] **Step 4:** Run `bash tests/test_guard.sh`. Expected: PASS, with the old cases unchanged.
- [ ] **Step 5:** Commit: `git commit -m "feat: guard approval records and raw stack output"`.

## Phase 3: Render, key gate, substitution table

### Task 12: Tools image and static template scan

**Files:**
- Create: `scripts/stack/images/tools.Dockerfile` (pinned `python:3.9-slim`, adds nothing but `bash`), `scripts/stack/images/render.Dockerfile` (pinned consul-template image, plus the helm binary copied from a pinned helm image). Take the pinned digests and the working flags from the S-a section of `docs/decisions.md` and from `tests/spikes/stack-render/run.sh`.
- Create: `scripts/stack/stack_tpl.py`
- Create: `tests/fixtures/stack/env-repo/packages/worker-a/` (Chart.yaml, `templates/configmap.yaml`, `values-development.yml.tpl` with two `secret` blocks and one literal bucket)
- Test: `tests/test_stack_tpl.sh`

**Interfaces:**
- Produces: `static_values(tpl_text: str) -> tuple[str, list[tuple[str, list[str]]], list[str]]`. It returns the values text with each `{{ .Data.data.F }}` replaced by `vault:<path>#F`, the Vault paths with their fields, and the unsupported template actions found. It supports exactly `{{- with secret (print "P") }}`, `{{ .Data.data.F }}`, and `{{- end }}`, with or without trim marks.
- Produces: `flatten_manifests(manifests: list[dict]) -> dict` in the `keys.json` shape for one service. yq converts YAML to JSON only. Python walks the JSON: the ConfigMap data files, the Secret key names, and the Deployment container env names. A ConfigMap data file that holds YAML is parsed again. Spike S-a found that yq 4.30.8 does not scope `as $x` bindings per node.
- Produces: `apply_render_map(tpl_text: str, functions: dict) -> str`, which renames each deploy-tool function in template actions to its consul-template name (`stack.yaml` `render.functions`, spec section 6). It renames only inside `{{ }}` actions, not in plain text.

- [ ] **Step 1: Write the failing test.** Assert:
  - On the fixture, the static values hold `vault:secret/acme/worker-a/storage#bucket`.
  - The Vault list is `[("secret/acme/worker-a/storage", ["bucket", "project"]), ("secret/acme/chat", ["token"])]`.
  - The unsupported list is `[]`.
  - A template with `{{ range ... }}` lists `range` as unsupported.
  - `flatten_manifests` gives `storage.bucket` with `source: vault`, and the literal bucket with `source: literal`.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement with regular expressions over the action syntax above. `flatten_manifests` walks dicts and lists with dotted paths and `[n]` indexes.
- [ ] **Step 4:** Run it. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: static scan of env repo values templates"`.

### Task 13: Render into the tmpfs volume

**Files:**
- Create: `scripts/stack-render.sh`, `scripts/stack/render_in_container.sh`
- Test: `tests/live/test_stack_render_live.sh`

**Interfaces:**
- Consumes: plan.json, `stack.yaml` `env_source` per service, and Task 12.
- Produces: `stack-render.sh <stack id> [--static]`.
  - `--static` renders against a throwaway `vault server -dev`, seeded with a placeholder at every path and field from `static_values`. It uses the same render image, function map, and `render.values` and `render.data`. It reads no real Vault and needs no approval. It writes `keys-static.json` to the state folder.
  - Without `--static`: create the volume `wstack-<id>-render` (`--driver local --opt type=tmpfs --opt device=tmpfs`). Run the render image with `~/.vault-token` mounted read-only and `VAULT_ADDR` passed. Write per service `/render/<app>/files/<configmap>/<key>` and `/render/<app>/env`. Write `/render/secrets.list` with each value and its base64, URL, and JSON-escaped forms, one per line. Write `keys.json` to the state folder through the tools container. `keys.json` holds paths and markers only.
  - A holder container (`wstack-<id>-holder`, tools image, `sleep infinity`) mounts the volume from the render until `--down`. Spike S-a found that the files of a tmpfs volume are gone after the last container that uses it stops.
  - A `<no value>` line in any rendered file stops the render with the label `template error`.
  - On a failure, it prints the exit code and one fixed label from spec section 6, never tool output. The real key set prints only as a count.
  - Exit 0 rendered. Exit 1 a render failure, after the holder and the volume are removed. Exit 2 bad call.

- [ ] **Step 1: Write the failing live test.** Start a `vault server -dev` container with a known test token and put two test secrets in it. Run `stack-render.sh` with `HOME` set to a temp folder whose `.vault-token` holds the test token, against the Task 12 fixture. Assert:
  - `keys.json` has the 3 keys with the right sources.
  - `grep -r` of the temp `HOME` and of the command output for both test secret values finds nothing.
  - The volume exists.
  - With a revoked token, the run exits 1, prints the label `permission denied`, and the volume no longer exists.
  - A fixture value that holds the made-up secret in an error message never reaches the command output.
  - After a 5 s wait with no other container, the holder still keeps the rendered files (count > 0).
  - A fixture template with a `<no value>` result exits 1 with `template error`.
  - `keys-static.json` and `keys.json` hold the same key paths for the fixture.
- [ ] **Step 2:** Run `bash tests/live/test_stack_render_live.sh`. Expected: FAIL.
- [ ] **Step 3:** Implement the container path that spike S-a proved. Do not build the host pipe.
- [ ] **Step 4:** Run it. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: render stack configuration into a tmpfs volume"`.

### Task 14: Key gate

**Files:**
- Create: `scripts/stack/stack_gate.py`
- Test: `tests/test_stack_gate.sh`

**Interfaces:**
- Produces: `markers_for(value: str, from_vault: bool) -> list[str]`, which runs in the render container and returns any of `vault, url, host, bucket, topic, subscription, project, email, channel`.
- Produces: `classify(keys: dict, stack_yaml_keys: dict) -> dict` with `unclassified: list[str]`, `needs_real: list[str]` (marked keys under plain `allow`), and `stale_entries: list[str]`. Glob match uses `fnmatch` on the dotted path.

- [ ] **Step 1: Write the failing test.** Assert:
  - `markers_for("https://x.example/a", False)` contains `url`. `markers_for("gs://b", False)` contains `bucket`. `markers_for("projects/p/topics/t", False)` contains `topic`. `markers_for("#alerts", False)` contains `channel`. `markers_for("30", False)` is `[]`.
  - `classify` on the fixture keys with a full `stack.yaml` returns 3 empty lists.
  - Removing one entry lists that key under `unclassified`.
  - A marked key under `allow` is listed under `needs_real`.
  - An entry that matches nothing is listed under `stale_entries`.
  - `*.timeout` matches `a.b.timeout`.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement. Pass `markers_for` results into `keys.json` from the render container (Task 13 calls it).
- [ ] **Step 4:** Run it. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: stack key gate"`.

### Task 15: Substitution table and hash

**Files:**
- Create: `scripts/stack/stack_table.py`, `scripts/stack/gap-catalog.json`
- Test: `tests/test_stack_table.sh`

**Interfaces:**
- Produces: `build_rows(plan: dict, keys: dict, slices: dict, catalog: dict, deny_list: list[str], vault_paths: list[str], infra_images: dict) -> list[dict]`, `render_md(rows: list[dict]) -> str`, and `table_hash(plan, slices, keys, catalog, deny_list, vault_paths, infra_images, stub_hashes) -> str`.
- The hash input is exactly the list in spec section 8, serialized as sorted JSON:
  - services
  - chosen tree path and branch per service and for the env repo
  - `keys` and `gaps` entries
  - image tag and digest per substitute and per infra image
  - stub content hashes
  - the deny list
  - the key set of each template, from `keys-static.json` or from `keys.json`
  - the Vault paths
  - the catalog
- `gap-catalog.json` first entries:
  - `pubsub-emulator`: "no dead-letter topic", "no IAM", "different ack deadline", "topics created by the stack"
  - `fake-gcs-server`: "no IAM", "anonymous credentials", "not byte-identical to GCS"
  - `emulated-amd64`: "runs under emulation on arm64"
  - `stub`: "canned responses"

- [ ] **Step 1: Write the failing test.** Assert:
  - The rows hold one `real` Vault row, one `real` egress row, one `blocked` row per deny host, and one `replaced` row per swapped resource key.
  - A Vault-sourced key shows as `vault:<path>#<field>`.
  - Each registry host of each image (from the Dockerfile `FROM` lines and the slice `image:` keys) gives one `real` row. The user decided on 2026-11-28 that images come from the registries the Dockerfiles name.
  - A slice service with `platform: linux/amd64` gives an `emulated-amd64` gap.
  - The Markdown has the 5 columns.
  - One assertion per hash input: change only that input, and `table_hash` changes. There are 10 inputs and 10 assertions.
  - A new commit sha in a tree does not change the hash.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run it. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: stack substitution table"`.

### Task 16: Substitution approval and compose isolation check

**Files:**
- Create: `scripts/stack-confirm-subs.sh`
- Modify: `scripts/guard.sh`, `scripts/stack/stack_records.py`
- Test: `tests/test_stack_confirm.sh`, `tests/test_guard.sh`

**Interfaces:**
- Produces: `stack-confirm-subs.sh <stack id> <sha256>`. If `sha256(substitutions.md)` differs from the argument, it exits 2. Otherwise it writes `confirmed/subs-<sha256>`. `stack_records.subs_approved(stack_id: str, sha: str) -> bool`.
- Guard rule 2: on `stack-confirm-subs.sh <id> <sha>`, recompute the file hash. On a mismatch: `ask` with the reason `wStack: table file does not match the hash`. On a match: `ask` with the reason `wStack stack <id>: approve these substitutions (<hash>), full table: <file path>`, followed by the first 9 rows. Spike S-h found that the prompt shows 9 rows. The skill shows the full table page before it runs the script.

- [ ] **Step 1: Write the failing tests.**
  - The guard asks with the table text in the reason. A changed file gives the mismatch reason.
  - `subs_approved` is false before the script and true after it.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run them. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: substitution approval for a stack"`.

## Phase 4: Infra and up

### Task 17: Compose generation

**Files:**
- Create: `scripts/stack/stack_compose.py` and `scripts/stack/images.json`. The JSON holds pinned digests: CoreDNS 1.12.0 from S-e, mitmproxy 12.3.1 and python 3.9-slim from S-b, and consul-template, helm, Vault, and yq from S-a. It also holds the emulator and fake-gcs-server images.
- Test: `tests/test_stack_compose.sh`

**Interfaces:**
- Produces:
  - `compose_names(stack_id: str) -> dict` with `project`, `network`, `volume`, and `image_prefix`.
  - `infra_compose(plan: dict, images: dict, edges: list[dict]) -> dict`. It is written as JSON, which Compose reads as YAML.
  - `service_env(plan: dict, app: str, ports: dict) -> dict`, the `WSTACK_*` variables of spec section 4. `WSTACK_URL_<APP>` is `http://recorder:<port>` for a real edge and the stub route for a stub edge.

- [ ] **Step 1: Write the failing test.** Assert:
  - The infra holds `pubsub`, `gcs`, `resolver`, `recorder`, and `tools`.
  - No service has `container_name`.
  - Every `ports` entry is a bare container port.
  - The recorder command has one reverse mode per real HTTP edge, plus the stub mode.
  - `service_env` uses upper case with `_`: `WSTACK_URL_WORKER_A`.
  - A stub edge points at the stub route.
  - Review Focus 1: two plans from two trees of one repository give two stack ids. Their `compose_names` values (project, network, volume, image prefix) are pairwise different.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run it. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: generate stack compose files"`.

### Task 18: stack-up.sh and --down

**Files:**
- Create: `scripts/stack-up.sh`
- Create: `tests/fixtures/bin/docker` (a fake that logs its arguments to `$FAKE_LOG` and fails on `FAKE_DOCKER_FAIL=<subcommand>`)
- Test: `tests/test_stack_up.sh`, `tests/live/test_stack_up_live.sh`

**Interfaces:**
- Produces: `stack-up.sh <stack id> [--task <task_id> --task-dir <dir>]` and `stack-up.sh <stack id> --down`. The task flags go to `missing_trees`. Exit codes:
  - 0: up
  - 1: a Docker error. `plan.json` keeps `planned`.
  - 2: bad call
  - 3: a hard check failed (a missing tree or table approval, or gate errors)
- Order:
  1. tree records, the gate, the table approval, and a Docker credential for each registry host (spec section 10)
  2. infra up, then the resolver IP
  3. services up with `dns:`, then health waits
  4. taps start, then `ports.json`
  5. `index_add` per service repo with its branch, then `status: up`
- `--down` runs `compose down -v`, removes the holder container and the render volume, and sets `status: down`.
- Consumes: `stack_tap.py` from Task 22 for the taps. Until Task 22 lands, the fake docker test asserts only the tools container command line for the tap.

- [ ] **Step 1: Write the failing tests.**
  - With the fake docker: a missing tree record exits 3 and prints the tree path. A missing table approval exits 3 and prints the hash. `FAKE_DOCKER_FAIL=up` exits 1, `plan.json` still says `planned`, and the log holds `volume rm`.
  - The fake log shows infra up before services up.
  - Live, with two made-up `python:3.9-slim` services that call each other: the stack comes up, `ports.json` has 2 entries, and `--down` removes the network and the volume.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run them. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: stack-up.sh starts and stops a stack"`.

### Task 19: Recorder addon

**Files:**
- Create: `scripts/stack/recorder/wstack_addon.py`
- Test: `tests/test_stack_recorder.sh`

**Interfaces:**
- Produces: the pure functions `stub_response(path: str, stub_root: str) -> tuple[int, bytes, str] | None` and `next_fault(control: dict, edge_port: int) -> tuple[dict | None, dict]` (the fault and the new control state). It also has the mitmproxy hooks `request` and `response`, which call them. The module imports mitmproxy only inside the hook registration, so the test runs on plain Python 3.9.
- Fault forms: `{"status": <code>}`, `{"delay": <seconds>}`, `{"drop": true}`, each with `count`.

- [ ] **Step 1: Write the failing test.** Assert:
  - A stub path that exists returns 200 with the file body and the content type from the extension.
  - A missing stub returns 404 with `wstack: no stub`.
  - `next_fault` with `count: 2` returns the fault twice, then `None`, and the control state ends with count 0.
  - A path with `..` is refused.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement with the flags recorded in spike S-b.
- [ ] **Step 4:** Run it. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: stack recorder addon"`.

## Phase 5: Run

### Task 20: Runner helper library

**Files:**
- Create: `scripts/stack/runner/wstack_stack.py`
- Test: `tests/test_stack_helper.sh`

**Interfaces:**
- Produces a module-level `stack` object with these calls:
  - `http(app, method, path, json=None, files=None, headers=None) -> Response` (`.status`, `.json()`, `.text`). It goes to `WSTACK_URL_<APP>`.
  - `publish(topic, data: bytes) -> str`, through the emulator REST API.
  - `wait_message(topic, match: Callable[[dict], bool], timeout: float) -> dict`, from the tap JSONL file.
  - `storage_list(bucket) -> list[str]`.
  - `calls(edge: str) -> list[dict]`, from the HAR.
  - `inject(edge: str, fault: dict, count: int) -> None`, which writes the control file and marks the scenario injected.
  - `wait_until(check: Callable[[], bool], timeout: float, interval: float = 1.0) -> None`.
  - `run_id: str`.
- `publish` to a topic of another app also marks the scenario injected (spec section 11).

- [ ] **Step 1: Write the failing test.** Use stdlib `http.server` fakes on localhost for an app, the emulator REST paths, and the fake-gcs listing. Add a temp tap file and a temp HAR. Assert:
  - `http` returns the fake's JSON.
  - Multipart `files` arrive with their names.
  - `publish` posts base64 data to `/v1/projects/<p>/topics/<t>:publish`.
  - `wait_message` returns the first matching line and raises `TimeoutError` after its timeout.
  - `inject` writes the control file and sets `stack.injected`.
  - `wait_until` raises `TimeoutError` with the last exception text.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement with `urllib.request` and `email`-free multipart encoding.
- [ ] **Step 4:** Run it. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: stack runner helper library"`.

### Task 21: Feature discovery and runner

**Files:**
- Create: `scripts/stack/runner/stack_runner.py`
- Create: `tests/fixtures/stack/features/{good-scope.py,partial-header.py,import-error.py}`
- Test: `tests/test_stack_runner.sh`

**Interfaces:**
- Produces: `parse_headers(path: str) -> list[dict]` (one dict per top-level function with a docstring header: `name`, `given`, `when`, `then`, `edges` as `[[from, to]]`, `kind`, `complete: bool`). It parses with `ast` and never imports the file.
- Produces: `run(feature_dirs: list[str], stack_services: set[str], out_path: str) -> int`. It writes `results.json` rows (shape above) and returns the count of `fail` plus `error`.
- A scenario whose edges name an app outside `stack_services` gets `not runnable` and does not run.
- Option B of open decision 1 (Gherkin) replaces `parse_headers` and the run loop with a behave runner. Nothing else in this plan changes.

- [ ] **Step 1: Write the failing test.** Assert:
  - `parse_headers(good-scope.py)` returns 2 complete scenarios with edges `[["example-service", "worker-a"]]`.
  - `partial-header.py` gives `complete: false`.
  - `import-error.py` still lists its scenarios, and `run` marks them `error`.
  - A scenario that raises `AssertionError` is `fail`.
  - A scenario that calls `stack.inject` has `injected: true`.
  - A scenario with an edge to `legacy-d` and `stack_services` without it is `not runnable`.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement. Order: files by name, scenarios by line number.
- [ ] **Step 4:** Run it. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: stack feature runner"`.

### Task 22: Pub/Sub taps

**Files:**
- Create: `scripts/stack/stack_tap.py`
- Test: `tests/test_stack_tap.sh`, `tests/live/test_stack_tap_live.sh`

**Interfaces:**
- Produces: `python3 stack_tap.py --emulator <host:port> --project <p> --out <jsonl> --interval 5`. Every 5 s it lists the topics, creates `wstack-tap-<topic>` once per topic, pulls, acks, and appends `{"topic", "tap_started", "received", "data_b64", "attributes"}` lines.

- [ ] **Step 1: Write the failing tests.**
  - Unit, against a stdlib fake of the REST paths: one tap per topic, no duplicate create, and one line per message.
  - Live, against the pinned emulator image: publish 3 messages, and the JSONL has 3 lines. A real subscriber on the same topic also receives 3 messages.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement with `urllib.request`.
- [ ] **Step 4:** Run them. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: Pub/Sub taps for stack evidence"`.

### Task 23: Redaction and the bundle scan

**Files:**
- Create: `scripts/stack/stack_redact.py`
- Test: `tests/test_stack_redact.sh`

**Interfaces:**
- Produces: `load_secrets(path: str) -> list[tuple[str, str]]` (form, label), `redact_line(line: str, secrets) -> str`, `short_values(secrets) -> list[str]` (the labels of values under 8 characters), and `scan_bundle(dir: str, secrets) -> list[str]` (the files with a hit). Also a CLI `redact` (stdin to stdout) and `scan <dir>` (exit 1 on a hit).

- [ ] **Step 1: Write the failing test.** Use a secrets list with `a+b.c*xyz`, its base64, URL-encoded, and JSON-escaped forms, and one 5-character value. Assert:
  - `redact_line` replaces each form with `[vault:<path>#<field>]`.
  - The regex characters are matched literally.
  - The short value is not replaced and is listed by `short_values`.
  - `scan_bundle` on a folder with one planted base64 form returns that file, and `scan` exits 1.
  - A clean folder exits 0.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement with `str.replace`, longest form first.
- [ ] **Step 4:** Run it. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: stack redaction and bundle scan"`.

### Task 24: Collectors and stack-logs.sh

**Files:**
- Create: `scripts/stack-logs.sh`, `scripts/stack/stack-collect.sh`
- Test: `tests/live/test_stack_collect_live.sh`

**Interfaces:**
- Produces: `stack-logs.sh <stack id> <app> [--since <time>]` (redacted logs on stdout). Also `stack-collect.sh <stack id> <bundle dir> <results.json>`. It first stops the recorder gracefully and starts it again, because mitmproxy writes the HAR only on a graceful stop (spike S-b). Then it writes these through the tools container with the render volume and a tmpfs `/tmp`, and runs `scan`:
  - per-app logs, per-scenario windows from the `results.json` times
  - `http.har`
  - `pubsub.jsonl`
  - storage listings
  - the resolver log
  - `commits.json`
  - versions
- On a scan hit, it deletes the bundle dir and exits 1.
- Each collector also runs `scripts/redact-log.sh` inside the container.

- [ ] **Step 1: Write the failing live test.** A made-up service prints a test secret and an `Authorization: Bearer x` header at start. Assert:
  - `stack-logs.sh` output has neither the secret nor the bearer value.
  - The bundle has every listed file.
  - Patch the redact step off with `WSTACK_TEST_SKIP_REDACT=1`. The script reads that variable in test mode (`WSTACK_TEST=1`) and ignores it otherwise. Then the scan deletes the bundle and the script exits 1.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run it. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: stack evidence collectors"`.

### Task 25: Coverage, scope, and stamp

**Files:**
- Create: `scripts/stack/stack_coverage.py`
- Test: `tests/test_stack_coverage.sh`

**Interfaces:**
- Produces:
  - `edge_classes(plan: dict, all_edges: list) -> list[dict]`, each `real` or `stub`.
  - `coverage_gaps(edges, results) -> list[dict]`: each real edge that lacks a passing `happy` row or a passing `failure` row.
  - `repo_scopes(plan, contracts_edges, edges, results) -> dict`: `full` or `partial` per repository, with `stub_edges`.
  - `tree_id(tree_path: str) -> str`.
  - `write_stamp(stack_id, plan, scopes) -> None`. `stack-run.sh` calls it after a full pass (Task 26).
- `tree_id` runs `git add -A` and `git write-tree` with `GIT_INDEX_FILE` set to a temp file.

- [ ] **Step 1: Write the failing test.** Use the Task 7 graph at depth 1, with results that cover every real edge both ways. Assert:
  - `coverage_gaps` is `[]`. Removing the failure row of `(worker-a, example-service)` lists it.
  - `example-service` is `full`. `client-c` is `partial` with stub edge `(client-c, legacy-d)`.
  - In a temp repo with uncommitted changes, `tree_id` equals `git rev-parse HEAD^{tree}` after committing that content.
  - `git diff --cached` is empty before the commit (the real index is unchanged).
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run it. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: stack coverage and pass stamp"`.

### Task 26: Report and stack-run.sh

**Files:**
- Create: `scripts/stack/stack_report.py`, `scripts/stack-run.sh`
- Test: `tests/test_stack_report.sh`, `tests/live/test_stack_run_live.sh`

**Interfaces:**
- Produces: `report_md(results, gaps, table_md, drift, commits, limits) -> str`. Its section order is exactly the 7 items of spec section 12. Every injected scenario carries `injected`. The 5 fixed limits are copied word for word from the spec.
- Produces: `stack-run.sh <stack id> [--feature <file>] [--scenario <name>] [--bundle <dir>] [--task <task_id> --task-dir <dir>]`. Order:
  1. `status: up`, records still valid, and no tree HEAD change since up. Otherwise exit 3 and say to run `/build-stack`.
  2. The runner in the tools container, with output streamed through `redact`.
  3. `stack-collect.sh`.
  4. Coverage.
  5. The report through `scripts/render-page.sh`.
  6. The stamp. It needs three things: every scenario passed, no gaps, and a clean scan.
  Exit 0 pass, 1 fail.

- [ ] **Step 1: Write the failing tests.**
  - The report headings appear in order, the limits text matches the spec, and an injected row shows `injected`.
  - Live, with the Task 18 stack plus one feature file with a happy and a failure scenario per edge: exit 0, `stamp.json` exists, and `report.html` exists.
  - With one failing scenario: exit 1 and no stamp.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run them. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: stack-run.sh runs scenarios and writes the evidence"`.

## Phase 6: Push hook

### Task 27: Pre-push hook and install

**Files:**
- Create: `scripts/stack/pre-push.sh`, `scripts/stack-hooks.sh`
- Modify: `scripts/guard.sh`
- Test: `tests/test_stack_hooks.sh`, `tests/test_guard.sh`

**Interfaces:**
- Produces: `stack-hooks.sh install <stack id>` and `stack-hooks.sh uninstall [<stack id>]`. Install covers only the repositories whose chosen tree had `needs_approval` because of its branch:
  - The existing `pre-push` holds the line `# File generated by pre-commit`: copy `pre-push.sh` as `pre-push.legacy`.
  - No `pre-push`: install as `pre-push`.
  - Another kind of hook, or an existing `pre-push.legacy`: exit 4 and print the file path.
  - Every install is recorded in `~/.wstack/stacks/hooks.json`.
- Produces: `pre-push.sh` (the hook), which follows spec section 14 step by step. Its tty test is `( : </dev/tty ) 2>/dev/null`. Its bypass is `WSTACK_STACK_CHECK=skip`. Its exit is 0 or 1. It runs under `/bin/bash` 3.2.
- Guard rule 3: `stack-hooks.sh install|uninstall` asks and names each repository. Guard rule 4: a `git push` with `WSTACK_STACK_CHECK=skip` or `--no-verify`, in a repository listed in `index.json`, asks.

- [ ] **Step 1: Write the failing tests.** Run the hook with `/bin/bash` and a temp `HOME`. Assert:
  - An unrelated branch passes.
  - A stack branch whose tree id is in a `full` stamp passes.
  - A `partial` stamp is a miss whose message lists the stub edge.
  - A miss with no terminal exits 1 and names `WSTACK_STACK_CHECK=skip`.
  - A miss under `script -q /dev/null` with input `y` exits 0, and with input `n` exits 1.
  - A delete ref passes.
  - Review Focus 5: two refs on stdin, one unrelated and one a miss, exits 1.
  - Install in a repo with a pre-commit-style hook writes `pre-push.legacy`. Install with an unknown hook exits 4. Uninstall restores the earlier files exactly (`cmp`).
  - The guard asks on `WSTACK_STACK_CHECK=skip git push` in an indexed repo, and passes in an unindexed repo.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run them. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: stack pre-push hook"`.

### Task 28: --forget

**Files:**
- Modify: `scripts/stack-up.sh` (adds `--forget`), `scripts/stack/stack_state.py`
- Test: `tests/test_stack_up.sh`

**Interfaces:**
- `stack-up.sh <stack id> --forget` first runs `--down` on a stack that is up. Then it runs `index_remove`, deletes the state folder, and runs `stack-hooks.sh uninstall` for each repository that no other stack in the index uses.

- [ ] **Step 1: Write the failing test.** With two stacks sharing one repository: forgetting one keeps that repository's hook. Forgetting both removes it. The index then has no entry for either id.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run it. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: forget a stack"`.

## Phase 7: Skills, wiring, release

### Task 29: The build-stack and run-stack skills

**Files:**
- Create: `skills/build-stack/SKILL.md`, `skills/run-stack/SKILL.md`
- Modify: `CLAUDE.md` (the list of user-invoked skills), `README.md`
- Test: the existing `tests/test_manifest.sh` and `tests/test_docs.sh`, extended for the two skills

**Interfaces:**
- `build-stack`: `disable-model-invocation: true`. Steps:
  1. `stack-plan.sh`. On exit 4, ask the person per app with AskUserQuestion, then rerun with `--choose`.
  2. `stack-confirm-tree.sh` per tree with `needs_approval`.
  3. `stack-render.sh --static`, then the table. If not approved, show the table and run `stack-confirm-subs.sh`. If approved, print it.
  4. `stack-render.sh`, the gate, and the table again. A changed hash needs a new approval.
  5. `stack-hooks.sh install`.
  6. `stack-up.sh`.
  Flags `--depth`, `--down`, `--forget`, and `--uninstall-hooks` map to the scripts. Every diagnosis uses `stack-logs.sh`.
- `run-stack`: `disable-model-invocation: true`. It calls `stack-run.sh` and shows the report path. On exit 3, it says to run `/build-stack`.
- Both skills name bundled files only as `${CLAUDE_PLUGIN_ROOT}/...`.

- [ ] **Step 1: Write the failing test.** Extend the manifest and docs tests:
  - Both skills exist with `disable-model-invocation: true`.
  - `CLAUDE.md` lists them as user-invoked.
  - No skill text names a script path without `${CLAUDE_PLUGIN_ROOT}`.
- [ ] **Step 2:** Run `bash tests/test_manifest.sh && bash tests/test_docs.sh`. Expected: FAIL.
- [ ] **Step 3:** Write both skills in simple English.
- [ ] **Step 4:** Run them. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: build-stack and run-stack skills"`.

### Task 30: Check kind `stack` in wStack tasks

**Files:**
- Modify: `skills/capture-evidence/SKILL.md` (new section "Stack check"), `skills/start-task/references/verify.md`
- Test: `tests/test_docs.sh` (extended)

**Interfaces:**
- A spec check of kind `stack` runs `stack-run.sh <stack id> --bundle /tmp/wstack-evidence/<task_id>/stack`. Its evidence line points at `report.html`.
- The task passes `--task <task_id> --task-dir "$task_dir"` to `stack-run.sh`. A tree approval inside the task passes the same flags to `stack-confirm-tree.sh`. A fix commit then needs no new approval.
- If `stack-run.sh` exits 3, a task-scoped record ended (spec section 5). The task stops with the reason `stack approval needed: <tree>: <end event>`, as in "Stop for the user".

- [ ] **Step 1: Write the failing test.** `test_docs.sh` asserts that `verify.md` names the `stack` check kind, the `--task` flag, and the stop reason `stack approval needed`.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Edit both files.
- [ ] **Step 4:** Run it. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: stack check kind in wStack tasks"`.

### Task 31: Release 0.13.0

**Files:**
- Modify: `CHANGELOG.md`, `.claude-plugin/plugin.json`, `docs/superpowers/specs/2026-11-28-local-stack-design.md` (status line)

- [ ] **Step 1:** Add `## 0.13.0 - <date>` with one `feat` line per user-visible change, in the existing format. Set `"version": "0.13.0"`.
- [ ] **Step 2:** Run `bash tests/test_changelog_format.sh`. Expected: PASS.
- [ ] **Step 3:** Grep the whole diff against `main` for the real service names in the private rollout note. Expected: no hit.
- [ ] **Step 4:** Run `bash tests/run-all.sh`. Expected: every test passes, and `find-test-skips.sh` on the saved log exits 0. Run each `tests/live/test_stack_*_live.sh` once. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "chore: release 0.13.0"`.
