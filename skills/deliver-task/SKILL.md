---
name: deliver-task
description: Use only inside a wStack task session, to deliver the finished work.
user-invocable: false
---

# Deliver

Goal: ship every target in the spec, write `report.md`, and close the task. Done when `status` is `delivered` or `in-review`, or when the task waits for the user's approval of a non-undoable target.

Set `$task_dir`, `$vault`, and `$scripts` as in the start-task skill. Change every frontmatter field with `frontmatter-set.sh`. Read the spec, `review.md`, and `run-log.md` first.

The Bash blocks in this skill hold placeholders such as `<task folder>`. Write the real value in place of each one. Inside single quotes, write each `'` of a value as `'\''`.

## Start

Two things start Deliver. Verify starts it with `status` as `verifying` and `result` as `pass`. The router starts it with `status` as `awaiting-deliver-approval`, or as `waiting-user` after a Deliver stop.

1. If `status` is `awaiting-deliver-approval` or `waiting-user`, go to "After the user answers".
2. Otherwise run `bash "$scripts/review-check.sh" gate "$task_dir" --check-only`. It recomputes the gate and sets nothing. If it exits non-zero, stop. Tell the user that Verify is not done, and give the stderr text.
3. If `report.md` is not in the task folder, copy `${CLAUDE_PLUGIN_ROOT}/templates/report.md` there and set its `task_id`.
4. Base check, for a `code` task whose `jq -r .handoff.base_commit "$task_dir/state.json"` is a sha: run `bash "$scripts/base-moved.sh" "<workspace_cwd>" <base_commit> [<base_branch>]`. Add `<base_branch>` when `contract-brief.md` has one. A `warning:` line means the base moved since the launch: write it as a `step` line in `run-log.md`, show it to the user, and go on. It never stops Deliver. If the script exits 1, write its stderr as a `step` line and go on.

## Sort the targets

Read `## Deliver targets` in the spec. Match each line to a row of this table. The Target column is the one name of a target. Use that name, never the raw spec text, in every stop item, in every `targets` item of `report.md`, and in every check below.

| Work type | Target | Who sees it | Undo | Approval |
|---|---|---|---|---|
| code | open a pull request | your team | yes | no |
| code | deploy | users of the environment | no | yes |
| thinking, ops | new Obsidian note | only you | yes | no |
| blog | draft on the blog platform | only you | yes | no |
| blog | publish | readers | no | yes |
| contract | write the contract files | only you | yes | no |
| video | rendered file in a folder | only you | yes | no |
| video | upload to a platform | viewers | no | yes |

A target with `yes` in the Approval column needs approval. A target in the spec's `## Non-undoable steps` needs approval too. The user approved the spec, so the pull request target needs no new approval, and that covers the push of `<task branch>`.

A remaining target is a target in the spec's `## Deliver targets`, by its Target name, that has no item with the same `target` value in the `targets` list of `report.md`. Ship only remaining targets. A stop item gives only the reason of a stop. It never decides which targets remain.

Run all remaining targets that need no approval first. Then handle the ones that need approval.

Read the work_mode once, before the first target: run `bash "$scripts/wstack-mode.sh" status` and read its `work_mode:` and `scope:` lines. With work_mode `away` and scope `team`, the morning queue is on. A session on a plugin before 0.29.0 prints `mode: night` for away and `audience: team` for scope team.

With the morning queue on, a target that other people can see is queued. Do not ship it. The scripts and the guard record each queued step themselves, in the morning queue. Append the Target name of each queued target to the `held` list of `report.md`. When a queued target ships, remove its name from `held` again. `held` is the internal name of the key, and it stays so, because `review-check.sh` reads it. The list is a one-line JSON string array, for example `["pull request"]`, because `review-check.sh` fails the gate on any other form. A queued target shows as the exit 4 of `pr-attach.sh` (the text `queued: away`) or a guard deny with the `wStack away:` text. After the last target, set `status` to `waiting-user`, append one stop item for each queued target with `"stage":"deliver"`, its `"target"`, and the reason `morning queue: <target>`, and stop. Keep the worktree while a target waits: do not remove it.

After the stop item, post one Inbox ask "Ship the queued steps?". Write `$task_dir/ask-queue.md` with one `:::question` block, the choices `Ship now` and `Wait`, and the line `Recommended: Wait`. Ask with it as "Post the ask" in `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/inbox.md` says. The typed words are `ship` and `wait`. Deliver never switches the work_mode to here itself: only the user does. An answer of `Ship now` resumes the task, and "Queued targets" in "After the user answers" says what Deliver does next. Name the task page in the reply, as the link that `bash "$scripts/page-url.sh" "$HOME/.wstack/pages/<task_id>/task.html" develop-details` prints: with the green stack run of Verify, it is the last step of a queued task. Shipping needs the user's Ship answer: the Inbox click or a typed `ship`.

