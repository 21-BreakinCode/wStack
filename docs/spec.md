# wStack: build specification

Version: 1.0 (2026-11-18)
Status: ready to build
Source: the confirmed decisions in `claude/2027-workflow-review.md` (Life Manager project). If this spec and that log disagree, this spec wins.

> Changes after version 1.0 live in the design docs under `docs/superpowers/`. Git ignores that folder, so it exists only on the maintainer's computer. If a design there and this spec disagree, the design wins.

## 0. How to read this spec

- This spec is for the agent that builds wStack. It is also the reference for the user.
- Rules marked **(confirmed)** come from the user. Do not change them without asking the user.
- Rules marked **ASSUME** are defaults that the spec author chose to fill a gap. If you find a better way, you can change an ASSUME rule. Write the change in `docs/decisions.md`.
- Section 17 lists facts that nobody tested. Before you build a part that depends on one of them, test that fact.
- Section 16 gives the build order and the done check for each part.

## 1. Goal

wStack is a Claude Code plugin. It runs one fixed pipeline for most of the user's development and editing work. AI agents do the work. The user starts a task, confirms the spec, and approves the steps that cannot be undone. Agents do the rest, often while the user sleeps.

```
/wstack:start-task ─► Confirmation ─► Execute ─► Verify ─► Ship ask ─► Deliver
                          ▲              ▲          │
                          │              └─ fail ───┤  (fix, max 3 tries)
                          └──── spec wrong ─────────┘

/wstack:run-retro (per project) ─► reads unread task folders ─► scripts, facts, wStack fixes
```

### 1.1 In scope (version 1)

- One entry command: `/wstack:start-task` **(confirmed)**.
- The six pipeline steps: Trigger point, Confirmation, Execute, Verify, Ship, Deliver **(confirmed)**. Ship is the ship ask between Verify and Deliver, and every task stops there.
- The task folder in the Obsidian vault **(confirmed)**.
- A reviewer agent and one task page, `task.html` **(confirmed)**.
- Evidence capture, compression, and pull request attachments **(confirmed)**.
- The weekly `/wstack:run-retro` command **(confirmed)**.
- The handover steps, moved from obsidian-kit 2.3.1. Since 0.22.0 they live in `/wstack:align-contract` and `/wstack:handover`.

### 1.2 Out of scope (version 1)

- Schedule triggers and event triggers (time of day, new Jira ticket, new email, new file). The user starts every task by hand **(confirmed)**.
- Any task that runs without the user's Mac.

## 2. Terms

| Term | Meaning |
|---|---|
| Task | One unit of work that goes through the pipeline once. One `/wstack:start-task` call starts one task. |
| Work type | The kind of task: code, ops, thinking, blog, video, or contract. Section 9 defines them. |
| Spec | The approved description of a task: what to do, and how the result will be checked. Stored in `spec.md`. |
| Task root | The vault folder of one task, `<tasks_dir>/<YYYY-MM-DD>-<slug>/`. It holds `task.md` and `work/`. Section 6 defines it. |
| Task folder | The `work/` folder of a task. It holds every task file except `task.md`. The skills call it `$task_dir`. |
| Slug | A short kebab-case name for a task, for example `fix-login-timeout`. |
| Undoable step | A step that the agent can reverse fully, before anyone else is affected. Example: open a pull request. |
| Non-undoable step | A step that the agent cannot reverse, or that other people can see before a reverse. Examples: merge, deploy, publish, upload, send a message, delete a file. |
| Worker agent | The Claude Code session that runs the task. |
| Reviewer agent | A separate subagent with a fresh context. It did not write the work. It checks the work in Verify. |
| Evidence | Proof that a check passed or failed: API logs, screenshots, videos, terminal recordings. |
| Task page | The one HTML page of a task, `task.html`, with the sections Design, Develop details, Review points, and Decisions. Section 10 defines it. |
| Guided diff | Code changes grouped by purpose. Each group has a one-line reason. |
| Contract | One YAML file in the vault for each mapped service (`<app_name>.contract.yaml`). A script renders a vault note and an HTML page from it. It states what the service does now: abilities, interfaces, dependencies, consumers, and gotchas. The optional `risk` section maps the paths that are hard to undo, and `scripts/risk_rate.py` rates a task from it. It describes `origin/<base_branch>`. |
| Drift | The contract no longer matches the code. The check finds it by comparing `verified_commit` with `origin/<base_branch>`. |
| Base branch | The branch that the contract describes, for example `main`. The contract frontmatter holds it as `base_branch`. |

## 3. Runtime environment (confirmed)

- All agents run as Claude Code sessions in the terminal on the user's Mac.
- The phone connects to a running session through Claude Code Remote Control.
- The Claude desktop app is not needed.
- The Mac must stay awake while a task runs. If the Mac sleeps, the session stops.
- Obsidian must stay open on the Mac, so that Obsidian Sync pulls notes that the user edits on the phone. (Not verified. See section 17.)
- Log in to Claude Code with the Claude subscription, not with an API key. Remote Control does not support API keys.
- Start sessions with `claude remote-control` or `claude --remote-control`. Or set "Enable Remote Control for all sessions" in `/config`. One remote session per Claude Code instance.
- A closed terminal or a long network outage ends the session. The failure path in section 7.6 covers this.

### 3.1 Prerequisites

| Tool | Version | Purpose |
|---|---|---|
| Claude Code | v2.1.51 or later | runs all agents. Remote Control is optional. |
| gh (GitHub CLI) | v2.99.0 or later | pull requests, `--attach` for evidence |
| Node.js | 20 or later | the page renderer `scripts/page/page.mjs` |
| ffmpeg | any recent version with libx265 and libx264 | video compression |
| cwebp or ffmpeg | any recent version | WebP screenshots |
| Playwright | any recent version | browser screenshots and videos |
| asciinema or VHS | any recent version | terminal recordings |

## 4. Plugin layout

Plugin facts from the Claude Code plugin reference:

- `name` is the only required manifest field. Use kebab-case. Every component is namespaced under it.
- `displayName` is the name shown in the UI. It can have any casing.
- Put the manifest at `.claude-plugin/plugin.json`. Put every other file at the plugin root.
- Prefer `skills/` over `commands/` for new plugins.
- `${CLAUDE_PLUGIN_ROOT}` is the plugin's install path. Each plugin update changes this path. Do not write state there.

The contract scripts need `yq` version 4.30.8 or later from mikefarah (`brew install yq`). `scripts/preflight.sh` checks for it.

So the plugin `name` is `wstack` and the `displayName` is `wStack`. The commands appear as `/wstack:start-task` and `/wstack:run-retro`.

