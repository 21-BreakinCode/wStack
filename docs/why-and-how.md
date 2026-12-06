# Why and how

This file maps each part of wStack to the problem it solves. wStack is a harness: the code and the rules around an agent that let it run a long task without the user. Each part stops one way that a long-running agent fails. Each part also bets on a model weakness, so each part names the bet. When a model release removes the weakness, the part can go.

The failure list comes from two Anthropic articles: "Effective harnesses for long-running agents" and "Harness design for long-running application development". The user keeps notes on them in the vault, in `03Resource/Zettelkasten/Fleeting/LongRunningTasksHarnessImpl/`.

## How to keep this file true

This file shows the current design only. History goes to `CHANGELOG.md`, and decisions go to `docs/decisions.md`.

- If a change adds, removes, or changes a part below, update its row in the map and its section in the same commit.
- If a change removes a part, write which bet went stale and what showed it.
- Each section names its files. If you rename a file, change its name here too.

## The map

| Failure | What you see | wStack part |
|---|---|---|
| One-shot exhaustion | The agent builds too much at once, and the context runs out mid-change | Spec with scope, one task per branch |
| Early victory | A fresh agent sees progress and calls the task done | Verification plan, evidence lines, the plan lock, the JSON check list, the review gate |
| Messy handoff | The next session builds on a broken or unknown state | Task folder state, status router, orientation, pause and handover |
| Self-evaluation bias | The builder praises its own work | Reviewer agent in a fresh context, reviewer examples, plan review, UI rubric, evidence from the real product, the user's guided code review |
| Scope drift and patch loops | The target moves, and patches pile up | Approved spec, re-review after each edit, retry limit, reset to the last good commit, wrong-spec path |
| Unsafe autonomy | The agent runs a step that it cannot undo | Worktree, undo steps, undo rating, guard rules, scope setting (solo or team), risk judge |
| Stopping to ask | The agent stops for the user who is away | Work_mode away and here, away stop hook, away decisions table, morning queue |
| Stale code knowledge | The agent works from an old picture of the service | Service contract, contract reader, contract hook |
| Silent harness errors | A failed step hides, so nobody fixes the harness | Errors speak out loud, the error log |
| Stale harness | A part stays after the model outgrew it | Retro, one-part trials |
| Harness cost | A small task pays for the whole flow | Light path for small tasks |

The first five rows are the five failure modes of the articles. The last six are wStack's own.

## Spec and Confirmation

Problem: with a short prompt, an agent either builds too much in one pass or builds too little. A spec with wrong low-level detail also sends every later step the wrong way.

How: `/start-task` turns the idea into `spec.md` with eight sections: Goal, Scope, Moves and renames, Verification plan, Non-undoable steps, Deliver targets, Contract changes, and Decisions. The user approves it before any work starts: the Plannotator Inbox asks the question with the task page attached, so the answer comes from the laptop, herdr, or the phone, and a typed `approve` works too. Each code task gets its own git worktree and branch, so one task is one unit of work. The spec names what to deliver and how to prove it. It leaves the code design to Execute.

Files: `skills/start-task/SKILL.md`, `skills/start-task/references/confirmation.md`, `skills/start-task/references/inbox.md`, `templates/spec.md`, `scripts/new-task-folder.sh`, `scripts/launch-task.sh`, `scripts/base-moved.sh`, `scripts/inbox-post.sh`, `scripts/inbox-read.sh`.

Bet: the model under-scopes or over-scopes a short request, and it cannot tell "done" without a written target.

## Light path for small tasks

Problem: a task inside the model's solo boundary still pays for the spec page, the Inbox ask, and the reviewer.

How: after the spec is written, Confirmation counts the repository paths in `## Scope` and `## Moves and renames`. A task with 3 paths or fewer and no non-undoable step is `small`. The `--light` flag of `/wstack:start-task` makes it small too, and `--full` keeps it normal. `task-state.py size` writes the size to `state.json`. A `step` line in `run-log.md` logs the size and the count. The retro counts the failed small tasks from it. In work_mode here, a small task shows the spec in the chat, and the user types `approve`. It builds no spec page and posts no spec ask. In work_mode away, it keeps the spec page and the Inbox ask, so the user can answer from the phone. The away approval rule, the ship page, the ship ask, the evidence lines, and the gate stay. If no check touches code, the reviewer does not run. A task with no `state.json` takes the normal path.