`pr-attach.sh` exit 4 means queued: the morning queue is on, so the pull request target is queued.

## Ship a target that needs no approval

### Pull request

1. Work in `workspace_cwd`. Take `<slug>` from the task id without its date prefix.
2. `<task branch>` is `task_branch` in the frontmatter of `spec.md`, or `wstack/<slug>` when it is empty. Run `git push -u origin <task branch>`. If it fails, stop as in "Stop".
3. Write the pull request body to `$task_dir/pr-body.md`: the goal, what changed, the review result, and the evidence links from `review.md`. Use the `capture-evidence` skill's rule for text logs: put them in the body as text. Run `bash "$scripts/repo-is-local-only.sh" "<repo>" "<local_evidence_only_repos>"`. Exit 0 means the repository is listed: leave the text logs out of the body.
4. Run `bash "$scripts/pr-attach.sh" --task-id <task_id> --title "<title>" --body-file "$task_dir/pr-body.md" --max-mb <pr media limit> --head <task branch> --repo "<repo>" --local-only-repos "<local_evidence_only_repos>" <evidence files>`. Take both values from the Config list in the start-task skill. If `<task branch>` already has an open pull request, the script prints its URL and creates nothing. For a listed repository, `pr-attach.sh` attaches nothing and says why. The evidence files are the top-level media files in `/tmp/wstack-evidence/<task_id>/`, never the files in its subfolders. `pr-attach.sh` makes the GitHub copies. Add `--base <default branch>` when the repository default is not what `gh` picks.
5. Act on the exit code.
   - Exit 0: take the pull request URL from the last URL in the output. If the output says `attachment upload failed`, say so in the report. If the output says `attachments skipped`, say why in the report.
   - Exit 3: the pull request does not exist. Stop as in "Stop". A retry runs `pr-attach.sh --head` again, which finds an open pull request first. Never create a second pull request.
   - Exit 1 or 2: read stderr. Stop as in "Stop".
6. Record the target: `bash "$scripts/frontmatter-set.sh" --append "$task_dir/report.md" targets '{"target":"open a pull request","url":"<url>","undo":"gh pr close <number>"}'`. `<number>` is the number at the end of the URL.

### Obsidian note

Execute already wrote the note in `$vault`. Never write it again. Record it: `{"target":"new Obsidian note","url":"<absolute note path>","undo":"delete the note <absolute note path>"}`.

### Blog draft and rendered video file

Make the draft or the file. Record its URL or path and the undo, which is to delete the draft or the file.

### Contract files

Use this for the `write the contract files` target of a `contract` task. The drafts are in `$task_dir`: `contract.draft.yaml` and `decisions.draft/`.

1. Find the contract path: `bash "$scripts/contract-path.sh" --vault "$vault" "<workspace_cwd>"`. `<workspace_cwd>` is the `workspace_cwd` value in the spec frontmatter. If it exits 1, map the repository now: read `${CLAUDE_PLUGIN_ROOT}/skills/align-contract/SKILL.md` and run its flow with `<workspace_cwd>` as the one target. Its Phase 4a asks the user before any write. If the flow maps the repository, run this step again. Otherwise stop as in "Stop" with the reason `repository not mapped`. If it exits 2, stop as in "Stop" with the stderr text. Otherwise `<contract_file>` is the path. If `$task_dir/docs-archive.txt` exists, `contract-verify-draft.sh` wrote it in Verify: keep it, and do not write it again. Otherwise write `$task_dir/docs-archive.txt`. It holds the path of each `- <path>: archive` line of `## Vault docs` in `spec.md`, one path on each line. If there is none, the file stays empty.
2. Run `bash "$scripts/contract-deliver.sh" write '<task folder>' '<contract_file>' <task_id> >'<task folder>/contract-files.txt'`. The script takes the lock and checks the draft, the decision ids, and the listed paths before it changes anything. Then it moves the old contract files and each listed doc to `_archive/<task_id>/` and copies the drafts. Last, it runs `set-verified`, which renders the vault note and the HTML page. It keeps `handover/`, `decisions/`, `diagrams/`, `_archive/`, `<app_name>.facts.md`, and every vault doc marked `keep` in place. It is safe to run again after a failure. It writes one line for each file to `contract-files.txt`: `new:`, `replaced:`, `moved:`, or `unchanged:`. "Finish" builds the file tree from these lines.

   Exit 4 means the lock is busy. Write a `stop` line in `run-log.md`. Append a stop item with `"stage":"deliver"`, `"target":"write the contract files"`, and the stderr text as the reason. Set `status` to `waiting-user` and stop. Exit 1 means a check or a step failed, and the stderr text names it. Write the same `stop` line and stop item with the stderr text, and stop.
