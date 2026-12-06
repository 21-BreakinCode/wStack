# Questions to the user

Goal: every question that a stage asks the user follows the work_mode of the project.

Read the setting once per stage: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/wstack-mode.sh" status` in `workspace_cwd` and read its `work_mode:` line. `work_mode: away` means "away" below. `work_mode: here` means "here" below. A session on a plugin before 0.29.0 prints `mode: night` for away and `mode: day` for here.

This rule covers a question that has options, a question about an unclear spec, and a question about a choice inside the work. It does not cover the approval of the spec, a non-undoable step, or a guard ask. Those stay stops for the user in every setting. One exception: step 7 of `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/confirmation.md` approves a spec with a low undo rating in work_mode away. In work_mode away, a non-undoable step that no rule places goes to the `wstack:risk-judge` agent. The ship ask of the task page follows "away" only. With `work_mode: away`, "Ship stop" in `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/verify.md` answers it. In work_mode here, it waits for the user on the task page.

## away

Do not ask. Hooks enforce this in a task session: the guard denies `AskUserQuestion`, and the Stop hook blocks a reply that ends with a question, except at the stops above. Answer the question yourself:

1. Pick the option that the spec, the contract brief, and the code already favor. If none favors one, pick the option that keeps the work local and easy to undo.
2. Append one row to `$task_dir/away-decisions.md`. If a task from before 0.29.0 has `night-decisions.md`, append to that file instead. If the file is missing, write the table head first:

   ```
   | Topic | Decision | Options with pros and cons | Impact scope |
   |---|---|---|---|
   ```

   Topic is the question. Decision is the pick and its why. Options holds every option with its pros and cons. Impact scope starts with `high`, `medium`, or `low`. Then it names what the pick touches and its undo. Write each cell on one line, and write each `|` in a cell as `\|`.
3. Write a `step` line in `run-log.md` with the time from `date -u +%Y-%m-%dT%H:%M:%SZ`, the stage that asks (for example `execute`), and the topic.
4. Go on with the work. The Decisions section of the task page shows the rows sorted by impact, so the user reads every answer in one place.

## here

Questions go to the Plannotator Inbox as question cards, with the task page attached. Nothing runs while the task waits. `<n>` is 1 for the first question file of the task, then 2, 3, and so on. Set `$active` from the stage that asks: `confirmation` gives `design`, and `execute` and `verify` give `develop`.

1. Write each question that is open now into `$task_dir/ask-<n>.md`, one `:::question` block each. Give 2 to 6 choices. Write the context in one to three short sentences under the question. Mark your pick with a `Recommended:` line, and keep the choices in their natural order:

   ```
   :::question
   Which path does the retry take?

   Retries now share the jobs queue, so one slow endpoint delays every job.

   - [ ] Retry in the worker — keeps the API fast
   - [ ] Retry in the API — simpler, slower responses

   Recommended: Retry in the worker
   :::
   ```

   For options that differ in a picture, put each picture in its choice: `- [ ] A — ![alt](/abs/path.png) what it means`.
2. Set `$work_dir` to `/tmp/wstack-evidence/<task_id>/page/`, and run `mkdir -p "$work_dir"`. Then run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/build-task-page.sh" --task-dir "$task_dir" --work-dir "$work_dir" --page "$HOME/.wstack/pages/<task_id>/task.html" --active "$active"`. If it exits non-zero, tell the user the stderr text and go on: the Inbox ask needs no new page.
3. Ask with the ask file `$task_dir/ask-<n>.md` as "Post the ask" in `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/inbox.md` says. The typed words are the choice labels. If `inbox-post.sh` exits non-zero, ask with the AskUserQuestion tool instead.
4. Read the answer as "Read the answer" in inbox.md says, with the caller `ask-<n>`. Apply each decision. A question with no answer stays open in the Inbox: if it matters, ask it in the chat. Write each question and its answer in `run-log.md`. An answer that the user types in the chat, or gives with AskUserQuestion, counts the same way.
5. Run `mv "$task_dir/ask-<n>.md" "$task_dir/ask-<n>.done.md"`, so the next question file gets a new number. Go on.
