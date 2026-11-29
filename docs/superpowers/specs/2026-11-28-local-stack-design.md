# Local stack: /build-stack and /run-stack

Status: built and released in wStack 0.13.0 (2026-11-29). Approved draft of 2026-11-28. The user answered every design decision through a relay session. Open decision 1 (feature file format) stays open, and the plan builds its option A. The builder check ran. The plan is `docs/superpowers/plans/2026-11-28-local-stack.md`. The build mode is subagent-driven.

This repository is public. This spec uses made-up service names. The concrete services, scenarios, and prerequisites of the first rollout are in a private rollout plan in the vault, next to the root service's contract.

## Intent

A developer changes a contract or an API of one service. Today the first real test of that change against its neighbor services is a deploy to the shared development environment. The user wants that test on the laptop first: start the service and its mapped neighbors locally, run every cross-service scenario, and keep the logs, the network traffic, and the behavior as evidence. The evidence then guards the push to the remote.

The user's rule for this feature: "costly is fine." Correctness and high confidence in the result are the aim. If cost was the only reason to cut something, this design keeps the more thorough option.

## Goals

- `/build-stack` builds and starts a root service and its mapped neighbors from the local trees, from scratch or after code drift.
- Free local substitutes replace remote resources, for example GCS and Pub/Sub. The user sees and approves every substitution before anything starts.
- Each service runs with its development configuration, rendered from the env repo with real development secrets, with local hosts swapped in.
- `/run-stack` runs every cross-service scenario, failure paths included, and writes an evidence bundle: logs, recorded HTTP calls, Pub/Sub messages, storage contents, scenario results, commits, and the limits of the run.
- A push of a commit that no passing run covered stops and asks the person, from Claude and from the person's own terminal.
- No file changes in any service repository. Other developers see no change.

## Non-goals

- No Kubernetes, minikube, KEDA, or ingress. A change to helm values or scaling rules is checked with `helm template` and lint, outside this feature.
- No proof that the deploy configuration is right. A development deploy still follows a passing local run.
- No Pub/Sub fault injection in v1. Fault injection covers HTTP edges only.
- No shared stack across machines, and no CI use.
- No scenario text in the contract. The contract keeps code facts.

## Anti-goals

- A local stack that reaches a real development resource by mistake, for example a real bucket, topic, or chat channel.
- A development secret on the Mac disk, in the evidence bundle, in a log file, or in the Claude transcript.
- A substitution, a tree choice, or a branch that the user did not see and approve.
- A change to another developer's workflow: a tracked file, a cicd.sh verb, or a global git setting.
- A pass that says more than the run proved. Every injected fault and every substitute is named in the report.

## Constraints

- Scripts follow the repository rules: `#!/usr/bin/env bash`, `set -euo pipefail`, `/bin/bash` 3.2, quoted paths. Python scripts use only the standard library and run on Python 3.9.
- Containers run on Docker Desktop for an arm64 Mac. Every image that wStack starts is pinned by tag and digest.
- Tests never write into `$HOME/Projects/LifeOS/`. Tests that touch `~/.wstack` set `HOME` to a temp folder. Test fixtures use made-up names only.
- Tests that need Docker, Vault, or the network live in `tests/live/`, outside `tests/run-all.sh`.
- Both skills are user-invoked (`disable-model-invocation: true`).
- Docs and skill text follow simple English.

## Terms

| Term | Meaning |
|---|---|
| Root service | The service whose tree the user runs `/build-stack` in. |
| Neighbor | A service one contract edge away from the root, in either direction. |
| Edge | One `depends_on` item with an `app` field: the contract's service calls that app. |
| Tree | One checkout of a repository: the main checkout or a git worktree. |
| Slice | The private files that tell wStack how to run one service. They live in `Services/<app>/stack/` in the vault. |
| Env repo | The repository that holds each service's helm chart and environment values. |
| Substitute | A local replacement for a remote resource, for example fake-gcs-server for GCS. |
| Stack id | `<root app>-<first 8 hex of sha1(root tree path)>`. It keys everything that one stack owns. |
| Recorder | The mitmproxy container that sits on every HTTP edge and records each call. |
| Tap | An extra Pub/Sub subscription that copies every message on a topic for the evidence. |
| Feature file | One Python file in a slice's `features/` folder that holds the scenarios of one scope. |
| Pass stamp | The record of a passing run: the tree id of every service tree in the stack. |

## Approaches

Where the stack definition lives:

- A. wStack generates the whole stack from the contracts. Rejected: a contract says which services talk, not how to start them (ports, env keys, configuration files, migrations). wStack is also public.
- B. Each repository owns a slice behind new cicd.sh verbs (STACK_UP, STACK_DOWN, STACK_TEST). Rejected by the user: it changes every other developer's repository.
- C. One hand-written compose file for the whole cluster. Rejected: it is a second manifest that drifts from the contracts and from each Dockerfile.
- D. A private slice per service in the vault, next to its contract. Picked by the user. wStack finds it through the Service Mapping, the same way it finds contracts. No repository file changes, and wStack stays generic.

Other choices the user made:

- Docker Compose, not minikube.
- Real development secrets, not placeholders.
- Internet egress allowed, with a hard key gate and a DNS deny wall.
- Neighbors run from local trees, with an enforced approval for every tree that is not on its remote default branch.
- A pre-push hook in each stack repository's own `.git/hooks`, not a global `core.hooksPath`. FACT: if a global `core.hooksPath` is set, pre-commit 4.6.2 refuses `pre-commit install` ("Cowardly refusing to install hooks with `core.hooksPath` set"). Tested on 2026-11-28 in a temp repo.
- If the substitution table is new or changed, wStack asks. That ask is enforced.
- On a terminal push with no passing run, the hook asks "push anyway? [y/N]". If no terminal is attached, it blocks.

## Design

### 1. Flow

```
/build-stack [--depth N] [--down] [--forget] [--uninstall-hooks]
  1 plan        contract graph -> services; trees; drift report; slice lint
  2 trees       per tree that needs it: guard ask -> confirmed/tree-*
  3 table       static substitution table -> guard ask if new -> confirmed/subs-*
  4 render      Vault -> consul-template -> helm template -> tmpfs volume
  5 key gate    every rendered key classified, else stop
  6 table       full table after render -> guard ask if new or changed
  7 hooks       pre-push hook installed per stack repo (guard ask, once)
  8 up          hard checks -> infra -> resolver IP -> services -> taps

/run-stack [--feature <file>] [--scenario <name>]
  1 check       stack up, records still valid, no tree drift since build
  2 run         runner container runs every feature file
  3 collect     logs, HAR, taps, storage list -> redact container -> bundle
  4 gate        secret scan of the whole bundle; one hit deletes it
  5 report      report page, coverage gaps, limits; pass stamp if all passed
```

### 2. Stack membership

1. wStack maps the current tree to its app (section 3), then reads that app's contract.
2. The neighbors are the apps in the root's `depends_on` items that have `app`, plus every mapped contract whose `depends_on` names the root. `--depth N` repeats the walk from each new service. The default depth is 1.
3. The root slice's `stack.yaml` can list apps under `outside:`. Those apps never join the stack at any depth, and the walk does not continue through them. A call to an outside app is a stub edge, and a call from it is an outside edge. Only the root slice's `outside:` counts.
4. Contract `consumers` items have no `app` field. A consumer enters the stack only through its own `depends_on` edge.
5. The env repo is a mapped app, but it does not run. Each slice names it in `stack.yaml` (section 4). It goes through the same tree approval as a running service, except for its default tree (section 5).
6. The drift report shows, per service tree: branch, HEAD, commits ahead and behind `origin/HEAD`, dirty state, HEAD against the edge's `mapped_commit`, and HEAD against the contract's `verified_commit`. For the env repo, it also shows the diff of each slice's values template against the slice's `compare_ref`. An example `compare_ref` is the branch that the development environment deploys from. Drift is a report, not a stop.

### 3. Trees and worktrees

- App mapping: `git rev-parse --path-format=absolute --git-common-dir`, minus its trailing `/.git`, matched against the Service Mapping `repo_path` after both sides resolve symlinks. The mapping never uses the folder name or the `handover` link, because `wt` worktrees have no `handover` link.
- The root service builds from the tree that `/build-stack` runs in.
- Each neighbor and the env repo list their trees with `git -C <repo_path> worktree list --porcelain`. wStack adds the branch, the commits ahead and behind `origin/HEAD`, and the dirty state of each tree.
- If a service has more than one tree, the skill asks the user which tree runs. The enforced approval is the next step (section 5).
- Isolation: the stack id keys everything that one stack owns. That is the compose project, network, tmpfs volume, image tags (`wstack-<id>-<app>`), emulators, resolver, recorder, and state folder `~/.wstack/stacks/<id>/`. Slices publish container ports only. Docker picks free host ports, and wStack writes them to `ports.json`. Two stacks from two worktrees of one repository then run side by side.

### 4. Slice layout and lint

```
Services/<app>/stack/
  stack.yaml    env source, key classification, extra gaps
  compose.yml   this app's services
  stubs/        canned responses for this app's externals
  features/     one Python file per feature scope
```

`stack.yaml`:

```yaml
env_source:
  app: env-repo                      # a Service Mapping app
  chart: packages/example-service
  values: packages/example-service/values-development.yml.tpl
  compare_ref: origin/development    # shown in the drift report
keys:                                # every rendered key, globs allowed
  example-config/config.yaml:
    storage.bucket_name: { swap: example-local }
    storage.project_id: { swap: "${WSTACK_PROJECT}" }
    "*.timeout": { allow: "a number, no resource" }
    alerts.chat_token: { swap: stub-token }
  env:
    STORAGE_EMULATOR_HOST: { swap: "${WSTACK_GCS_HOST}" }
gaps:                                # added to the catalog gaps for this app
  postgres: "development database version: 14.x"
render:                              # what the deploy tool adds (spike S-a)
  functions: { b64enc: sprig_b64enc, toJson: sprig_toJson }
  values: { image.tag: wstack-local }
  data: { namespace: example-service-dev }
```

