# Verify

Goal: prove the result works, prove it can be undone, and have it reviewed. Done when every check has a pass result with evidence, the undo steps exist, and no blocking finding is open.

Set `$task_dir`, `$vault`, and `$scripts` as in `SKILL.md`. Change every frontmatter field with `frontmatter-set.sh`. Read the spec first. Write results to `review.md` in the task folder. If `review.md` is not there, copy it from `${CLAUDE_PLUGIN_ROOT}/templates/review.md` and set its `task_id`.

## Order

Run the six steps in this order. If `result` in `review.md` is already `pass` when you start (a resumed task), skip to "Go on to Deliver".

1. Behavior check. First delete every line under `## Evidence` in `review.md`, so each check keeps one line. Run each check in the spec's `## Verification plan`. For each check, run the `capture-evidence` skill. It saves the evidence in `/tmp/wstack-evidence/<task_id>/` and writes one line per check under `## Evidence` in `review.md`: `- <check> → <file> → pass|fail`. A check whose only evidence is command output still gets a line. Save the output as a file in that folder. If a check fails, go to "A check fails".
   For each check that runs tests, save the test output to a file under `$TMPDIR` and run `bash "$scripts/find-test-skips.sh" "<output file>" --spec "$task_dir/spec.md"` on it. Exit 1 means the run skipped cases that the spec does not allow: the check fails, and you put the skip lines in the evidence line of the check. Exit 2 means the output file or the spec is missing or cannot be read: fix the call.
   For a `contract` task, the check `contract draft checks` runs `bash "$scripts/contract-verify-draft.sh" "<repository folder>" "$task_dir" "<contract path>" "<task_id>" "/tmp/wstack-evidence/<task_id>"`. `<contract path>` is the output of `bash "$scripts/contract-path.sh" --vault "$vault" "<repository folder>"`. The script runs four checks on `contract.draft.yaml`, writes one evidence file for each, and prints `PASS <check>` or `FAIL <check>` for each. Write one line under `## Evidence` for each check: `- <check> → check-<check>.txt → pass|fail`. Exit 1 means a check failed: go to "A check fails". Exit 2 means a bad call: fix the call.
   For a check of kind `stack`, first build the stack. Run `bash "$scripts/stack-build.sh" --vault "$vault" --tree "<repository folder>" --task <task_id> --task-dir "$task_dir"`. The first line of its output is `stack id: <stack id>`. The task flags make each tree approval task-scoped, so a fix commit needs no new approval. Act on the exit code of `stack-build.sh`:
   - 0: the stack is up. Follow "Stack check" in `${CLAUDE_PLUGIN_ROOT}/skills/capture-evidence/SKILL.md`. It runs `stack-run.sh`, never the `run-stack` skill.
   - 3 or 4: stop with the reason `stack approval needed: <each next: and choose line>`, as in "Stop for the user".
   - 1: the build failed, so go to "A check fails".
   - 2: a bad call or a missing prerequisite, such as Docker or `VAULT_ADDR`. Fix the call. If the call is correct, stop with the reason `missing tool: <the output>`, as in "Stop for the user".
   Then act on the exit code of `stack-run.sh`:
   - 0: pass. 1: fail, so go to "A check fails". 2: bad arguments. Fix the call.
   - 3 or 5: an app changed since the build, a task-scoped approval ended, or the stack is down. Run `stack-build.sh` again, as above. It takes the stack down and builds it again. If `stack-run.sh` exits 3 or 5 again right after a build that exited 0, the check fails.
