# Pause and Continue Jobs Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `/wstack:pause-work` writes a job folder that any fresh agent can continue, after it brings each background agent and shell to a clean stop. `/wstack:resume-work` becomes `/wstack:continue-work`.

**Architecture:** Three small scripts carry the parts that tests can pin: waiting for checkpoint files, copying files into a job with redaction, and pruning stale jobs. `list-pause-notes.sh` learns the job folder. The two skills hold the agent steps and call the scripts.

**Tech Stack:** bash 3.2 scripts, Markdown skills, bash test files with `tests/_assert.sh`.

**Spec:** `docs/superpowers/specs/2026-11-29-pause-continue-jobs-design.md`

## Global Constraints

- Every script starts with `#!/usr/bin/env bash` and `set -euo pipefail`, runs on `/bin/bash` 3.2, and quotes every path variable.
- Python code uses the standard library only and runs on Python 3.9.
- Skills name bundled files only as `${CLAUDE_PLUGIN_ROOT}/...`.
- The repository is public. Test fixtures use made-up names only (example-service, worker-a, Acme).
- Tests that touch `~/.wstack` set `HOME` to a temp folder.
- Session job folder: `~/.wstack/jobs/<folder name>-<YYYYMMDD-HHMMSS>/`. Task job folder: `<task folder>/pause/`.
- Job layout: `job.md`, `agents/<name>.md` (checkpoint), `agents/<name>-brief.md` (full brief), `files/` (copies).
- A taken session job is renamed `<name>.continued-<YYYYMMDD-HHMMSS>`. A taken task job is renamed `pause-<time>` (the note `time` with `:` replaced by `-`).
- Checkpoint wait: 3 minutes in total (180 seconds).
- Prune: delete continued jobs and resumed notes older than 14 days. List jobs no one took that are older than 30 days.
- `job.md` keeps the line form `- folder: <abs path>`.
- Markdown text follows the simple-english lint hook, which checks each `.md` write.

## Review Focus

1. A folder name with spaces (`/tmp/x/my repo`). Every script and the lookup handle it. Pinned in Task 2 and Task 3.
2. Two pauses in the same second for the same folder. The second pause never writes into the first job. Pinned in Task 2 (`mkdir` without `-p` on the job folder, exit 3).
3. A symlink inside `~/.wstack/jobs/` that points outside it. Prune never deletes through it. Pinned in Task 2.
4. A copied log with a secret in a task job (the vault syncs). The copy holds no secret, and a redaction failure leaves no partial file. Pinned in Task 3.
5. A pause written before 0.13.0 (`~/.wstack/pauses/*.md` or `<task>/pause.md`). `continue-work` still continues it. Pinned in Task 4.

---

### Task 1: Spike, message delivery to a running background agent (controller)

The controller runs this in its own Claude Code session, because it needs the Agent and SendMessage tools. It is throwaway. No commit.

- [ ] **Step 1:** Dispatch a background agent with this prompt: "Run `bash -c 'for i in 1 2 3 4 5 6 7 8 9 10; do date; sleep 20; done'` ten times, one Bash call each. If you get a message that starts with `Pause:`, follow it and stop."
- [ ] **Step 2:** After about 30 seconds, send it with SendMessage: "Pause: write the word checkpoint to `<scratchpad>/spike-checkpoint.md`. Then stop."
- [ ] **Step 3:** Within 3 minutes, look for the file.
- [ ] **Step 4:** Record the result as a ruling in `.superpowers/sdd/2026-11-29-pause-continue-jobs/progress.md`. If the file appeared, Task 5 keeps the wait. If not, Task 5 drops the message and the wait, and Task 3 drops `pause-wait.sh`.

### Task 2: Job lookup and prune scripts

**Files:**
- Modify: `scripts/list-pause-notes.sh`
- Create: `scripts/prune-jobs.sh`
- Test: `tests/test_list_pause_notes.sh` (extend), `tests/test_prune_jobs.sh` (new)

**Interfaces:**
- Produces: `list-pause-notes.sh <abs folder>` prints one path per line, newest first by the name time, across both places. A job prints `<job folder>/job.md`. An old note prints its `.md` path. A path that ends in `/job.md` is the new format.
- Produces: `prune-jobs.sh [--now <YYYYMMDD-HHMMSS>]`. The root is fixed at `$HOME/.wstack`. It deletes each continued job folder and resumed note older than 14 days and prints `deleted <path>` for it. It prints `stale <path>` for each open job older than 30 days. Ages come from the time in the name, not the file time. Exit codes: 0 on success, 2 on a bad argument.
- Produces: a session job folder is created only with `mkdir` (no `-p`) on its final path. Task 5 uses that rule. An existing folder means exit 3 for the caller.

