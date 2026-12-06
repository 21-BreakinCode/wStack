# wStack

wStack is a Claude Code plugin. It runs one fixed pipeline for development and editing work. AI agents do the work. You start a task, approve the spec, and approve each step that you cannot undo.

## The pipeline

Type `/wstack:start-task <rough idea>`. The task goes through these steps:

1. Confirmation: an agent turns your idea into a spec. You approve it in the Plannotator Inbox or by typing `approve`.
2. Execute: an agent does the work and logs each step in `run-log.md`. It stops before a step that you cannot undo.
3. Verify: an agent tests the work against the spec and records evidence. A reviewer agent then reviews the result.
4. Ship: the task asks "Ship this task?". Pick Deliver, Fix first, or Hold.
5. Deliver: the agent sends the result to the targets of the spec. A code task opens a pull request.
6. Audit: `/wstack:start-task --task <task_id>` reads the pull request again. It asks before it pushes, replies, or merges.

A failed check sends the task back to Execute, up to `retry_limit` times. A wrong spec sends it back to Confirmation.

A small task plans 3 paths or fewer and has no step that you cannot undo. In work_mode here, it takes the light path: the spec shows in the chat, and you type `approve`. `--light` and `--full` set the size yourself.

![The wStack pipeline with its fail loops](docs/diagrams/pipeline.svg)

The task runs in the session where you type it. A `code` task gets a git worktree, and the session enters it. To run tasks in parallel, start another Claude session. If the repository has no `wStack.yaml`, start-task aligns it first.

![The task launch sequence](docs/diagrams/launcher.svg)

## Commands

| Command | What it does |
|---|---|
| `/wstack:align-contract [<repo-path> ...]` | Set up a repository: org file, service mapping row, `./handover` link, local git exclude, and `wStack.yaml`. Safe to run again. If the contract is missing, it asks whether to launch a contract task. If the contract exists, it redraws stale deep dives and opens the contract page. `--check` reports every mapped repository and changes nothing. |
| `/wstack:contract [<service>] [--note]` | Open the page of a service contract, or its vault note with `--note`. `/wstack:contract [<service>] draw [<what>]` draws a deep dive. When you ask to see or draw a contract, Claude also runs it. |
| `/wstack:start-task [--light \| --full] <idea>` | Start a task. `--light` asks for the light path of a small task, and `--full` forces the normal path. `--task <task_id>` runs a task, and audits an `in-review` task. No arguments resumes an open task, or else a paused job. `--continue [<path>]` continues from a pause job or note. For a task, it prints `cd "<workspace_cwd>" && claude "/wstack:start-task --task <task_id>"`. |
| `/wstack:pause-work` | Write a job that any agent can continue, then stop the agents and shells of the session. Run it before you close the computer. |
| `/wstack:stack` | Build a local Docker stack of the service and its contract neighbors, then run the cross-service scenarios. `--down` stops it. `--forget` removes its state. |
| `/wstack:handover [<topic>]` | With a topic, write a handover document under `./handover/`. With none, wrap up all active handovers in the vault. |
| `/wstack:run-retro [list \| all]` | Find the patterns of the user in the finished tasks that no retro read yet. Each proposal becomes a project script or note, a contract fact, or a wStack change. Run it inside a project repository for that project and a drift check of the service contract of that repository. `list` shows the unread tasks per repository. `all` reads every project. For a project, it also reads the Claude sessions of the repository that ran outside wStack tasks. The retro file names what it did not check, with counts. |
| `/wstack:mode [status \| away \| here \| auto \| set <key> <value> \| allow add \| allow remove \| report]` | Show or change the work_mode (away or here), the scope (solo or team), the one-part trial, and the allowed risky steps. `away` and `here` flip the work_mode until the next edge of the away window, and `auto` removes the flip. `set` takes `scope`, `away_window`, `trial_off`, or `trial_tasks`. |

The agent uses three helper skills: `build-task-page`, `capture-evidence`, and `deliver-task`. Each skill file in `skills/` has the full arguments.

## Service contract

A service contract is one YAML file per mapped service, in the vault next to the handover files. It states what the service does now. The top keys are `app_name`, `repo`, `base_branch`, `verified_commit`, `verified_at`, `pending`, `ignore`, `tags`, `summary`, `sections`, and `planned`. `team_docs`, `abilities`, `interfaces`, and `depends_on` list their `sources` globs.

The optional section `risk` is the risk map. Each item names the paths where a change is hard to undo. It has `paths`, a `level` of `low`, `medium`, or `high`, and an `undo` line. The contract reader proposes new items in the gate patch, and you approve them with the spec. Confirmation rates each task from the paths that it plans to change, and writes `Undo rating:` under `## Scope`. After the work, wStack rates the changed files again. If the rating rose, the task stops for you. Four facts let wStack approve a spec itself in work_mode away: the rating is `low`, no step is non-undoable, the contract does not change, and no deliver target pushes or opens a pull request.

A `code` or `ops` task runs the contract gate in Confirmation. The gate finds the stale sections and patches them after you approve the spec. Each write keeps an undo copy. The drift check of the retro writes `<retro>.contract-before.yaml` in the Retros folder. `docs/spec.md` describes the gate, the views, and the scripts.

## Task pages and answers

