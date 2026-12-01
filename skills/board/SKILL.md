---
name: board
description: Show every open RD (a task session), the ones that wait for the user first, write a snapshot page, and close finished workspaces. With --watch, open a live monitor of the RDs, their tools, and their subagents.
disable-model-invocation: true
---

# board

## Config

Resolve each value in this order. Take the first one that is set and is not a literal `${user_config...}` text.

- Vault path: the shell variable `WSTACK_VAULT_PATH`, then `EVAL_WSTACK_VAULT_PATH`, then `${user_config.vault_path}`.
- Tasks folder: `WSTACK_TASKS_DIR`, then `EVAL_WSTACK_TASKS_DIR`, then `${user_config.tasks_dir}`, then `Workflow/Tasks`.

Read the shell variables with `echo "${WSTACK_VAULT_PATH:-}" "${EVAL_WSTACK_VAULT_PATH:-}"`. Read the other shell variables the same way. If no vault path is set, ask the user for it and stop.

If the vault path is relative, make it absolute with `cd <value> && pwd`.

In this file `$vault` is the vault path, `$tasks_dir` is the tasks folder, and `$scripts` is `${CLAUDE_PLUGIN_ROOT}/scripts`.

## Watch mode

If the user passes `--watch`, do only these steps and stop. Skip the Steps section.

1. Build the command `bash "$scripts/board-watch.sh" --vault "$vault" --tasks-dir "$tasks_dir"`.
2. If the shell variable `HERDR_ENV` is `1`, run `herdr pane split --current --direction down --no-focus` and read the new pane id from `.result.pane.pane_id` in its JSON reply. Run `herdr pane run <pane id> '<the command>'`. Wrap the whole command in single quotes once, and write each inner path in double quotes. If the vault path holds a `'`, write each `'` as `'\''` inside the single-quoted command. Print the pane id and `herdr pane close <pane id>`. If the variable `WSTACK_HERDR_SESSION` is set, write `--session $WSTACK_HERDR_SESSION` right after `herdr` in each herdr command.
3. If `HERDR_ENV` is not `1`, print the command and tell the user to run it in another terminal.

The monitor shows each open RD with its stage, the tool it calls now, and each running subagent with its tool. It refreshes every 3 seconds. Ctrl-C ends it.

## Steps

1. Set `$rows` to the output of `bash "$scripts/board.sh" --vault "$vault" --tasks-dir "$tasks_dir"`. If it fails, print its stderr and stop. If `$rows` is empty, tell the user that no RD is open and stop.
2. Print one table for each group, in this order: `needs you`, `stalled`, `stopped`, `working`, `paused`, `finished`, `other`. Skip a group with no row. The columns are task, stage (`status`), herdr, last step, changes, age, and goal. A `stopped` row shows the resume command `/wstack:start-task` (resume mode) in its herdr column. A `stalled` row shows `idle <idle_minutes>m` in its herdr column. A `working` row with herdr `unknown` says `unknown`.
3. Under each table that has rows with a workspace id other than `n/a`, print `herdr workspace focus <id>` for each of those rows.
4. Set `$draft` to `mktemp "${TMPDIR:-/tmp}/board.XXXXXX"`. Read it, then write the same tables into it with the Write tool. Follow `${CLAUDE_PLUGIN_ROOT}/templates/page-guide.md` for the draft (rules 1, 4, 7, and 9). Set `$board_dir` to `$vault/$(dirname "$tasks_dir")/Board`. Run `mkdir -p "$board_dir"`. Run `bash "$scripts/render-page.sh" "$draft" "$board_dir/board.html"`. Print the page path. If the render fails, print its stderr and go on. Exit code 1 means the page is too wide. It still exists, so print its path.
5. If `finished` rows exist, ask once which to close: task names, `all`, or `none`. End the reply and wait. Any answer that is not a list of names or `all` means `none`.
6. For each task to close, read `workspace_cwd` from its `spec.md` and take the workspace id from its row. If `workspace_cwd` is empty, skip the task and say so.
   - Run `git -C <workspace_cwd> rev-parse --path-format=absolute --git-dir` and the same with `--git-common-dir`. If the two paths differ, the workspace has a worktree. Run `git -C <workspace_cwd> status --porcelain`. If it fails or prints anything, skip the task and say why. Otherwise run `herdr worktree remove --workspace <id>`.
   - If the two paths are the same, or `workspace_cwd` is not a git directory, run `herdr workspace close <id>`.
   - If the variable `WSTACK_HERDR_SESSION` is set, write `--session $WSTACK_HERDR_SESSION` right after `herdr`.
   - If a close command fails, report that task as skipped with the first line of its stderr, and go on.
7. Report what was closed and what was skipped, each with its reason.