- [ ] **Step 1: Write the failing tests.** In `tests/test_list_pause_notes.sh` add, with `HOME` in a temp folder and the folder `/tmp/x/my repo`:
  - `jobs and old notes of the folder list newest first`: a job `my repo-20261129-100000/job.md` and a note `my repo-20261128-100000.md`, both with `- folder: /tmp/x/my repo`. Output is the job.md path, then the note path.
  - `a continued job is skipped`: `my repo-20261129-100000.continued-20261129-110000/job.md` prints nothing.
  - `a job of another folder is skipped`: `- folder: /tmp/x/other` prints nothing.

  In `tests/test_prune_jobs.sh`, with `--now 20261129-120000`:
  - `a continued job of 15 days is deleted`: `jobs/a-20261101-000000.continued-20261114-000000/` is gone and `deleted` names it.
  - `a continued job of 13 days stays`: `.continued-20261116-130000` stays.
  - `a resumed note of 15 days is deleted`: `pauses/a-20261101-000000.resumed-20261114-000000.md`.
  - `an open job of 31 days is listed, not deleted`: `jobs/a-20261029-000000/` stays and prints `stale`.
  - `a symlink is never followed`: `jobs/b-20261101-000000.continued-20261101-000000` is a symlink to a folder outside `$HOME/.wstack` with a file in it. The target file stays.
  - `a bad --now exits 2`.
  - `no ~/.wstack exits 0 with no output`.

- [ ] **Step 2: Run them and make sure they fail.** Run: `bash tests/test_list_pause_notes.sh` and `bash tests/test_prune_jobs.sh`. Expected: the new asserts FAIL.

- [ ] **Step 3: Implement.** In `list-pause-notes.sh`, also read `$HOME/.wstack/jobs/*/job.md`. Skip a folder name that holds `.continued-`. Match the `- folder:` line as today. Sort both kinds by the 15-character time at the end of the name. In `prune-jobs.sh`, match names with a fixed regex. Compute the age from the name time with `date -j -f %Y%m%d-%H%M%S` (BSD) and a GNU fallback. Skip a symlink (`[ -L ]`). Remove a folder with `rm -rf -- "$HOME/.wstack/jobs/$name"`, and only after its name matches the regex.

- [ ] **Step 4: Run the tests under both shells.** Run: `bash tests/test_list_pause_notes.sh && /bin/bash tests/test_list_pause_notes.sh && bash tests/test_prune_jobs.sh && /bin/bash tests/test_prune_jobs.sh`. Expected: `Failed: 0` for each.

- [ ] **Step 5: Commit.** `git add scripts/list-pause-notes.sh scripts/prune-jobs.sh tests/test_list_pause_notes.sh tests/test_prune_jobs.sh && git commit -m "feat: pause jobs are found and pruned by name time"`

### Task 3: Copy and wait scripts

**Files:**
- Create: `scripts/job-copy.sh`, `scripts/pause-wait.sh`. The Task 1 ruling decides whether `pause-wait.sh` is built.
- Test: `tests/test_job_copy.sh`, `tests/test_pause_wait.sh`

**Interfaces:**
- Produces: `job-copy.sh <job folder> <file>...` copies each text file to `<job folder>/files/<basename>` through `scripts/redact-log.sh`. A name clash gets a `2-`, `3-` prefix. It prints `copied<TAB><source><TAB>files/<name>` or `not copied<TAB><source><TAB><reason>`. Reasons: `binary`, `secret name`, `missing`. Secret names are `.env`, `.env.*`, `*.pem`, `*.key`, and names that hold `token` or `secret` (case-insensitive). Exit codes: 0 on success, 1 on a failed redaction (no partial file stays), 2 on a bad argument.
- Produces: `pause-wait.sh <seconds> <file>...` looks for the files every 2 seconds, up to the time limit. Exit codes: 0 means each file exists, 1 means the limit passed (it prints each missing file, one per line), 2 means a bad argument.