Files: `skills/start-task/SKILL.md`, `skills/start-task/references/confirmation.md`, `skills/start-task/references/verify.md`, `scripts/new-task-folder.sh`, `scripts/task-state.py`.

Bet: on a small task, the full flow costs more than it saves, and a path count is a fair test of size.

## Task folder state

Problem: each session starts with no memory. Without state outside the context, the next session guesses.

How: every task has a folder in the vault. `task.md` holds the goal line. The `work/` folder holds `spec.md`, `run-log.md`, `review.md`, and `report.md`. The `status` field in the front matter of `spec.md` is the one source of the stage. `run-log.md` holds one timestamped line for each step, retry, and stop, and a `stopped_for_user` list for each stop. Scripts change front matter, so a model rewrite cannot damage it. A new task also holds `work/state.json`: the check list and the handoff block. Only `scripts/task-state.py` writes it, and it checks the file against `templates/state.schema.json` on each write. `new-task-folder.sh` creates it, and `launch-task.sh` sets `base_commit` in it. One session works one task: `launch-task.sh` refuses (exit 8) when the launching session is in `session_ids` of another open task, so two tasks never share a transcript. One task has one live session: it refuses (exit 9) while another session of the task changed its transcript in the last 15 minutes. A code task branches from `origin/<base_branch>` of the contract, else `origin/HEAD`, and gets `poetry install` when it has `poetry.lock`. Deliver runs `base-moved.sh`, which warns when the base moved since `base_commit`.

Files: `templates/run-log.md`, `templates/review.md`, `templates/report.md`, `templates/state.schema.json`, `scripts/task-state.py`, `scripts/frontmatter-set.sh`, `scripts/lib/frontmatter.sh`, `scripts/lib/task-dir.sh`.

Bet: the model loses detail across a context reset or a compaction, and it edits free text more freely than fixed fields.

## Status router, orientation, pause, and handover

Problem: a resumed session builds on top of a state that it does not know, or on top of a broken result.

How: `/start-task --task <id>` reads `status` and jumps to its stage. With no arguments, it lists the open tasks. When Execute starts and the run log already has Execute lines, the agent orients first. With `work/state.json`, it reads the whole `handoff` block, the whole run log, `git log --oneline <base_commit>..HEAD`, and `git status --short`. Then it runs the check named by `handoff.smoke_check` as a smoke test. On a pass, `task-state.py good` sets `last_good_commit`. On a fail, it fixes the broken baseline before new work. Confirmation sets `smoke_check` after the plan lock: the fastest check that runs as a local command. `task-state.py handoff` rewrites the block at each step end, each stop, and each pause, with the stage and one sentence for the next step. An old task with no `state.json` orients as before: the last 20 run-log lines, `git log --oneline -20`, and the fastest check that the model picks. `/pause-work` stops every agent and shell and writes a job that any session can continue: `job.md` for people, and `job.json` with the same handoff block plus the stopped agents and shells. `task-state.py job` writes it. `/start-task --continue` checks `job.json` with `task-state.py check` first and stops on a broken file with the field name. With no `job.json`, it reads `job.md`. `/handover` writes a handover note for a topic.

Files: `skills/start-task/references/execute.md` (Start, Log), `skills/start-task/SKILL.md` (Stop items), `skills/start-task/references/confirmation.md` (smoke check), `skills/start-task/references/continue.md`, `skills/pause-work/SKILL.md`, `skills/handover/SKILL.md`, `scripts/task-state.py`, `scripts/list-open-tasks.sh`, `scripts/list-pause-notes.sh`.

Bet: the model does not check the state before it works, and it does not notice that an earlier session left the work broken.

## Verification plan, evidence, and the review gate

Problem: an agent calls a task done after a partial check. A later agent can also weaken the target, for example with a new skip, and then pass it.