2. Stale references. If the task has no git repository, skip this step. Otherwise always run it. The base is the base of the git range that step 4 gives the reviewer. For a task with a contract, that is the merge base of `HEAD` and `origin/<base_branch>`, from `git -C "<repository folder>" merge-base HEAD "origin/<base_branch>"`. `<base_branch>` is the output of `source "$scripts/lib/frontmatter.sh"; fm_get "$task_dir/contract-brief.md" base_branch`. A task with no contract has no `base_branch`, so use the base of the range that you will give the reviewer. Run `bash "$scripts/find-stale-refs.sh" --repo "<repository folder>" --base "<base>" --spec "$task_dir/spec.md"`. The script reads the old forms from `## Moves and renames` in the spec and from the `R` and `D` entries of the diff. Exit 1 means hits. Write the hits as the evidence of the check `stale references`. Give each hit to the reviewer in step 4. Exit 2 means a bad call, for example a base that is not a commit: fix the call.
3. Rollback check. Find the undo method for the work type in the spec. Confirm that it works. Write the undo steps under `## Decisions` in `review.md`. If no working undo exists, treat it as a failed check.
4. Final review. Dispatch the `wstack:reviewer` agent defined in `${CLAUDE_PLUGIN_ROOT}/agents/reviewer.md`. Give it the task folder, the change (a diff file or a git range), and the stale-reference hits of step 2. If `$task_dir/contract-brief.md` exists, read the contract path with `source "$scripts/lib/frontmatter.sh"; fm_get "$task_dir/contract-brief.md" contract_file` and also give it the contract path. If `contract-brief.md` does not exist, the task has no contract: give the reviewer no contract path. For a `contract` task, give it `$task_dir/contract.draft.yaml` as the change. Tell it that `contract-refs.sh` in step 1 already proved that every ref exists. So it judges only whether each ref shows its claim, against the code at `origin/<base_branch>`. For a new project (`project: new`), it checks two things. Each section that needs `sources` has them. Each answer under `## Contract changes` in the spec is a plan item under `planned`. For an existing project, it also judges each entry of the `diagrams` block as an item, as `agents/reviewer.md` says. If you edited the work after the last review, give the reviewer only the diff of the edit. "An edit after the last review" says how. It writes its findings into `review.md` and sets both finding counts with `review-check.sh counts`. If `agents/reviewer.md` is not there, stop with the reason `missing agents/reviewer.md`, as in "Stop for the user".
5. Upload the evidence. Run this after the last compression and before the page build. Run it for every task type that saved evidence.

   ```bash
   bash "$scripts/evidence-upload.sh" --task-id <task_id> --dir "/tmp/wstack-evidence/<task_id>" --bucket "<r2_bucket>" --domain "<evidence_domain>" --repo "<repo>" --local-only-repos "<local_evidence_only_repos>"
   ```

   Take the values from the Config list in `SKILL.md`. For a task with no repository, pass an empty `--repo`. The script prints `local only: <dir>` or one `https://<domain>/evidence/<task_id>/<file>` line per file. If it exits non-zero, stop with the reason `evidence upload failed`, as in "Stop for the user". Then extend each evidence line under `## Evidence` in `review.md`: `- <check> → <file> → pass|fail → <link>`. Use the printed URL whose last part is the file name. Use `local only` when the script printed `local only` or printed no URL for that file. Set `evidence_location` in the `review.md` frontmatter to `r2` or `local only`.
6. Review page. Run the `build-review-page` skill to build `review.html` in `$HOME/.wstack/pages/<task_id>/`. If the skill is not there, stop with the reason `missing build-review-page skill`, as in "Stop for the user".

After step 4, go to "A check fails" for each open blocking finding. A blocking finding is a spec mismatch, a correctness bug, a security problem, or a contract mismatch. A non-blocking finding (design or test coverage) does not stop the task. If you fix it, follow "An edit after the last review".

When all six steps pass, run `bash "$scripts/review-check.sh" gate "$task_dir"`. It recounts the findings. It needs a pass on every `## Evidence` line, 0 blocking findings, undo steps under `## Decisions`, and `review.html`. Act on its exit code:

- 0: it set `result` to `pass` in `review.md`. Write a `step` line in `run-log.md`.
- 1: a condition failed, and stderr names it. Go to "A check fails".
- 2: a bad call. Fix the call.

## An edit after the last review

Any edit to the work after the last review needs a new review, also a fix for a non-blocking finding. This rule also covers a fix after a failed try.

1. Before the edit, save the reviewed work. For a `contract` task, run `cp "$task_dir/contract.draft.yaml" "$task_dir/contract.draft.reviewed.yaml"`. For a task with a git repository, keep the output of `git -C "<repository folder>" rev-parse HEAD` as the reviewed commit.
2. Edit the work.
3. Run the Order again from step 1, so the scripted checks run on the edited work.
4. In step 4, give the reviewer only the diff of the edit. For a `contract` task, run `diff -u "$task_dir/contract.draft.reviewed.yaml" "$task_dir/contract.draft.yaml" > "$task_dir/edit.diff"`, and give it `edit.diff`. If the files differ, `diff` exits 1. That exit is expected. For a git repository, give it the range `<reviewed commit>..HEAD`. Tell it that the rest of the work passed the last review. If the reviewed copy is missing, give the reviewer the whole draft.