3. Draw the deep dives. Run `contract-diagram.sh stale` as `bash "$scripts/contract-diagram.sh" stale '<contract_file>'`. It prints one `stale: <subject> <path>` line for each deep dive whose drawn shape changed. If it exits non-zero, write a `step` line in `run-log.md` with the stderr text. Skip the rest of this step and go on to step 4. If a `yq` call below fails, do the same. Run the Draw steps of `${CLAUDE_PLUGIN_ROOT}/skills/contract/references/draw.md` for each listed subject. Then run `yq '.diagrams.flow' '<contract_file>'`. If it prints anything but `null`, and `diagrams/flow.html` is not in the contract folder, run the Draw steps for `flow` too. Run them inside a task, with the contract path, `--backup-dir "$task_dir/diagrams.backup"`, and `--record "$task_dir/diagrams.drawn.txt"`. A skipped or failed deep dive only writes a `run-log.md` line and never stops Deliver. The undo of the target needs no change, because `contract-deliver.sh undo` restores the files in `diagrams.drawn.txt`.
4. If `$task_dir/disagreements.md` exists and `report.md` has no `## Doc and code disagree` heading, add that heading at the end of `report.md`. Copy the lines of `disagreements.md` under it.
5. Record the target: `{"target":"write the contract files","url":"<contract_file>","undo":"bash <scripts>/contract-deliver.sh undo '<task folder>' '<contract_file>' <task_id>"}`. Write the real values for `<scripts>`, `<task folder>`, `<contract_file>`, and `<task_id>`. The undo deletes the new files and moves the archived files back, all or nothing. It does not render the restored contract. If it prints a `rebuild the page:` line, the user runs that command after the undo. The command builds the HTML page of the old contract again.

## Contract write-back

Run this once, right after the `open a pull request` target is recorded, for a `code` or `ops` task. If `$task_dir/contract-brief.md` does not exist, the task has no contract: skip this section. If `targets` in `report.md` already holds a `contract write-back` item, skip it too.

Read the values in the same Bash call as the commands that use them: `source "$scripts/lib/frontmatter.sh"; contract_file="$(fm_get "$task_dir/contract-brief.md" contract_file)"`, and the same for `base_branch`. The contract folder is the folder that holds `$contract_file`. `<pr>` is the number at the end of the pull request URL.

1. Dispatch the `wstack:contract-reader` agent. Give it the repository folder, the contract path, and this input: "propose contract edits for the diff `origin/<base_branch>...<task branch>` and the spec's `## Contract changes`". Write the part of the reply after the line `=== PATCH ===` to `$task_dir/contract.patch.yaml`. It is YAML with a `sections:` map, an optional `remove_planned:` list of plan ids, and an optional top-level `diagrams:` block. If that part is `None`, write no patch file and skip step 2. Decisions do not depend on the patch, so step 3 still runs.

   Then test the patch on a copy, because after the merge a refused patch has no fix. Run `source "$scripts/lib/frontmatter.sh"; contract_file="$(fm_get "$task_dir/contract-brief.md" contract_file)"; test_dir="$(mktemp -d)"; cp "$contract_file" "$test_dir/" && HOME="$test_dir" bash "$scripts/contract-edit.sh" apply "$test_dir/$(basename "$contract_file")" "$task_dir/contract.patch.yaml"; test_exit=$?; rm -rf "$test_dir"; exit "$test_exit"`. `HOME` points to the temp folder, so the render does not touch the real page. If it exits non-zero, the patch is refused. Dispatch the reader once more with the same input and the stderr text, and ask it to fix the patch. Write the new patch to `contract.patch.yaml` and test it the same way. If the second patch is refused too, stop as in "Stop" with `"target":"contract write-back"` and the reason `contract patch refused: <stderr text>`.