```
wstack/
├── .claude-plugin/
│   └── plugin.json
├── skills/
│   ├── start-task/                user command: /wstack:start-task (launch, --task, --continue, resume)
│   │   └── references/            confirmation, execute, verify, decisions, continue, audit
│   ├── align-contract/            user command: /wstack:align-contract (org, service row, settings, contract)
│   │   └── references/org.md      org file scaffold
│   ├── contract/                  command: /wstack:contract [<service>] [draw] (model can run it too)
│   │   └── references/draw.md     draw steps of a deep dive
│   ├── stack/                     user command: /wstack:stack (build if not up, then run)
│   │   └── references/            build, run, slice
│   ├── handover/                  user command: /wstack:handover [<topic>] (create, or daily wrap-up)
│   │   └── references/            create, wrap-up
│   ├── mode/                      user command: /wstack:mode
│   ├── run-retro/SKILL.md         user command: /wstack:run-retro
│   ├── pause-work/SKILL.md        user command: /wstack:pause-work
│   ├── build-task-page/SKILL.md   helper: build task.html
│   ├── capture-evidence/SKILL.md  helper: capture, compress, upload evidence
│   └── deliver-task/SKILL.md      helper: deliver rules and approval gate
├── agents/
│   ├── reviewer.md                reviewer agent (fresh context)
│   ├── retro-analyst.md           reads task folders for /wstack:run-retro
│   ├── contract-reader.md         reads a service contract, returns a brief and a patch
│   └── contract-historian.md      answers why-questions from decisions and history
├── hooks/
│   ├── hooks.json                 guard, the contract drift hook, and the settings band module
│   ├── register.tsx               settings band above the prompt and /wstack-set
│   └── register.test.tsx          band tests for claude plugin test
├── types/
│   └── index.d.ts                 state type of the settings band
├── themes/
│   └── night-shift.json           Night Shift theme of every wStack page (a copy of cr-nightshift)
├── templates/
│   ├── retro-note.md              exit note of a task
│   ├── facts.md                   project facts file next to the contract
│   ├── contract.yaml              service contract (YAML)
│   ├── decision.md                one decision file
│   ├── spec.md
│   ├── run-log.md
│   ├── review.md
│   ├── report.md
│   ├── initiation.md              handover initiation file for an org
│   ├── page-guide.md              what each page holds
│   ├── page-format.md             the page draft syntax
│   └── mobile.css                 CSS override for the narrow layout
├── scripts/
│   ├── new-task-folder.sh         creates the task folder from templates
│   ├── compress-media.sh          WebP, H.265, JPEG, H.264 conversion
│   ├── pr-attach.sh               makes GitHub copies and calls gh --attach
│   ├── inbox-post.sh              asks a question in the Plannotator Inbox, with the task page attached
│   ├── inbox-read.sh              reads the answer from the Plannotator Inbox thread of the task
│   ├── contract-path.sh           prints the contract path of a repository
│   ├── contract-check.sh          drift check, no network call
│   ├── contract-edit.sh           the only editor of the contract YAML; renders after every write
│   ├── contract-validate.sh       checks the contract YAML against the schema
│   ├── contract-refs.sh           proves that every ref of the contract exists at its commit
│   ├── contract-render.sh         writes the vault note and the HTML page from the contract YAML
│   ├── contract_render.py         the renderer that contract-render.sh calls
│   ├── contract_diagrams.py       draws the diagrams block as ASCII, hashes subjects
│   ├── contract_diagrams_svg.py   draws the diagrams block as SVG
│   ├── contract_diagrams_arch_svg.py  draws the architecture picture for contract_diagrams_svg.py
│   ├── contract-diagram.sh        stamps, installs, lists stale, and restores deep dives
│   ├── contract-open.sh           finds a contract, renders stale views, opens the page or the note
│   ├── contract-deliver.sh        write, undo, and rehearse the Deliver step of a contract task
│   ├── contract-verify-draft.sh   writes docs-archive.txt, runs the scripted checks on contract.draft.yaml, writes their evidence lines
│   ├── contract-consumers.sh      git grep for hosts and route prefixes in each local clone, with a time limit per clone
│   ├── find-test-skips.sh         prints the skip lines of a saved test output
│   ├── find-stale-refs.sh         lists the files that still name an old path or name after a rename
│   ├── facts-add.sh               adds one confirmed or rejected fact to the facts file, under the contract lock
│   ├── contract-hook.sh           SessionStart and PostToolUse drift hook
│   ├── archive-tasks.py           moves finished tasks into Tasks/_archive/<week>/ with the Obsidian CLI
│   ├── archive-candidates.sh      prints the delivered or cancelled tasks that a retro read, for the archive question
│   ├── session-id-add.sh          adds a session id to session_ids in spec.md
│   ├── base-moved.sh              Deliver's warning when the base branch moved since base_commit
│   ├── diagram-preview.sh         screenshots a diagram HTML to a PNG with playwright-cli behind a local server
│   ├── probe-page.sh              finds raw backticks, a dark-theme break, and overflow at 1366 and 375 px in a page
│   ├── transcript-stats.sh        tool use, errors and time range of the sessions of a task
│   ├── lib/transcripts.sh         finds transcripts and subagent folders by session id
│   ├── lib/task-dir.sh            task_dir_of finds a task root (top level, then the archive), work_dir_of and task_root_of map between root and work/
│   ├── lib/repo.sh                main_checkout: finds the main checkout from a worktree
│   ├── lib/frontmatter.sh         fm_get, fm_set, fm_append, fm_to_json: read and write frontmatter (fm_replace keeps the file mode)
│   ├── lib/page_cli.sh            find_page_cli: the path of page/page.mjs, and a node check
│   ├── page/                      the page renderer, copied from answer-me-with-html 0.6.4 (MIT)
│   └── handover/                  resolvers, exclude and symlink scripts, the mapping check, Python helpers
├── docs/
│   └── decisions.md               changes to ASSUME rules, with reasons
└── README.md
```

## 5. Configuration

Put these values in `userConfig` in `plugin.json`. When the user enables the plugin, Claude Code asks for them.

| Key | Type | Default | Meaning |
|---|---|---|---|
| `vault_path` | directory | none, required | Absolute path of the Obsidian vault. |
| `tasks_dir` | string | `Workflow/Tasks` | Task folder root, relative to `vault_path`. |
| `retry_limit` | number | `3` | Maximum fix-and-verify loops of one finding key before the task waits for the user. `scripts/retry-count.sh` counts the tries of each key, so new findings never stop the task. **(confirmed as a placeholder. The user can change it.)** |
| `local_evidence_only_repos` | string, multiple | empty | Repository names (owner/repo) whose evidence must never leave the Mac. ASSUME: added for company-policy cases (section 15). |
| `pr_media_max_mb` | number | `10` | Size limit for each pull request attachment. |

Mark no value as `sensitive`, because gh keeps its own credentials.

## 6. Task folder (confirmed)

One task root per task in the Obsidian vault. It holds text only. Media never goes into the vault, because the user's Obsidian Sync plan has a 1 GB limit.

The task root holds `task.md`, the one note that the user opens. Every other task file is in `work/`, the task folder.

```
<vault_path>/<tasks_dir>/<YYYY-MM-DD>-<slug>/
  task.md         the user's note: goal line, status, page link, branch, pull request, audit marks
  work/
    spec.md       Confirmation: the approved spec and how the work will be checked
    run-log.md    Execute: steps taken, retries, where it stopped and why, tokens used
    review.md     Verify: check results, evidence list with pass/fail, reviewer findings
    report.md     Deliver: what shipped, where, and how to undo it
    retro-note.md Deliver: the exit note for the retro (also written at a retry-limit cancel)
    audit.md      /wstack:start-task --task <task_id>: alignment, mismatches, comments, and checks of the last run
```

- `scripts/new-task-folder.sh` creates `task.md` and `work/`. It writes the first line of the idea as the goal line of `task.md`. After the approval, `scripts/task-goal-set.sh` writes the first sentence of the approved `## Goal` there.
- `scripts/lib/task-dir.sh` maps the two folders. `work_dir_of <task root>` prints `work/`. `task_root_of <task folder>` prints the task root.
- A task root with no `work/` holds every task file at its top level. Both helpers then print that one folder. If Deliver opens a pull request for such a task, Deliver adds `task.md` to it.
- `status` stays in `spec.md` as the source of truth. `scripts/frontmatter-set.sh` copies each status change into `task.md`.

The task page stays outside the vault, to save sync quota:

```
~/.wstack/pages/<task_id>/
  task.html       every stage: the one page of the task (section 10)
```

A paused task adds these files to the task folder. Section 6.2 describes the `paused` status.

```
  pause/            /wstack:pause-work: the job folder, with job.md, agents/, and files/
  pause-<time>/     /wstack:start-task --continue: the old pause/ after the continue, kept as history
  pause-abandoned-<YYYYMMDD-HHMMSS>/   /wstack:pause-work: a pause/ left by an unfinished pause, kept as history
  pause.md          before 0.13.0: the old pause note, where the task stopped and the git state
  pause-<time>.md   /wstack:start-task --continue: the old pause.md after the resume, kept as history
```

A task with a contract adds these files. Section 7.2 describes the gate.

