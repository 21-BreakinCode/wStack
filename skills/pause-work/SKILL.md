---
name: pause-work
description: Pause the work of this session. Bring each background agent and shell to a clean stop, and write a job that any agent can continue.
disable-model-invocation: true
---

# pause-work

Usage: `/wstack:pause-work [--task <task_id>] [--handover <note path>]`. It works in any Claude Code session. Compacting a conversation does not stop background agents or shells, so run this skill before you close the computer.

A pause writes a job. A job is a folder with a `job.md` file. A fresh agent with no memory of this session continues from that folder alone. The agent can be Claude or another tool. The pause stops only the subagents, shells, and processes of this session. Each other session runs its own `/wstack:pause-work`.

## Config

Resolve each value in this order. Take the first one that is set and is not a literal `${user_config...}` text.

- Vault path: the shell variable `WSTACK_VAULT_PATH`, then `EVAL_WSTACK_VAULT_PATH`, then `${user_config.vault_path}`.
- Tasks folder: `WSTACK_TASKS_DIR`, then `EVAL_WSTACK_TASKS_DIR`, then `${user_config.tasks_dir}`, then `Workflow/Tasks`.

Print the shell variables in one call:

```sh
printf '%s\n' \
  "VAULT_PATH WSTACK=${WSTACK_VAULT_PATH:-} EVAL=${EVAL_WSTACK_VAULT_PATH:-}" \
  "TASKS_DIR WSTACK=${WSTACK_TASKS_DIR:-} EVAL=${EVAL_WSTACK_TASKS_DIR:-}"
```

If a value is a relative path, make it absolute with `cd <value> && pwd`. If no vault path is set and the user gave `--task`, ask the user for the vault path and stop. If no vault path is set and there is no `--task`, this is a session pause: go to "Step 1". Each Bash call is a new shell. Start each Bash call with `vault=<abs path>; tasks_dir=<value>; scripts="${CLAUDE_PLUGIN_ROOT}/scripts"`.

## Find the context

1. With `--task <task_id>`, this is a task pause. The task root is `$vault/$tasks_dir/<task_id>`. `$task_dir` is `$(source "$scripts/lib/task-dir.sh" && work_dir_of "$vault/$tasks_dir/<task_id>")`, as in `start-task`. If it has no `spec.md`, tell the user and stop.
2. Without `--task`, run `bash "$scripts/list-open-tasks.sh" --vault "$vault" --tasks-dir "$tasks_dir"`. Each line is `task_id`, `status`, `workspace_cwd`, and `folder`, split by tabs. Pick the lines whose `workspace_cwd` is the current directory (`pwd`). Of those, keep the tasks for which your context shows that you ran `/wstack:start-task --task <id>` (or its work mode) in this session. If you keep one task, this is a task pause for it, and `$task_dir` is `work_dir_of` of its `folder`, from `$scripts/lib/task-dir.sh`, because `folder` is the task root. If you keep more than one, ask the user which task to pause, or this session only. If you keep none but picked at least one line, ask the user once: "Pause task <id>, or this session only?" with each picked id, and follow the answer. A repository root can be the `workspace_cwd` of a task that this session never touched.
3. If no line has the current directory as its `workspace_cwd`, this is a session pause.
4. For a task pause, read the status: `(source "$scripts/lib/frontmatter.sh" && fm_get "$task_dir/spec.md" status)`. If status is `paused`, tell the user the task is already paused. If status is `delivered` or `cancelled`, tell the user the task is closed. In both cases do not write a task job and do not change the status. Go on as a session pause: start at "Step 1", then still run "Step 2" in its normal place and report what you stopped. The job goes to `~/.wstack/jobs/`, so each agent still gets the checkpoint message and a brief. The task status stays as it is.

## Step 1: write the job

### Find the handover note

A pause can link one handover note of `/wstack:handover`. The job stays the agent view. The note gets a short block, the view for a person, with a link to the job. A pause that links no note writes nothing into the vault.

1. With `--handover <note path>`, make the path absolute. If the file does not exist, tell the user and stop. That file is the linked note.
2. Without the flag and with no vault path, link no note.
3. Without the flag, look for the live handover note of the current branch. Run this in one Bash call:

   ```sh
   export LIFEOS_ROOT="$vault"
   branch="$(git rev-parse --abbrev-ref HEAD)" \
     && org="$(bash "$scripts/handover/resolve-org.sh")" \
     && service="$(bash "$scripts/handover/resolve-service.sh" "$PWD" "$org")" \
     && python3 "$scripts/handover/pause_link.py" find "$vault/01Project/$org/${service#*|}/handover" "$branch"
   ```

   It prints each live note of the service whose `branch:` frontmatter equals the current branch. If it prints one line, that note is the linked note. If it prints two or more lines, ask the user which note to link, or none. If it prints nothing or fails, link no note.