2. Add the pending item. Run this in one Bash call. Write the real values for `<task folder>`, `<pr>`, and `<task_id>`:

   ```bash
   set -e
   scripts="${CLAUDE_PLUGIN_ROOT}/scripts"
   task_dir='<task folder>'
   source "$scripts/lib/frontmatter.sh"
   contract_file="$(fm_get "$task_dir/contract-brief.md" contract_file)"
   bash "$scripts/contract-edit.sh" lock "$contract_file"
   trap 'bash "$scripts/contract-edit.sh" unlock "$contract_file"' EXIT
   bash "$scripts/contract-edit.sh" pending-add "$contract_file" <pr> <task_id>
   ```

   Exit 4 means the lock is busy. Write a `stop` line in `run-log.md`. Append a stop item with `"stage":"deliver"`, `"target":"contract write-back"`, and the stderr text as the reason. Set `status` to `waiting-user` and stop. Any other non-zero exit means a command failed after the lock. The trap already ran `unlock`. Write the same `stop` line and stop item with the stderr text, and stop.
3. Write the decision files. If the spec's `## Decisions` is `None`, skip this step. For each item, write a draft `$task_dir/decisions.writeback/<slug>.md` from `${CLAUDE_PLUGIN_ROOT}/templates/decision.md`. Leave `{{id}}` as it is. Fill `{{date}}`, `{{title}}`, and `{{task_id}}`. Fill `{{tasks_dir}}` from `$tasks_dir`. Fill `## Context`, `## Options`, `## Choice`, and `## Why` from the item. If the pull request adds a file under `docs/adr/`, the decision file links that path and copies no text from it. Then number and copy the drafts in one Bash call, under the lock, so that two tasks cannot take the same id:

   ```bash
   set -e
   setopt NULL_GLOB 2>/dev/null || true
   scripts="${CLAUDE_PLUGIN_ROOT}/scripts"
   task_dir='<task folder>'
   source "$scripts/lib/frontmatter.sh"
   contract_file="$(fm_get "$task_dir/contract-brief.md" contract_file)"
   decisions_dir="$(dirname "$contract_file")/decisions"
   task_id="$(fm_get "$task_dir/spec.md" task_id)"
   bash "$scripts/contract-edit.sh" lock "$contract_file"
   trap 'bash "$scripts/contract-edit.sh" unlock "$contract_file"' EXIT
   mkdir -p "$decisions_dir"
   for draft in "$task_dir/decisions.writeback"/*.md; do
     decision_file=""
     for existing in "$decisions_dir"/[0-9][0-9][0-9][0-9]-"$(basename "$draft")"; do
       [ -e "$existing" ] || continue
       if grep -s '^task: ' "$existing" | grep -qE "/$task_id/(task|spec)]]"; then decision_file="$existing"; fi
     done
     if [ -z "$decision_file" ]; then
       id="$(bash "$scripts/contract-edit.sh" next-decision-id "$decisions_dir")"
       decision_file="$decisions_dir/$id-$(basename "$draft")"
       sed "s/{{id}}/$id/g" "$draft" > "$decision_file"
     fi
     echo "decision file: $decision_file"
   done
   ```

   The `task` link ends in `/<task_id>/task]]`. A file from before 0.17.0 ends in `/<task_id>/spec]]`, and the match accepts both. A decision file `<id>-<slug>.md` with the same slug and the same `task` link is a copy from an earlier run of this step. The block keeps it and its id, so a retry makes no second copy. Act on a non-zero exit as in step 2.
4. Record the target: `bash "$scripts/frontmatter-set.sh" --append "$task_dir/report.md" targets '{"target":"contract write-back","url":"<contract_file>","undo":"bash <scripts>/contract-edit.sh pending-remove <contract_file> <pr>, and delete <decision files>"}'`. Write the real values for `<scripts>`, `<pr>`, and `<decision files>`. The decision files are the `decision file:` lines of step 3.

The contract text does not change here. It changes after the merge, as "Pending items" says.

## Targets that need approval

If no remaining target needs approval, go to "Finish".

If `ship_approved_at` in `report.md` is set, the user picked Deliver on the ship ask of the task page. Then every target counts as approved. Skip steps 0 to 5, and run each remaining target as "Yes" in "After the user answers" says. Only the user's Deliver sets `ship_approved_at`. Without it, steps 0 to 5 run as below, also after a Deliver that Claude picked in work_mode away.

