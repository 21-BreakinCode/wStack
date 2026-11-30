# Questions to the user

Goal: every question that a stage asks the user follows the `decision:` setting of the project.

Read the setting once per stage: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/wstack-mode.sh" status` in `workspace_cwd` and read its `decision:` and `device:` lines. `decision: sleep` and `away: on` mean the same thing here. A line that reads `not set` counts as `interact`.

This rule covers a question that has options, a question about an unclear spec, and a question about a choice inside the work. It does not cover the approval of the spec, a non-undoable step, or a guard ask. Those stay stops for the user in every setting. Away mode handles a non-undoable step with the `wstack:risk-judge` agent.

## sleep

Do not ask. Answer the question yourself:

1. Pick the option that the spec, the contract brief, and the code already favor. If none favors one, pick the option that keeps the work local and easy to undo.
2. Append one row to the table under `## Decisions` in `$task_dir/review.md`. If the section has no table, write the table head first:

   ```
   | Time | Stage | Question | Options | Picked | Why |
   |---|---|---|---|---|---|
   ```

   `Time` comes from `date -u +%Y-%m-%dT%H:%M:%SZ`. Write each cell on one line, and write each `|` in a cell as `\|`.
3. Go on with the work. The review page shows the table, so the user reads every answer in one place.

## interact

Ask the user with the AskUserQuestion tool, one question at a time.

If the options differ in a flow, a request path, a service call, a state change, or a file structure, show them first:

1. Write a draft to `$HOME/.wstack/pages/<task_id>/decision-<n>.md`. `<n>` is 1 for the first question of the task, then 2, 3, and so on. The title is the question. Write one section for each option. Each section holds a diagram in a fenced block and one line on what the option trades off.
2. Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/render-page.sh" "$HOME/.wstack/pages/<task_id>/decision-<n>.md" "$HOME/.wstack/pages/<task_id>/decision-<n>.html"`. If it exits non-zero, ask the question without the page.
3. With `device: mobile`, publish the page by `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/mobile.md` with `$page` set to that HTML file. Else run `open "<the HTML file>"`.
4. Ask the question. Name the page path or the artifact URL in the question text.