### Write the job folder

Write the job before you stop anything, so a failed stop still leaves a job.

- Session pause: the job folder is `~/.wstack/jobs/<current folder name>-<YYYYMMDD-HHMMSS>/`. Take the time from `date +%Y%m%d-%H%M%S`.
- Task pause: the job folder is `$task_dir/pause/`.

For a session pause, create the folder in one Bash call:

```sh
mkdir -p ~/.wstack/jobs
job_dir="$HOME/.wstack/jobs/<current folder name>-<YYYYMMDD-HHMMSS>"
mkdir "$job_dir"
mkdir "$job_dir/agents"
```

If the folder exists, the plain `mkdir` fails. Then take a new time and try again.

A task `pause/` folder counts only while the task status is `paused`. Here the status is never `paused`, because "Find the context" step 4 refused that case. So an existing `$task_dir/pause/` is from a pause that did not finish. The block renames it to `pause-abandoned-<YYYYMMDD-HHMMSS>/` and keeps it as history. If it prints `renamed`, tell the user. For a task pause, create the folder in one Bash call. Start the call with `task_dir=<abs task folder>`.

```sh
job_dir="$task_dir/pause"
abandoned_dir="$task_dir/pause-abandoned-$(date +%Y%m%d-%H%M%S)"
if [ -d "$job_dir" ] && [ ! -e "$abandoned_dir" ]; then
  mv "$job_dir" "$abandoned_dir"
  echo "renamed $job_dir to $abandoned_dir"
fi
mkdir "$job_dir"
mkdir "$job_dir/agents"
```

If the plain `mkdir` fails, run the block again.

Write `$job_dir/job.md` from this template. Fill "## Job" and "## Read first" from your own context and from git. Write `pending` under the other sections. Later steps fill them.

```md
# Job: <goal in a few words>

## How to continue (any agent)

1. Take the job: rename this folder to `<folder name>.continued-<YYYYMMDD-HHMMSS>`, so no one picks it up twice.
2. Read this whole file.
3. Compare the git state below with the repository. Report each difference. Do not reset, stash, or discard anything.
4. Read each file under "Read first". Paths that start with `files/` or `agents/` are inside this folder.
5. For each entry under "Stopped agents", read its brief. If it has a checkpoint, go on from the checkpoint. If not, run the brief again from the start. You can do the work yourself or give it to a new agent of your own.
6. For each entry under "Stopped shells", run the command again in its folder.
7. Go on with "Next steps" in order.

## Job

- time: <ISO time from `date -u +%Y-%m-%dT%H:%M:%SZ`>
- folder: <the current folder, absolute path>
- status before the pause: <task pause only: the status from "Find the context" step 4>
- goal: <the goal of the session in one or two lines>
- done: <what is finished>
- in progress: <the step you were on>
- next steps: <the next steps, in order>
- handover: <absolute note path>
- git state: <for the current repository and for every worktree the session used: path, branch, HEAD, uncommitted paths from `git -C "<path>" status --porcelain`, or none>

## Read first

<one path per line: repository paths absolute, copies as files/...>

## Stopped agents

## Stopped shells

## Still running

## Source agent context (optional)
```

For a task pause, replace step 1 of "How to continue" with these two steps. Then number the next steps from 3.

```md
1. Take the job: rename this folder to `pause-<time>`, with the `time` field below and `:` replaced by `-`. In wStack, `/wstack:start-task --task <task_id>` does this rename and the status step below. An agent outside wStack does both by hand.
2. In `<abs task folder>/spec.md`, set `status` to the `paused_from` value and clear `paused_from`.
```

- Write the `- handover:` line only when "Find the handover note" picked a note. It must keep exactly that form. `/wstack:start-task --continue` and `prune-jobs.sh` read it.
- The line `- folder: <path>` must keep exactly that form. `/wstack:start-task --continue` finds a session job by it.
- Paths inside the job folder are relative to `job.md`. Paths outside it are absolute.
- Leave the uncommitted work where it is. Do not commit, stash, or discard it.

## Step 2: stop background work

List every background agent and background shell this session started. Use your own context. If the ListAgents tool is available, use it to find the subagents. A compaction can remove the task ids from your context. Then tell the user to open `/tasks`. It lists everything running in the background. The user stops what they pick there.

### Stop agents at a clean spot