0. If the `work_mode:` line reads `away`, dispatch the `wstack:risk-judge` agent for each of these targets that no rule places (the guard places a target in a team repository with the queue, and with scope `solo` it runs and records the step). Give it the target's command, `workspace_cwd`, the task id, and "main worktree: <path>". Find the path as the first `worktree` line of `git worktree list --porcelain`, run plainly in `workspace_cwd`, with no `-C`. If it returns a `proceed` line, the target ships. A `proceed` line stands in for the user's yes. Ship that target as "After the user answers" does for a yes, and name the judgment in the report. A `hold` or `stop` line is a stop for the user: go on with steps 1 to 5 for that target.
1. Write the short report in your reply: each remaining target that needs approval, what it does, and how to undo it, or that it cannot be undone.
2. Run `bash "$scripts/frontmatter-set.sh" "$task_dir/report.md" approval_needed true`.
3. Write a `stop` line in `run-log.md`. Append one stop item for each of these targets, with `"stage":"deliver"`, its `"target"`, and the reason `<target> needs approval`, as "Stop items" in the start-task skill says.
4. Set `status` to `awaiting-deliver-approval` in `spec.md`.
5. Ask the user for a yes or no on each of these targets. End the reply with that question. Write nothing after it. Never run the target before the answer.

## After the user answers

This rule runs the same way in the same session and in a resumed task. If `status` is `waiting-user` and the last stop item has the reason `morning queue: <target>` (or the old `night queue: <target>`), go to "Queued targets". If `status` is `waiting-user` for any other reason, a target failed. Go to "Retry a failed target". Otherwise find the first remaining target that needs approval and handle only that one. Ask the user about the next one in the same reply when the user has not answered it yet.

- No: keep `status` as `awaiting-deliver-approval`. Ask what to change. If the user wants to drop the target, remove it from the spec's `## Deliver targets` first. A dropped target does not remain. Then go on as in "When no target remains". If the user wants a change to the work, write a `step` line in `run-log.md` with the change. Set `result` in `review.md` to empty and `status` to `executing`. Make the change as "An edit after the last review" in `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/verify.md` says. That rule clears `ship_approved_at`. Set `status` to `verifying` before you run the Order of Verify again, so the task stops at a new ship ask.
- Yes: set `approved_at` in `report.md` to `date -u +%Y-%m-%dT%H:%M:%SZ`. Run the target.

### Other targets

Run the target. Record its URL and its undo, or `"undo":"none"` if it has none.

### Queued targets

The queued targets are the `target` values of the stop items with the reason `morning queue: <target>` or `night queue: <target>`, whose target is still a remaining target (it has no item in the `targets` list of `report.md`). Read the answer to `$task_dir/ask-queue.md` as "Read the answer" in `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/inbox.md` says, with the caller `ask-queue`. A typed `ship` counts as Ship. A typed `wait`, or no pick, counts as Wait.

- Ship, and the `work_mode:` line of `bash "$scripts/wstack-mode.sh" status` reads `here`: ship each queued target as "Yes" says. After each one, remove its name from `held`: run `bash "$scripts/frontmatter-set.sh" "$task_dir/report.md" held '<the list without it>'`, a one-line JSON string array such as `[]`. Then run `mv "$task_dir/ask-queue.md" "$task_dir/ask-queue.done.md"` and go on as in "When no target remains".
- Ship, and the `work_mode:` line still reads `away`: keep `status` as `waiting-user`. Tell the user that the away window of this repository is still on, and that Ship works once the work_mode is here: in the morning, or after the user presses the work_mode in the band, or types `! bash "${CLAUDE_PLUGIN_ROOT}/scripts/wstack-mode.sh" here`. In work_mode away the guard denies that call from Claude, so do not run it. Then wait for a new Ship.
- Wait, or no pick: keep `status` as `waiting-user` and keep the queue. End the reply.

### Retry a failed target

The failed target is the `target` of the last stop item, and `status` is `waiting-user`.

- Yes: set `status` to `verifying`, so a resumed task comes back to Deliver through Verify. For a target that needs approval, set `approved_at` in `report.md`. Never do this for a target that needs no approval. For `open a pull request`, run the steps of "Pull request" again from step 1. For another target, run its steps again. Record the target as usual. If it fails again, stop again as in "Stop".
- No: keep `status` as `waiting-user`. Ask what to change. If the user wants to drop the target, remove it from the spec's `## Deliver targets` first. Then go on as in "When no target remains". If the user wants a change to the work, write a `step` line in `run-log.md` with the change. Set `result` in `review.md` to empty and `status` to `executing`. Make the change as "An edit after the last review" in `${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/verify.md` says. That rule clears `ship_approved_at`. Set `status` to `verifying` before you run the Order of Verify again, so the task stops at a new ship ask.

### When no target remains

After each target, look for a remaining target. Ship a remaining target that needs no approval at once. For a remaining target that needs approval, handle it as above if the user already answered it, or else go to "Targets that need approval". Run "Finish" only when no target remains.

## Finish