- [ ] **Step 1: Write the failing tests.**
  - `test_job_copy.sh` asserts:
    - `a log with a token is copied redacted`: the source holds `Authorization: Bearer FAKE_TOKEN_123`. The copy does not hold `FAKE_TOKEN_123`.
    - `a binary file is not copied`: the source is `printf '\000\001'`.
    - `.env and worker-a.pem are not copied`.
    - `two files named report.md get report.md and 2-report.md`.
    - `a missing file prints not copied missing`.
    - `a job folder with spaces works`.
    - `a redaction failure leaves no partial file`: `WSTACK_REDACT` points at a stub that exits 1.
  - `test_pause_wait.sh`: `files that exist exit 0 at once`, `a file made after 2 seconds exits 0` (create it from a background subshell inside the test, then `wait`), `a file that never appears exits 1 after the limit and prints its path` (limit 3), `a bad seconds value exits 2`.

- [ ] **Step 2: Run them and make sure they fail.** Run: `bash tests/test_job_copy.sh` and `bash tests/test_pause_wait.sh`. Expected: FAIL, no script.

- [ ] **Step 3: Implement both scripts.** `job-copy.sh` reads `WSTACK_REDACT` (default `<script dir>/redact-log.sh`). A non-empty file that fails `LC_ALL=C grep -qI ''` is binary. The script redacts into a temp file in the job folder. It moves the temp file into place only after a successful redaction.

- [ ] **Step 4: Run the tests under both shells.** Expected: `Failed: 0` for each file under `bash` and `/bin/bash`.

- [ ] **Step 5: Commit.** `git add scripts/job-copy.sh scripts/pause-wait.sh tests/test_job_copy.sh tests/test_pause_wait.sh && git commit -m "feat: pause copies job files redacted and waits for checkpoints"`

### Task 4: Rename to continue-work and read job folders

**Files:**
- Move: `skills/resume-work/` to `skills/continue-work/` (`git mv`)
- Modify: `skills/continue-work/SKILL.md`, `skills/start-task/SKILL.md:83`, `skills/pause-work/SKILL.md` (the continue command only), `README.md`, `CLAUDE.md`, `docs/spec.md`
- Test: `tests/test_skills.sh:6,27,56,70,79-85`, `tests/test_docs.sh:70`, `tests/test_pause_resume_blocks.sh`

**Interfaces:**
- Consumes: `list-pause-notes.sh` output (Task 2). A path that ends in `/job.md` is the new format.
- Produces: `continue-work` Step 3 restore block. For a task with a `$task_dir/pause/` folder, it renames that folder to `$task_dir/pause-<time>/`. Otherwise it renames `$task_dir/pause.md` to `pause-<time>.md` as today. The status restore is unchanged.
- Produces: the `paused` row of `start-task` reads `${CLAUDE_PLUGIN_ROOT}/skills/continue-work/SKILL.md`. Its note is `$task_dir/pause/job.md`. With no such file, its note is `$task_dir/pause.md`.

- [ ] **Step 1: Write the failing tests.**
  - In `test_pause_resume_blocks.sh`, set `resume_skill` to `skills/continue-work/SKILL.md`. Add for each shell: `a task job folder is renamed to pause-<time>` (make `$task_dir/pause/job.md`, run the block, `pause-$note_time/job.md` exists and `pause/` is gone), and keep the old `pause.md` cases.
  - In `test_skills.sh`, change `resume-work` to `continue-work` in the skill lists and asserts, and add: `continue-work follows the How to continue steps of a job.md`, `continue-work still reads an old pause note`, `continue-work renames a session job folder to .continued-<time> first`, `no live file names resume-work` (`grep -rl resume-work skills scripts README.md CLAUDE.md docs/spec.md` prints nothing).
  - In `test_docs.sh:70`, the README names `/wstack:continue-work`.

- [ ] **Step 2: Run them and make sure they fail.** Run: `bash tests/test_skills.sh; bash tests/test_pause_resume_blocks.sh; bash tests/test_docs.sh`. Expected: the new asserts FAIL.

- [ ] **Step 3: Implement.** `git mv skills/resume-work skills/continue-work`. Set `name: continue-work` and the usage line. In "Find the note", a `/job.md` path is a job. For a session job, the first step renames the folder, then the skill follows the "How to continue" steps of `job.md`. An old note keeps today's Steps 1-4. Update the references in `start-task`, `pause-work`, `README.md`, `CLAUDE.md` (the user-invoked skill list), and `docs/spec.md`. Older design docs and old CHANGELOG entries keep the old name.