## Go on to Deliver

Run the `deliver-task` skill and follow it. It reads `status` as `verifying` and `result` as `pass`. If the `deliver-task` skill is not there, stop with the reason `missing deliver-task skill`, as in "Stop for the user".

## A check fails

First decide who is wrong.

- The spec is wrong or unclear when the plan contradicts the goal. A check that the goal asks for and the work cannot meet is a failed try, not a wrong spec. Set `result` to `waiting` in `review.md`. Set `retries` to `0` and `status` to `drafting`, so the new spec gets a fresh run of tries. Name the contradiction to the user. Make the last line of the reply one question about which side is right. Write nothing after it. Confirmation takes over. A wrong spec does not count as a retry.
- The work is wrong in every other case. Set `result` to `fail` in `review.md`. Count the failed try as below.

## Count the try

Execute and Verify share one counter, `retries` in `run-log.md`. A failed try in either stage adds 1.

1. Write a `retry` line in `run-log.md` that names the failed check.
2. Read `retries`, add 1, and set it: `bash "$scripts/frontmatter-set.sh" "$task_dir/run-log.md" retries <value>`.
3. Take the retry limit from the Config list in `SKILL.md`. If `retries` is less than the limit, set `status` to `executing`, fix the work, set `status` back to `verifying`, and run the order again from step 1. If a review already ran, follow "An edit after the last review" for the fix.
4. If `retries` reached the limit, stop as below.

Never ask the user between tries. If you find no fix inside the spec's scope, run the order again anyway, so the next failure counts. Never end a reply while `status` is `executing` or `verifying`. Every reply ends through a stop below, the wrong-spec path, or a change to the next stage.

## Stop for the user

Use this stop for the retry limit, a missing file, a missing tool, a failed evidence upload, and `stack approval needed`.

1. Write a `stop` line in `run-log.md`.
2. Append a stop item with `"stage":"verify"` and the reason, as "Stop items" in `SKILL.md` says. For the retry limit, the reason is `retry_limit reached: <failed check>`.
3. Set `result` to `waiting` in `review.md`. Set `status` to `waiting-user` in `spec.md`.
4. Tell the user the reason. For the retry limit, name the check that keeps failing and the number of tries, and offer three choices: try again with their direction, change the spec, or cancel. For any other stop, ask the user to fix the cause and to tell you when it is fixed. End the reply. Wait.

## After the user answers a stop

This rule runs the same way in the same session and in a resumed task. "Stop items" in `SKILL.md` sends a `verify` stop here. `execute.md` sends an Execute retry-limit stop here. Resume the stage that the item names in `stage`.

Retry-limit stop:

- Try again: set `retries` to `0`, set `status` to `executing`, and write a `step` line with the user's direction. Fix the work. If `stage` is `verify`, set `status` to `verifying` and run the Order again from step 1. If `stage` is `execute`, go on with Execute.
- Change the spec: set `retries` to `0` and `status` to `drafting`. Then follow `confirmation.md`.
- Cancel: write `retro-note.md` as step 6 of "Finish" in `${CLAUDE_PLUGIN_ROOT}/skills/deliver-task/SKILL.md` says. The note covers the work done so far, because Deliver never ran. `## Spec gaps` or `## Surprises` names the cause of the stop, with its `run-log.md` stop line. Then set `status` to `cancelled`.

Any other stop (a missing file, a missing tool, a failed evidence upload, or `stack approval needed`):

- Stack approval needed, and the user says to go on: run each `next:` command of the reason, in order. The guard asks the user on each one. If a command exits non-zero, stop again with the reason `stack approval needed: <the command>: <its output>`. For a `choose <app>` line, add the `--choose <app>=<tree path>` that the user named to the `stack-build.sh` call. Then set `status` to `verifying` and run the Order again from step 1.
- The user fixed the cause: set `status` to `verifying` and run the Order again from the step that stopped.
- Cancel: set `status` to `cancelled`.