```
  contract-brief.md             Confirmation: gate state in frontmatter (contract_file, base_branch, checked_commit, stale_sections), then the reader's brief. No file means the task has no contract
  contract.gate-patch.yaml      Confirmation: the reader's YAML patch (a `sections:` map and an optional `remove_planned:` list) for stale sections and built plan items
  contract.before.yaml          Confirmation: copy of the contract before the gate patch, for undo. A contract task writes it in Deliver
  contract.patch.yaml           Deliver: the reader's YAML patch for the pull request, applied after the merge
  contract.writeback.before.yaml  After the merge: copy of the contract before the write-back, for undo
```

Each copy is written once. The write-back has its own copies, so its undo keeps the gate change.

A `contract` task adds `contract.draft.yaml` (plan items sit in its `planned` list), `disagreements.md`, and `decisions.draft/`. Execute writes them. `disagreements.md` lists each place where a doc and the code disagree, and Deliver copies it into the report. Deliver copies the draft and the decision files into the vault with `contract-deliver.sh`. The script prints one line for each file. The Deliver step saves that output in `contract-files.txt`, so Finish builds the file tree from it.

Each agent reads the files from the steps before it. `/wstack:run-retro` reads every finished task folder that no retro read yet.

### 6.1 File frontmatter

ASSUME: every file starts with YAML frontmatter, so that `/wstack:run-retro` can read fields without parsing prose.

A list value in frontmatter is one-line JSON, like `ignore: ["tests/**"]`. Block-style YAML lists (`- item` lines) are an error. This rule covers the Markdown task files. The contract is a plain YAML file with no frontmatter, so it uses normal YAML lists.

`task.md`:

```yaml
---
task_id: 2026-11-18-fix-login-timeout
status: in-review        # a copy of status in work/spec.md
work_type: code
repo: owner/repo
branch: wstack/fix-login-timeout   # code tasks only, from launch-task.sh
page: /Users/<user>/.wstack/pages/2026-11-18-fix-login-timeout/task.html
pr: 42                   # Deliver sets it when it opens a pull request
shipped_head:            # the pushed commit at Deliver
audited_head:            # the head of the last /wstack:start-task --task <task_id> run that sent every pick
audited_at:              # the UTC collect time of that run
---
```

`spec.md`:

```yaml
---
task_id: 2026-11-18-fix-login-timeout
work_type: code            # code | ops | thinking | blog | video
repo: owner/repo           # code and ops tasks only
status: awaiting-approval  # see 6.2
paused_from:               # the status before /wstack:pause-work; empty when the task is not paused
session_ids: []            # every Claude session that worked on the task, newest last
approved_at:               # ISO 8601 time, set when the user approves
created_at: 2026-11-18T22:10:00+08:00
---
```

`run-log.md`:

```yaml
---
task_id: 2026-11-18-fix-login-timeout
started_at:
ended_at:
retries: 0
stopped_for_user: []       # stop items, shape in skills/start-task/SKILL.md
tokens_used:               # see section 17, item 1
subagent_tokens:           # tokens of the subagents of the task's sessions; tokens_used counts only the main sessions
---
```

`review.md`:

```yaml
---
task_id: 2026-11-18-fix-login-timeout
result: pass               # pass | fail | waiting
blocking_findings: 0
non_blocking_findings: 0
evidence_location: inbox   # inbox: the ship ask attaches the files
---
```

`report.md`:

```yaml
---
task_id: 2026-11-18-fix-login-timeout
delivered_at:
targets: []                # list of {target, url, undo}
approval_needed: false
approved_at:
ship_approved_at:          # set only by the user's Deliver on the ship ask
---
```

### 6.2 Task status values

ASSUME: `spec.md` holds the current status. The worker agent updates it at each step.

| Status | Meaning |
|---|---|
| `drafting` | Confirmation: the spec is being written. |
| `awaiting-approval` | Confirmation: the spec waits for the user's approval. |
| `executing` | Execute: the agent works. |
| `waiting-user` | The agent stopped and waits for the user: a non-undoable step during Execute, the retry limit, or a wrong spec. |
| `verifying` | Verify: checks, evidence, and review run. |
| `awaiting-ship` | Verify: the task page waits for the user's answer to the ship ask "Ship this task?". |
| `awaiting-deliver-approval` | Deliver: a non-undoable target waits for the user's approval. |
| `in-review` | Deliver opened the pull request. The task waits for `/wstack:start-task --task <task_id>`. |
| `delivered` | All targets are done. |
| `cancelled` | The user stopped the task, or the launch failed. |
| `paused` | The user ran `/wstack:pause-work` for the task. `paused_from` in `spec.md` holds the old status, and the job folder `pause/` in the task folder holds where the task stopped. `/wstack:start-task --continue` restores the status and renames the folder to `pause-<time>/`. A pause outside a task writes the job folder `~/.wstack/jobs/<folder name>-<YYYYMMDD-HHMMSS>/`. An old note `pause.md` from before 0.13.0 becomes `pause-<time>.md`. |

### 6.3 Handover notes and pause jobs

A pause job is the agent view of paused work. A handover note of `/wstack:handover` is the view for a person. A pause can link the two.

- `/wstack:handover` writes the current branch into the note frontmatter as `branch:`.
- `/wstack:pause-work --handover <note path>` links that note. Without the flag, the pause links the one live handover note of the current service whose `branch:` equals the current branch. With two or more such notes, the pause asks the user. With none, the pause links no note and writes nothing into the vault.
- A link has two halves. `job.md` gets the line `- handover: <absolute note path>` under "## Job". The note gets a block between `<!-- wstack:pause -->` and `<!-- /wstack:pause -->` under `## Where it stands` at its end. The block holds the time, a one-line status, the next step, and `job: <absolute job folder path>`. A later pause replaces the block. Text outside the markers never changes. `scripts/handover/pause_link.py` writes the block.
- `/wstack:start-task --continue <handover note path>` continues the linked job when its folder exists. If not, it shows the TL;DR, To-Be, and Acceptance Criteria sections of the note as the job.
- When `/wstack:start-task --continue` takes a job that links a note, it replaces the block with `continued at <time> by <agent>` and the new job folder path.
- `prune-jobs.sh` keeps a job whose linked note exists and is not archived. A note is archived when it has the `status/archived` tag or sits under `04Archive/`.
- `/wstack:handover` shows the linked job of each note: paused, continued, or missing. Archiving a note does not delete its job. The next prune removes it.

## 7. Pipeline

### 7.1 Trigger point (confirmed)

- The user types `/wstack:start-task <rough idea>` in the terminal or in the Claude app through Remote Control.
- The worker agent works out the work type (section 9) and the steps. The user does not choose a type.
- The agent creates the task folder with `scripts/new-task-folder.sh`.
- A `code` task gets a worktree at `<root>/<repo>/<branch slug>`, recorded as `workspace_cwd`. It starts at `origin/<base_branch>` of the contract when the repository has one, else at `origin/HEAD`. A worktree with `poetry.lock` gets `poetry install`. `launch-task.sh` refuses a launch while another session of the task is live: a session id in `session_ids` whose transcript changed in the last 15 minutes. Deliver runs `base-moved.sh` and warns when the base branch moved since `base_commit`. `<root>` is the `directory` key in the `[worktrees]` section of the herdr config (`$HERDR_CONFIG_PATH`, else `~/.config/herdr/config.toml`). A missing or relative value gives `~/.herdr/worktrees`. The session moves into the worktree with `EnterWorktree`. If the tool refuses, the agent prints a `cd` line and stops. Other work types run in the current session.
- Repeating jobs ("fixed workflows") also start by hand with `/wstack:start-task`.

### 7.2 Confirmation (confirmed)

Purpose: turn the rough idea into one clear spec that the user approves.

1. The agent writes `spec.md` in one of two ways:
   - The user gives a rough idea. The agent asks questions, one at a time, and writes the spec.
   - The user gives a written spec. The agent finds the unclear parts and asks about them.