1. Fill `## What shipped`, `## Where`, and `## How to undo` in `report.md`. List each target with its URL, and each undo step. Write `## Where` in this order:
   - The file tree: a code block with one line for each file that the targets wrote, labeled `NEW`, `REPLACED`, `MOVED`, or `UNCHANGED`. For a `contract` task, build it from the `new:`, `replaced:`, `moved:`, and `unchanged:` lines in `$task_dir/contract-files.txt`. If `$task_dir/diagrams.drawn.txt` exists, add one line for each of its lines. Each line holds a path and a backup path, split by a tab. An empty backup column is `NEW`. Otherwise it is `REPLACED`. Next to the label, write the old copy of a `replaced:` line and the new path of a `moved:` line. For another work type, build it from the `targets` list. A file path is `NEW`. If the file was there before the task, it is `REPLACED`. A URL, such as a pull request, gets one line with the URL.
   - One line for each repository of the task that the targets did not change: `<repository folder>: no change`. A `contract` task never changes its repository. Its result is in the vault, which is not a git repository, so `git diff` shows nothing.
   - The page links, from `bash "$scripts/page-url.sh" "<page>"`: the task page `$HOME/.wstack/pages/<task_id>/task.html`. For a `contract` task, also the contract page `$HOME/.wstack/pages/contracts/<app_name>.html`. Also give the vault note name `<app_name>`. The user opens it in Obsidian with Cmd+O. Also give `/wstack:contract <app_name>`, which opens the page later from any session. Last, give `/wstack:contract <app_name> draw`, which draws another deep dive. `<app_name>` is the output of `yq '.app_name' "$task_dir/contract.draft.yaml"`.
   - The reading order: the files in the order of `## Guided diff` in `review.md`. For a blog or video task, use `## Before and after`.
2. For a code task, add the cleanup command `git -C "<repository folder>" worktree remove "<workspace_cwd>"` under `## How to undo`. Write the command only. Never run it.
3. Set `delivered_at` and `approval_needed` in `report.md`. Set `delivered_at` to `date -u +%Y-%m-%dT%H:%M:%SZ`. Keep `approval_needed` as `true` only if a target waited for the user.
4. Set `ended_at` in `run-log.md` to the same kind of time.
5. Count the tokens. If `session_ids` in `spec.md` is not empty, run `bash "$scripts/session-tokens.sh"` with one `--session <id>` per id, plus `--since <started_at>` and `--until <time of the last run-log line>`, so the count holds only this task's window of the sessions. Set `tokens_used` in `run-log.md` to line 1 and `subagent_tokens` to line 2. Otherwise run `bash "$scripts/session-tokens.sh" "<workspace_cwd>"`, set `tokens_used` to the number, and leave `subagent_tokens` empty. If the script exits 2, leave `tokens_used` and `subagent_tokens` empty and write a `step` line: `tokens_used not available`.
6. Write the exit note. If `$task_dir/retro-note.md` exists, keep it and skip this step. Otherwise copy `${CLAUDE_PLUGIN_ROOT}/templates/retro-note.md` to `$task_dir/retro-note.md`. Set `task_id`. Set `written_at` to `date -u +%Y-%m-%dT%H:%M:%SZ`. Then fill the six sections. Write them from `run-log.md` and from what you remember of the work. Next week's retro reads the note. Each bullet names its evidence: a `run-log.md` line, a file and line, or a command. A section with nothing to say holds `None.`
   - `## Slow or repeated steps`: what took long or ran again, and why.
   - `## Would script`: each step that you did by hand more than once, with the script that can replace it.
   - `## Spec gaps`: what the spec questions did not ask, and what that cost.
   - `## Tool and guard friction`: prompts, guard asks, failed commands, and waits.
   - `## Surprises`: anything else the next task needs to know.
   - `## Fact candidates`: a habit or rule of the user on this project that you learned in this task, with the reason. The weekly retro asks the user about each one.