How: the spec lists each check with its pass rule and its evidence. Verify runs each check, and `capture-evidence` saves a file for each one under `## Evidence` in `review.md`. Browser checks use real page captures, not only command output. `preflight.sh plan --spec` reads the tools from the words of the verification plan, so a plan with no terminal recording never asks for `vhs`. `diagram-preview.sh` screenshots a diagram behind a local server, because `playwright-cli` blocks `file://`. `probe-page.sh` replaces the hand probe of a page: raw backticks, a dark-theme break, and overflow at 1366 and 375 px. `find-test-skips.sh` fails a test run that skips a case the spec does not allow. The tests hold no wall-clock or real-clock assert and make no CDN request, so a busy machine or a slow network cannot fail them. If `~/.ssh` holds a symbolic link, `tests/run-evals.sh` prints a `SKIP` line that an `- allowed skip:` spec line can match, because the eval sandbox cannot start then. At approval, `review-check.sh lock` writes `plan_sha`, the hash of the verification plan, into `spec.md`. `review-check.sh gate` checks six things: every evidence line is a pass, the plan has no more checks than evidence lines, no blocking finding is open, undo steps exist, the task page exists, and the plan still matches `plan_sha`. Only the gate sets `result: pass`.

The JSON check list: each new task has `work/state.json`, and only `scripts/task-state.py` writes it. Every write checks the whole file against `templates/state.schema.json` first and after, so a hand edit fails out loud. At approval, `review-check.sh lock` also runs `task-state.py checks-from-plan`, which gives each plan check an id (`c1`, `c2`, and so on) in `checks[]`. Each evidence line carries its id as `[check:<id>]`. `task-state.py pass` marks a check as passed only when its evidence file exists. Verify runs `task-state.py reset-passes` at the start of each run. When `state.json` exists, the gate needs `passes: true` and a tagged evidence line for each id, and it names each id that fails. So one evidence line can no longer hide a missing check. An old task with no `state.json` keeps the count check only.

The task page shows the run log as a Timeline and the queued steps as a Queue, so the user can check an away run in the morning.

Files: `skills/start-task/references/verify.md`, `skills/capture-evidence/SKILL.md`, `scripts/review-check.sh`, `scripts/task-state.py`, `templates/state.schema.json`, `scripts/find-test-skips.sh`, `scripts/find-stale-refs.sh`, `scripts/build-task-page.sh`, `scripts/preflight.sh`, `scripts/diagram-preview.sh`, `scripts/probe-page.sh`, `scripts/lib/browser_page.sh`.

Bet: the model calls work done too early, and it lowers the bar when the bar is text that it can edit. It also edits JSON less freely than Markdown, and a script check catches the edits it still makes.

## Reviewer in a fresh context

Problem: the agent that built the work praises it.

How: Verify sends the change to the `reviewer` agent. The agent did not write the work, and it starts with a fresh context. It reads the spec, the diff, and the evidence. It writes findings with a kind, and the kind sets whether the finding blocks: spec mismatch, correctness, security, contract mismatch, and UI rubric block. `review-check.sh counts` recounts the findings from their headings, so a wrong count cannot pass the gate. Before the merge, the same agent audits the pull request head in audit mode. Before each review, it reads up to 5 past misses from the private file `~/.wstack/reviewer-examples.md`. Each one is a finding that a later review, an audit, or the user caught after a pass. `/run-retro` collects them as `missed finding` proposals. The file stays out of the repository, because the repository is public and a real finding can name a private service.

Right before the ship ask of a code task, `inbox-guide.sh` sends the branch diff to the task thread of the Plannotator Inbox as a guided review, so the user also reads the diff and comments on its lines. The Plannotator pages use the theme `wstack-night-shift`, so they look like the task page.

Files: `agents/reviewer.md`, `skills/start-task/references/audit.md`, `~/.wstack/reviewer-examples.md` (private), `scripts/inbox-guide.sh`, `scripts/plannotator-theme.sh`, `themes/plannotator-night-shift.json`.

Bet: a model is a lenient judge of its own work, and a separate skeptic is easier to tune than a self-critic.

## Plan review and the UI rubric

Problem: a weak check passes bad work, and a reviewer grades UI work too kindly.

