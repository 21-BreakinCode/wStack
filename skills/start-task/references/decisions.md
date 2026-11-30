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

Each question gets a local decision page that waits for the user's answer. Set `$pages` to `$HOME/.wstack/pages/<task_id>`. `<n>` is 1 for the first question of the task, then 2, 3, and so on.

1. Write a draft to `$pages/decision-<n>.md`. The title is the question. Write one section for each option, with one line on what the option trades off. Options can differ in a flow, a request path, a service call, a state change, or a file structure. Then give each section a diagram in a fenced block.
2. Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/render-page.sh" "$pages/decision-<n>.md" "$pages/decision-<n>.html"`. If it exits non-zero, ask the question with the AskUserQuestion tool instead, and stop this rule.
3. With `device: mobile`, a phone cannot reach a server on this computer. Publish the page by `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/mobile.md` with `$page` set to the HTML file. Then ask the question with the AskUserQuestion tool and name the artifact URL in it. Stop this rule.
4. With `device: laptop`, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/decision-ask.sh" "$pages/decision-<n>.html" "$pages/decision-<n>.answer" "<option 1>" "<option 2>" ...`. It opens the page with one button for each option and a field for another answer, and prints the URL. Tell the user the question and the URL in one short line.
5. Wait for the answer: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/pause-wait.sh" 540 "$pages/decision-<n>.answer"` again until it exits 0. Each run waits up to 9 minutes. Do no other work while you wait.
6. Read the answer file. It holds the option text, or `other: <text>` for another answer. Write the question and the answer in `run-log.md`, then go on.