- `compose.yml` builds each service from `${WSTACK_TREE_<APP>}` with the repository's own Dockerfile. It labels each container `wstack.app=<app>`. It mounts the rendered files from the tmpfs volume read-only.
- wStack variables: `WSTACK_NETWORK`, `WSTACK_PROJECT`, `WSTACK_PUBSUB_HOST`, `WSTACK_GCS_HOST`, `WSTACK_RENDER_VOLUME`, `WSTACK_TREE_<APP>`, and `WSTACK_URL_<APP>` (the recorder port for that app). App names become upper case with `_` for `-`.
- A slice can declare `cdn: { bucket: <bucket name> }` in `stack.yaml`. The stack then also has `WSTACK_CDN_HOST`, the host name of the cdn service. Two slices that declare different buckets stop `up` with one line.
- If an edge's app is not in the stack, its `WSTACK_URL_<APP>` points at the recorder stub route for that app. Its stub files live in the calling slice's `stubs/`.
- The slice lint stops `/build-stack` on any of these:
  - a `cdn` entry that is not a mapping with a bucket name
  - `container_name`
  - a fixed host port
  - an image without tag and digest
  - an `env_source` app that is not in the Service Mapping
  - a feature function with a partial header (section 11)
  - a stub path that does not exist
  - an `outside` value that is not a list of app names
- If the root slice's `outside:` names the root or an app that is not in the Service Mapping, the plan stops with one line. A slice folder with neither `stack.yaml` nor `compose.yml` counts as no slice.

### 5. Branch and tree approval

- Records are needed for every tree that is not on its `origin/HEAD` branch (the root included), and for every service with more than one tree. Two services on feature branches is a normal case: two asks, and both can be approved.
- Env repo default tree: a default tree is on the `origin/HEAD` branch, is clean, and has HEAD at `origin/<that branch>`. If exactly one env repo tree is a default tree, the plan picks it with no choice and no record. It prints one line that names the tree. A running service never gets this default. The table hash holds the env tree, its branch, the values keys, and their Vault paths (section 8). A new Vault path or field then asks the user again.
- The skill runs `stack-confirm-tree.sh <stack id> <tree path>` once per such tree. The guard (`scripts/guard.sh`) asks on every such command. The guard computes the reason from git itself: app, tree path, branch, sha, commits ahead and behind `origin/<default>`, and dirty state. FACT: spike S1 in `docs/decisions.md` shows that a guard `ask` prompts in bypassPermissions mode and shows the reason text.
- Approval writes `confirmed/tree-<sha1 of tree path>` with the tree path, branch, sha, and scope.
- Two scopes:
  - `commit` (outside a wStack task): the record covers exactly that sha. A new commit asks again.
  - `task` (inside a wStack task): the record covers that sha and every later commit on the same tree and branch, until the scope ends. The guard's reason names the scope and the task id.
- A task-scoped record ends at the first of these events:
  1. The task ends: the task's `status` is `delivered` or `cancelled`, or the task folder no longer exists.
  2. The tree changes: a different tree path for that service.
  3. The branch changes: the tree's current branch differs from the record's branch, or HEAD is detached.
  4. The branch moves in a way other than a fast forward: the approved sha is no longer an ancestor of HEAD (`git merge-base --is-ancestor <approved sha> HEAD` fails). A rebase, an amend, a reset to another commit, and a force move all end the scope.
- Hard check in `up` and in `/run-stack`: each tree that needs a record has a valid one. A `commit` record is valid for the same tree path, branch, and HEAD sha. A `task` record is valid for the same tree path, branch, and task while none of the four end events happened. Otherwise the check exits 3 and names each tree and the end event.
- Seat belt limit: a model that writes a record file by hand gets past the check. The guard closes that path. It asks on any Write or Edit tool call into `~/.wstack/stacks/*/confirmed/`, and on any Bash command that names that folder, except the approval scripts. This needs a new `Write|Edit` matcher in `hooks/hooks.json`.

### 6. Render and secrets

- A render container runs consul-template against the real `VAULT_ADDR`, then `helm template <chart>` with the rendered values, for each service. The user's `~/.vault-token` is mounted read-only. The token never goes into an env var or an image.
- consul-template reads exactly the `secret (print "<path>")` blocks and the `.Data.data.<field>` names in each values template.
- The output goes into a Docker tmpfs volume per stack. That volume lives in Docker Desktop VM memory and never on the Mac disk. Services mount it read-only and read their configuration files from it.
- A service can read a secret from an env var. Then the slice entrypoint sources an env file from the volume, so `docker inspect` does not show the value.
- Lifetime: the values stay until `/build-stack --down`, the next render, or a Docker restart. Container logs stay in Docker's log store inside the VM until `--down` removes the containers. ASSUME: Docker Desktop VM swap can page tmpfs to the VM disk. Not checked.
- The render also writes the secret value list into the volume: every value read from Vault, and its base64, URL-encoded, and JSON-escaped forms. Section 12 uses it.
- A holder container mounts the tmpfs volume from the render until `--down`. FACT from spike S-a: the files of a tmpfs volume are gone after the last container that uses it stops.
- The deploy tool adds template functions, values, and template data that consul-template and helm do not have. `stack.yaml` `render` supplies them. `functions` maps each deploy-tool function name to a consul-template name. `values` sets values such as `image.tag`. `data` sets template data such as the namespace. If a `<no value>` line remains after the render, the render stops and names the template line.
- On a failure, the render prints an exit code and one fixed label. The labels are `permission denied`, `secret missing`, `vault unreachable`, `template error`, `helm error`, `yq error`, and `unknown error`. The render never prints tool output, because consul-template, helm, and yq errors can quote a value. The static render is the one exception. Its dev Vault holds only placeholders, so it also prints the first consul-template or helm error line, cut to 300 characters. For a nil values key it adds a hint about a missing `render.values` entry.
- The real key set prints only as a count. A key path can hold a Vault value. A path that only the real render has prints as an 8-character sha256 prefix.
- yq converts YAML to JSON only. The key listing runs in Python. FACT from spike S-a: yq 4.30.8 does not scope `as $x` bindings per node.
- FACT from spike S-a: the container path reaches the real Vault on the laptop, so the render needs no host pipe. If a later service cannot reach Vault from a container, the fallback pipe is `consul-template -dry` into `helm template -f -` into a writer container.