How: before the approval ask, Confirmation sends the Goal and the verification plan to the `reviewer` agent in plan mode. It returns the weak checks: a check that cannot fail, a Goal sentence with no check, and a check with no evidence file. Confirmation writes them to `plan-review.md` with a `weak_checks` count, once for each spec version. The task page shows them under the plan, and the light path shows them in the chat. The user still approves. In work_mode away, a weak check blocks the away approval, so the spec ask goes to the user. A plan line can name `rubric: ui`. Then the reviewer scores design, originality, craft, and function from 1 to 5 from the page captures. A score below 3 is a blocking finding of kind `ui-rubric`, and `review-check.sh` knows the kind. A `design` finding stays non-blocking.

Files: `agents/reviewer.md`, `skills/start-task/references/confirmation.md`, `skills/capture-evidence/SKILL.md`, `scripts/build-task-page.sh`, `scripts/review-check.sh`.

Bet: the model writes checks that its own work passes, and it grades taste leniently without a fixed scale.

## Re-review, retry limit, and the wrong-spec path

Problem: the target moves during the work, and the agent patches on top of patches.

How: any edit after a review needs a new review of that edit. Execute and Verify share one retry counter, `retries` in `run-log.md`. `retry-count.sh` writes each `retry` line with a finding key: the failed check name, or the finding kind and its `Where:` line. The task stops for the user only when one key reaches the retry limit (3 by default), so new findings never stop it and one finding that keeps coming back does. When the plan contradicts the goal, Verify sends the spec back to Confirmation for a new approval instead of a new patch. After the second failed try, the agent throws the patches away: `git reset --hard <last_good_commit>` on the task branch, then a new approach named in the run log. Verify step 1 and the orientation smoke check set `last_good_commit` with `task-state.py good`, which refuses a branch that is not `task_branch`. A `step` line keeps the old `HEAD`, so `git reset --hard <old HEAD>` undoes the reset. `task-state.py reset-passes` runs after it. The counter stays. With no `last_good_commit` or no `state.json`, the old path runs. No guard rule names a reset, so the guard and the risk judge never see it (`tests/test_guard_reset.sh`).

Files: `skills/start-task/references/verify.md` ("An edit after the last review", "Count the try", "Reset to the last good commit", "A check fails"), `skills/start-task/references/execute.md` ("Retry"), `scripts/retry-count.sh`, `scripts/task-state.py` (`good`, `reset-passes`).

Bet: without a fixed target and a stop rule, the model loops on surface fixes.

## Undo, guard, and risk judge

Problem: an agent that runs alone can do a step that it cannot take back. Examples are a merge, a force push, a delete, and a deploy.

How: the work happens in a worktree on a task branch, so the default branch stays clean. Verify writes the undo steps under `## Decisions` and proves that they work. The spec gets an undo rating from the risk map in the service contract, and Verify rates the changed files again. The guard runs its rules first. The rules that match a script or file name read command words only (`scripts/lib/quiet_check.py --command-words`), so a commit message, a heredoc, or `printf` and `sed` text that names a script no longer asks. The `scope` setting of the repository decides a risky step: `solo` runs it and records it, and `team` queues it in work_mode away and asks in work_mode here. An `allow_risk_move` entry in `wStack.yaml` (a move, an undo command, and a reason) lets one team step in work_mode here run without the ask. A grant, from `scope: solo` or from an entry, applies only to a plain command that provably runs in the session repository. A command with `cd`, `git -C`, another folder, or a push to anything but a named remote of the repository does not get it. The `risk-judge` agent rates only an away step that no rule places, and it returns proceed, hold, or stop. Hold and stop wait for the user. The judge records its judgment with `risk-record.sh --command`, so it writes no file outside the worktree, and the guard looks it up. The match drops only an fd copy such as `2>&1` and a redirect to `/dev/null`, so a step that adds `2>&1` still finds its judgment, and a step that adds `> file` needs a new one. In work_mode here the guard asks the user for such a step.

The queue does not need a task. A session can still start ticket work without a task and hold its outward steps only in chat. To stop that, `scripts/ticket-nudge.sh` runs on each prompt in a repository with a service contract and no open task. A prompt with a ticket key or a work word gets a hint. It names the work_mode and the scope setting, and says that the user starts a task with `/wstack:start-task`.

Files: `scripts/guard.sh`, `scripts/lib/quiet_check.py`, `scripts/risk_rate.py`, `scripts/risk-record.sh`, `scripts/ticket-nudge.sh`, `agents/risk-judge.md`, `skills/mode/SKILL.md`, `hooks/hooks.json`.