2. The spec must hold these sections:
   - Goal: what the result must do.
   - Scope: what is in and what is out.
   - Moves and renames: each path, file name, or name that the work moves or renames, one `<old> -> <new>` line each, or `None`.
   - Verification plan: how the work will be checked. Name each check, its pass rule, and the evidence it will produce.
   - Non-undoable steps: every step that will need the user's approval.
   - Deliver targets: where the result goes (section 11).
   - Contract changes: the planned contract changes, or `None`.
   - Decisions: each choice between named options, with the options and the reason, or `None`.
3. When the user's Obsidian notes are relevant, the agent reads them as context. The vault is the ground truth.
4. The agent sets `status: awaiting-approval` and waits. The Plannotator Inbox asks "Approve this spec?" (Approve is suggested), with `task.html` attached. An Inbox pick of Approve or a typed `approve` approves. An unanswered card never approves. After the user approves, the agent sets `approved_at` and `status: executing`.
5. Pages follow the layout rules in section 10.1. The Plannotator Inbox shows the page and asks the question (section 10.2).

Done when: `spec.md` has all its sections (eight, or nine for a `contract` task, with `## Vault docs`) and `approved_at` is set.

Contract gate. For a `code` or `ops` task, the gate runs before the spec is written:

1. Find the contract of the repository. If the repository has no service mapping, write `Contract: not mapped` to `run-log.md` and go on. The task has no contract. If the contract file does not exist, go to step 4.
2. Fetch `origin/<base_branch>`. If the fetch fails, go on with the local ref and say so.
3. Resolve the pending items, as "Pending items" in the `deliver-task` skill says. A merged pull request moves its patch into the contract. A closed one drops its item and its patch, and sets the decision files of its task to `status: withdrawn`.
4. Run the drift check. If the contract file is missing or the check fails, ask the user to set up a contract first or to go on without one. To go on without one, the agent writes the spec with no `contract-brief.md`. Otherwise dispatch the `contract-reader` agent. The gate writes `contract-brief.md`. If sections are stale, it also writes `contract.gate-patch.yaml`.
5. When the agent writes the spec, it reads the brief with the vault notes. The spec adds a `## Contract changes` section.
6. If the check exited 0 or 1, the agent applies the gate patch after approval and removes the built plan items from `planned` in the contract. If the patch has a key under `sections:` for each stale section, it sets `verified_commit` to `checked_commit`. This is the commit that the gate checked. Otherwise `verified_commit` stays, and the agent names the sections that stay stale. Every contract write takes the lock folder `<contract>.lock`. If the lock is busy, the task stops.
7. A gate stop starts its reason with `contract gate:`. When the user answers, the gate runs again from step 1.

For a `contract` task, a new project gets one question for each contract section before approval. The task runs in the repository folder, with no worktree, because it reads only `origin/<base_branch>`. For an existing project, the spec lists the team docs and the code areas to read. A repository with no service mapping stops the task. The message says to run `/wstack:align-contract`.

### 7.3 Execute (confirmed)

Purpose: do the work without the user.

- The agent works and iterates on its own. It does not stop for questions that the spec already answers.
- The agent stops only before a non-undoable step. It sets `status: waiting-user`, writes the reason in `run-log.md`, and asks the user.
- The agent writes each step, each retry, and each stop into `run-log.md`.
- ASSUME: for code tasks, the agent works on a new branch that starts at a fresh fetch of the remote default branch. The branch is `<email local part>/<ticket key>/<slug>` when the Goal names a ticket key, else `wstack/<slug>`. `task_branch` in `spec.md` records it. The agent never commits to the default branch.

Done when: the agent believes the spec is met and `run-log.md` lists every step.

### 7.4 Verify (confirmed)

Purpose: prove that the result works, prove that it can be undone, and review it.

Order:

1. Behavior check: run each check from the spec's verification plan. Record evidence for each check (section 12). A test run that reports skipped cases fails its check, unless the spec names the skip.
2. Stale references: if the spec lists a move or a rename, or the diff renames or deletes a file, run `find-stale-refs.sh`. It lists the files that still name the old form. The reviewer judges each hit.
3. Rollback check: confirm that a working way to undo the result exists. Write the undo steps in `review.md`.
4. Final review: start the reviewer agent (section 8.2). It writes findings into `review.md`.
5. Build the task page with the Develop details section active (section 10).

Findings:

| Finding | Kinds | Action |
|---|---|---|
| Blocking | spec mismatch, correctness, security | Back to Execute. Counts toward `retry_limit`. |
| Non-blocking | design, test coverage | The result goes on to Deliver. Findings appear at the top of the Develop details section for the user to decide later. |

Done when: every check has a pass result with evidence, the undo steps exist, and no blocking finding is open.

### 7.5 Deliver (confirmed)

- After the user's Deliver at the ship ask, the agent delivers every target without a second ask.
- Without the user's Deliver (`work_mode: away`), a team repository queues each target that others see, and each other risky target goes to the risk judge when no rule places it.
- Every task stops at the ship ask "Ship this task?" at the end of the Develop details section of `task.html` (Deliver, Fix first, Hold). The status is `awaiting-ship`, and the stop stage is `ship`. A typed `deliver`, `fix first`, or `hold` also answers it. A typed `cancel` writes `retro-note.md` and cancels the task.
- The user's Deliver sets `ship_approved_at` in `report.md` and approves every target. Claude never sets it.
- With `work_mode: away`, Claude picks Deliver (the result is `pass` and no finding blocks) or Hold. It appends a row with the Topic `Ship this task?` to `away-decisions.md`. The Decisions section of the page shows that table. The guard still queues or judges each risky target. The final reply lists every row, high impact first.
- The agent writes `report.md`: what shipped, where, the URLs, and how to undo each target.
- Deliver never merges. If Deliver opened a pull request, it writes `pr` and `shipped_head` into `task.md` and sets the status `in-review`. Otherwise the status becomes `delivered`.
- At the end, the session leaves the task worktree with `ExitWorktree` and keeps it on disk.

Section 11 lists the targets.

### 7.6 Failure path (confirmed)

```
Verify fails
  ├─ spec right, work wrong ──► back to Execute
  │     fix and verify again, up to retry_limit tries
  │     still failing ──► report to the user, status: waiting-user
  └─ spec wrong or unclear ──► back to Confirmation
        the agent asks the user
```

If the session ends (closed terminal, Mac asleep, network outage), the task stays in its last status.

ASSUME: the user can resume a task in a new session. To do this, the user runs `/wstack:start-task` with no arguments. The agent then lists the tasks that are not `delivered` or `cancelled`. It continues the chosen task in the same session, and enters its worktree first.

### 7.7 Audit: /wstack:start-task --task <task_id> (confirmed)

The user runs `/wstack:start-task --task <task_id>` after Deliver, often days later, in a fresh session. A run reads only files and the output of `scripts/audit-collect.sh`, never an earlier chat.

- With no task, it lists the `in-review` tasks. It enters the task worktree, unless the session already runs there.
- `audit-collect.sh` reads `pr` and `audited_head`, else `shipped_head`, from `task.md`. It prints the pull request state and head, the new commits, and whether the base moved or conflicts exist. It also prints the review decision, the new comments from `audited_at` on, the CI checks, and `collected_at`. It drops the comments of the user's own gh login, so a reply that the audit posted does not come back as a new comment. Every gh call only reads.
- The reviewer agent in audit mode compares the code at the head with the design. Each mismatch gets the picks "fix code to design" and "update design to code". Each comment gets the suggested action fix, reply, or skip. The run writes `work/audit.md`, which is the Review points section of the page. Its first heading is a `## Review points` summary, so the labels of the other sections stay on the page.
- A fix runs the tests that cover it, then the reviewer, then rebuilds the page. The audit asks before the push and before each posted reply. A blocking finding in `review.md`, also one from an earlier run, stops the push and the merge ask. The audit lists each one as a mismatch, so a fix and its review can clear it. Work_mode away prepares the fixes and the reply drafts, and stops before anything leaves the Mac. In a team repository, the morning queue holds the push, the replies, and the merge.
- If every pick was sent, the run writes `audited_head` and `audited_at` (the value of `collected_at`) into `task.md`. If a pick waits, both keys stay, so the next run collects the same comments again.
- All green: the pull request is open with no conflict, every check passed, and no review decision is `CHANGES_REQUESTED`. Also, no item waits, and the local branch has no commit that the pull request lacks. Then the audit asks "Merge now?". On yes, it runs `gh pr merge <n> --merge`.
- A merge sets `delivered`. A pull request closed without a merge sets `cancelled`.

