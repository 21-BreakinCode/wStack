# Execute

Goal: do the work in the spec without the user. Done when you believe the spec is met and `run-log.md` lists every step.

Set `$task_dir`, `$vault`, and `$scripts` as in `SKILL.md`. Change every frontmatter field with `frontmatter-set.sh`. Read the spec first. Its answers settle your questions, so do not ask the user about anything the spec already answers.

## Start

0. If `approved_at` in `spec.md` is empty, nobody approved the spec. Set `status` to `drafting`. Then read `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/confirmation.md` and follow it.
1. If `status` is `waiting-user`, read the last item of `stopped_for_user` in `run-log.md`. Go on as "Stop items" in `SKILL.md` says for its `stage`.
2. If `started_at` in `run-log.md` is empty, set it once to `date -u +%Y-%m-%dT%H:%M:%SZ`: `bash "$scripts/frontmatter-set.sh" "$task_dir/run-log.md" started_at <time>`. Never set it again.
3. For a code task, work in `workspace_cwd`. The branch is `task_branch` in the frontmatter of `spec.md`. If it is empty, it is `wstack/<slug>`, and `<slug>` is the task id without its date prefix. Run `git switch <branch>`, or `git switch -c <branch>` if the branch does not exist. `launch-task.sh` made `workspace_cwd` a worktree on that branch, so the switch usually changes nothing. Commit only on that branch. Never commit to the default branch.
4. If `started_at` was already set when you reached step 2, Execute ran before, maybe in another session. Orient before new work. First read the trial: run `bash "$scripts/wstack-mode.sh" status` in `workspace_cwd` and read its `trial_off:` line. If it names `orientation-smoke`, the part is off for a trial. Do every orientation step below except the smoke test, and write the `step` line `orientation: smoke check skipped, trial_off: orientation-smoke`. The retro then compares the retries of this task with the tasks before the trial. If `$task_dir/state.json` exists, orient from it:
   - Run `python3 "$scripts/task-state.py" check "$task_dir/state.json"`. If it exits 1, show its stderr text to the user. It names the broken field. Stop as "Stop before a non-undoable step" says, with the reason `state.json broken: <first stderr line>`.
   - Read the whole `handoff` block (`jq .handoff "$task_dir/state.json"`) and the whole `run-log.md`. For a code task, run `git log --oneline <base_commit>..HEAD` and `git status --short` in `workspace_cwd`, with `base_commit` from the handoff block. If `base_commit` is null, run `git log --oneline -20`.
   - Run the check whose id is `handoff.smoke_check` in `checks[]` as the smoke test. If `smoke_check` is null, run the fastest check of `## Verification plan`. If it fails, fix that first, before new work, and write the `step` line `baseline broken: <check>: <first failing line>`. Count it as a failed try: write a `retry` line and add 1 to `retries`, as "Retry" says. If it passes, for a code task run `python3 "$scripts/task-state.py" good "$task_dir"`, which sets `last_good_commit`. Then write the `step` line `orientation: <check> passed`.

   Without `state.json`, orient as before. Read the last 20 lines of `run-log.md`. For a code task, run `git log --oneline -20` and `git status --short` in `workspace_cwd`. Then run the fastest check of `## Verification plan` as a smoke test. If it fails, fix that first, before new work, and write the `step` line `baseline broken: <check>: <first failing line>`. Count it as a failed try: write a `retry` line and add 1 to `retries`, as "Retry" says. If it passes, write the `step` line `orientation: <check> passed`.

## Log

Write one line to `run-log.md` under `## Steps` for each step, each retry, and each stop:

`- <ISO time> <step|retry|stop|pause> <text>`

Use `date -u +%Y-%m-%dT%H:%M:%SZ` for the time. Append the line after the step succeeds.

When `$task_dir/state.json` exists, write the handoff block after each `step` line, so a fresh agent can go on from it:

`python3 "$scripts/task-state.py" handoff "$task_dir" --stage <status of spec.md> --next '<one sentence: the next step>' --clear-blockers`

Use `--blocker '<text>'` once for each open blocker in place of `--clear-blockers`. A stop writes the handoff block in "Stop items" of `SKILL.md`. A pause writes it in `pause-work`. If the call exits non-zero, show its stderr text to the user and write it as a `step` line. It names the broken field.

