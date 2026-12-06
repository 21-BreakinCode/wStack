# Continue a paused job

Usage: `/wstack:start-task --continue [<job folder, job.md, handover note, or note path>]`. It works in any Claude Code session. `/wstack:pause-work` writes the jobs. A job is a folder with a `job.md`. An old note is `~/.wstack/pauses/*.md` or `<task folder>/pause.md`, written before 0.13.0. A handover note is a note of `/wstack:handover`. A pause can link one, and then the note holds a pause block with a link to the job.

## Config

`/wstack:start-task` reads this file by path, so `${CLAUDE_PLUGIN_ROOT}` and `${user_config...}` in it are not replaced. Reuse the `$vault`, `$tasks_dir`, and `$scripts` that start-task resolved. If start-task found no vault path, skip the task lookup. Each Bash call is a new shell. Start each Bash call with `vault=<abs path>; tasks_dir=<value>; scripts=<scripts folder>`.

## Find the note

1. With a path, use it. A folder path means its `job.md`. A path that ends in `/job.md` is a job. If the path does not exist, say so and stop. A job in a folder named `pause` that has a `spec.md` beside it is a task job. A note named `pause.md` that has a `spec.md` in its folder is a task note. Any other job or note is a session job or a session note. For a task job, set `$task_dir` to the folder that holds `pause/`. For a task note, set `$task_dir` to the folder of `pause.md`. The task id is `task_id` in `$task_dir/spec.md`.
   A `.md` path that is not `job.md`, is not named `pause.md`, and is not under `~/.wstack/pauses/` is a handover note. Run `python3 "$scripts/handover/pause_link.py" state "<abs note path>"`. If it prints `paused <job folder>` or `continued <job folder>`, use that job folder as the path, and go on as for a job. If it prints `missing`, the note links no job folder that exists. Then read the note and show the user the TL;DR, To-Be, and Acceptance Criteria sections as the job. Go on from there, and stop following this file.
2. Without an argument, look for both kinds. Run `bash "$scripts/list-open-tasks.sh" --vault "$vault" --tasks-dir "$tasks_dir"`. Look at the lines whose `workspace_cwd` is the current directory (`pwd`). The task notes are in `work_dir_of` of their folders (from `$scripts/lib/task-dir.sh`), because `folder` is the task root. A folder holds either `pause/job.md` or `pause.md`. If the task status is not `paused`, skip its folder. Run `bash "$scripts/list-pause-notes.sh" "$(pwd)"`. It prints the session jobs and old session notes of the current folder, newest first. A line that ends in `/job.md` is a job. Any other line is an old note.
3. If only one kind exists, use it. For session lines, use the first line. If it printed more than one line, tell the user which one you use and list the others. If there is more than one task note, list them and ask the user which one to resume.
4. If both kinds exist, list them and ask the user which one to resume.
5. If you found no note, tell the user there is nothing to resume and stop.
6. For a task note, hand the task off and stop. A file read by path gets no configuration values, so do not run the steps below in this session. Read `workspace_cwd` with `(source "$scripts/lib/frontmatter.sh" && fm_get "$task_dir/spec.md" workspace_cwd)`. Tell the user to run `cd '<workspace_cwd>' && claude '/wstack:start-task --task <task_id>'`, with the path as is inside the single quotes and no backslash. Its `paused` row runs Steps 1-3 in that session. If `pwd` is already `<workspace_cwd>`, say that `/wstack:start-task --task <task_id>` in this session also works. When start-task reads this file, it starts at Step 1, so this step does not run there.
7. For a session job, check its `job.json` first, as "Read job.json first" says. Then take the job, before you follow any step of `job.md`. If the folder name already holds `.continued-`, the job was taken before. Then do not rename it, and tell the user that the job was taken before. If not, rename its folder to `<name>.continued-<time>` with `mv`, so no other agent takes it. `<name>` is the folder name, and `<time>` comes from `date +%Y%m%d-%H%M%S`. Then read `job.md` in the renamed folder. If it holds a `- handover: <note path>` line, mark the note as continued with `python3 "$scripts/handover/pause_link.py" continue "<note path>" "<abs job folder>" '<agent>'`. The job folder is the renamed folder, and `<agent>` is your name, for example `Claude`. If the note does not exist, or the command exits 1, tell the user and go on. Then follow its "How to continue (any agent)" steps from step 2, because step 1 is done. Paths inside the folder are relative to `job.md`, so the rename keeps them valid. Steps 1 to 4 below do not run for a session job. If a step fails, the renamed folder stays, so the user passes its path to `/wstack:start-task --continue`. An old note keeps Steps 1 to 4 below.