Known limit: the guard watches Bash commands. The guard does not see a post through an MCP tool, such as a Slack or Jira message. So the morning queue does not hold it. See `docs/roadmap.md`.

Known limit: the guard reads the remote name, not where it points. A `solo` repository that pushes to a remote named like `upstream`, which points to a team repository, still gets the scope `solo` grant.

Bet: the model does not judge the reach of a command well, and a mistake outside the worktree is costly.

## Away and here (work_mode)

Problem: a long task stops for a question while the user is away, and no one answers it. A task that answers alone can also post a step that other people see, while they sleep.

How: each repository has a work_mode, away or here. The `away_window` of `wStack.yaml` (default `22:00-08:00`) sets the work_mode, and `/wstack:mode away|here|auto` flips it until the next window edge. In work_mode away, the guard denies `AskUserQuestion`, and the Stop hook blocks a reply that ends with a question while the task runs. The agent picks the option that the spec and the code favor, or the one that is local and easy to undo, and it writes each pick as a row in `away-decisions.md`. The task page shows the rows sorted by impact, the run log as a Timeline, and the held steps as a Queue. In a team repository, every step that others see waits in the morning queue until the user ships it from the Inbox. The band shows `away · until 08:00 · solo · queue N`. The spec approval and a guard ask still stop for the user. With scope `team`, a step it cannot undo waits in the queue. With scope `solo`, it runs and the report marks it "no undo".

Rename (0.29.0): the band read `night (flipped) · until 22:00` in the afternoon, and `audience` read as "push or not". The names are now `work_mode` (`away` or `here`), `away_window`, and `scope` (`solo` or `team`). `scripts/lib/settings.sh` reads the new keys first, then the old keys `night` and `audience` (value `me`). `status` prints a `note:` line for each old key or value. The old words `night` and `day` of `/wstack:mode` work with a warning. The band reads both the old and the new `status` lines. The guard reads both word sets and keeps every rule as it was. Readers accept the old `night-decisions.md`. These old names go away after one release.

Files: `skills/start-task/references/decisions.md`, `scripts/sleep_stop.py`, `scripts/wstack-mode.sh`, `scripts/lib/settings.sh`, `hooks/register.tsx`, `skills/mode/SKILL.md`, `skills/deliver-task/SKILL.md`, `scripts/build-task-page.sh`.

Bet: the model stops to ask when it can decide, a decision log is enough for the user to check the picks later, and a queue the user ships by hand is enough to keep the team from seeing an away step.

## Service contract

Problem: a fresh agent reads a large service with no map, or with an old map.

How: each service has a contract file in the vault. It lists the abilities, interfaces, dependencies, consumers, gotchas, and risk paths, each with a code ref at a verified commit. The contract gate in Confirmation checks that the contract is fresh, and the `contract-reader` agent writes a brief for the task. The contract hook warns after a pull, merge, or switch that makes the contract stale. On a rebuild, `contract-ref-shift.sh --write` moves each ref whose file did not change. With `--auto-same-lines`, it also moves a ref whose cited lines did not change. The agent moves no ref by hand. The script uses the grandparent of the repository folder as a workspace root, so it finds a clone at `<root>/<owner>/<repo>`. In Verify, one call of `contract-verify-draft.sh` writes `docs-archive.txt`, runs the checks, and writes their `## Evidence` lines with the check id, so the agent copies no line by hand. Deliver reuses that `docs-archive.txt`, so the rehearsal and the real write archive the same docs. The template seeds `ignore` with tool config files, `contract-check.sh` never counts a tracked symlink as unclaimed, and a rebuild keeps the live `ignore` list, so the coverage check fails only on real code. Two more checks catch claims that a ref only seems to show: each number in an item text must be in its cited lines, and each flow edge must cite a ref in the folder of a part at one end. `contract-consumers.sh` finds the consumers in the local clones, with a time limit per clone, so a missed caller is not left to memory.

Files: `skills/align-contract/SKILL.md`, `agents/contract-reader.md`, `agents/contract-historian.md`, `scripts/contract-check.sh`, `scripts/contract-hook.sh`, `scripts/contract-ref-shift.sh`, `scripts/contract-verify-draft.sh`, `scripts/contract-consumers.sh`, `templates/contract.yaml`.