- [ ] **Step 4: Run the tests under both shells.** Run each of the three files under `bash` and `/bin/bash`. Expected: `Failed: 0`.

- [ ] **Step 5: Commit.** `git add -A skills tests README.md CLAUDE.md docs/spec.md && git commit -m "feat: resume-work becomes continue-work and reads job folders"`

### Task 5: pause-work writes a clean job

**Files:**
- Modify: `skills/pause-work/SKILL.md`, `docs/spec.md` (the pause section), `README.md` (the pause lines)
- Test: `tests/test_skills.sh:69-93`

**Interfaces:**
- Consumes: `job-copy.sh`, `pause-wait.sh` (Task 3), `prune-jobs.sh` and the `mkdir` rule (Task 2), the continue command (Task 4), the Task 1 ruling.
- Produces: `job.md` with the sections of the spec, in this order: `## How to continue (any agent)`, `## Job`, `## Read first`, `## Stopped agents`, `## Stopped shells`, `## Still running`, `## Source agent context (optional)`.

- [ ] **Step 1: Write the failing asserts in `test_skills.sh`.**
  - `pause-work writes job.md before it stops anything` (the "write the job" heading comes before the "stop agents" heading).
  - `pause-work names both job locations` (`~/.wstack/jobs/<current folder name>-<YYYYMMDD-HHMMSS>/` and `$task_dir/pause/`).
  - `job.md holds the seven sections in order` (each heading above, in order).
  - `How to continue takes the job first and never resets` (step 1 holds `.continued-`, and the text holds `Do not reset, stash, or discard anything.`).
  - `pause-work asks each agent for a checkpoint and waits 180 seconds` (`Pause: write your partial results` and `pause-wait.sh 180`). The Task 1 ruling decides whether this assert stays.
  - `pause-work writes a full brief for every stopped agent` (`agents/<name>-brief.md` and `every stopped agent`).
  - `pause-work copies outside files with job-copy.sh` and `lists source agent context` (`job-copy.sh`, `transcripts.sh`, `${CLAUDE_SESSION_ID}`).
  - `pause-work prunes stale jobs and asks about stale ones` (`prune-jobs.sh` and `stale`).
  - `pause-work pauses only its own session` (`only the subagents, shells, and processes of this session`).
  - Keep the trace, playwright-cli, `/tasks`, and refusal asserts. Change the note-path and field asserts to the job form.

- [ ] **Step 2: Run them and make sure they fail.** Run: `bash tests/test_skills.sh`. Expected: the new asserts FAIL.

- [ ] **Step 3: Rewrite the steps of `skills/pause-work/SKILL.md`** in the spec order:
  1. Find the context.
  2. Write the job.
  3. Stop agents at a clean spot.
  4. Stop shells and traced processes. Keep today's rules and blocks word for word, so `test_pause_resume_blocks.sh` still runs the trace block.
  5. Copy files.
  6. Fill the source agent context.
  7. Finish `job.md` and the task status.
  8. Prune.
  9. Tell the user.

   The checkpoint message is: "Pause: write your partial results and your open steps to `<abs job folder>/agents/<name>.md`. Then stop." The brief holds the whole dispatch prompt. If the context lost it, the skill reads the first user message of the agent's transcript (`transcript_subagent_files` in `scripts/lib/transcripts.sh`). Update the pause parts of `docs/spec.md` and `README.md`.

- [ ] **Step 4: Run the tests under both shells.** Run: `bash tests/test_skills.sh && /bin/bash tests/test_skills.sh && bash tests/test_pause_resume_blocks.sh && bash tests/test_docs.sh`. Expected: `Failed: 0`.

- [ ] **Step 5: Live check (controller).** In a scratch folder, start one background agent with a slow loop. Run `/wstack:pause-work`. Make sure that the job folder has `job.md` and a brief. After a passed spike, it also has a checkpoint. Then make sure that `/wstack:continue-work` in a new session finds the job.

- [ ] **Step 6: Commit.** `git add skills/pause-work/SKILL.md docs/spec.md README.md tests/test_skills.sh && git commit -m "feat: pause-work stops work at a clean spot and writes a job any agent can continue"`

The 0.13.0 CHANGELOG entry for this feature goes in with Task 31 of the local stack plan.