### 7. Key gate (hard stop before `up`)

- The expected key set comes from a static render: the same render against a throwaway `vault server -dev`, seeded with a placeholder at every secret path and field that the template names. FACT from spike S-a: the static and the real render gave the same 62 key paths.
- A gate container reads the rendered files and env from the volume and prints key paths and markers, never values. Key paths print only after the redact step of section 12, because a key name can hold a Vault value. FACT from spike S-a: 3 key names in one template held strings that Vault also holds.
- Every leaf key in every rendered ConfigMap file, and every container env var, matches one entry in `stack.yaml` `keys`: `swap: <local value>`, `allow: <reason>`, or `allow_real: <reason>`. Globs are allowed.
- An unclassified key stops `/build-stack`, and the gate lists each one.
- The gate marks each value that came from Vault. It also marks each value that looks like a URL, host, bucket, topic, subscription, project ID, email, or chat channel. A marked value needs `swap` or `allow_real`. `allow` is not enough.
- The gate also lists every `keys` entry that matches no rendered key. That catches a stale `stack.yaml` after an env repo change.
- Credential files (a cloud service-account file, an API credentials file, a chat token) are ordinary keys under this rule. The default slice swaps them to emulator or stub values.

### 8. Substitution table

wStack generates the table from the files that drive the stack, so it cannot drift from what runs. One row per remote resource per running service:

| Column | Content |
|---|---|
| service | The app. `(all)` for stack-wide rows. |
| remote resource | The key path and its source: a literal from the values template, or `vault:<path>#<field>`. Never a Vault value. |
| status | replaced, real, blocked, or not reproduced. |
| local substitute | Image tag and digest, a stub folder, or "none". |
| known gaps | From the gap catalog, plus `stack.yaml` `gaps`. |

- replaced: every `swap` key that names a resource.
- real: Vault reads (the Vault host and the list of paths), every `allow_real` key, and internet egress.
- blocked: every host in the deny list.
- not reproduced: what the slice does not start, for example autoscaling, ingress, a database proxy, a metrics gateway, or GPU nodes.
- The gap catalog is a wStack file, one entry per substitute kind. Its first entries: the Pub/Sub emulator has no dead-letter topic, no IAM, a different ack deadline, and topics that the stack creates. fake-gcs-server has no IAM, anonymous credentials, and is not byte-identical to GCS. The cdn has no edge cache, no signed URLs, no custom headers or CORS rules from the real CDN, and a self-signed CA.
- A slice with a `cdn` entry gets one replaced row for its bucket. A stack with no `cdn` entry hashes as before, because the cdn catalog entry joins the hash only when a slice declares `cdn`.
- Why Vault values stay out: the guard's reason text can land in the Claude transcript on disk, and the table goes into the evidence bundle. ASSUME: the reason is written to the transcript. Not checked.

Gate:

1. The plan step writes `substitutions.md` and its sha256.
2. If `confirmed/subs-<sha256>` exists, the skill prints the table and goes on.
3. Otherwise the skill runs `stack-confirm-subs.sh <stack id> <sha256>`. The guard checks that the file's hash equals the argument, and asks with the table in the reason. Approval writes the record.
4. The first table comes from the values template text, before any Vault read. Its Vault row tells the user which paths will be read.
5. After the render, the table is generated again. A service whose whole configuration is one Vault value reveals new keys only now. If the hash changed, the gate asks again before `up`.
6. Hard check in `up`: `up` generates the table from the source files again and exits 3 unless a record exists for that exact hash.
7. FACT from spike S-h: the guard prompt shows the first 9 rows of a reason, then `… (+30 more lines)`. So the reason carries the hash, the table file path, and the first 9 rows. The skill shows the full table page before the ask. The approval is still enforced.

Inputs to the table hash. A change to any one of them asks again:

- the list of services in the stack
- the chosen tree path and branch of each service and of the env repo (not the sha, because the tree approval already covers each commit)
- every `stack.yaml` `keys` entry, `gaps` entry, and `cdn` entry
- the image tag and digest of every substitute and every wStack infra image
- the content hash of every file in each `stubs/` folder
- the content of the org deny list
- the key set of each values template, with the literal values and Vault references (static table)
- the rendered key set of each service (full table)
- the Vault paths that the render reads
- the gap catalog content

