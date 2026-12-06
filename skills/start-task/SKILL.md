---
name: start-task
description: Start, continue, or resume a wStack task. Confirm the spec, execute, verify, deliver.
disable-model-invocation: true
---

# start-task

Pick the mode from the arguments.

| Arguments | Mode |
|---|---|
| `--task <task_id>` | work |
| `--continue [<job folder, job.md, handover note, or note path>]` | continue |
| `--light <idea>` or `--full <idea>` | launch, with a size flag |
| any other text | launch |
| none | resume |

## Config

Resolve each value in this order. Take the first one that is set and is not a literal `${user_config...}` text.

- Vault path: the shell variable `WSTACK_VAULT_PATH`, then `EVAL_WSTACK_VAULT_PATH`, then `${user_config.vault_path}`.
- Tasks folder: `WSTACK_TASKS_DIR`, then `EVAL_WSTACK_TASKS_DIR`, then `${user_config.tasks_dir}`, then `Workflow/Tasks`.
- Retry limit: `WSTACK_RETRY_LIMIT`, then `EVAL_WSTACK_RETRY_LIMIT`, then `${user_config.retry_limit}`, then `3`.
- Local-only evidence repos: `WSTACK_LOCAL_EVIDENCE_ONLY_REPOS`, then `EVAL_WSTACK_LOCAL_EVIDENCE_ONLY_REPOS`, then `${user_config.local_evidence_only_repos}`, then empty. The value is a comma list of `owner/repo`.
- Pull request media limit in MB: `WSTACK_PR_MEDIA_MAX_MB`, then `EVAL_WSTACK_PR_MEDIA_MAX_MB`, then `${user_config.pr_media_max_mb}`, then `10`.

Print every config shell variable in one call:

```sh
printf '%s\n' \
  "VAULT_PATH WSTACK=${WSTACK_VAULT_PATH:-} EVAL=${EVAL_WSTACK_VAULT_PATH:-}" \
  "TASKS_DIR WSTACK=${WSTACK_TASKS_DIR:-} EVAL=${EVAL_WSTACK_TASKS_DIR:-}" \
  "RETRY_LIMIT WSTACK=${WSTACK_RETRY_LIMIT:-} EVAL=${EVAL_WSTACK_RETRY_LIMIT:-}" \
  "LOCAL_EVIDENCE_ONLY_REPOS WSTACK=${WSTACK_LOCAL_EVIDENCE_ONLY_REPOS:-} EVAL=${EVAL_WSTACK_LOCAL_EVIDENCE_ONLY_REPOS:-}" \
  "PR_MEDIA_MAX_MB WSTACK=${WSTACK_PR_MEDIA_MAX_MB:-} EVAL=${EVAL_WSTACK_PR_MEDIA_MAX_MB:-}"
```

Use the printed values in the order above. If no vault path is set, ask the user for it and stop.

If a value is a relative path, make it absolute with `cd <value> && pwd`.

In this file `$vault` is the vault path, `$tasks_dir` is the tasks folder, and `$scripts` is `${CLAUDE_PLUGIN_ROOT}/scripts`.

`$task_dir` is the `work/` folder of the task. `$task_root` is `$(source "$scripts/lib/task-dir.sh" && task_root_of "$task_dir")` and holds `task.md`. For a new task, it is the parent of `$task_dir`. An old task has no `work/`, so both are the same folder. The task id is the name of `$task_root`. In every wStack skill and agent, "task folder" and `<task folder>` mean `$task_dir`, the `work/` folder. Besides `work/`, the task root holds only `task.md`.

## Launch mode

The argument is a rough idea. Run these steps in order.

1. Run `bash "$scripts/preflight.sh" base`. If it exits 1, print its output and stop. The output holds the install commands.
2. Pick the work type: `code`, `ops`, `thinking`, `blog`, `video`, or `contract`. If the idea asks to set up, create, or rebuild a service contract, pick `contract`.
3. Pick the slug. Write 2 to 4 English words from the idea, lowercase, joined by hyphens. It starts with a letter, holds only `a-z`, `0-9`, and `-`, and has 32 characters at most. For an idea in another language, use English words for its meaning.
4. If this session entered a worktree with `EnterWorktree`, call `ExitWorktree` with `action: "keep"` first. After step 3, pick the repository for a `code` or `contract` task. Use the git repository of the current directory, or a repository that the idea names. Take the path from `git rev-parse --show-toplevel` and `owner/repo` from `gh repo view --json nameWithOwner -q .nameWithOwner`. If the task is `code` or `contract` and no repository exists, ask the user one question and stop until they answer.
5. Run `bash "$scripts/new-task-folder.sh" --vault "$vault" --tasks-dir "$tasks_dir" --slug <slug> --work-type <type> [--repo owner/repo] --idea '<idea text>'`. The idea text is the arguments. Put it in single quotes, and write each `'` in it as `'\''`. If a task folder already has the slug, the script adds `-2`, `-3`, and so on. The last output line is `$task_dir`, the work folder. The task id is the name of its parent folder.
6. Run `bash "$scripts/launch-task.sh" --task-dir "$task_dir" --vault "$vault" [--repo-path <path>]`. Add `--repo-path` only for a `code` or `contract` task with a repository. Show the user each `launch-task:` line on stderr, such as a failed fetch or a failed `poetry install`. Act on the exit code:

| Exit | Meaning | Action |
|---|---|---|
| 0 | ready | The last output line is `workspace_cwd`. For a `code` task, call the `EnterWorktree` tool with `path` set to `workspace_cwd`. If the tool refuses, print `cd "<repo path>" && claude "/wstack:start-task --task <task_id>"` and stop. `<repo path>` is the `--repo-path` value. Then run work mode in this session for the task. |
| 6 | git failed to create the worktree | Print the error from stderr. Stop. |
| 7 | the repository has no `wStack.yaml` | The script cancelled the task. Align the repository now: read `${CLAUDE_PLUGIN_ROOT}/skills/align-contract/SKILL.md` and run its flow with the repository path as the one target. Its Phase 4a still asks the user before any write. If the flow wrote the settings file, run steps 5 and 6 again. Otherwise stop. |
| 8 | this session already holds another open task | The script cancelled the new task. Print stderr. Tell the user to start a fresh Claude session and run the idea there. Stop. |
| 9 | another session of this task is live | Print stderr. Tell the user to continue the task in that session. Stop. |
| 1 | bad input | Print stderr. Stop. |

Size flag: `--light` asks for the light path of a small task, and `--full` forces the normal path. Drop the flag from the idea text. In step 5, add `--size-flag light` or `--size-flag full`. The script writes it as `size_flag` in `spec.md`, and Confirmation reads it in "Task size".

`new-task-folder.sh` writes the idea text under `## Goal` in `spec.md`. Work mode reads the idea there.

## Work mode

The argument is `--task <task_id>`. The task root is `$vault/$tasks_dir/<task_id>`. `$task_dir` is `$(source "$scripts/lib/task-dir.sh" && work_dir_of "$vault/$tasks_dir/<task_id>")`. If that root does not exist and `(source "$scripts/lib/task-dir.sh" && task_dir_of "$vault" "$tasks_dir" <task_id>)` prints a path, tell the user that the task is archived, give the path, and stop.

Enter the task worktree first. Read `work_type` and `workspace_cwd` from `$task_dir/spec.md`. For a `code` task, run steps 5 and 6 of "Resume mode". If this session already runs inside `workspace_cwd`, step 5 skips both.

0. Read the work_mode: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/wstack-mode.sh" status` in `workspace_cwd`. Write the `step` line `work_mode: <work_mode line>, scope: <scope>` in `run-log.md`. Every question of every stage follows `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/decisions.md` with the `work_mode:` line. If its `trial_off:` line names a part, also write the `step` line `trial_off: <part> (trial_tasks <n>)`. That line makes this task a trial task for the retro.
1. Record this session on the task: `bash "$scripts/session-id-add.sh" "$task_dir/spec.md" "${CLAUDE_SESSION_ID}"`. If it exits 3, write the `step` line `session id not available` in `run-log.md`. If it exits with any other non-zero code, write the `step` line `session id not recorded: <first stderr line>`. Go on in every case.
2. Read the status from the frontmatter only: `(source "$scripts/lib/frontmatter.sh" && fm_get "$task_dir/spec.md" status)`.
3. Continue from that stage:

| Status | Stage |
|---|---|
| `drafting`, `awaiting-approval` | Confirmation. Read `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/confirmation.md` and follow it. |
| `executing` | Execute. Read `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/execute.md` and follow it. |
| `paused` | Read `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/continue.md` and follow Steps 1-3 with the note `$task_dir/pause/job.md`. With no such file, the note is `$task_dir/pause.md`. Then continue with the restored status. |
| `waiting-user` | Read the last item of `stopped_for_user` in `run-log.md`. Go on as "Stop items" says for its `stage`. |
| `verifying` | Verify. Read `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/verify.md` and follow it. |
| `awaiting-deliver-approval` | Deliver. Run the `deliver-task` skill and follow its "After the user answers" section. |
| `awaiting-ship` | Ship. Read `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/verify.md` and follow its "After the ship answer" section. |
| `in-review` | Audit. Read `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/audit.md` and follow it with the task id as its argument. |
| `delivered`, `cancelled` | Tell the user the task is closed. Stop. |