## 8. Agents

### 8.1 Worker agent

The main Claude Code session. It runs the `start-task` skill, owns the task folder, and performs every action, including approved non-undoable actions.

### 8.2 Reviewer agent (confirmed)

File: `agents/reviewer.md`. It runs as a subagent with a fresh context. It did not write the work.

Inputs: `spec.md`, the change (diff, draft, or rendered file), `review.md` check results, and the evidence list.

It checks, for code:

1. Spec match: the change does what the spec says, and nothing more.
2. Correctness: bugs, missed edge cases, wrong error handling.
3. Security: secrets in code, unsafe input handling, permission mistakes.
4. Design: code that is hard to change later, duplicate logic, code that does not follow the repository's existing patterns.
5. Tests: whether the tests cover the change, not only whether they pass.

For blog posts: facts, tone, and links against the spec.
For videos: cuts, audio, and length against the spec.
For thinking work: the result answers the question in the spec, every claim links to a source, and guesses are marked as guesses.
For a contract draft: the claim review covers all claims, not a sample. The reviewer reads every item and every diagram entry, and judges whether each ref shows its claim. Before it, `contract-verify-draft.sh` writes two more check files. `check-claim-numbers.txt` proves that each number in an item text is in its cited lines. `check-edge-refs.txt` proves that each flow edge cites a ref in the folder of a part at one end. `scripts/contract-consumers.sh` finds the consumers: it runs `git grep` for the hosts and route prefixes at `origin/HEAD` of each local clone, with a time limit for each clone.

Output: a findings list in `review.md`. Each finding has: id, kind, blocking (yes or no), file and line or timestamp, problem, and suggested fix.

### 8.3 Retro analyst agent

File: `agents/retro-analyst.md`. Used by `/wstack:run-retro` (section 13).

### 8.4 Contract reader agent

File: `agents/contract-reader.md`. Dispatched by the gate (section 7.2) and by the write-back in Deliver. It reads one contract, the team docs it lists, and the code at `origin/<base_branch>`. It returns a brief, the freshness, the plan items that bear on the input, and a YAML patch for the stale sections. It is read only. If the work contradicts the contract, and the spec's `## Contract changes` does not list the change, the reviewer reports a `contract-mismatch` finding.

### 8.5 Contract historian agent

File: `agents/contract-historian.md`. It answers "why is X like this?" from `decisions/`, the team ADRs that the contract lists in `team_docs`, the git log, and the linked task folders. It is read only. If no record gives the reason, it says so.

### 8.6 Risk judge agent

If no rule places a step, `wstack:risk-judge` judges it, in work_mode away or here: undo, reach, undo steps, and a reason. It runs read-only commands only. It writes its judgment only with `risk-record.sh --source judge --command '<command>'`, and it writes no file. A judgment matches the command words without an fd copy such as `2>&1` and without a redirect to `/dev/null`, in the record and in the guard's lookup. Any other redirect target stays in the match. The Execute and Deliver stages dispatch it instead of a stop.

## 9. Work types (confirmed)

The list is not complete. The worker agent picks the closest type. If no type fits, it uses the closest type and says so in `spec.md`.

| Work type | Examples | Verify "Behavior" | Undo method |
|---|---|---|---|
| code | Acme tasks, side projects, bug fixes, refactors, dependency upgrades, writing tests, reviewing other people's pull requests, READMEs | tests pass, the app runs, API checks pass | close the pull request, revert, or delete the branch |
| ops | log and incident analysis, incident write-ups | findings link to log lines, timeline is complete | delete the new note |
| thinking | research, analysis, learning input and output | answers the spec question, every claim has a source, guesses are marked | delete the new note |
| blog | blog posts | facts, tone, and links checked | delete the draft |
| video | video editing | cuts, audio, length, plays correctly | delete the rendered file |
| contract | set up or rebuild the service contract of a mapped repository | each ref in `contract.draft.yaml` exists at `origin/<base_branch>`, and the validator and the coverage check pass. In a new project, each answer is a plan item | `contract-deliver.sh undo`: delete the new contract, its note and page, and the copied decision files, then restore the files from `_archive/<task_id>/` |

### 9.1 Thinking work (confirmed)

- The agent always writes a new note in the Obsidian vault. It never overwrites an existing note.
- Undo means: delete that note.
- Deliver: always undoable, so the agent saves the note and sends a short summary without asking.

### 9.2 Learning (confirmed)

- Input: the agent finds and prepares material for the user to read, watch, or study.
- Output: the agent helps the user make notes, a blog post, or a talk. It also tests what the user learned with quizzes, flashcards, or an "explain it back" exercise.

### 9.3 Contract diagrams

The contract YAML has an optional top-level `diagrams` block. A contract with no block stays valid. A new project has no block. The block has four subjects:

- `flow`: `parts`, `callers`, `dependencies`, and `edges`. Each edge joins two flow ids, and at least one end is a part.
- `sequences`: key flows, step by step. Each sequence has an `id`, a `title`, and `steps`.
- `states`: the status lifecycle of a record, with `initial` and `transitions`.
- `architecture`: a `style` (`clean`, `hexagonal`, or `layered`), `layers` of components, and `implements` pairs of an adapter and a port.

An architecture layer can carry `sibling`, a boolean and optional. A layer with `sibling: true` is drawn beside the nested layers in both views. `contract-validate.sh` rejects any other value with `bad sibling flag`.

The vault note is for the phone. No line in a note code block is wider than 40 columns (`NOTE_COLUMNS`), and a wide character counts as two columns. Each subject has one note view:

- `flow`: an overview drawing with the parts box, one `N callers` node, the part links, the dependency callbacks, and one `N dependencies` node. Under it, one list per part holds its "called by" and "calls" lines, `<name>: <edge label>`.
- `sequences`: a numbered list, `1. <from> → <to>: <label>`.
- `states`: `Start: <state>` and a key grouped by source state, `<n>. → <to>: <label>`.
- `architecture`: a tree in a code block, then an `Implements:` list.

A cut text in a code block ends in `…[n]`. The full text is listed under `labels:`, wrapped at 40 columns. A wide-character name is cut at about 15 characters.

The HTML page is for the laptop. A figure stays in the 760 px text column with its caption, key, and cards. Only the box that holds the SVG can grow, up to `min(1200px, calc(100vw - 32px))`, centered on the column. A wider SVG scrolls in that box. Every SVG of the test fixture `tests/fixtures/contract/media-shaped-diagrams.yaml` is at most 1100 px wide (`PAGE_LIMIT`). That fixture has 4 parts, 8 callers, 9 dependencies, 37 edges, a 7-participant sequence, and a 10-transition lifecycle. The page views are:

- `flow`: an overview SVG drawn top to bottom, and a grid of part cards with the same lists as the note.
- `sequences`: the arrows carry step numbers, and a key `<ol>` sits under the picture.
- `states`: the ladder layout. An arrow between neighbor rows of one column runs straight up or down between the boxes. A back arrow to the previous column runs in the gap. A long back arrow keeps a lane under the boxes. An arrow between rows that are not neighbors uses a leg right of the column. Each arrow has a number, and a key `<ol>` sits under the picture.
- `architecture`: if a layer is wider than 1100 px, its pills wrap inside it. If the picture is wider than 1100 px, siblings move under the nested group. Implements lanes are 8 px apart.