### 9. Infra

Per stack, on the stack's own network:

- Pub/Sub emulator and fake-gcs-server, pinned by digest.
- One local project id (`WSTACK_PROJECT`). Each slice maps every project-id key to it.
- Resolver: a DNS container that every service uses as its `dns:` server, so Docker's embedded DNS still resolves container names and forwards the rest to it. It logs every query. It answers NXDOMAIN for the org deny list in `01Project/<org>/stack-deny.txt`. `up` starts the infra first, reads the resolver IP, then starts the services with it. Docker picks each stack's subnet. FACT from spike S-e: CoreDNS 1.12.0 does this. Its image has no shell, so the Corefile is a mount.
- Recorder: one mitmproxy container with one reverse-mode port per HTTP edge, and stub routes that serve files from the slices' `stubs/`. A wStack addon reads a fault control file for injection (section 11). It writes a HAR file into the tmpfs volume, and one call log line per finished or dropped call. FACT from spike S-b: mitmproxy 12.3.1 runs several `--mode reverse:<url>@<port>` listeners in one process, and the addon finds the listener port in `flow.client_conn.sockname[1]`. It writes the HAR only on a graceful stop, so the collector stops the recorder before it reads the HAR.
- Cdn: only when a slice declares `cdn`. It runs `stack_cdn.py` in the tools image. At start it makes a throwaway CA and a server certificate for the host name `cdn`, then deletes the CA key. The server key stays in a temp folder in the container. It writes `/render/cdn/ca.pem` and `/render/cdn/ca-bundle.pem` (the system CAs plus that CA) and answers `GET` and `HEAD` on `https://cdn/<object path>` with that object of the declared bucket in fake-gcs-server. It needs no internet.
- Egress is allowed. The resolver deny list and the key gate are two separate walls. Neither one stops a hard-coded IP address. The report says so.

### 10. Build and start

- Compose builds each service from its chosen tree with BuildKit cache. The build reads the working tree, including uncommitted changes, and writes nothing into it.
- Build arguments and build secrets that a Dockerfile needs (for example a private module token) come from the slice. The spike for each service names them.
- Images come from the registries that each Dockerfile and slice name, with the person's existing Docker login. The user decided this on 2026-11-28: the stack uses the same images as CI, with no base-image override. The substitution table shows one "real" row per registry host.
- Before any pull, the plan step checks that the person's Docker configuration has a credential for each registry host (`credHelpers` or `auths`). A host without one stops the plan and names the login command.
- If a service fails spike S-c, the slice can use one of two fallbacks:
  - `platform: linux/amd64` (emulation on the Mac). The table shows an "emulated amd64" gap row for it.
  - A stub in place of the service. Its edges then become stub edges (section 11).
  The person picks the fallback per service after the spike.
- `up` order: hard checks (sections 5 and 8), infra, resolver IP, services, health waits, then taps on every topic in the local project. Each service creates its own topics, subscriptions, and buckets, or the slice adds an init container that does it.
- `--down` stops and removes the stack's containers, network, and tmpfs volume, and leaves the records and runs.

### 11. Features and runner

Feature files:

```python
# features/order-sync.py: scenarios of one scope. Split a scope into more files when it grows long.
from wstack_stack import stack


def round_trip_completes():
    """
    Given: one video folder in the storage substitute
    When:  the client posts it to /folders
    Then:  the task reaches done within 300 s
    Edges: example-service -> worker-a, worker-a -> example-service
    Kind:  happy
    """
    folder = stack.http("example-service", "POST", "/folders", files={...})
    stack.wait_until(lambda: stack.http(...).json()["status"] == "done", timeout=300)
```

- Each top-level function with a full header (Given, When, Then, Edges, Kind) is one scenario. The runner finds them with `ast`. If a file fails to import, the report still lists its scenarios. A function with a partial header fails the slice lint.
- `Kind` is `happy` or `failure`. `Edges` names app pairs in the call direction.
- The runner container (pinned `python:3.9-slim`) mounts the wStack helper `wstack_stack` and each slice's `features/` and `features/data/`. It runs the files in name order and the scenarios in file order.
- Helper calls, all stdlib:
  - `stack.http(app, method, path, ...)` through the recorder.
  - `stack.publish(topic, data)`, and `stack.wait_message(topic, match, timeout)` from the taps.
  - `stack.storage_list(bucket)`, and `stack.storage_put(bucket, path, data)`, which creates a missing bucket.
  - `stack.calls(edge)` from the recorder call log `/render/recorder/calls.jsonl`.
  - `stack.inject(edge, fault, count)` and `stack.wait_until(check, timeout)`.
  - `stack.run(app, command, timeout, service, env)` and `stack.stub(to_app, path, body, status)`.
  - `stack.run_id` for unique names.