## Read job.json first

A new job of `/wstack:pause-work` holds `job.json` next to `job.md`. An old job has none. Only `task-state.py` writes it. If the job folder holds `job.json`, run `python3 "$scripts/task-state.py" check "<job folder>/job.json"` before you read `job.md`.

- Exit 1: the file is broken. Show its stderr text to the user. It names the broken field. Stop, and do not take the job. Tell the user to fix or delete `job.json`, and then to run `--continue` again.
- Exit 0: read `job.json` first. Its `handoff` block holds the stage, the next step, the blockers, and the files touched. Its `agents` and `shells` lists name the stopped agents and shells. Then read `job.md` for the rest. When the two differ, `job.json` wins.

With no `job.json`, read `job.md` as before.

## Step 1: compare the git state

Read the `git state` field of the note or of `job.md`. For the repository and each worktree it lists, run `git -C "<path>" rev-parse --abbrev-ref HEAD`, `git -C "<path>" rev-parse HEAD`, and `git -C "<path>" status --porcelain`. Report every difference in branch, HEAD, uncommitted paths, and worktrees. Do not discard, reset, or stash anything.

If a path in the note does not exist, for example a moved folder or another Mac, say so. Keep the note. Ask the user before you go on.

## Step 2: show the note

For a task job, check its `job.json` first, as "Read job.json first" says. Show the user the goal, done, in progress, and next steps of the note. Read each file under `read first on resume`, or under "Read first" in `job.md`. For a task job, also read each entry under "Stopped agents" as the "How to continue" steps say. For a task job, do not follow the rename or status steps of `job.md`. Step 3 does them. If a listed file does not exist, say so, keep the note, and ask the user before you go on.

## Step 3: mark the note as used

- Task note: read the status and `paused_from` first, with `(source "$scripts/lib/frontmatter.sh" && fm_get "$task_dir/spec.md" status)` and the same command for `paused_from`. Does the status read `paused` while `paused_from` is empty? Then ask the user for the status now, before the block below runs. Start the block with `user_status=<answer>`. If the status is `paused`, the block restores the old status. It leaves any other status alone. Then it clears `paused_from` and renames the note, so the history stays and the next pause starts clean.

  ```sh
  set -e
  current_status="$(source "$scripts/lib/frontmatter.sh" && fm_get "$task_dir/spec.md" status)"
  if [ "$current_status" = paused ]; then
    old_status="${user_status:-$(source "$scripts/lib/frontmatter.sh" && fm_get "$task_dir/spec.md" paused_from)}"
    bash "$scripts/frontmatter-set.sh" "$task_dir/spec.md" status "$old_status"
  fi
  bash "$scripts/frontmatter-set.sh" "$task_dir/spec.md" paused_from ""
  if [ -d "$task_dir/pause" ]; then
    mv "$task_dir/pause" "$task_dir/pause-<time>"
  else
    mv "$task_dir/pause.md" "$task_dir/pause-<time>.md"
  fi
  ```

  A task job is the folder `$task_dir/pause/`. It becomes `pause-<time>/`. An old task note `pause.md` becomes `pause-<time>.md`. `<time>` is the `time` field of the note or of `job.md`, with `:` replaced by `-`. If `job.md` of a task job holds a `- handover: <note path>` line, mark the note as continued after the block: run `python3 "$scripts/handover/pause_link.py" continue "<note path>" "$task_dir/pause-<time>" '<agent>'`, with your name as `<agent>`. If the status is not `paused`, tell the user that the block left it alone. A failed write stops the block, so `paused_from` and the note stay. Then print the stderr text, ask the user for a valid status, and run the block again with `user_status=<answer>`.
- Session job: Step 6 item 7 did the rename. Nothing runs here.
- Old session note: rename it to `<name>.resumed-<time>.md` with `mv`, so the next resume does not pick it again. `<time>` comes from `date +%Y%m%d-%H%M%S`.

## Step 4: continue

This step is for an old session note. A session job goes on with the "How to continue" steps of its `job.md`. Go on from the first of the next steps. For a task note, start-task goes on after Step 3 with the restored status.