## Work

Iterate on your own. Test your work as you go.

## Stop before a non-undoable step

A non-undoable step is one the spec lists under `## Non-undoable steps`. A merge, a push to the default branch, a force push, a delete, and a deploy are always non-undoable.

Execute never pushes the task branch and never opens the pull request. The Deliver stage does both. When the spec lists `open a pull request` under `## Deliver targets`, the user's approval of the spec removes the stop of Deliver for those two actions. A merge needs the user's Deliver on the ship ask. In work_mode away, a `proceed` from the risk judge counts instead, for a step that no rule places.

Read the work_mode once: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/wstack-mode.sh" status` and read its `work_mode:` and `scope:` lines.

With `work_mode: away`, do not stop yet. In a team repository, the guard queues each step that others see (the morning queue), so do not run it by hand. With scope `solo`, the guard runs risky steps and records them. For a step that no rule places, dispatch the `wstack:risk-judge` agent with the command, the folder, the task id, and "main worktree: <path>". Find the path as the first `worktree` line of `git worktree list --porcelain`, run plainly in the folder, with no `-C`. A `proceed` line stands in for the user's yes: run the step, and name the judgment in `run-log.md`. A `hold` or `stop` line is a stop for the user. Stop as below, and do not go around the step.

In work_mode here, stop before a non-undoable step:

1. Write a `stop` line in `run-log.md` with the reason.
2. Append a stop item with `"stage":"execute"` and the reason, as "Stop items" in `SKILL.md` says.
3. Set `status` to `waiting-user` in `spec.md`.
4. Tell the user the step and the reason. Ask for a yes or no. End the reply. Wait.

If the guard hook asks or denies a command in work_mode here, treat it as a non-undoable step and stop the same way. In work_mode away, a deny with the text `wStack away: no risk judgment ...` goes to the judge as above. Any other ask or deny is a stop.

Stop also when the spec is wrong or unclear. Stop the same way with the reason `spec unclear: <question>`. In step 4, ask the question instead of a yes or no. Each question follows `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/decisions.md`. With `work_mode: away`, answer the question there and go on without a stop.

## After the user answers a stop

This rule runs the same way when the user answers in the same session and when a resumed task reaches Start step 1.

If the reason starts with `retry_limit`, follow "Retry-limit stop" in `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/verify.md` instead.

If the reason starts with `spec unclear`:

- The answer changes the spec: set `status` to `drafting`. Then read `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/confirmation.md` and follow it. The changed spec needs a new approval.
- The answer changes nothing in the spec: set `status` to `executing`, write a `step` line with the answer, and go on with the work.

For a stop before a non-undoable step:

- Yes: set `status` to `executing`, write a `step` line, and run the stopped step.
- No: keep `status` as `waiting-user` and ask what to change.

## Retry

When a try fails, follow "Count the try" in `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/verify.md`. `retry-count.sh` writes the `retry` line with the finding key and counts the tries of that key. Read `retries` from `run-log.md`, add 1, and set it with `frontmatter-set.sh`. If `retry-count.sh` printed `try 2` and exited 0, follow "Reset to the last good commit" in `verify.md`. Then try again. Execute and Verify share this one counter, as `verify.md` says. Take the retry limit from the Config list in `SKILL.md`. When `retry-count.sh` exits 1, stop as above with the reason `retry_limit reached: <finding key>`.

## Thinking and ops work

Write the result as a new note in `$vault`. Never overwrite an existing note. If the name is taken, add `-2`, `-3`, and so on. Undo means: delete that note.

## Contract work

Use this for a `contract` task. Execute writes drafts only, in the task folder. No file in the contract folder changes before Deliver.