- Jobs: `stack.run` starts a one-shot job of a service that has no HTTP or Pub/Sub trigger, for example a CronJob command. The runner has no Docker access. The helper writes `/jobs/<run id>-<n>.request.json` into a host folder of the run and waits for `<run id>-<n>.result.json`. On the host, `stack_jobs.py` checks the request. The app must run in the stack, and the service must have the label `wstack.app: <app>`. The command must be a non-empty list of strings. The timeout must be above 0 and at most 3600 s. `env` holds at most 20 entries. Each name matches `^[A-Z_][A-Z0-9_]*$` and does not start with `WSTACK_`. Each value is one line. Each entry becomes `-e NAME=value`. The values reach no log, results.json, or report. Job output that prints a value goes through the redact step. Then it runs `docker compose run --rm --no-deps` of that service with the stack's compose files and env. The output goes through the redact step into `logs/jobs/` of the bundle. The result holds the exit code and the last 200 redacted lines. A refused request or a timeout gives no exit code. The report lists the job commands of each scenario, and the limits say that the jobs ran in place of their schedule.
- Runtime stubs: `stack.stub` writes an entry into `/render/stubs/runtime.json`. The render volume is mounted in the runner and in the recorder. For a call to `${WSTACK_URL_<TO_APP>}/<path>`, the recorder checks that file before the slice's `stubs/` files. The path rules of the stub files apply. The runner removes the file before each scenario, and `stack-run.sh` removes it before each run. So a stub never reaches the next scenario. `stack.stub` does not mark a scenario "injected", because it stands in for an app outside the stack, the same as a stub file.
- Fault injection: `stack.inject` writes the recorder control file. Faults are `status:<code>`, `delay:<seconds>`, and `drop`. The runner marks every scenario that called it as "injected". Rule: a failure scenario first uses a real input that makes the real service fail. Injection is for paths with no real trigger. Spike S-g looks for real triggers.
- A Pub/Sub edge has no recorder in v1. Its failure scenario uses a real trigger, or `stack.publish` of a crafted message in place of the publisher. A scenario that publishes for another app is also marked "injected". So every edge can get a failure scenario.
- Edge classes, per run:
  - Real edge: both apps run in the stack. Coverage counts it.
  - Stub edge: one app is outside the stack and the recorder serves its stub. The report lists it as "stubbed, not proved". Coverage does not count it.
- Coverage: `/run-stack` lists every real edge with no happy scenario or no failure scenario. A gap blocks the pass stamp. Real edges between two neighbors count too.
- A scenario that names an edge to an app outside the stack does not run. The report lists it as "not runnable in this stack". It is not a failure.
- Runner output: the runner's stdout and stderr stream through the redact container (section 12) before any wStack script prints them. The person and Claude see only redacted text.

### 12. Evidence and redaction

Bundle folder: `/tmp/wstack-evidence/<task_id>/stack/` inside a wStack task, otherwise `~/.wstack/stacks/<id>/runs/<timestamp>/`. Contents:

- `report.md` and `report.html` (through `scripts/render-page.sh`)
- per-service logs, cut into per-scenario windows
- `http.har` from the recorder
- `pubsub.jsonl` from the taps
- storage listings after each scenario
- resolver query log
- `results.json`: per scenario, result, duration, edges, the substitutes on its path, and the injected flag
- `commits.json`: per service tree, path, branch, sha, tree id, and dirty state
- the substitution table, the drift report, image ids, and Docker and Compose versions

Redaction, three layers:

1. Every collector streams through a redact container that mounts the tmpfs volume. It replaces each exact secret value, and each encoded form, with `[vault:<path>#<field>]`. Unredacted output never reaches the Mac disk. The redact container uses a tmpfs `/tmp`.
2. `scripts/redact-log.sh` runs in the same container for values that do not come from Vault, for example Authorization headers and session cookies.
3. A final gate scans the whole bundle for every secret value and encoding. One hit deletes the bundle and fails the run, so nothing uploads. Each hit line names the file, the line number, and the Vault ref, never the value. Before the delete, the run prints the Result, Scenarios, and Coverage lines of the report.

A secret value shorter than 8 characters cannot be redacted safely by value. The render report names each such field.

`report.md` and `results.json` go through layer 1 of the redact step too, so the final gate sees them as redacted text. Layer 2 does not run on them: its name rule would cut a table row at a key path such as `db-secret/production_password:`. Their texts are names, refs, scenario headers, and runner output that `results.json` holds too. `report.html` comes from the redacted `report.md`.

Public text is not a secret form. `stack-run.sh` writes `public-texts.txt` in the state folder before the runner starts. It holds the org deny list, each key and text of each slice's `stack.yaml`, the literal text of each values template, each app name of the plan and its edges, each compose service name of the slices, and each stub file path under `stubs/`. The redact step and the final gate skip each form of those texts, because a person wrote them. A Vault value that equals one of them is skipped too, so a username equal to an app name stays in a stub path. A Vault value that only holds a public text, or that a public text only holds, stays secret. A Vault value that reaches a file only through a Vault read is in none of them, so it stays secret. The render also leaves out the fields of a GCP service-account key that are the same for every key: `type`, `universe_domain`, `auth_uri`, `token_uri`, and `auth_provider_x509_cert_url`.

Raw container output. Many services print their configuration at start. Claude reads command output into its transcript. So:

- `scripts/stack-logs.sh <stack id> <app> [--since <time>]` prints a service's logs through the redact container. The skills use it for every diagnosis.
- The guard asks on raw Docker commands while a stack is up (a stack whose `plan.json` says `up`). The raw commands are `docker logs`, `exec`, `cp`, and `inspect`, and `docker compose logs`, `exec`, and `cp`. wStack's own scripts are not raw commands.
- Limit: this is a seat belt for a cooperative agent. Output that a person views in their own terminal is theirs.

Report page order:

1. result summary
2. coverage gaps
3. scenario table: G/W/T, result, edges, substitutes, injected flag
4. limits: the substitution table and the fixed limits below
5. drift report
6. commits
7. links to the raw files

Fixed limits, in every report:

- Local evidence comes before a development deploy and does not replace it.
- The run does not prove the deploy configuration: helm values, scaling, ingress, IAM.
- Each substitute differs from the real resource as its table row states.
- Egress was allowed. The key gate and the DNS deny list do not stop a hard-coded IP address.
- Injected faults show only how the caller handles that fault.

### 13. Pass stamp

- If every scenario passed, coverage has no gaps, and the bundle gate passed, `/run-stack` writes `stamp.json`. Otherwise it writes no stamp.
- The stamp records, per service tree, its tree id: `git write-tree` of the working tree through a temporary index (`GIT_INDEX_FILE`), so the real index does not change. A run on a dirty tree still vouches for the commit that the person makes from exactly that content.
- Limit: an ignored file can change a build without a change to the tree id. The report says so.
- Scope per repository: the stamp marks each repository `full` or `partial`. `full` needs two things. Every contract edge of the repository (both directions) was a real edge in the run. Each of those edges has both scenario kinds. Otherwise the scope is `partial`, with the list of its stub edges. Example: a neighbor whose own neighbor sat outside the stack is `partial`. A run with a larger `--depth`, or a run rooted at that neighbor, can make it `full`.
- The stamp folder index `~/.wstack/stacks/index.json` maps each git common dir to its stack ids and to the branch that each stack used for that repository.

### 14. Pre-push hook

- Install scope: only repositories whose chosen tree was off its default branch, that is, the repositories with changes under test. A repository that ran from its default branch gets no hook. A repository in no stack is never touched.
- Install target: `$(git rev-parse --git-common-dir)/hooks/` of each such repository. That folder is untracked, local, and shared by every worktree of the repository. No other hook name changes.
- If the existing `pre-push` came from pre-commit, wStack installs its hook as `pre-push.legacy`. FACT: pre-commit 4.6.2's pre-push hook runs `pre-push.legacy` first with the same arguments and stdin, and a non-zero exit fails the push. Tested on 2026-11-28.
- If no `pre-push` exists, wStack installs its hook as `pre-push`.
- If another kind of hook exists, or a `pre-push.legacy` exists already, the install stops and shows the file to the user. wStack does not chain it automatically.
- The install changes `.git`, so the guard asks first. `/build-stack --uninstall-hooks` removes the wStack hooks and restores the files that it moved. `~/.wstack/stacks/hooks.json` records every install.
- Hook logic, per pushed ref on stdin:
  1. Skip a delete.
  2. Find the stacks that used this common dir with the pushed local branch. If there are none, exit 0. A push of an unrelated branch therefore never asks.
  3. Compute `git rev-parse <local sha>^{tree}`.
  4. If a stamp of one of those stacks holds that tree id for this repository with scope `full`, allow the push.
  5. Otherwise it is a miss. Print the reason: the stack, the last passing run, what differs, and the stub edges for a `partial` scope.
- On a miss with a terminal attached, the hook asks "push anyway? [y/N]" on `/dev/tty`. A "y" allows the push. Anything else blocks it.
- On a miss with no terminal attached, the hook blocks and names the bypass `WSTACK_STACK_CHECK=skip`. The hook tests for a terminal by opening `/dev/tty`, not with `-t 0`, because a pre-push hook's stdin is always the ref list. FACT: a command from Claude's Bash tool cannot open `/dev/tty` ("device not configured"). Tested on 2026-11-28.
- `/build-stack --forget` removes the stack from the index, deletes its folder, and uninstalls each hook that no other stack needs. `--down` keeps all of that.
- Claude-run pushes have no terminal, so they hit the block. The guard asks on any push command that carries `WSTACK_STACK_CHECK=skip` or `--no-verify` in a stack repository. The person's approval is the override.
- Limit: `git push --no-verify` in the person's own terminal skips every pre-push hook. That is the person's choice.

### 15. Guard rules

New rules in `scripts/guard.sh`, each with tests in `tests/test_guard.sh`:

1. `stack-confirm-tree.sh`: ask, with the reason from section 5.
2. `stack-confirm-subs.sh`: check the file hash, then ask with the table.
3. `stack-hooks.sh install` and `stack-hooks.sh uninstall`: ask, naming each repository.
4. A push with `WSTACK_STACK_CHECK=skip` or `--no-verify` in a stack repository: ask.
5. A Write or Edit tool call, or a Bash command, that names `~/.wstack/stacks/*/confirmed/` outside the approval scripts: ask.
6. A raw `docker logs`, `exec`, `cp`, or `inspect`, or `docker compose logs`, `exec`, or `cp`, while a stack is up: ask (section 12).