The key lists every transition of a lifecycle, grouped by source state. A key line is `<from> → <to>: <label>`, or `<from> → <to>` with no label. The page counts use real plurals, such as "1 ability" and "67 abilities".

Every part, edge, step, transition, and architecture component cites `refs`. `contract-refs.sh` proves them like any other ref. `contract-validate.sh` checks the shape of the block.

`scripts/contract_diagrams.py` draws the block as ASCII, and `scripts/contract_diagrams_svg.py` draws it as SVG. `contract_render.py` calls both. The vault note shows the ASCII under `## Diagrams`. The HTML page shows the SVG in the same place. Every contract edit redraws both, so they always match the YAML.

A deep dive is one HTML page that the wStack page renderer draws from a page draft for one subject: `flow`, `sequence:<id>`, `states:<id>`, or `architecture`. It lives in `diagrams/<subject slug>.html` next to the contract. `contract-diagram.sh install` writes three `meta` tags into its head: `wstack-subject`, `wstack-subject-hash`, and `wstack-drawn-at`. `contract_diagrams.py` computes the hash from the drawn shape of the subject. The hash ignores `refs`, so a change that only moves cited lines keeps the deep dive fresh. If the hash of a deep dive differs from the current subject, the note and the page mark it `stale`. If its subject is gone, they mark it `subject removed`.

Three flows draw deep dives, each with the steps of `/wstack:contract <service> draw`:

- Deliver of a contract task redraws each stale deep dive. If the contract has a `flow` and no deep dive of `flow` exists, it draws `flow`.
- If the apply of a contract update changed the `diagrams` block, the update redraws the stale deep dives. This holds for gate step 9, "Pending items" of `deliver-task`, and the retro.
- `/wstack:contract <service> draw` draws one deep dive on request.

The gate and the write-back keep separate backup lists, so each undo restores only its own files. If a deep dive fails in a task, the task writes one line in `run-log.md` and goes on.

## 10. Task page (confirmed)

Each task has one HTML page, `~/.wstack/pages/<task_id>/task.html`. Each stage builds the whole page again from the files in the task folder with `scripts/build-task-page.sh`. So every section shows the latest state.

### 10.1 Layout rules

- One narrow column. No wide presentation.
- A sticky navbar at the top. No sidebar.
- The same page works on a phone and on a laptop.
- ASSUME: maximum content width 760 px, body text at least 16 px, tap targets at least 44 px high.
- Gate is the theme of every page that `scripts/render-page.sh` renders. `templates/page-guide.md` is the one page guide for every page.
- A page opens with a callout that holds the answer. The task page holds no ask: the Plannotator Inbox asks each question, with the page attached.

### 10.2 Where the page opens

- The agent asks each question in the Plannotator Inbox with `scripts/inbox-post.sh`. The message attaches `task.html` and holds one question card. The thread is named after the task id, so every ask of a task lands in one thread. A new ask closes the open cards of the thread first.
- The user answers on the laptop, in herdr, or on the phone. With the plannotator Claude Code plugin, the answer comes back to the session as its next turn. `scripts/inbox-read.sh` reads the answer from the thread.
- The phone opens the Inbox over Tailscale (`plannotator inbox --tailscale`), and only the Tailscale account that owns the Mac gets in.
- The agent also gives the local link of `task.html`. A typed answer in the chat always works, so a missing plannotator never stops a task.

### 10.3 Page sections, in order

```
┌──────────────────────────────────────────────────────┐
│ Design | Develop | Review | Decisions    sticky top navbar of anchor links
├──────────────────────────────────────────────────────┤
│ Design           #design           spec.md, by Confirmation
│ Develop details  #develop-details  review.md, by Execute and Verify
│ Review points    #review-points    audit.md, by /wstack:start-task --task <task_id>
│ Decisions        #decisions        away-decisions.md (old: night-decisions.md), by any stage while away
└──────────────────────────────────────────────────────┘
```

- Design is always on the page. It holds the spec and, while Confirmation runs, the ask "Approve this spec?".
- Develop details shows once `review.md` has a result or a finding. It holds these parts in order: the Result callout with the verdict, Findings, the choices and undo steps, Evidence, the Diagram, and the Guided diff. Findings list the blocking ones first. Evidence has one item per check, with its evidence link and pass or fail. The Diagram is an architecture delta, or a sequence or flowchart. The Guided diff groups the changes by purpose, each with a one-line reason. For blog posts and videos, the last part is a before-and-after view. While Verify waits, it ends with the ship ask "Ship this task?" (Deliver, Fix first, Hold). For the status `in-review` or `delivered`, the page leaves the ship ask out. Deliver builds the page again after it sets the status.
- Review points shows once `audit.md` exists. It holds the alignment result, the mismatches, the review comments, and the CI checks, with one pick per mismatch and per comment.
- Decisions shows once `away-decisions.md` (or the old `night-decisions.md`) has a row. It is one table with the columns Topic, Decision, Options with pros and cons, and Impact scope, high impact first.
- The active section is the section of the current stage. In work_mode here, a decision question is the file `work/ask-<n>.md` with `:::question` blocks. The Inbox asks it, and an answered one becomes `ask-<n>.done.md`.
- The questions "Approve this spec?" and "Ship this task?" end with a version tag. So an Inbox answer to an older version gives `none`.

### 10.4 Build method

- `build-task-page.sh` writes one Markdown draft from `spec.md`, `review.md`, `audit.md`, and `away-decisions.md`. `scripts/render-page.sh` renders it with the wStack page renderer (`scripts/page/page.mjs`) and the `doc` template. Then the build adds an id to each section heading and a sticky navbar of anchor links. The pages set a Content-Security-Policy that blocks an injected script, so the navbar has no script. A test pins the heading ids that the renderer makes.
- The page hides the Reply and Remark buttons of the renderer (`templates/mobile.css`). The Inbox carries the answer and its own comments.
- The build writes the page to `~/.wstack/pages/<task_id>/task.html`, outside the vault. Its working files go to `/tmp/wstack-evidence/<task_id>/page/`.
- The Diagram section is `diagram.excalidraw` from the work folder. `scripts/render-excalidraw.sh` turns it into an SVG:
  - Default for code changes: the "architecture delta" type (before and after).
  - When the logic changed but the structure did not: sequence or flowchart.
- If the default page layout breaks the rules in 10.1, apply `templates/mobile.css`. (Not tested. See section 17.)

## 11. Deliver targets (confirmed)

The agent always performs the action. "Needs approval" means the agent waits for the user's approval first.

| Work type | Target | Undo | Needs approval |
|---|---|---|---|
| code | open a pull request (not merged) | yes | no |
| code | deploy | no | yes |
| thinking, ops | new Obsidian note | yes | no |
| blog | draft on the blog platform | yes | no |
| blog | publish | no | yes |
| video | rendered file in a folder | yes | no |
| video | upload to a platform | no | yes |

Deliver has no merge target. `/wstack:start-task --task <task_id>` merges the pull request after the user's yes to "Merge now?" (section 7.7). A merge can be reverted, but other people can see it before the revert. So it counts as non-undoable, and the audit always asks.

## 12. Evidence (confirmed)

### 12.1 What to record

The agent records evidence during Verify, one set per check in the spec's verification plan.

| Kind | Tool | Format |
|---|---|---|
| API behavior | `curl -v` or a script that saves each request and response with status, headers, and body | text |
| Web pages | Playwright screenshots and video | images, video |
| Terminal output | asciinema or VHS | recording |
| Any screen | macOS `screencapture` | image |

For API behavior, the text log is the main evidence, because the user can read the exact data and compare it with the expected result.

### 12.2 Compression

| Use | Screenshots | Videos | Logs |
|---|---|---|---|
| Local copy, attached to the Inbox | WebP | H.265: `ffmpeg -i in.mov -c:v libx265 -preset veryfast -crf 28 -tag:v hvc1 out.mp4` | text |
| Pull request attachment | JPEG | H.264 MP4: `ffmpeg -i in.mov -c:v libx264 -preset veryfast -crf 28 -movflags +faststart out.mp4` | text in the PR body |

