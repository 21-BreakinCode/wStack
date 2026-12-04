---
name: build-task-page
description: Use only inside a wStack task session, to build the task page.
user-invocable: false
---

# Task page

Build `task.html` in `$HOME/.wstack/pages/<task_id>/` from the files in `$task_dir`, the `work/` folder of the task. The page has one section for each step: Design, Develop details, Review points, and Decisions. A sticky bar at the top links to each section. Only the active section holds an ask. `page-head.sh` writes the page title `<task_id>`, the Result panel, and the ship ask "Ship this task?". Never write them into `review.md`.

Set `$work_dir` to `/tmp/wstack-evidence/<task_id>/page/`. Run `mkdir -p "$work_dir"`. The evidence upload and the pull request take only the top-level files of that folder. So the build files in `page/` stay out of both. Set `$active` to the section of the current step: `design`, `develop`, or `review`.

## Steps

1. For `--active develop`, check that `review.md` has these five headings in this order: `## Findings`, `## Decisions`, `## Evidence`, `## Diagram`, `## Guided diff`. For a blog or video task, the fifth heading is `## Before and after`. Keep the line `<!-- wstack:diagram -->` under `## Diagram`. Follow `${CLAUDE_PLUGIN_ROOT}/templates/page-guide.md` for the draft (rules 1 to 10, and the task row of its page shapes).
2. For `--active develop`, write `diagram.excalidraw` into `$task_dir`. The file is Excalidraw JSON with an `elements` array. Pick the diagram by what changed.
   - Structure changed: draw an architecture delta. Show the parts before and after the change.
   - Logic changed and structure did not: draw a sequence or a flowchart.
   - Keep the labels short. The page shows the diagram at phone width.
3. Build the page. To put a question in the active section, write it as an ask panel into a file, and add `--ask <file>`.

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/build-task-page.sh" --task-dir "$task_dir" --work-dir "$work_dir" --page "$HOME/.wstack/pages/<task_id>/task.html" --active "$active"
   ```

4. Read the exit code.
   - Exit 0: the page is at `$HOME/.wstack/pages/<task_id>/task.html` and fits at 375 px. Give the user the link that `bash "${CLAUDE_PLUGIN_ROOT}/scripts/page-url.sh" "$HOME/.wstack/pages/<task_id>/task.html" <anchor>` prints, with the anchor of the active section: `design`, `develop-details`, or `review-points`. If `mobile` is `true` in `spec.md`, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/phone-link.sh" "$HOME/.wstack/pages/<task_id>/task.html"`. Exit 0: put its `link:` line in the next reply. Exit 3: tell the user the last three lines of its output (why, the start command, and the Tailscale note), and go on. Any other exit: tell the user the stderr line, and go on. The task never stops because of the phone link.
   - Exit 1 with a message about the diagram: `diagram.excalidraw` is broken. Fix the JSON and run step 3 again.
   - Exit 1 with a number on the last line: the page is wider than 375 px. Find the wide table or code block in the task files. Shorten it and run step 3 again.
   - Exit 2: a tool is missing or failed. Read the message, then stop with that reason, as in "Stop for the user" in `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/verify.md`.
5. Read the warnings. If one says `diagram not rendered`, the network or the browser failed. The page still built, and the Develop details section says why. Tell the user in the next reply. Do not retry in a loop.

## Rules

- Never write an `.svg` file into the vault. The build writes `diagram.svg` into `$work_dir`.
- The page needs `playwright-cli` and network access to `cdn.jsdelivr.net` for the diagram.
- The page title is `<task_id>`. Pass `"<task_id>"` as the title to `reply-pick.sh`.