The hook timeout stays 10 s. The guard reads files and runs git only. It runs no Docker command.

### 16. Wiring into wStack tasks

- A new check kind `stack` in `skills/capture-evidence/SKILL.md` and `skills/start-task/references/verify.md`. The task's `Verify` stage runs the run-stack script, not the skill. The bundle goes through the existing R2 upload and PR attachment, after the bundle gate passes.
- The skills `build-stack` and `run-stack` are user-invoked. Their scripts can run inside a task. The guard asks still apply.
- A task worktree is a new tree path, so its first build asks for the tree approval and the substitution table once.
- Inside a task, the tree approval has the `task` scope (section 5). A fix commit in the `Execute` or `Verify` loop is a fast forward on the same branch, so it does not ask again. The loop keeps the `verify.md` rule "Never ask the user between tries."
- If a task-scoped record ends inside the loop (a new tree, a new branch, or a rebase), the stack check exits 3. The task then stops with the reason `stack approval needed: <tree>: <end event>`, as in "Stop for the user".

### 17. State layout

```
~/.wstack/stacks/
  index.json                 git common dir -> stack ids
  hooks.json                 installed hooks and moved files
  <id>/
    plan.json                services, trees, edges, drift
    ports.json               host ports picked by Docker
    built.json               tree ids of the last build
    no-hook.txt              repositories that got no pre-push hook, with the reason
    substitutions.md         the current table
    confirmed/               tree-* and subs-* records
    stamp.json               last pass
    runs/<timestamp>/        bundles outside a task
```

No secret value is ever written under `~/.wstack/`.

## Spikes

Each spike runs before the code that depends on it. The plan records each result in `docs/decisions.md` with made-up names. The private rollout plan holds the real names.

| Spike | Question | Pass |
|---|---|---|
| S-a | Does a container render a values template with consul-template against the real Vault, then helm, into a tmpfs volume? | The rendered key set equals the static key set (ruling R2). Passed on 2026-11-28. |
| S-b | Does one mitmproxy process run several reverse modes, stub routes, an addon fault, and a HAR dump? | Three edges recorded, one injected 503 seen by the caller. Passed on 2026-11-28. |
| S-c | Does each service image build and run on arm64 without a GPU? | Every service in the rollout starts and passes its health check. |
| S-d | Does each image pull with the person's existing Docker login? | Every image of every slice pulls. |
| S-e | Does Docker's embedded DNS forward to a resolver container and still resolve container names? | A deny-listed host gets NXDOMAIN, and a container name resolves. Passed on 2026-11-28. |
| S-f | Does each external reach its stub through a swapped key? | Each external call shows in the HAR on a stub route. |
| S-g | Which failure paths have a real trigger? | A list of real inputs, and the paths that need injection. |
| S-h | Does the guard prompt show a long multi-line reason in full? | A 40-row reason shows completely. Failed on 2026-11-28: 9 rows show. Section 8 gate step 7 uses the fallback. |

## Prerequisites outside wStack

- Each service in a stack has a contract, a Service Mapping row, and an `app` field on every `depends_on` item that names another mapped service. The private rollout plan lists the ones that are missing today.
- Each service has a slice in `Services/<app>/stack/`.
- The org deny list exists in `01Project/<org>/stack-deny.txt`.

## Open decisions

### 1. Feature file format

Feature file format. The relay session read the user's words ("features with G/W/T header") as plain scripts with a G/W/T header. Two options:

- A. Python files with a G/W/T docstring header per scenario, as in section 11. Pros: stdlib only, one language, the runner lists scenarios with `ast` without running them. Cons: G/W/T text and code can disagree. My recommendation.
- B. Gherkin `.feature` files with behave or pytest-bdd step definitions in the runner image. Pros: standard G/W/T, steps reused across files, readable by people who do not read Python. Cons: a dependency in the runner image, and a second layer (step text to step code) that can drift.

The plan builds option A. If the user picks B, sections 4 and 11 and the runner tasks change.

### 2. Tree approval inside a wStack task (decided)

The user picked option B on 2026-11-28: inside a task, one approval covers later commits on the same tree and branch. Outside a task, the approval stays per commit. Section 5 defines the `task` scope and its four end events. The other options were A (a stop after every fix commit) and C (the person runs both commands by hand before `Verify`).

## Builder's calls

These are decided by the designer, not by the user. The user can change them.

- Raw container output (section 12): a redacted log script plus a guard rule, not only a warning in the skill text.
- Edge classes and pass scope (sections 11 and 13): only real edges count for coverage, and a push clears only with scope `full`.
- Pub/Sub failure scenarios through `stack.publish` of a crafted message, marked "injected".
- Hook install scope (section 14): only repositories with changes under test, and the check runs only for the branch that a stack used.
- `/build-stack --forget` removes a stack.
- The resolver image: CoreDNS 1.12.0, from spike S-e.
- The order of files and scenarios in a run (name order), and unique names through `stack.run_id`.
- Tap creation timing: after `up`, then again every 5 s for new topics. The report shows the start time of each tap.
- The slice lint runs in the plan step, before any ask.
- Coverage gaps block the pass stamp. During the rollout, each push therefore asks "push anyway?" until every edge has both kinds of scenario.