Reasons, from GitHub's documentation:

- GitHub accepts PNG, GIF, JPEG, SVG, and video (.mp4, .mov, .webm). It does not list WebP.
- Video codec support depends on the browser. GitHub recommends H.264.
- Size limit: 10 MB for images. 10 MB for videos on a free plan, 100 MB on a paid plan.

If a pull request file is larger than `pr_media_max_mb`, the agent shortens the video or lowers its resolution until it fits.

### 12.3 Storage

- Working folder: `/tmp/wstack-evidence/<task_id>/`. The ship ask attaches each file at its top level to the Inbox message, and the Inbox keeps a copy under `~/.plannotator/inbox/blobs/`.
- No evidence leaves the Mac, except the pull request copies of section 12.6.
- Never in the Obsidian vault.
- `review.md` lists each evidence file by name with its check and its pass or fail result.

macOS can delete files in `/tmp` after a restart. The Inbox copy stays until the user deletes the thread.

### 12.6 Pull request attachments

For code tasks, the agent attaches the GitHub copies to the pull request description:

```bash
gh pr create --title "<title>" --body-file /tmp/wstack-evidence/<task_id>/pr-body.md \
  --attach /tmp/wstack-evidence/<task_id>/gh/check-1.jpg \
  --attach /tmp/wstack-evidence/<task_id>/gh/flow.mp4
```

If an upload fails, the agent keeps the local copy and writes the failure in `review.md`.

## 13. /wstack:run-retro (confirmed)

- Purpose: find how the user works on each project, and turn each repeated pattern into a lasting change. Each proposal has a target: `project` (a script, a check, or a CLAUDE.md line in the project repository), `facts` (a fact in the contract facts file), or `wstack` (the plugin).
- The user runs it by hand. `/wstack:run-retro list` prints the unread tasks per repository (`collect-week.sh --summary`) and stops. If a project has three or more finished tasks in the list, the user runs its retro. Otherwise the user runs one retro a week.
- Scope: inside a GitHub repository, the retro reads only the tasks of that repository (`collect-week.sh --repo`). The retro file is then `<YYYY-Www>-<repo>.md`. Outside a repository, or with `all`, it reads every unread task and checks no contract.
- The retro analyst agent reads every finished task in the scope that has no `retro_read` mark, and open tasks as context. The retro sets the mark after it reads a task.
- Two rules come from outside skills, with no dependency. "Delete first" (first-principles-skill): each proposal says whether the step can go away before it gets a script. `retro-check.py` fails a proposal without `Delete first: yes|no, <why>`, a known task or session id, and a number. "No false zero" (history-find): `retro-coverage.py` writes the `Not checked:` line of the retro file with a count for each gap.
- Sessions outside tasks: for a project scope, `collect-sessions.py` reads the Claude Code transcripts whose cwd is the repository, a live worktree, or the shared worktree root, since the last retro of that scope. It drops the sessions that a task spec lists. The analyst reads one short card per session. No embedding model runs: the analyst model reads the cards.
- It looks for:
  - repeated agent steps that can become a tool or a script
  - tasks that the user started by hand several times and that can become a fixed workflow
  - tasks that used more tokens than needed
  - retries and blocking findings that point to weak spots in specs or checks
  - the same kind of fix in two or more tasks of one project
  - the same project rule found by hand in two or more tasks of one project
  - other improvements it finds
- Output: a list of proposals. Each proposal has the target, the evidence (task ids and numbers), the delete-first answer, the change, and the expected gain. The page follows the layout rules in 10.1. It ends with an ask that picks the proposals to apply. The vault note holds no ask block.
- The user chooses which proposals to apply. The agent applies only the chosen ones.
- ASSUME: the agent saves the retro to `<vault_path>/<tasks_dir>/../Retros/<YYYY-Www>.md`.
- Apply: a `wstack` or `project` change is a commit on `wstack/retro-<week>` in its repository, never pushed. A `facts` change goes through `facts-add.sh`.
- Drift walk: for a repository scope, the retro also checks the service contract of the current repository. It fetches `origin/<base_branch>`, resolves the pending items of the contract as the gate does, and runs `contract-check.sh`. A repository with no mapping or no contract gets a `Contract:` status line, and the retro goes on.
- If sections are stale, the `contract-reader` agent writes a YAML patch to `<retro>.contract-patch.yaml` in the Retros folder. The user picks the sections to update in the same Plannotator Inbox message as the proposals, with the retro page attached.
- Contract write: the retro applies the chosen sections under the contract lock. It first copies the contract once to `<retro>.contract-before.yaml` for undo. If every stale section was applied, `verified_commit` moves to the checked commit. The retro file gets a `## Contract` section with the status, the applied and still stale sections, and the undo.
- After the user answers, the retro runs three steps. It sets `retro_read` on each finished task it read. It writes the facts the user accepted (`facts-add.sh`). It archives the tasks the user named (`archive-tasks.py`). It records the last two under `## Facts` and `## Archived` in the retro file. All three run before the proposals apply.
- Exit notes: each task writes `retro-note.md` in its task folder at exit. The analyst reads it.
- Project facts: `<app_name>.facts.md` sits next to the contract. It has `## Facts` and `## Not facts`. The analyst proposes fact candidates from `## Fact candidates` of the notes. The user answers each one, and `scripts/facts-add.sh` writes the answer under the contract lock. The `contract-reader` agent returns the `## Facts` lines as `### Project facts`. Confirmation copies them into `contract-brief.md`, and the spec follows them.
- Transcript stats: `collect-week.sh` adds `transcript_stats` for each task with `session_ids`. It passes `--since` (run-log `started_at`) and `--until` (the time of the last run-log line, else `ended_at`), so a session that ran other work before or after the task counts only the task window. Deliver passes the same window to `session-tokens.sh`. The analyst compares the note and the run log with the counts, and finds `top_bash` commands that repeat across tasks.
- Targeted reopen: where the evidence raises a question, the analyst writes it in a `## Questions` block. The retro asks a read-only fork of the last task session (`--resume <id> --fork-session --tools Read,Grep,Glob --strict-mcp-config --no-session-persistence`). The fork leaves the original session as it was. The answers go under `## Task answers` in the retro file, and the analyst revises the proposals with them. A failed fork writes its error as the answer, and the retro goes on.

The name is `retro`, not `review`, because "review" already means the final review inside Verify.

### 13.1 Page theme

- `render-page.sh` takes an optional `--theme-file <path>`. Without it, every page uses the Night Shift theme. If `<AM_HOME or ~/.answer-me-with-html>/themes/cr-nightshift.json` exists, that file is the theme. Else the bundled `themes/night-shift.json` is the theme.

## 14. Approval rules, in one place

The agent asks the user before these actions, and never otherwise:

1. Approving the spec (Confirmation).
2. A non-undoable step during Execute.
3. A non-undoable deliver target (section 11).
4. After `retry_limit` failed tries.
5. When the spec is wrong or unclear.
6. The ship ask "Ship this task?" (section 7.5). The user's Deliver approves every deliver target of item 3, so those targets need no second ask after it. Item 2 comes before the ship ask, so Deliver does not cover it.
7. In `/wstack:start-task --task <task_id>` (section 7.7): each push, each posted reply, and the merge ("Merge now?").

A contract write needs no new approval. The approved spec covers the gate's contract update, and the write after a merge. A `contract` task covers `write the contract files` as a deliver target. Every write takes the lock folder `<contract>.lock`. A busy lock stops the task, and the agent never writes without the lock.

The user approves in the Claude Code session, in the terminal or in the Claude app. An answer in the Plannotator Inbox is one way to give that answer.

## 14.1 Work_mode away and here