7. Set `status` to `delivered` in `spec.md`, unless Deliver opened a pull request: the `targets` list of `report.md` holds an `open a pull request` item. Then do these steps instead. `$task_root` is `$(source "$scripts/lib/task-dir.sh" && task_root_of "$task_dir")`.
   1. If `$task_root/task.md` does not exist, the task is an old one with no `work/`. Copy `${CLAUDE_PLUGIN_ROOT}/templates/task.md` to `$task_root/task.md`. Replace `{{task_id}}`, `{{status}}`, `{{work_type}}`, and `{{repo}}` with the values in `spec.md`. Replace `{{page}}` with `$HOME/.wstack/pages/<task_id>/task.html`.
   2. In `$task_root/task.md`, set `pr` to the pull request number. The number is the trailing digits of the `url` of the `open a pull request` item in the `targets` list of `report.md`. Set `shipped_head` to the output of `git -C "$workspace_cwd" rev-parse HEAD`, run after the push.
   3. Set `status` to `in-review` in `spec.md`.

   After the status is set, in both cases, build the page again. Then the page shows the current status and no ship ask. Run `mkdir -p "/tmp/wstack-evidence/<task_id>/page/"`, then `bash "$scripts/build-task-page.sh" --task-dir "$task_dir" --work-dir "/tmp/wstack-evidence/<task_id>/page/" --page "$HOME/.wstack/pages/<task_id>/task.html" --active develop`. For the status `in-review` or `delivered`, the builder leaves the ship ask out. If it exits non-zero, write a `step` line in `run-log.md` with its stderr text, and go on. The targets already shipped.
8. Tell the user what shipped and how to undo it. Then give the parts of `## Where` in `report.md`: the file tree, the line for each repository that did not change, the open commands, and the reading order. If `away-decisions.md` (or the old `night-decisions.md`) in `$task_dir` has rows, list every row, high impact first, then medium, then low. Each row is an answer that Claude gave for the user. Ask nothing.
9. If this session entered the task worktree with `EnterWorktree`, call `ExitWorktree` with `action: "keep"`. The worktree stays on disk.

## Stop

Use this stop when a target fails. Never retry the target before the user says yes.

1. Write a `stop` line in `run-log.md`.
2. Append a stop item with `"stage":"deliver"`, `"target":"<failed target>"`, and the reason, as "Stop items" in the start-task skill says.
3. Set `status` to `waiting-user` in `spec.md`.
4. Tell the user the reason. Ask for a yes or no to try again. End the reply. Wait.

## Pending items

The contract gate runs this (step G4 of Confirmation). At G4 the brief does not exist yet. `$contract_file` comes from `contract-path.sh`, and `<base_branch>` from `yq '.base_branch' "$contract_file"`. Read `pending` with `yq -o json -I0 '.pending' "$contract_file"`. It is a list of `{"pr":<n>,"task":"<id>"}` items. If it is empty, do nothing.

For each item, run `gh pr view <pr> --json state -q .state` in the repository folder. The task root of the item is the output of `(source "$scripts/lib/task-dir.sh" && task_dir_of "$vault" "$tasks_dir" <task>)`. It finds the task in the archive too. If it prints nothing, the folder does not exist. The task folder of the item is `work_dir_of` of that root, from the same file, because `contract.patch.yaml` and `contract.writeback.before.yaml` are in `work/`.