Change `status` only with `bash "$scripts/frontmatter-set.sh" "$task_dir/spec.md" status <value>`.

Shell lines run in zsh:

- For a separator line, use `printf '%s\n' ---`, not `echo =====`.
- Write `"${c}:path"`, not `"$c:path"`, because zsh reads `:p` as a modifier.
- Quote a word list or use an array: zsh does not split an unquoted `$var`.

## Waiting for a subagent

This rule applies to every stage. After you dispatch a subagent or start a background command, never end a turn to wait for it while it is not running. If a notice gives a result and says that the agent still waits on its own background work, find out whether the agent still runs. If it does not run, that notice is its result. Go on.

## Stop items

Each time a stage sets `status` to `waiting-user`, it first appends one stop item to `stopped_for_user` in `run-log.md`:

`bash "$scripts/frontmatter-set.sh" --append "$task_dir/run-log.md" stopped_for_user '{"at":"<ISO time>","stage":"<stage>","reason":"<reason>"}'`

With `$task_dir/state.json`, also write the handoff block, so a fresh agent sees the stop:

`python3 "$scripts/task-state.py" handoff "$task_dir" --stage waiting-user --next '<what the user must answer>' --blocker '<reason>'`

If the call exits non-zero, show its stderr text to the user. It names the broken field.

`<ISO time>` comes from `date -u +%Y-%m-%dT%H:%M:%SZ`. The stage is `confirmation`, `execute`, `verify`, `ship`, or `deliver`. A Deliver item also has `"target":"<target>"`, the Target name from the table in the `deliver-task` skill. No other item has `target`.

When the user answers a stop, in the same session or in a resumed task, tell the user the reason of the last item. Then go on by its `stage`:

| Stage | Go on with |
|---|---|
| `confirmation` | "After a stop" in `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/confirmation.md` |
| `execute` | "After the user answers a stop" in `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/execute.md` |
| `verify` | "After the user answers a stop" in `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/verify.md` |
| `ship` | "After the ship answer" in `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/verify.md` |
| `deliver` | The `deliver-task` skill. Follow its "After the user answers" section. |

If `stopped_for_user` is empty, ask the user which stage to resume.

## Continue mode

The argument is `--continue`, with or without a path. Read `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/continue.md` and follow it from "Find the note", with the path or with no argument. Reuse `$vault`, `$tasks_dir`, and `$scripts` from this file, and skip its Config section.

## Resume mode

No arguments.

1. Run `bash "$scripts/list-open-tasks.sh" --vault "$vault" --tasks-dir "$tasks_dir"`. Each line is `task_id`, `status`, `workspace_cwd`, and `folder`, split by tabs. An `in-review` task is in the list, and work mode audits it. Also run `bash "$scripts/list-pause-notes.sh" "$(pwd)"`. It prints the paused session jobs and old session notes of the current folder, newest first.
2. If both lists are empty, tell the user there is no open task. Then run Continue mode with no path. It looks for the paused session jobs of the current folder. If it finds none, it tells the user that there is nothing to resume. Stop.
3. Pick the task. Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/wstack-mode.sh" status` and read its `work_mode:` line. With `work_mode: away`, read `stopped_for_user` in `run-log.md` of `work_dir_of` of each `folder`, from `$scripts/lib/task-dir.sh`. Pick the task with the oldest `at` time. A task with no item comes last. Write the `step` line `resume pick: <task_id>, oldest stop item` in its `run-log.md`. A session job comes after every task. To pick a session job, run Continue mode with its path, and stop this list. In work_mode here, ask the user which task or job to resume. Show the task id and the status of each task, and the path of each job.
4. If `workspace_cwd` of the task does not exist, tell the user that the working folder of the task is gone. Stop.
5. Compare real paths, so a symlink or a subfolder does not count as another folder. First run `pwd -P` and keep its output as the session path. Then the real path of `workspace_cwd` is the output of `(cd "<workspace_cwd>" && pwd -P)`. The subshell keeps the `cd` from moving the folder of this session. If the session path is that path, or starts with that path and a `/`, this session already runs inside `workspace_cwd`. Then skip this step and step 6. If this session runs outside `workspace_cwd` and entered a worktree with `EnterWorktree`, call `ExitWorktree` with `action: "keep"`.
6. For a `code` task (`work_type` in its `spec.md`), call `EnterWorktree` with `path` set to `workspace_cwd`. If the tool refuses, print `cd "<repo path>" && claude "/wstack:start-task --task <task_id>"` and stop. `<repo path>` is the path on the first `worktree` line of `git -C "<workspace_cwd>" worktree list --porcelain`.
7. Run work mode for the task in this session.