Each repository has a work_mode, away or here. Away is the time window of the repository, `away_window`. Its default is `22:00-08:00`, in UTC+8 or in the zone that the env var `WSTACK_TIMEZONE` names. `/wstack:mode away|here|auto` flips the work_mode until the next edge of the window. A repository with no `wStack.yaml` is always here. The file sets `away_window`, `scope` (`solo` or `team`, default `team`), and `allow_risk_move` (entries with `move`, `undo`, `why`, and an optional `match`). Everything is per repository. The keys `decision` and `dev_mode` are gone since 0.27.0: `wstack-mode.sh status` prints an `error:` line that names the replacement. The keys `night` and `audience` (value `me`) and the words `night` and `day` are the names before 0.29.0. They work for one release, and `status` prints a `note:` line that names the new name.

In work_mode away, wStack answers its own questions and logs each row in `away-decisions.md`. In work_mode here, it asks. The guard decides each step by this table:

| Step | Away, scope solo | Away, scope team | Here, scope solo | Here, scope team |
|---|---|---|---|---|
| A local step | run | run | run | run |
| A step others see that can be undone (push a task branch, open a pull request) | run | queue | run | run |
| A push to the default branch, or a pull request merge | run | queue | run | ask, unless `allow_risk_move` names it |
| A step that cannot be undone (force push, branch delete, repo delete, R2 delete, deploy) | run, marked "no undo" | queue | run, marked "no undo" | ask, unless `allow_risk_move` names it |
| A post to Slack or another channel, through Bash | run | queue | run | run |
| A `/stack` approval | run, listed in the report | run, listed in the report | ask | ask |
| A risky step that no rule places | judge | queue | judge | ask |

A queued step is denied now, and saved with its command, folder, task, and reason, in the morning queue. The task stays open and keeps its worktree. `pr-attach.sh` exits 4 with `queued: away`. The Deliver stage posts the Inbox ask "Ship the queued steps?", and the answer resumes the task in work_mode here, where Deliver ships the queued steps. The `wstack:risk-judge` agent sees only the last row (section 8.6).

The kill switch is the file `~/.wstack/guard-off`. Remove it with `rm ~/.wstack/guard-off` to turn the guard back on.

Hooks enforce work_mode away in a task session. If the work_mode is away, the session has an open task, and the guard is on, `wstack-mode.sh status` prints `enforce: on`. With `enforce: on`, the guard denies `AskUserQuestion`. The Stop hook `scripts/sleep_stop.py` then blocks a reply that ends with a question or an offer, once. The Stop hook blocks only in the statuses where the task runs on its own: `drafting`, `executing`, and `verifying`. In every other status, the task waits for the user, so the Stop hook lets the reply through. A session with no open task is never blocked. The band shows the work_mode and the scope, and it shows `GUARD OFF` and `queued: <n>` while each one applies.

The name rules read command words only: the rules for `gh pr merge`, `evidence-delete.sh`, `wstack-mode.sh`, and a write to `wStack.yaml`. `scripts/lib/quiet_check.py --command-words` drops the text that no shell runs: comments, data heredoc bodies, `git commit` messages, and the text of `echo`, `printf`, and a `sed` script. Some text stays: text that the command pipes or feeds into a shell, a `sed` script that runs a command or names a file, and a command that it cannot read. A heredoc body stays too when another command of the same text can run a file, as in `cat <<'EOF' > run.sh` and then `bash run.sh`. A `$( )` inside a message stays judged. So a commit message or a heredoc that names a script passes, and a real call still asks.

The queue has limits. The guard reads one command text, not files or shell state. It misses three cases. One is a file that is written and then run. One is a group on other lines that is piped into a shell. One is `exec > >(bash)`.

## 15. Security and privacy

- GitHub Enterprise Server: its docs say uploaded attachment URLs can be viewed without authentication, even for private repositories. If a repository is on GitHub Enterprise Server, do not attach evidence to its pull requests until the user approves.
- Never put secrets, tokens, or personal data in evidence. Before upload, the agent removes `Authorization` headers, cookies, and API keys from API logs.

## 16. Build order and done checks

Build in this order. Each step must pass its done check before the next step starts.

| Step | Build | Done check |
|---|---|---|
| 1 | Plugin skeleton: `plugin.json` (name `wstack`, displayName `wStack`, userConfig), empty skills | `claude plugin validate ./wstack` passes. `/wstack:start-task` appears in Claude Code. |
| 2 | Task folder and templates | `/wstack:start-task test idea` creates `<tasks_dir>/<date>-test-idea/` with `task.md`, and `work/` with the four `.md` files and frontmatter. |
| 3 | Confirmation | For a rough idea, the agent asks questions one at a time, writes a `spec.md` with all its sections, and stops at `awaiting-approval`. |
| 4 | Execute | After approval, the agent works on the task branch (`task_branch` in `spec.md`), logs steps in `run-log.md`, and stops before a non-undoable step. |
| 5 | Verify checks and failure path | A failing check sends the task back to Execute. After `retry_limit` failures, the status is `waiting-user`. |
| 6 | Reviewer agent | On a sample change with one planted bug, the reviewer agent reports it as a blocking finding. |
| 7 | Task page | `~/.wstack/pages/<task_id>/task.html` has its sections in order, a sticky top navbar, and no horizontal scroll at 375 px width. |
| 8 | Evidence capture and compression | One API check produces a text log. One UI check produces a WebP screenshot and an H.265 video. |
| 9 | Inbox asks | `inbox-post.sh` posts the page and a question; an answer at 390 px comes back through `inbox-read.sh pick`. |
| 10 | Pull request attachments | `gh pr create --attach` shows a JPEG and an H.264 video inline in the PR description, each under 10 MB. |
| 11 | Deliver and audit | Undoable targets ship without asking. A pull request sets `in-review`. `/wstack:start-task --task <task_id>` asks "Merge now?", then merges and deletes evidence. `report.md` lists undo steps. |
| 12 | Phone answers | The Inbox over Tailscale shows the task page and its question card on the phone. |
| 13 | `/wstack:run-retro` | On a week of sample task folders, it lists at least one proposal with task ids and numbers. |

## 17. Check first (not verified)

| # | Item | Why it matters | How to check |
|---|---|---|---|
| 1 | How an agent reads the session token count and writes it into `run-log.md` | `/wstack:run-retro` needs it to find token savings | Check Claude Code docs for usage output, hooks data, or OpenTelemetry. |
| 2 | Whether the rendered pages work at phone width | Layout rules in 10.1 | Open a sample page at 375 px. If the layout breaks, write `templates/mobile.css`. |
| 3 | Whether Obsidian Sync runs only while Obsidian is open | Phone edits reaching the Mac | Edit a note on the phone with Obsidian closed on the Mac, then check the file on disk. |
| 4 | Whether the phone can open a local HTML file through Remote Control | Mobile mode design | Assumed no. Test once. |
| 7 | Whether a plugin skill can run as `/start-task` without the `wstack:` prefix | Command name the user types | Install the plugin and test. If not, use `/wstack:start-task`. |

## 18. Setup to-dos for the user

1. Install plannotator and run `plannotator inbox` once. The plannotator Claude Code plugin is optional: it brings each answer back by itself.
2. For phone answers, run Tailscale on the Mac and the phone, and turn on "Over your tailnet" in the Inbox Settings.
3. Update gh to v2.99.0 or later.
4. Install wStack and fill in the `userConfig` values.

## 19. Later (not in version 1)

- Schedule triggers and event triggers (time of day, new Jira ticket, new email, new file).
- A different value for `retry_limit` after real use.

## Sources

- Claude Code plugin manifest reference: https://code.claude.com/docs/en/plugins-reference
- Claude Code Remote Control: https://code.claude.com/docs/en/remote-control.md
- answer-me-with-html, the source of `scripts/page/`: https://github.com/QingYunA/answer-me-with-html
- Plannotator Inbox: https://plannotator.ai/docs/reference/inbox/
- GitHub CLI `--attach`: https://github.blog/changelog/2026-09-01-github-cli-media-in-issues-pull-requests-and-comments
- GitHub attachment types and limits: https://docs.github.com/en/get-started/writing-on-github/working-with-advanced-formatting/attaching-files
