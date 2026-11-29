# Pause and continue as clean jobs

Date: 2026-11-29. Status: design, waiting for the user's approval. Ships in wStack 0.13.0, after the final-review fix wave and before Task 31 of the local stack plan.

## Intent

A pause today kills work in the middle. On 2026-11-29 `/wstack:pause-work` stopped a final reviewer before it wrote its report, so the next session ran the 10-minute review again from zero. The note also depends on Claude: it points at `~/.claude/projects/.../memory/` and at a log under `~/.claude/jobs/<id>/tmp/`, it names agents by Claude task ids, and it gives `/wstack:` commands.

The user wants three things:

1. Rename `/wstack:resume-work` to `/wstack:continue-work`.
2. A pause finds every running background agent and shell and brings each one to a clean stop. When the pause ends, nothing runs, and the work can go on later without loss.
3. The most important one: a pause is a clean job. A fresh agent with no memory of the session picks it up. The agent can be Claude or another tool.

## Terms

- Job: the handoff that a pause writes. It is a folder.
- Job file: `job.md` in the job folder. It is the entry point for any agent.
- Checkpoint: a file that a running agent writes at the request of the pause. It holds the partial results and the steps the agent has left.
- Full brief: everything a fresh agent needs to run a stopped job again from the start. It holds the whole dispatch prompt and a copy of each file that the prompt names and that lives outside the repository.
- Source agent: the agent that ran `/wstack:pause-work`.

## Goals

- At the end of `/wstack:pause-work`, no agent, shell, or process of the session still runs. The one exception is a process that the pause lists and the user keeps.
- A running agent gets up to 3 minutes to write a checkpoint before the pause stops it.
- Any agent continues the job from the job folder alone, with no `/wstack:` command and no access to the source agent's private files.
- The job file lists the source agent's own context paths, for an agent that can read them.
- `/wstack:continue-work` continues a job in Claude Code with the same steps that the job file gives to any agent.

## Non-goals

- A live transfer of a running agent to another tool. Stopped work starts again from a checkpoint or a full brief.
- A change to the herdr flow of `scripts/resume-task.sh`.
- A pause of another session. The user uses the two skills on their own, in any session, like a standalone skill. So a pause stops only the subagents, shells, and processes of its own session. Each herdr session runs its own `/wstack:pause-work`. A herdr task worker that this session launched goes under "Still running" with its pane name.
- An alias for `/wstack:resume-work`. It is removed.

## Anti-goals

- A job that looks complete but needs a file only the source agent can read. That is the failure this design exists to prevent.
- A secret copied into a job folder in the vault.
- A pause that kills a process of another session.

## Approaches

The user picked approach 1.

1. Job folder in `~/.wstack/jobs/<folder name>-<YYYYMMDD-HHMMSS>/`, with `job.md`, `agents/`, and `files/`. A task pause writes the same layout to `<task folder>/pause/`. The cost: a person hands another agent a folder path, not one file.
2. One `job.md` with every brief, report, and log inline. It is easy to paste into any agent. The 2026-11-29 job holds four review reports, a 4300-line log, and three ledgers. Inline, that is too large for a prompt.
3. Job folder inside the repository at `.wstack/jobs/`. Any agent opened in the repository sees it. But it needs a `.gitignore` entry. It can leak into a commit of a public repository. A pause outside a git repository has no place to write.

For the clean stop the user picked "checkpoint, then stop" over two others. "Wait for each to finish" makes a pause take 10 minutes or more. "Stop now, record the brief" loses partial work. The user added a rule for an agent that does not stop within 3 minutes. The next agent runs it again from the start. So its full brief must hold the full context.

The user also asked about stale jobs and `/private/tmp`. macOS empties `/tmp` at every restart, and a job must outlive a restart. So jobs stay in `~/.wstack/jobs/`, with the cleanup rule below.

## Design

### Job folder layout

```text
~/.wstack/jobs/<folder name>-<YYYYMMDD-HHMMSS>/     session pause
<vault>/<tasks dir>/<task id>/pause/                task pause
  job.md
  agents/<name>.md            checkpoint written by the agent
  agents/<name>-brief.md      full brief, for an agent that did not stop in time
  files/<copied files>        files outside the repository that the job needs
```

Paths inside the job folder are relative to `job.md`, so a rename of the folder keeps them valid. Paths outside the job folder are absolute.

### job.md

The job file starts with steps that any agent follows. It then holds the fields of today's note, plus three new sections.

```md
# Job: <goal in a few words>

## How to continue (any agent)

1. Take the job: rename this folder to `<name>.continued-<YYYYMMDD-HHMMSS>` (task pause: `pause-<time>`), so no one picks it up twice.
2. Read this whole file.
3. Compare the git state below with the repository. Report each difference. Do not reset, stash, or discard anything.
4. Read each file under "Read first". Paths that start with `files/` or `agents/` are inside this folder.
5. For each entry under "Stopped agents", read its brief. If it has a checkpoint, go on from the checkpoint. If not, run the brief again from the start. You can do the work yourself or give it to a new agent of your own.
6. For each entry under "Stopped shells", run the command again in its folder.
7. Go on with "Next steps" in order.

## Job

- time:
- folder: <abs path>      (the exact form `- folder: <path>`, the lookup reads it)
- status before the pause: <task pause only>
- goal:
- done:
- in progress:
- next steps:
- git state:

## Read first
<one path per line: repository paths absolute, copies as files/...>

## Stopped agents
<per agent: name, what it was doing, `agents/<name>.md` or `agents/<name>-brief.md`>

## Stopped shells
<per shell: the command, its folder, why it stopped>

## Still running
<each process the pause saw and did not stop, with its pid, or none>

## Source agent context (optional)
<the source agent's private paths: transcript, memory files, plan files. Only some agents can read them. The job does not depend on them.>
```