1. Read `repo`, `workspace_cwd`, and `base_branch` from the spec. The user approved `base_branch` with the spec. `<repository folder>` is `workspace_cwd`.
2. Find the contract folder: `bash "$scripts/contract-path.sh" --vault "$vault" "<repository folder>"`. It prints the contract path. The contract folder is the folder of that path. The file can be missing. If it exits 1, map the repository now: read `${CLAUDE_PLUGIN_ROOT}/skills/align-contract/SKILL.md` and run its flow with `<repository folder>` as the one target. Its Phase 4a asks the user before any write. If the flow maps the repository, run this step again. Otherwise write a `stop` line and append a stop item with the reason `repository not mapped`, as "Stop items" in `SKILL.md` says. Set `status` to `waiting-user` and stop. If it exits 2, stop the same way with the stderr text as the reason.
3. Run `git -C "<repository folder>" fetch origin "<base_branch>"`. Run `git -C "<repository folder>" rev-parse "origin/<base_branch>"`. Keep the output for step 6. It is `verified_commit`, the code that this task absorbs from. Read the code with `git -C "<repository folder>" ls-tree -r --name-only "origin/<base_branch>"` and `git -C "<repository folder>" show "origin/<base_branch>:<path>"`. Never read the local `HEAD`.
4. If the spec says `project: new`, no code exists yet, so no claim has a ref to cite. The user's answers under `## Contract changes` hold the plan. Write each answer as an item under `planned`: an `id` in kebab case, a `title` that states the answer in one line, and a `why` from the answer. A plan item needs no `refs`. Give each section that needs `sources` the planned globs of its answer line, and leave the `items` of every section empty. Do not read other sources. Go to step 6.
5. If the project exists, read the team docs and the code areas that the spec lists under `## Contract changes`. Read every vault doc in the contract folder too, `docs/` included, on every contract task. Examples are `PRD.md`, `DECISIONS.md`, and the files in `docs/`. Check each claim against the code. Sort each fact:
   - The code shows it is true: it becomes an item in a section of the contract.
   - It is a planned item that the code does not show yet: it becomes an item under `planned`, with an `id` in kebab case, a `title`, and a `why`. If a gotcha is the reason for the plan item, give the gotcha `planned: <id>`. The plan item does not repeat the gotcha text.
   - It is a repository ADR, a file in `docs/adr/` of the repository: add the glob `docs/adr/**` to the `sources` of `team_docs`. Make no decision file for it.
   - It is a choice about the service in a vault decisions file: it becomes one file in `decisions.draft/`.
   - The code contradicts a doc: it goes into `disagreements.md` in step 7, not into the contract.

   The spec choices that set how wStack works, such as `base_branch` and the `ignore` list, are YAML fields, not decision files.
   Before you cite another repository, fetch it. `<clone>` is the local clone of that repository: the `repo_path` in the Service Mapping whose `origin` remote names it, or `<workspace_root>/<owner>/<repo>`, or `<workspace_root>/<repo>`. `<default branch>` is the output of `git -C "<clone>" symbolic-ref --short refs/remotes/origin/HEAD`, without the `origin/` prefix. Run `git -C "<clone>" fetch origin "<default branch>"`. Then cite `<owner>/<repo>@<commit>:path:lines`, where `<commit>` is the output of `git -C "<clone>" rev-parse "origin/<default branch>"`. If the fetch fails, cite the local commit that the same `rev-parse` prints.