1. If no background agent runs, go to "Stop shells and traced processes". Give each running agent a short name of letters, digits, and `-`. Its checkpoint file is `<abs job folder>/agents/<name>.md`.
2. Send each running agent this message with the SendMessage tool: "Pause: write your partial results and your open steps to `<abs job folder>/agents/<name>.md`. Before you write it, stop your own background shells. Then stop."
3. Wait for the checkpoints in one Bash call: `bash "$scripts/pause-wait.sh" 180 <each checkpoint file>`. It waits up to 3 minutes in total. If it exits 1, it prints the files that did not appear.
4. Stop each agent with the TaskStop tool. Also stop an agent that wrote its checkpoint.
5. Write `agents/<name>-brief.md` for every stopped agent. It holds the whole dispatch prompt and a list of each outside file the prompt names. "Step 3" copies those files. An agent with no checkpoint runs again from its brief alone.
6. If a compaction removed a dispatch prompt from your context, read it from the agent's transcript. List the transcripts with `(source "$scripts/lib/transcripts.sh" && transcript_subagent_files "${CLAUDE_SESSION_ID}")`. The first user message of the transcript holds the prompt.

### Stop shells and traced processes

1. Leave a background shell that ends within the 3 minutes of the wait. Stop a longer one with the TaskStop tool. Note its command, its folder, and why it stopped.
2. Look for processes the session started that outlive its tools: test runs, `playwright-cli` sessions, and dev servers. A path match alone is not a trace, because other sessions run in the same repository. A process is traced to this session only in one of two cases.
   - (a) Its parent chain reaches the Claude process of this session.
   - (b) This session started it with a named Bash call. Its command line matches that call. Its working folder is the current folder or a worktree this session used. To read the working folder, run `lsof -a -p <pid> -d cwd -Fn`. The line that starts with `n` holds it.

   A process that an earlier Bash call started with `&` has parent 1 after that call ends, so rule (a) does not find it. Judge a process with parent 1 by rule (b). If your context no longer shows the Bash call that started it, do not stop it. List it and ask the user.

   Run this in one Bash call. It lists the candidates with the answer for rule (a). Replace `<path>` with the current folder, then with each worktree path.

   ```sh
   session_pid="$(ps -o ppid= -p $$ | tr -d ' ')"
   reaches_session() {  # <pid>
     walk="$1"
     while [ -n "$walk" ] && [ "$walk" -gt 1 ]; do
       [ "$walk" = "$session_pid" ] && return 0
       walk="$(ps -o ppid= -p "$walk" | tr -d ' ')"
     done
     return 1
   }
   ps -axo pid=,command= | grep -F -- "<path>" | grep -v "grep -F" | while read -r pid command; do
     [ "$pid" = "$session_pid" ] && continue
     if reaches_session "$pid"; then echo "traced $pid $command"; else echo "other $pid $command"; fi
   done
   ```

   Stop each `traced` process with `kill <pid>`. Never stop a direct child of `$session_pid` that is not a shell. It is an MCP or LSP server. If an `other` process meets rule (b), stop it. Leave every other process alone. Run the command again to check.
3. Stop the browser sessions of `playwright-cli`. Its browser daemon runs detached as `node …/cliDaemon.js <session>`, with no folder path, so the search above does not find it. Run `ps -axo pid=,command= | grep -F 'cliDaemon.js '`. The word after `cliDaemon.js` is the session name. Stop a session that this session opened. When `ps -p <pid>` prints nothing for a session named `wstack-width-<pid>` or `wstack-excalidraw-<pid>`, the script that opened it is gone. Stop that session too. Stop a session with `cd "$(mktemp -d)" && playwright-cli -s <session> close`, not with `kill`. Leave every other session alone.
4. List every process and session you saw and did not stop.

## Step 3: copy files

Copy each file outside the repository that the job needs. These are the outside files under "Read first" and the outside files that a brief names. Also read each checkpoint and each brief. Copy each absolute path that a checkpoint or a brief names outside the repository and outside the job folder. A checkpoint can name a scratch file that only the stopped agent can read. Run `bash "$scripts/job-copy.sh" "<abs job folder>" <file>...`. It copies text files into `files/` through the redactor. It prints one line per file, split by tabs: `copied`, the source, and `files/<name>`. Or it prints `not copied`, the source, and a reason.

- For a `copied` line, write `files/<name>` in place of the source path in `job.md`, in the brief, and in the checkpoint. Add each `files/<name>` under "Read first".
- For a `not copied` line, keep the absolute path and add `(not copied: <reason>)`.
- If it exits 1, stderr names the file whose redaction failed. List that file as not copied. Then run the script again for the files after it.
- If it exits 2, fix the arguments and run it again.

## Step 4: fill the source agent context

Under "Source agent context (optional)", list your own private paths as absolute paths. Do not copy them. Only some agents can read them, and the job does not depend on them. For Claude, list these:

- The transcripts, from `(source "$scripts/lib/transcripts.sh" && transcript_main_files "${CLAUDE_SESSION_ID}" && transcript_subagent_files "${CLAUDE_SESSION_ID}")`.
- The memory files the session used.
- The plan files the session used.

## Step 5: finish job.md

1. Read the git state again with `git -C "<path>" status --porcelain` and `rev-parse HEAD` for each path, and replace the `git state` field, because stopped work can change the files.
2. Under "Stopped agents", write for each agent its name and what it was doing. Add `agents/<name>-brief.md`. If the checkpoint exists, also add `agents/<name>.md`.
3. Under "Stopped shells", write for each shell the command, its folder, and why it stopped.
4. Under "Still running", write each process and session that is still running, with its pid. If nothing runs, write `none`.
5. Replace each `pending` that is left with `none`.
6. Redact the job, for a task job and a session job alike. A task job sits in the vault, and a sync service can copy it. The block runs `redact-log.sh` over `job.md` and every file under `agents/`. It redacts each file into a temp file and moves the temp file into place only on success. Run it in one Bash call:

   ```sh
   job_dir="<abs job folder>"
   { printf '%s\n' "$job_dir/job.md"; find "$job_dir/agents" -type f; } | while IFS= read -r redact_target; do
     redacted_temp="$(mktemp)"
     if bash "$scripts/redact-log.sh" "$redact_target" "$redacted_temp"; then
       mv "$redacted_temp" "$redact_target"
     else
       rm -f "$redacted_temp"
       echo "redaction failed: $redact_target"
     fi
   done
   ```

   For each `redaction failed` line, tell the user that the file is not redacted. Name the file.
7. For a task pause only, set the status and add a log line:

```sh
bash "$scripts/frontmatter-set.sh" "$task_dir/spec.md" paused_from "<status before the pause>"
bash "$scripts/frontmatter-set.sh" "$task_dir/spec.md" status paused
```

Append `- <ISO time> pause <in progress>` to `$task_dir/run-log.md` under `## Steps`. If `$task_dir/state.json` exists, also write its handoff block:

```sh
python3 "$scripts/task-state.py" handoff "$task_dir" --stage paused --next '<the first of the next steps>'
```

8. If a note is linked, write the pause block into it. The status is the `in progress` field in one line. The next step is the first of the `next steps`. Run this in one Bash call:

   ```sh
   python3 "$scripts/handover/pause_link.py" pause "<abs note path>" "<abs job folder>" '<status>' '<next step>'
   ```

   It writes the block between `<!-- wstack:pause -->` and `<!-- /wstack:pause -->` under `## Where it stands` at the end of the note. A later pause replaces the block. Text outside the markers never changes. If it exits 1, the note has more than one block or a broken block. Tell the user, and leave the note alone.

9. Write `job.json` next to `job.md`. It holds the same handoff block as the task, plus the stopped agents and shells, in a form that `task-state.py check` proves. `job.md` stays for people. `task-state.py` is the only writer of `job.json`. Take each text from the redacted `job.md`, so `job.json` holds no secret. Pass `--agent` once for each stopped agent name, and `--shell` once for each stopped shell as `<command> in <folder>`. For a task pause with `$task_dir/state.json`, add `--task-dir "$task_dir"`. The task fields then come from `state.json`. For a task pause with no `state.json`, an old task, skip this step. A session pause has no `--task-dir`, and its task fields are null.

   ```sh
   python3 "$scripts/task-state.py" job "<abs job folder>" --next '<the first of the next steps>' --agent '<name>' --shell '<command> in <folder>'
   ```

   If it exits non-zero, show its stderr text to the user. It names the broken field. `job.md` still holds the job.

## Step 6: prune old jobs

Run `bash "$scripts/prune-jobs.sh"`. It deletes continued jobs and resumed notes older than 14 days, and prints `deleted <path>` for each. It prints `stale <path>` for each open job older than 30 days. For each `stale <path>` line, ask the user to delete or keep that job. If the user says delete, run `rm -rf -- "<path>"` with the exact printed path. If `prune-jobs.sh` fails, report its error and go on. The job is already written.

## Step 7: tell the user

Tell the user the job folder, what you stopped, and anything still running. If a note is linked, name the note. Give the continue command. For a session pause, it is `cd '<folder>' && claude '/wstack:start-task --continue <job folder>'`, with the `folder` field of `job.md`. For a task pause, it is `cd '<workspace_cwd>' && claude '/wstack:start-task --task <task_id>'`. Write each path as is inside the single quotes, with no backslash. Inside double quotes a backslash stays in the path, so the pasted path does not exist. `/wstack:start-task --continue` prints the same command for a task job. To continue with any other agent, give it the job folder. It reads `job.md` and follows "How to continue". After a refusal, also tell the user the reason, and that the task status stays as it is.