### Pause steps

1. Find the context (session or task pause), as today.
2. Create the job folder and write `job.md` with the job fields, before anything stops. A failed stop still leaves a job.
3. Stop agents at a clean spot. Send each running background agent this message: "Pause: write your partial results and your open steps to `<abs job folder>/agents/<name>.md`. Then stop." Wait until each file exists, up to 3 minutes in total. A new script `scripts/pause-wait.sh <seconds> <file>...` waits and prints the files that did not appear. Stop each agent with TaskStop after its file appears. Then write `agents/<name>-brief.md` for every stopped agent: the whole dispatch prompt and a copy of each outside file it names (my call: a checkpoint alone lacks the spec and rules the agent worked from). An agent with no checkpoint runs again from the brief alone. If a compaction removed the prompt from the source agent's context, read it from the first user message of that agent's transcript.
4. Stop shells. A background shell that ends within the same 3 minutes is left to end. A longer one is stopped, and its command and folder go under "Stopped shells". The traced-process rules (a) and (b) and the playwright-cli rule of today stay as they are.
5. Copy files. Each file under "Read first" that is outside the repository goes into `files/`. Example: a log under `~/.claude/jobs/<id>/tmp/`. Each copied text file goes through `scripts/redact-log.sh`, for a session pause and a task pause alike. A binary file or a file with a secret-looking name (`.env`, `*.pem`, `*token*`) is not copied. "Read first" lists it by its absolute path, marked "not copied" (my call).
6. Fill "Source agent context". For Claude, this means the transcript found by `scripts/lib/transcripts.sh`, the memory files the session used, and the plan files.
7. Finish `job.md`: read the git state again and fill "Stopped agents", "Stopped shells", and "Still running". For a task pause, set `paused_from` and `status: paused` and add the run-log line, as today.
8. Clean up stale jobs (rule below), then tell the user the job path and the continue command.

### continue-work

`/wstack:continue-work [<job folder or job.md>]` replaces `resume-work`.

- With no argument, it finds the jobs of the current folder in `~/.wstack/jobs/`, and the old notes in `~/.wstack/pauses/`, newest first. `scripts/list-pause-notes.sh` reads both places.
- A task pause hands off to `/wstack:start-task --task <id>`, as today. The `paused` row of `start-task` reads `skills/continue-work/SKILL.md`.
- For a job folder, it follows the "How to continue" steps of `job.md`. Then it restores the task status (task pause) and renames the folder.
- An old note (`~/.wstack/pauses/*.md` or `<task>/pause.md`) gets today's resume steps, so a pause written before 0.13.0 still continues.

### Stale job cleanup

- At each run, `/wstack:pause-work` deletes `~/.wstack/jobs/*.continued-*` folders and `~/.wstack/pauses/*.resumed-*.md` notes older than 14 days. The deletion uses a script with a fixed root and a name pattern, never a variable glob in skill text.
- A job that no one continued is never deleted on its own. The pause lists each one older than 30 days and asks the user to delete or keep it.
- A task pause lives in the task folder and goes into the archive with the task.

### Rename

`skills/resume-work/` becomes `skills/continue-work/`. Every live reference changes. The files are `README.md`, `CLAUDE.md`, `docs/spec.md`, `skills/start-task/SKILL.md`, and `skills/pause-work/SKILL.md`. The tests are `tests/test_skills.sh`, `tests/test_docs.sh`, and `tests/test_pause_resume_blocks.sh`. `CHANGELOG.md` gets a 0.13.0 entry, and older entries keep the old name. Old design docs under `docs/superpowers/` keep the old name, because they record history.

## Constraints

- Scripts follow `CLAUDE.md`: `#!/usr/bin/env bash`, `set -euo pipefail`, bash 3.2, quoted paths.
- The repository is public. Examples use made-up names only.
- A task job folder sits in the vault, which a sync service can copy. So copied logs go through the redactor.

## Calls made after the builder check

- First plan task: a spike of 10 minutes or less. It sends a message to a running background agent and records whether the agent acts on it before it ends. If the agent does not, the pause writes briefs only and skips the 3-minute wait, and `pause-wait.sh` is not built.
- The continuing agent renames the job folder as its first step, so two agents never take the same job. A failure after the rename leaves the folder in place, and a person passes its path to `continue-work`. So step 7 of "How to continue" moves to step 1.
- For a task, the current pause is `<task folder>/pause/` (new) or `<task folder>/pause.md` (old), whichever exists. The `paused` row of `start-task` reads both.

## Left to the builder

- The exact text of the checkpoint message, and how `pause-wait.sh` polls.
- How `continue-work` decides that a job is old-format or new-format.
- The test split between `tests/test_skills.sh` (skill text) and a new script test for `pause-wait.sh` and the cleanup script.