Each task has one page, `~/.wstack/pages/<task_id>/task.html`, in the Night Shift theme. If answer-me-with-html has the theme file `themes/cr-nightshift.json`, every page uses that file. Else it uses the bundled copy. wStack asks every question in the [Plannotator Inbox](https://github.com/backnotprop/plannotator) (Apache-2.0 or MIT), with the page attached. You answer with one click on the laptop, in herdr, or on the phone. With the plannotator Claude Code plugin, the answer comes back to the session as its next turn. Without it, type `inbox`, and wStack reads the answer. A typed answer such as `approve` always works.

Install plannotator, then turn its Inbox on once:

```
curl -fsSL https://plannotator.ai/install.sh | bash
claude plugin marketplace add backnotprop/plannotator
claude plugin install plannotator@plannotator
plannotator inbox
```

The plannotator plugin is optional: it only brings the answer back by itself. To open the Inbox on your phone, run `plannotator inbox --tailscale`, or turn on "Over your tailnet" in its Settings. Only your own Tailscale account can open it. If plannotator is missing, each ask names the install command, and the task goes on with typed answers.

To open the Inbox on the phone without Tailscale, use Cloudflare Access with your own domain. `docs/runbook-inbox-remote.md` lists what you set up and the one command.

To give the Plannotator pages the Night Shift colors, run `scripts/plannotator-theme.sh install` from the plugin folder once. `preflight.sh base` prints this command with the full path until the theme is in use. Before the ship ask of a code task, wStack also sends the branch diff to the task thread as a guided code review. You comment on diff lines, and the comments come back with your answer.

## Install

wStack needs no other plugin. Its pages need Node.js 20 or later. The GitHub repository 21-BreakinCode/wStack is public.

```
claude plugin marketplace add 21-BreakinCode/wStack
claude plugin install wstack@wstack
```

wStack renders its pages with its own renderer in `scripts/page/`. The renderer is inspired by [answer-me-with-html](https://github.com/QingYunA/answer-me-with-html), and its code comes from answer-me-with-html 0.6.4 under the MIT license.

`/wstack:start-task` checks the base tools first. Run `bash scripts/preflight.sh base` to run the same check. It only reports, and it names the install command of each missing tool:

```
xcode-select --install
brew upgrade gh
mise use -g node@26
brew install jq
brew install yq
claude update
npm i -g @playwright/cli@0.1.24
```

`yq` must be mikefarah `yq` 4.30.8 or later.

## Configuration

When you install wStack, Claude Code asks for these values.

| Key | Default | Meaning |
|---|---|---|
| `vault_path` | none, required | Absolute path of your Obsidian vault. |
| `tasks_dir` | `Workflow/Tasks` | Task folder root, relative to `vault_path`. |
| `retry_limit` | `3` | Maximum fix-and-verify loops before the task waits for you. |
| `local_evidence_only_repos` | empty list | Repositories (`owner/repo`) whose evidence never goes on a pull request. |
| `pr_media_max_mb` | `10` | Size limit in MB for each pull request attachment. |

Evidence stays on your Mac in `/tmp/wstack-evidence/<task_id>/`. The ship ask attaches it to the Plannotator Inbox message, and the Inbox keeps a copy.

Each repository has a `wStack.yaml` with the keys `away_window` (the hours of work_mode away), `scope` (`solo` or `team`), `allow_risk_move`, `trial_off`, and `trial_tasks`. `trial_off: orientation-smoke` or `trial_off: reviewer` turns one wStack part off for `trial_tasks` tasks (default 5), and the retro then proposes to keep or remove the part. `none` ends the trial. A band above the prompt shows the work_mode and the scope, for example `away · until 08:00 · solo · queue 2`. Press the work_mode to switch it. In work_mode away, wStack decides each question itself and logs the decision in `away-decisions.md`. In a team repository in work_mode away, every step that others see waits in the morning queue. Deliver ships it after the user picks Ship in the Inbox ask. In work_mode here, wStack asks. In a team repository, three steps ask: a step that cannot be undone, a push to the default branch, and a pull request merge. An `allow_risk_move` entry lifts the ask for its step. The guard queues these steps in every session, with or without a task. In a task session, hooks also stop Claude from asking you in work_mode away. A repository can have a service contract and no open task. There, a prompt that names a ticket or a deploy tells Claude the work_mode. It also tells Claude that you start a task with `/wstack:start-task`. The band also shows `GUARD OFF` and the count of queued steps while each one applies. If a hook logged an error in `~/.wstack/errors.log`, it shows `errors: <n>` in red. `docs/runbook-errors.md` says how to report each error as a GitHub issue. The work_mode away and here and the kill switch `~/.wstack/guard-off` are in section 14.1 of `docs/spec.md`.

## Diagrams

The diagrams in `docs/diagrams/` are Excalidraw scenes. To render a scene to SVG, run:

```
bash scripts/render-excalidraw.sh docs/diagrams/pipeline.excalidraw docs/diagrams/pipeline.svg
```

The script needs `playwright-cli` and network access to the jsDelivr CDN.

## Tests

Run `bash tests/run-all.sh` before a merge to main.

## More

- `docs/spec.md` is the spec.
- `docs/decisions.md` holds decisions and spike results.
- `CHANGELOG.md` lists the changes of each version.