6. Write `contract.draft.yaml` from `${CLAUDE_PLUGIN_ROOT}/templates/contract.yaml`. Fill `app_name`, `repo`, `base_branch`, and `tags`. In `tags`, `{{org_kebab}}` is the `<ORG>` folder of the contract path, `01Project/<ORG>/`, in kebab case by the rule of `PREFIX` in Phase 2 of `${CLAUDE_PLUGIN_ROOT}/skills/handover/references/create.md`: insert `-` before each uppercase letter except the first, lowercase the result, and collapse repeated `-`. The folder `BreakinCode` gives `breakin-code`, so the tag is `project/breakin-code/<app_name>`. Set `verified_commit` to the SHA from step 3, as a quoted string. Write `summary` in one or two sentences. Keep all eight keys under `sections:`. Give `team_docs`, `abilities`, `interfaces`, and `depends_on` a `sources` list of repo-relative globs. `consumers`, `gotchas`, `open_questions`, and `risk` have no `sources`. Leave `open_questions` empty, because it holds only what a later task finds. Copy `sections.risk` from the live contract into the draft unchanged, because its items come from the user and the gate, not from the code. For a new contract, leave `risk` empty. On a rebuild, also copy `ignore` from the live contract unchanged, so a live `ignore: []` stays `[]`. For a new contract, keep the `ignore` list of the template. Each item has `text`, one claim in at most 25 words, and `refs`, at least one `path:lines` ref at `verified_commit`. In a flow list, put a ref that holds a comma in double quotes, for example `refs: ["app/main.py:10,40-42"]`, or write `refs` as a block list. A `depends_on` item that names a mapped service has `app` and `mapped_commit`, the `verified_commit` of that service's contract. If the repository holds an OpenAPI document, set `openapi` to its path, and list in `interfaces` only what the document does not show. State only what is true now, in the present tense.
   For an existing project, also fill `diagrams` from the code at `origin/<base_branch>`:
   - `diagrams.flow`: the `parts` are the processes and modules of the service. The `callers` come from `consumers`. To find them, run `bash "$scripts/contract-consumers.sh" --mapping-from "<contract path>" <host>... <route prefix>...` with the hosts and route prefixes of the service. It searches `origin/HEAD` of each local clone. A `timeout:` line names a clone that it did not search in full: write it in the run log. The `dependencies` are network services, databases, queues, and storage. Each call is one edge, labeled with its route, topic, or protocol.
   - `diagrams.sequences`: add up to five, one for each key flow.
   - `diagrams.states`: add one state lifecycle for each record with a status field.
   - `diagrams.architecture`: add it only for code with clean, hexagonal, or layered layers. List the layers from outer to inner. Set `sibling: true` on a layer that sits beside the others instead of around them, for example workers that import every layer. The page draws it under the nested layers when side by side is wider than 1100 px.
   - Every entry that needs `refs` cites them at `verified_commit`.

   For a new project, keep `diagrams: {}`.
   A rebuild can start from the current contract. If the user undid the last contract task, it can start from the `contract.draft.yaml` of that task. Copy it. Fetch the clone of each repository that a cross-repo ref names, as step 5 says. The script does not fetch. It compares each cross-repo ref with `origin/HEAD` of the clone, which the fetch moves. Then run `bash "$scripts/contract-ref-shift.sh" "<repo>" "<draft>" "<verified_commit of the draft>" "<new verified_commit>" --mapping-from "<contract path>" --write "<draft>" --auto-same-lines`. If it exits non-zero, show its stderr text to the user in the reply, and write it as a `step` line in `run-log.md`. Then stop as "Stop before a non-undoable step" says, with the reason `ref shift failed: <first stderr line>`. `--write` puts the new ref of each `shift:` line in the draft, and `--auto-same-lines` shifts a ref whose cited lines keep the same text. Read again each ref it lists as `changed:`. Write the draft you started from in the run log. The reviewer still judges the whole draft.
7. Write `$task_dir/disagreements.md` with each disagreement from step 5, one line each: `- <doc path>: <what the doc says>. The code: <what the code does> (<ref>)`. If there is no disagreement, do not make the file. Deliver copies it into `report.md`.
8. Write each decision to `decisions.draft/<id>-<slug>.md` from `${CLAUDE_PLUGIN_ROOT}/templates/decision.md`. Fill `{{tasks_dir}}` from `$tasks_dir`. Get the first `<id>` from `bash "$scripts/contract-edit.sh" next-decision-id "<contract folder>/decisions"`. Number the other files after it, so a copy into `decisions/` never overwrites a decision. A decision file holds only a choice about the service that the task made. If there is no decision file, do not make `decisions.draft/`. For a new project, write one file, `<id>-baseline.md`, that records the baseline choices from the answers.
9. A vault doc marked `keep` in `## Vault docs` of the spec stays where it is. Deliver archives each doc marked `archive`.

## Learning tasks

- Input: find and prepare material for the user to read, watch, or study.
- Output: help the user make notes, a blog post, or a talk. Test what the user learned with quizzes, flashcards, or an "explain it back" exercise.

## Panes

If you open a herdr pane for this task, open it in your own workspace with `herdr pane split --current --direction right --no-focus`, and close it before Deliver.

## Finish

When the spec is met, write a `step` line that says so. Set `status` to `verifying`. Then read `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/verify.md` and follow it.