- `OPEN`: keep the item.
- `gh` fails or prints another value: keep the item.
- `MERGED`: if the task folder of the item does not exist, keep the item, and tell the user the missing path. Otherwise write the change into the contract. Run this in one Bash call. `<task folder>` is the task folder of the item. The rules below the block say which lines to skip:

  ```bash
  set -e
  scripts="${CLAUDE_PLUGIN_ROOT}/scripts"
  contract_file='<contract_file>'
  task_folder='<task folder>'
  bash "$scripts/contract-edit.sh" lock "$contract_file"
  trap 'bash "$scripts/contract-edit.sh" unlock "$contract_file"' EXIT
  [ -f "$task_folder/contract.writeback.before.yaml" ] || cp "$contract_file" "$task_folder/contract.writeback.before.new.yaml"
  bash "$scripts/contract-edit.sh" apply "$contract_file" "$task_folder/contract.patch.yaml"
  [ ! -f "$task_folder/contract.writeback.before.new.yaml" ] || mv "$task_folder/contract.writeback.before.new.yaml" "$task_folder/contract.writeback.before.yaml"
  yq -p yaml -o json '[.planned[]?.id]' "$task_folder/contract.writeback.before.yaml" | jq -r --argjson remove "$(yq -p yaml -o json '.remove_planned // []' "$task_folder/contract.patch.yaml")" '$remove - ($remove - .) | select(length > 0) | "undo planned: " + join(",")'
  bash "$scripts/contract-edit.sh" pending-remove "$contract_file" <pr>
  ```

  - If `<task folder>/contract.patch.yaml` does not exist, skip the three lines that name `contract.writeback.before` and the `apply` line.
  - The write-back has its own snapshot, `contract.writeback.before.yaml`, and it is written once, after `apply` succeeds. The gate's step 9 writes `contract.before.yaml`. An undo of the write-back keeps the gate's change and the changes of other tasks before the write-back.
  - `apply` prints the applied section keys. The line after `apply` prints `undo planned: <ids>`: each id in the patch's `remove_planned` list that the snapshot holds. It reads the snapshot, not the output of `apply`, so a second run prints the same ids, although `apply` removes nothing then. Read the keys and the ids from the output of the call. A shell variable does not outlive the call.
  - If `apply` printed the line `diagrams`, redraw the deep dives after the call. Otherwise skip the redraw. Run `bash "$scripts/contract-diagram.sh" stale '<contract_file>'`. It prints one `stale: <subject> <path>` line for each deep dive whose drawn shape changed. If it exits non-zero, write a `step` line in `run-log.md` with the stderr text and skip the redraw. Run the Draw steps of `${CLAUDE_PLUGIN_ROOT}/skills/contract/references/draw.md` for each listed subject. Run them inside a task, with the contract path, `--backup-dir '<task folder>/diagrams.writeback.backup'`, and `--record '<task folder>/diagrams.writeback.drawn.txt'`. `<task folder>` is the folder of the merged task, not the caller's task. A skipped or failed deep dive only writes a `run-log.md` line and never stops the caller.
  - Some calls change the contract: `apply` printed a section key or `diagrams`, or the call printed an `undo planned:` line. For such a call, set the undo of the `contract write-back` target to the undo command: `bash '<scripts>/contract-edit.sh' apply '<contract_file>' '<task folder>/contract.writeback.before.yaml' --sections '<applied keys, joined by commas>' --planned '<removed ids, joined by commas>' --diagrams`. Do this in `report.md` of that task. Put each value in single quotes, as in the block. The removed ids are the ids of the `undo planned:` line. If the call printed no `undo planned:` line, leave out the `--planned` flag and its value. If `apply` printed no section key, leave out the `--sections` flag and its value. If `apply` printed no `diagrams` line, leave out `--diagrams`. With `--planned` alone, `apply` restores only those plan items from the snapshot and changes no section. With `--diagrams` and no `--sections`, `apply` restores only the `diagrams` block.
  - If the redraw drew anything, `<task folder>/diagrams.writeback.drawn.txt` exists. Put this command first in the undo: `bash '<scripts>/contract-diagram.sh' restore '<task folder>/diagrams.writeback.drawn.txt'`. It puts the old deep dive files back. Join the `apply` command to it with ` && `. Then the render of `apply` sees the old files and shows no false `stale` badge.
- `CLOSED`: the pull request did not merge. The contract text must not change. The decision files of the item's task get `status: withdrawn`. Run this in one Bash call. `<task>` is the `task` value of the item:

  ```bash
  set -e
  setopt NULL_GLOB 2>/dev/null || true
  scripts="${CLAUDE_PLUGIN_ROOT}/scripts"
  contract_file='<contract_file>'
  source "$scripts/lib/frontmatter.sh"
  bash "$scripts/contract-edit.sh" lock "$contract_file"
  trap 'bash "$scripts/contract-edit.sh" unlock "$contract_file"' EXIT
  for decision_file in "$(dirname "$contract_file")/decisions"/*.md; do
    grep -s '^task: ' "$decision_file" | grep -qE '/<task>/(task|spec)]]' || continue
    fm_set "$decision_file" status withdrawn
    printf 'decision withdrawn: %s\n' "$decision_file"
  done
  bash "$scripts/contract-edit.sh" pending-remove "$contract_file" <pr>
  ```

  For each `decision withdrawn:` line, write a `step` line in `run-log.md` with the path and its undo: `source '<scripts>/lib/frontmatter.sh'; fm_set '<decision file>' status accepted`.

Exit 4 from `lock` means the lock is busy. Write a `stop` line in `run-log.md`. Append a stop item with the stage of the caller (`confirmation` at G4) and the reason `contract gate: <stderr text>`. Set `status` to `waiting-user` and stop. Any other non-zero exit means a command failed after the lock. The trap already ran `unlock`. Write the same `stop` line and stop item, with the reason `contract gate: <stderr text>`. Set `status` to `waiting-user` and stop. "After a stop" in Confirmation then runs the gate again from G1.

A `MERGED` item can stay stuck: its task folder is missing, or its call fails each time. For example, the patch can name a section key that the contract does not have. Then every later gate stops at it or keeps it. If the user says to drop the item, run `pending-remove` for its pull request, with the same lock and trap lines as the `MERGED` call. Do not withdraw its decisions.

`verified_commit` does not move here. The gate's own check finds what the merged change touched, and the reader compares those sections with the code.