Bet: the model cannot learn a service fast from the code alone, and an unchecked map drifts from the code.

## Errors speak out loud

Problem: a harness step that fails in silence hides the next thing to fix.

How: a script that finds a problem exits non-zero and names the fix. A hook that must not block the session writes to `~/.wstack/errors.log`, and the band shows the count. `tests/test_error_sites.sh` fails on each error sink that has no reason comment. `docs/runbook-errors.md` turns an error into a GitHub issue.

Files: `CLAUDE.md`, `scripts/lib/error_log.sh`, `tests/test_error_sites.sh`, `docs/runbook-errors.md`.

Bet: a skipped error is the same as a missing harness part, because no one sees it.

## Retro

Problem: a harness part stays after the model outgrew it, and a missing part stays missing.

How: `/run-retro` sends the finished task folders to the `retro-analyst` agent. Inside a repository, it reads only the tasks of that project. It returns proposals with evidence from the run logs, the reviews, and the retro notes. Each proposal names a target: `project`, `facts`, or `wstack`. A `missed finding` proposal goes to the reviewer examples, and a `trial result` proposal judges a one-part trial. Each proposal also has a `Delete first` line that asks whether the step can go away. That line is the stale-part test of the research, applied to every finding. `retro-check.py` fails a proposal whose `Delete first` line does not start with yes or no, or whose evidence names no known task or session. Inside a repository, `collect-sessions.py` also gives the analyst one short card per Claude session that ran outside wStack tasks. `retro-coverage.py` writes the `Not checked:` line with counts, so an empty retro never reads as nothing to find. Token counts and transcript stats cover only the task window (run-log `started_at` to its last line), so work before or after the task in the same session does not inflate them. The user picks which proposals to apply.

Files: `skills/run-retro/SKILL.md`, `agents/retro-analyst.md`, `templates/retro-note.md`, `scripts/collect-sessions.py`, `scripts/retro-check.py`, `scripts/retro-coverage.py`.

Bet: the harness cannot judge itself, so each part needs evidence from real runs to stay.

## Bets to test again

Each bet above can go stale at a model release. Test one part at a time: turn it off for a few tasks, and compare the reviews and retries. Removing many parts at once hides which part carried the load.

A part with an id can be turned off for a trial. `trial_off: <id>` in the project settings turns off one part, and `trial_tasks: <n>` sets how many tasks the trial runs. Only `/wstack:mode set` writes them, and it refuses a second part. Each part checks the setting through `part_on <id>` in `scripts/lib/settings.sh`. The `trial_off:` line of the mode `status` shows its answer, and the skills read that line. Each task that starts with a trial writes the `step` line `trial_off: <id> (trial_tasks <n>)` in `run-log.md`. The retro compares the retries and findings of those tasks with the tasks before. After `<n>` trial tasks, it proposes to keep or remove the part. The user ends the trial with `set trial_off none`. A part with no id has no trial switch yet.

| Id | Part | Remove it when |
|---|---|---|
| `orientation-smoke` | Orientation smoke test | Resumed tasks show no broken baseline over many runs |
| - | Plan lock | No task ever changes its plan after approval |
| - | Evidence count | No task ever reaches the gate with a check that has no evidence line |
| - | JSON check list | No task ever reaches the gate with a check id that has no pass or no tagged line |
| `reviewer` | Reviewer agent | Reviews of solo runs find no blocking issue that the builder missed |
| - | Reviewer examples | Reviews with the examples miss as much as reviews without them, over many tasks |
| - | Plan review | Plan reviews find no weak check over many specs |
| - | UI rubric | Over many tasks, UI work scores 3 or more, and the user asks for no design fix after the ship |
| - | Retry limit | Tasks never reach the limit |
| - | Stop hook for work_mode away | The model never ends a running task with a question |
| - | Morning queue | Team repositories see no harm from an away step that ran, over many nights |
| - | Narrow grant (plain command only) | No run shows a grant used by a command that left the session repository |

## Open gaps

The gaps that no part covers yet are in `docs/roadmap.md`, ranked, each with the failure it stops.
