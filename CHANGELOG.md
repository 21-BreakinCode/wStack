# Changelog

## 0.32.0 - 2026-12-07

The retro 2026-W49 fixes, one change for each proposal.

- **feat:** `contract-ref-shift.sh` takes `owner/repo` or a folder. Without `--mapping-from`, it finds a clone at `<root>/<owner>/<repo>` through the grandparent of the repository folder. The new `--write` and `--patch` modes apply each shift to the draft or to the write-back patch. With `--auto-same-lines`, a ref whose cited lines keep the same text shifts with no hand check.
- **feat:** `contract-verify-draft.sh` writes `docs-archive.txt` from `## Vault docs` before the undo rehearsal. It also writes the `## Evidence` lines in `review.md`, with `→ local only` for a local-only repository. Deliver reuses the file.
- **change:** The contract template seeds `ignore` with common tool files. A rebuild keeps the `ignore` list of the live contract, so `ignore: []` stays. `contract-check.sh` never counts a tracked symbolic link as unclaimed. `contract-validate.sh` accepts an edge from a caller to a dependency.
- **feat:** The draft checks fail a number that is not in the cited lines. They also fail a flow edge with no ref in the folders of a part at one end. `contract-consumers.sh` searches the local clones at `origin/HEAD` for service hosts and route prefixes, with a time limit for each clone.
- **fix:** `tokens_used` and the transcript stats count only the task window, from `started_at` to the last run-log line. If the launching session already holds an open task, `launch-task.sh` exits 8.
- **fix:** The guard name rules read the command words only. A heredoc that writes a note, a `sed` script, or a commit message that names a guarded script no longer asks. A heredoc script that the same command runs still asks. Work mode lists three zsh traps.
- **feat:** `preflight.sh plan --spec` reads the tool needs from the verification plan, so a plan with no terminal recording needs no `vhs`. New `diagram-preview.sh` screenshots a diagram, and new `probe-page.sh` reports raw backticks, a dark-theme break, and overflow at 1366 and 375 px.
- **feat:** The draft checks fail a gotcha over 25 words. `retry-count.sh` counts each retry by its finding key. If one key returns as often as the retry limit, the task stops.
- **fix:** The tests no longer depend on load, the clock, or the network. They no longer share a fixed port or `/tmp` folder, so two suites can run at the same time. The risk judge records with `--command`, and a judgment matches the same command with `2>&1` or a `/dev/null` redirect added. If `~/.ssh` holds a symbolic link, `run-evals.sh` prints an allowed-skip line.
- **feat:** `launch-task.sh` branches from `origin/<base_branch>` of the contract. If the repository has `poetry.lock`, it runs `poetry install`. While another session of the task is live, it exits 9. Deliver runs `base-moved.sh`, which warns if the base branch moved.

## 0.31.0 - 2026-12-06

- **feat:** Inside a repository, the retro also reads the Claude sessions that ran outside wStack tasks. `collect-sessions.py` finds them by working folder: the repository, a live worktree, or the shared worktree root. It reads them since the last retro of that repository, and it drops the sessions that a task spec lists. The analyst reads one short card per session. No embedding model runs.
- **feat:** `retro-check.py` checks the analyst reply before the retro saves it. A proposal fails without `Delete first: yes|no, <why>`, a known task or session id with a number, or a valid target. The skill sends the errors back to the analyst once. If the reply still fails, the retro file records the errors.
- **feat:** `retro-coverage.py` writes the `Not checked:` line of the retro file with a count for each gap. The model no longer writes it by hand.

## 0.30.0 - 2026-12-06

- **feat:** Before the ship ask of a code task, `scripts/inbox-guide.sh` sends the task branch diff to the task thread of the Plannotator Inbox as a guided code review. The user comments on diff lines, and the comments come back with the answer. The script refuses a guide that misses a changed file, places a file twice, or names a file with no change.
- **feat:** `themes/plannotator-night-shift.json` gives the Plannotator pages (Inbox, plan review, code review, annotate) the Night Shift colors. `scripts/plannotator-theme.sh install` turns it on, and `preflight.sh base` prints that line until the theme is in use.
- **docs:** `docs/runbook-inbox-remote.md` says how to open the Inbox on the phone with Tailscale or with Cloudflare Access on your own domain. `docs/decisions.md` S-review-surface says why the base64 share link and `annotate --gate` are not used.

## 0.29.0 - 2026-12-06

If another wStack task is mid-run, wait before you install this version. A session that changes version mid-run reads the renamed status lines.

- **feat:** Each new task has `work/state.json`. Only `scripts/task-state.py` writes it, and `templates/state.schema.json` checks it. Old tasks with no file take the old path.
- **feat:** The verification plan becomes a check list with ids `c1`, `c2`, and so on. Each evidence line carries `[check:<id>]`. The gate names each check id that has no pass or no evidence line.
- **feat:** A `handoff` block in `state.json` holds the stage, the next step, the blockers, the smoke check, and the last good commit. Orientation reads the whole block, the whole run log, and the git log from the base commit, with no line limit. `/wstack:pause-work` writes `job.json`, and `--continue` reads and checks it before `job.md`.
- **feat:** At the second failed try, the task branch resets to `last_good_commit`. The run log holds the undo command.
- **breaking:** `night|day` is now `work_mode` `away|here`. The old names work for one release. The `night:` key is now `away_window`. `audience: me|team` is now `scope: solo|team`. Old keys, values, and `/wstack:mode night|day` still work and print a rename note in `status`. The band reads both the old and the new status lines. New tasks write `away-decisions.md`, and readers still accept `night-decisions.md`.
- **feat:** Light path for small tasks: 3 planned paths or fewer and no non-undoable step, or `--light`. In work_mode here, a small task shows the spec in the chat and skips the spec page and ask. `--full` forces the full flow.
- **feat:** Plan review: before the approval ask, the reviewer judges the verification plan and writes `plan-review.md`. A weak check blocks the away approval. A plan line with `rubric: ui` gets four UI scores, and a score below 3 is a blocking `ui-rubric` finding.
- **feat:** `/run-retro` proposes `missed finding` examples for the private file `~/.wstack/reviewer-examples.md` (5 at most), and the reviewer reads it. `trial_off: <part>` and `trial_tasks: <n>` turn off one part (`orientation-smoke` or `reviewer`) for a trial. The retro compares the trial tasks with the tasks before.
- **docs:** `docs/roadmap.md` drops the five gaps that this release closes.

## 0.28.0 - 2026-12-06

- **feat:** Every wStack page (task page, evidence, retro, stack report, contract drawing) uses the answer-me-with-html theme `cr-nightshift`. If `<AM_HOME or ~/.answer-me-with-html>/themes/cr-nightshift.json` exists, `render-page.sh` reads it. Else it uses the bundled `themes/night-shift.json`, which is now a copy of `cr-nightshift`. The copy adds diagram colors and CJK fonts, and it drops the old phone toolbar rules.

## 0.27.3 - 2026-12-06

- **fix:** The night queue no longer holds a heredoc that feeds a script file, such as `node am.mjs render - <<'EOF'`. Its body is the stdin of that script, so a `curl` line in it is data. This applies to node, python, python3, ruby, and perl with a script file. `node - <<'EOF'`, `python3 <<'EOF'`, and a pipe into a shell still queue.

## 0.27.2 - 2026-12-06

- **fix:** A new UserPromptSubmit hook, `scripts/ticket-nudge.sh`, runs in a repository with a service contract and no open task. A prompt with a ticket key or a work word (implement, deploy, pull request) gets one line: the mode, the audience, and that the user starts a task with `/wstack:start-task`. At night in a team repository, the line also says that the guard queues each step that others see. Other repositories and other prompts get nothing.
- **fix:** The guard's refusal of a compound `wstack-mode.sh` call now says to run `status` or `report` alone.
- **docs:** The README says that the night queue works in every session, and that only the no-ask rule needs a task.

## 0.27.1 - 2026-12-06

- **fix:** `status` no longer prints the `personal-repos.txt` note for a listed repository whose `wStack.yaml` already says `audience: me`. When every listed repository has it, one note says to delete the old file.

## 0.27.0 - 2026-12-06

- **breaking:** The `decision` setting is gone. Night mode replaces `decision: sleep`. `status` prints an `error:` line for it, and `set decision ...` is refused with the fix.
- **breaking:** The `dev_mode` setting is gone. The audience and the night queue replace `local_only` and `to_remote`. `status` prints an `error:` line for it.
- **breaking:** The away and quiet flag files are gone, and so is `personal-repos.txt`. Each repository now holds its own mode and audience in `wStack.yaml`.
- **breaking:** `/wstack:mode away`, `/wstack:mode quiet`, and `/wstack:mode personal` are gone. Use `/wstack:mode night`, `/wstack:mode day`, `/wstack:mode auto`, and `/wstack:mode set audience me`.
- **breaking:** `sleep-decisions.md` is now `night-decisions.md`. The task page reads the new name.
- **feat:** Night and day mode for each repository. The `night:` window (default `22:00-08:00`) sets the mode. `/wstack:mode night|day|auto` flips it until the next window edge.
- **feat:** `audience: me|team`. With `me`, risky steps run and wStack records them. With `team`, every step that others see waits in the morning queue at night, and by day a step that cannot be undone, a push to the default branch, and a merge ask the user.
- **feat:** `allow_risk_move:` entries in `wStack.yaml` let one day-time team step run without the ask. Manage them with `/wstack:mode allow add|remove`.
- **feat:** The guard runs its rules first. A grant, from `audience: me` or from an entry, applies only to a plain command that provably runs in the session repository. A command with `cd`, `git -C`, another folder, or a push to anything but a named remote of the repository never gets it.
- **feat:** The risk judge rates only a night step that no rule places. The judge records its judgment from a command file (`--command-file`) that it writes with the Write tool, so the record holds the exact command, and the guard looks the judgment up. By day the guard asks the user for such a step.
- **feat:** The band shows `night · until 08:00 · audience me · queue N`. The queue counts the steps of every worktree of the repository. Steps that the user shipped drop out while the task is open. Known limit: a task that ships with no pull request becomes delivered, and its steps count again until the next night starts.
- **feat:** `status` prints an `error:` line for a bad `night:` window, a bad `audience:` value, a bad `flip:` line, and each invalid `allow_risk_move` entry, and the band shows each one in red. Each falls back to its default.
- **feat:** A command that can run in more than 16 folders (a long chain of `cd` steps) is one the guard cannot read: it is denied at night and asks by day.
- **feat:** The task page has a Timeline section (the run log) and a Queue section (held steps). A held target that shipped drops out of the queue.
- **feat:** Deliver queues each target that others see in a team repository at night. It posts one Inbox ask "Ship the queued steps?", and the targets ship only on the user's Ship answer.
- **docs:** Migration: `status` prints a line for each gone key. For a repository that was on the old personal list, paste `audience: me` into its `wStack.yaml`. Known limit: MCP tool posts are outside the guard, so the night queue does not hold them. `docs/roadmap.md` lists it.

## 0.26.3 - 2026-12-06

- **breaking:** The `device` setting is gone. Since 0.26.0 it only chose whether an Inbox ask also gave the local page link, and every ask now gives both the Inbox link and the local page link. The band shows `dev_mode` and `decision` only. `wstack-mode.sh set device ...` is refused with the fix. A `device:` line in an existing `wStack.yaml` is read by nothing, and `status` prints a note to delete it.
- **docs:** The `wStack.yaml` template comments describe the Inbox instead of the phone link and the pasted Reply.

## 0.26.2 - 2026-12-06

- **feat:** `review-check.sh gate` fails when the verification plan has more checks than `## Evidence` has lines, and it names both counts. A check is a top-level `- ` or `1. ` item of the plan. An `allowed skip:` line and an indented sub-item are not checks. A plan in prose has no items, so the count does not apply. All 27 passed tasks in the vault still pass.
- **fix:** `tests/test_contract_hook.sh` feeds the hook with a here-string instead of a pipe. The hook can exit before it reads its input, and the writer of a pipe then died of SIGPIPE (exit 141) under the parallel suite. The old file failed 6 of 40 runs at 8 jobs, the new file 0 of 40.
- **fix:** `tests/test_settings.sh` compares the clock with a reading before and after it, so a minute that turns between two reads no longer fails a check.

## 0.26.1 - 2026-12-06

- **breaking:** The retro asks in the Plannotator Inbox too. One message holds the proposals, the contract sections, the archive pick, and the fact candidates, with the retro page attached. `inbox-post.sh` has a second form for a page with no task folder: `--state-dir`, `--thread`, and `--project`. A typed answer in the chat still works.
- **breaking:** `scripts/reply-pick.sh` and `scripts/reply-comments.sh` are gone, because no page asks for a pasted Reply any more. `page-head.sh retro` prints one `:::question-multi` block with every proposal, with no six-option groups.
- **breaking:** The `--mobile` task flag and the `mobile` key of `spec.md` are gone. Nothing read them since 0.26.0: the Inbox shows every task on the phone. `device` in `wStack.yaml` still picks whether an ask also gives the local page link.

## 0.26.0 - 2026-12-06

- **breaking:** Every task question goes to the [Plannotator Inbox](https://github.com/backnotprop/plannotator), with the task page attached. You answer "Approve this spec?", "Ship this task?", the interact questions, and the audit picks with one click on the laptop, in herdr, or on the phone. With the plannotator Claude Code plugin, the answer comes back to the session as its next turn. Without it, type `inbox`, and wStack reads the answer. A typed answer such as `approve` still works, and a missing plannotator never stops a task: each ask names the install command.
- **feat:** `scripts/inbox-post.sh` posts the task page and one ask to the Inbox thread named after the task id. The ship ask also attaches the evidence files. A new ask closes the open cards of the thread first. `scripts/inbox-read.sh pick` reads the sent answer to the exact versioned question, so an answer to an older page gives `none`.
- **change:** The task page is a read-only view. It has no ask panel, and it hides the Reply and Remark buttons.
- **change:** Every page uses the Night Shift theme (`themes/night-shift.json`). `themes/gate.json` is gone.
- **breaking:** The phone link and the page server are gone: `scripts/phone-link.sh`, `/wstack:mode phone`, and `page.mjs serve`. The Inbox over Tailscale (`plannotator inbox --tailscale`) shows the pages on the phone, for your own Tailscale account only.
- **breaking:** R2 evidence is gone: the upload and delete scripts and the config keys `r2_bucket`, `evidence_domain`, and `evidence_retention_days`. Evidence stays on the Mac, and the Inbox keeps a copy of each attached file. `local_evidence_only_repos` still keeps media off pull requests. The guard still asks before the old delete script of an older plugin version runs.
- **docs:** The plannotator share link was checked and left out. It is a deprecated flow that uploads to plannotator.ai, expires after 7 days, and never sends the answer back to the session. `docs/decisions.md` (S-inbox) has the facts.
- **docs:** The retro page keeps its pasted Reply in this release. Moving it to the Inbox is the next step.

## 0.25.1 - 2026-12-06

- **feat:** `docs/why-and-how.md` maps each wStack part to the failure of a long-running agent that it stops, how it works, and the model weakness it bets on. It also lists the bets to test again at a model release. `CLAUDE.md` asks each change to a part to update it.
- **feat:** The verification plan is locked at approval. `review-check.sh lock <task_dir>` writes `plan_sha`, the sha256 of the lines under `## Verification plan`, into `spec.md`. Confirmation runs it at the spec approval, before any other change. `review-check.sh gate` fails when the plan changed after approval, for example with a new allowed skip. A task approved before 0.25.1 has no `plan_sha`, so the gate warns and still passes.
- **feat:** Execute orients before it works in a resumed session: the last run-log lines, `git log --oneline -20`, `git status --short`, and the fastest check of the verification plan as a smoke test. Execute fixes a broken baseline first and logs it as `baseline broken`.
- **docs:** `docs/roadmap.md` lists five ranked gaps from the research: a light path by task size, revert to a known good commit, a check list that the gate can match, reviewer calibration, and a stress test of one part at a time.

## 0.25.0 - 2026-12-06

- **feat:** `/wstack:run-retro list` prints the tasks that no retro read yet, one row per repository, with the finished count, the open count, and the oldest date. It marks the current repository and says where to run each retro. `collect-week.sh --summary` prints the rows.
- **change:** Inside a GitHub repository, `/wstack:run-retro` reads only the tasks of that repository and checks its contract. The retro file is `<week>-<repo>.md`. Outside a repository, or with `all`, it reads every unread task and checks no contract. `collect-week.sh --repo <owner/repo>` filters the tasks.
- **feat:** Each retro proposal names a target: `project` (a script, a check, or a CLAUDE.md line in the project repository), `facts` (a fact in the contract facts file), or `wstack`. The apply step commits a `project` change on `wstack/retro-<week>` in that repository and never pushes. It writes a `facts` change with `facts-add.sh`.
- **feat:** The retro analyst looks for the same kind of fix and the same hand-found rule in two or more tasks of one project. It reads the CLAUDE.md and the scripts of the project first, so it does not propose what the project already has.
- **feat:** Each proposal has a `Delete first` line: can the step go away before it gets a script. The idea comes from first-principles-skill by danyuchn. The retro file has a `Not checked:` line, so an empty result never reads as "nothing to find". The idea comes from history-find by danyuchn. wStack adds no dependency on either skill.

## 0.24.7 - 2026-12-06

- **docs:** `guard.sh` names a known limit of the judge record check. The check reads the command text, so a risk script name that bash builds at run time is not checked: an empty expansion inside the name, a glob, a variable, or the output of printf or eval. A plain call, a call inside arithmetic, and a name split by quotes are still checked. No cooperative agent writes such a name by mistake, so the guard keeps this limit.

## 0.24.6 - 2026-12-06

- **change:** A diagram renders in about 2 seconds instead of up to 60. The 20 MB @excalidraw/utils bundle downloads once into `~/.wstack/cache` (or `$WSTACK_CACHE_DIR`), pinned by its sha256 and checked on each render, and the browser reads it from that file. Before, each render downloaded it, and parallel renders could time out. A damaged cache file downloads again. Without a usable cache (no shasum, a folder it cannot write, a failed download), a warning names why and the browser downloads the bundle from the CDN, as before.
- **change:** `wstack-mode.sh status`, which the band runs after each turn, takes about 75 ms instead of about 380 ms. It finds wStack.yaml once, reads its values in bash, and lists the open tasks with one awk for all task folders. The sleep check of an AskUserQuestion call takes about 80 ms instead of about 180 ms.
- **change:** A guard call that the rules judge takes about 60 ms instead of about 100 ms. It finds wStack.yaml once per call, and on bash 4 or later it edits short command text in place instead of starting tr.
- **change:** `fm_get` reads front matter in bash, and `settings_raw_value` reads wStack.yaml in bash, with the same results as the awk versions.
- **change:** `risk_contract.py` loads argparse, subprocess, and tempfile only when it needs them, so `held-count` and `lookup` start faster. `contract-validate.sh` checks the yq version only when yq cannot read the file. `evidence-delete.sh` starts one jq per listing instead of two.
- **change:** 146 scripts and tests find their folder without starting `dirname`.
- **fix:** `check-page-width.sh` lets the local server pick its own port (`scripts/lib/static_server.sh`), so two checks at the same time never race for one port.
- **change:** The slow test files do less work: `test_contract_blocks.sh` runs its zsh half as `test_contract_blocks_zsh.sh`. `test_build_task_page.sh` leaves the serial lane and opens one browser per width. The guard test fixture builds the hook input in bash. The fake tools start with `/bin/bash`.
- **fix:** The render tests print the renderer's error when a render fails.

## 0.24.5 - 2026-12-05

- **change:** The guard hook runs in about 30 ms instead of about 90 ms for a read-only command, and in about 95 ms instead of about 160 ms for other commands. It reads the hook input with one jq start instead of seven.
- **change:** For a read-only command without a quote or a backslash, or with a new line, the guard starts no python3 and no git. The plain split gives the same segments as quiet_check.py for such a command. The default branch lookup runs only for a command that the rules judge.
- **change:** `guard.sh` and `lib/modes.sh` find their folder without `dirname`.

## 0.24.4 - 2026-12-05

- **change:** `tests/run-all.sh` runs 8 test files at a time, and the full suite takes about 5 minutes instead of about 13. `WSTACK_TEST_JOBS` sets the count. The slowest files of the last run start first. The times are in the git-ignored `tests/.last-times`.
- **change:** A file with the line `# test-lane: serial` runs in one shared lane, one file after another. Four files that bind a port they chose first carry it.
- **change:** The runner prints each file's output as one block, then the 10 slowest files and the names of the failed files.
- **fix:** If a job of the runner is killed, the run still prints every other log and names each file that did not run.
- **fix:** A pipe into `grep -q` could make a check fail on a match: `grep -q` exits early, the writer gets SIGPIPE, and `pipefail` reports the pipe as failed. All 245 such checks now use `grep_all` from `tests/_assert.sh`, which reads all input.
- **fix:** The 8 wall-clock limits in the guard tests use `time_limit_ms`. The runner makes each limit three times longer when files share the CPU.
- **change:** `test_guard.sh` is split into `test_guard.sh`, `test_guard_quiet.sh`, and `test_guard_away.sh`, which share `tests/lib/guard_fixture.sh`. The 620 checks stay the same.
- **change:** The new `tests/test_run_all.sh` covers the runner: the exit code, the output blocks, the serial lane, the order, and a bad `WSTACK_TEST_JOBS`.
- **docs:** The README drops the Layout section and its diagram.

## 0.24.3 - 2026-12-05

- **fix:** The risk judge can record a step that spans lines, such as a commit with a message body. Before, the guard read any line break as a second command and denied the judge's own record call, so such a step could never run in away mode. The record call still passes only as one command with no redirection.
- **fix:** The risk judge reads `~/.wstack/personal-repos.txt` with the Read tool. Before, it used Bash, the guard denied the read, and the judge rated every repository as reaching others.

## 0.24.2 - 2026-12-05

- **fix:** An audit read every place in `scripts/` and `hooks/` that can hide an error: 367 sites across about 80 files. 31 swallowed errors now speak out loud. Each one exits with a named message, logs to `~/.wstack/errors.log` from a hook, or keeps the reason that it used to drop. One example is a corrupt stack `plan.json`. Others are a failed `shasum` in the guard, bad JSON in `held`, and a corrupt pre-push `index.json`.
- **fix:** Each other site carries a same-line comment. `# expected:` marks a normal outcome. `# handled:` marks an error that is re-raised or turned into a named exit. `# fail open:` marks a hook that logs it.
- **feat:** The new `tests/test_error_sites.sh` fails on each error-hiding site that has no such comment. The sites are `2>/dev/null`, `>/dev/null 2>&1`, `|| true`, `|| exit 0`, and `except`.
- **fix:** `contract-open.sh` names a vault with no `01Project` folder. Before, it exited 1 with no message.
- **fix:** The error log writes a repeat of its last line only once, so one repeating error counts once in the band.
- **fix:** A failed `git fetch` at launch prints its reason, with any credential in the remote URL masked.
- **fix:** A job container that `docker rm` cannot remove is named on stderr.
- **docs:** The top rule in `CLAUDE.md` names the four comment tags and the test. The `held` list of `report.md` is a JSON string array, as `deliver-task` now says.

## 0.24.1 - 2026-12-05

- **fix:** `contract-validate.sh` names a badly shaped contract instead of a jq crash. Each of these is now an error that names the section: a section that is not a map, an `items` that is not a list, and an item that is not a map. This holds for every section, not only `risk`.
- **fix:** `contract-refs.sh`, `contract-ref-shift.sh`, the contract renderer, and `risk_rate.py` stop on a badly shaped contract. Each error names the broken part and points to `contract-validate.sh`. Before, they crashed with a traceback, printed a jq error and exited 0, or skipped the part in silence. The new `scripts/contract_shape.py` holds the shape rules that they share.
- **fix:** `contract-validate.sh` names three more shapes: a `sources` element that is not a string, a plan item that is not a map, and `refs` that is not a list. Every shape error of the readers is now a validator error too.
- **fix:** If `risk_rate.py`, `contract-ref-shift.sh`, or `contract-render.sh` exits non-zero, the skill shows you the error text and writes it in `run-log.md`. A failed re-rate or ref shift stops the task. Its check did not run.
- **feat:** A hook that must not block the session logs its error in `~/.wstack/errors.log`. `status` prints `errors: <n>`, and the band shows the count in red.
- **docs:** `docs/runbook-errors.md` turns an error into a GitHub issue. `scripts/error-issue-draft.sh` drafts the issue, and `.github/ISSUE_TEMPLATE/harness-error.md` is the form. The draft is scrubbed and needs your yes before it is posted.
- **docs:** `CLAUDE.md` opens with the top rule: errors speak out loud.

## 0.24.0 - 2026-12-05

- **feat:** A service contract can hold a risk map: the optional section `sections.risk`. Each item names the paths where a change is hard to undo, with `paths`, `level`, and `undo`. The contract note and page show it as "Risk map".
- **feat:** The contract reader proposes risk items in the gate patch for migrations, auth, payment, infrastructure, and public API paths. You approve them with the spec.
- **feat:** Confirmation rates each task with the new `scripts/risk_rate.py` and writes `undo_rating` in `spec.md` and an `Undo rating:` line under `## Scope`.
- **feat:** After the work, wStack rates the files that really changed. If the rating rose, the task stops for you.
- **feat:** Four facts let wStack approve a spec itself under `decision: sleep`: the undo rating is `low`, no step is non-undoable, the contract does not change, and no deliver target pushes or opens a pull request. Every other spec still waits for you.
- **fix:** The contract gate can add the `risk` section to a contract made before 0.24.0, and its undo removes the section again.

## 0.23.1 - 2026-12-05

- **fix:** The sleep Stop hook reads only the last line of a reply. It no longer treats a heading, a quoted "let me know" above the last line, `主要我`, or `需要我們` as a question. It now finds a question inside full-width brackets, such as `（要繼續嗎？）`.
- **fix:** The sleep deny of `AskUserQuestion` names the way to lift it: `/wstack-set decision interact`.

## 0.23.0 - 2026-12-05

- **feat:** Hooks enforce sleep and away mode in a task session. The guard denies `AskUserQuestion`, and a new Stop hook (`scripts/sleep_stop.py`) blocks a reply that ends with a question or an offer. It blocks only while the task runs on its own (`drafting`, `executing`, `verifying`). Every place where the task waits for you stays a stop. A session with no open task is never blocked.
- **feat:** `wstack-mode.sh status` prints `guard: on|off` for the kill switch and `enforce: on|off` for the sleep hooks.
- **feat:** The band shows `sleep enforced` while the hooks act. It shows `GUARD OFF` in red, and `away: on`, `quiet: on`, and `held: <n>` in yellow, while each one applies.
- **docs:** `docs/roadmap.md` adds a risk map in the service contract and page answers without a paste.

## 0.22.0 - 2026-12-04

- **breaking:** wStack has 8 skills that you start, not 15. The old names are gone. The next bullets give the new name of each old command.
- **breaking:** `/wstack:init-org`, `/wstack:init-service`, and `/wstack:mode init` are now `/wstack:align-contract`.
- **breaking:** `/wstack:open-contract` is now `/wstack:contract`.
- **breaking:** `/wstack:draw-contract` is now `/wstack:contract <service> draw`.
- **breaking:** `/wstack:continue-work` is now `/wstack:start-task --continue`.
- **breaking:** `/wstack:audit-review <task_id>` is now `/wstack:start-task --task <task_id>`.
- **breaking:** `/wstack:build-stack` and `/wstack:run-stack` are now `/wstack:stack`.
- **breaking:** `/wstack:create-handover <topic>` is now `/wstack:handover <topic>`.
- **breaking:** `/wstack:wrap-up-handovers` is now `/wstack:handover`.
- **breaking:** `/wstack:phone-link` is now `/wstack:mode phone`.
- **feat:** `/wstack:align-contract` is safe to run again. It scaffolds a missing org file, then does the old init-service work. If the contract exists, it redraws the stale deep dives and opens the contract page.
- **feat:** wStack runs a missing step itself, in place of a stop that names another command. `start-task` aligns a repository that has no `wStack.yaml`, and it audits an `in-review` task. If the stack is not up, `/wstack:stack` builds it first. `align-contract` scaffolds a missing org file. A step that writes still asks you once.
- **feat:** `/wstack:start-task` with no arguments also finds the paused session jobs of the current folder.
- **fix:** With `decision: sleep`, the contract gate no longer asks whether to go on without a contract. It goes on and logs the decision. Work mode writes the decision setting in `run-log.md` before the first stage.
- **feat:** Every page link that wStack prints is a `file://` URL, with the anchor of the section. Terminals such as Herdr open it on Cmd-click. `scripts/page-url.sh` makes the link.

## 0.21.0 - 2026-12-03

- **breaking:** wStack needs no other plugin. Its own renderer in `scripts/page/` builds every page: the task page, the asks, the retro page, the stack report, the notes, and the contract deep dives. It needs Node.js 20 or later. The renderer is inspired by answer-me-with-html, and its code comes from answer-me-with-html 0.6.4 under the MIT license. `scripts/page/README.md` lists what came from where.
- **breaking:** The phone link uses the wStack page server. `/wstack:phone-link` copies the page into `~/.wstack/serve/pages/`. If no server runs, it prints `node "<plugin>/scripts/page/page.mjs" serve --tailscale ...`. A running `am serve` no longer counts. Stop it, and start the wStack page server. The secret file `~/.wstack/am-serve-secret` stays the same.
- **change:** `/wstack:draw-contract` draws a deep dive as a page with the `flow`, `sequence`, `state`, or `tree` component. It no longer uses the diagram-design plugin, so a task never skips a deep dive for a missing plugin.
- **feat:** The guided diff on the task page shows the real hunks of each changed file, with the changed words marked. A `diff view=inline` block shows a prose change as one row for each changed line. `templates/page-format.md` holds the draft syntax for every page.
- **change:** `scripts/preflight.sh base` no longer looks for the answer-me-with-html plugin. It asks for Node.js 20 or later.

## 0.20.0 - 2026-12-03

- **breaking:** The settings band above the prompt is now part of the `wstack` plugin. One install gives you the workflow and the band. The marketplace no longer lists `wstack-settings`. If you installed it, run `claude plugin uninstall wstack-settings@wstack`, so only one band and one `/wstack-set` remain.
- **change:** The band shows in every project while `wstack` is on. A project with no `wStack.yaml` shows the `/wstack:init-service` hint. The band has no separate off switch.
- **change:** The band runs `scripts/wstack-mode.sh` of its own plugin, and it reads `vault_path` and `tasks_dir` from the `wstack` options. Before, it looked up the `wstack` install with `claude plugin list` and read the options from the settings files.

## 0.19.0 - 2026-12-03

- **feat:** The `wstack-settings` band shows `task: <task_id>`, the open wStack task of the session, or `task: none`. A session that ran `/wstack:start-task` shows its task in any folder, also with no wStack worktree. A new session inside a worktree that wStack made shows the task of that worktree. A delivered or cancelled task does not show. `/wstack-set` with no arguments prints the same line. Update with `claude plugin install wstack-settings@wstack` (0.3.0).
- **feat:** `wstack-mode.sh status` prints a last line, `task: <task_id>` or `task: none`. It reads the session id from `CLAUDE_CODE_SESSION_ID` and the vault from `WSTACK_VAULT_PATH`, else `CLAUDE_PLUGIN_OPTION_VAULT_PATH`. With no vault, the line is `task: none`.

## 0.18.0 - 2026-12-02

- **feat:** The `wstack-settings` plugin is now part of this repository, in `mods/wstack-settings`, and the wstack marketplace lists it. Install it with `claude plugin install wstack-settings@wstack`. Before, it was a local mod outside the repository.
- **fix:** A press on a key in the band above the prompt now sticks. It always writes the other value to `wStack.yaml`. Before, a press on `dev_mode` sent the old names `work` and `quiet`, which `wstack-mode.sh set` refuses. A press on a value from the file went back to the time default, so the band showed `(auto)` again.
- **fix:** The band shows `(auto)` only for a time default. A `dev_mode` with an old name in the file shows without `(auto)`, and a press writes the new name. An invalid value shows `(invalid)`.
- **fix:** A press writes the other value of what the band shows. A hand edit of `wStack.yaml` or a new time default after the draw does not change that.
- **fix:** `wstack-mode.sh set` replaces the line that wStack reads. Before, a hand-written line with a comment, quotes, no space after the colon, or an invalid value stayed in place. The command then added a second line that wStack never read, so the value did not change. Now the command also removes such a second line.

## 0.17.3 - 2026-12-02

- **fix:** `/wstack:audit-review` reads `blocking_findings` in `review.md` before the push and before the merge ask. A blocking finding from an earlier run now stops both, as a new one does. The audit lists it as a mismatch with the pick `fix code to design`, so a fix and its review can clear it.
- **fix:** `/wstack:audit-review` shows a comment from the same second as the last collect again. Before, such a comment never came back.
- **fix:** The Review points section of the task page keeps the labels Alignment, Mismatches, Comments, and Checks. `audit.md` now starts with a short `## Review points` summary.
- **fix:** After you approve the spec, the goal line of `task.md` holds the first sentence of the approved Goal. Before, it kept the rough idea from the launch. The new script `scripts/task-goal-set.sh` writes the line.
- **fix:** A launch that fails with exit 6 or 7 now also sets `task.md` to `cancelled`. Before, `task.md` stayed at `drafting`.
- **fix:** At the end of Deliver, the task page is built again. It shows the current status, and the ship ask is gone for the status `in-review` or `delivered`.
- **fix:** The review gate needs the Develop details section in `task.html`. The page of the spec step alone no longer passes.
- **fix:** A page build with no ask file keeps the open interact question on the page. An answered question file is renamed `ask-<n>.done.md`.
- **fix:** `/wstack:start-task` and `/wstack:audit-review` compare real paths. A session in a subfolder of the worktree, or under a symlink, no longer leaves and enters the worktree again.
- **fix:** A `HOME` that holds `|` or `&` no longer breaks the page link in `task.md`.
- **docs:** The spec says that the audit drops the comments of your own gh login. Deliver says where the pull request number comes from. The retro file heading `## RD answers` is now `## Task answers`, and the docs say "task session" in place of "RD". The ship-stop eval and a contract eval grader use the 0.17 words.

## 0.17.2 - 2026-12-02

- **fix:** `/wstack:audit-review` names each reply draft by the GitHub id of its comment, `audit-reply-<comment id>.md`. Before, the name was the place of the comment in the run, so a later run showed an older draft for another comment. If you pick Reply on a comment that had no draft, the audit writes the draft first.

## 0.17.1 - 2026-12-02

- **fix:** The settings template that `/wstack:init-service` writes now describes 0.17.0. `mobile` prints a phone link for the task page. `dev_mode` takes `to_remote` or `only_local`. `decision` names the Decisions section and the active section of the task page.

## 0.17.0 - 2026-12-02

- **feat:** A task has one page, `$HOME/.wstack/pages/<task_id>/task.html`, with a sticky navbar: Design, Develop details, Review points, Decisions. It replaces `spec.html`, `review.html`, and `decision-<n>.html`. Every stage writes its section.
- **feat:** The vault task folder holds `task.md` at its root (status, page link, branch, pr, `shipped_head`, `audited_head`, `audited_at`). Every other task file is in `work/`.
- **feat:** `/wstack:start-task` runs in the current session. A `code` task gets a git worktree and the session enters it with `EnterWorktree`. If Claude Code refuses, it prints a `cd ... && claude ...` line.
- **feat:** `/wstack:audit-review [task]` reads the task files and the pull request: new commits, base moves, new comments since `audited_at`, and CI checks. It runs the reviewer in audit mode and rebuilds Review points. It asks per mismatch (fix the code to the design, or update the design to the code) and per comment (fix, reply, or skip). It asks before it pushes, replies, and merges (`gh pr merge --merge`). Then the task is `delivered` (merged) or `cancelled` (closed).
- **feat:** Deliver opens the pull request and sets the new status `in-review`.
- **change:** The sleep Decisions table reads `| Topic | Decision | Options with pros and cons | Impact scope |`, sorted high, medium, low.
- **breaking:** `/wstack:board`, its `--watch` option, and the board snapshot page are gone.
- **breaking:** `resume-task.sh`, the herdr task workspace, the per-task Claude session, the task-session Remote Control names, `scripts/lib/herdr.sh`, and the herdr preflight warning are gone. Run another Claude session to work on tasks in parallel.
- **breaking:** The `merge` deliver target is gone. Merge in `/wstack:audit-review`.

## 0.16.1 - 2026-12-01

- **change:** The `dev_mode` value `local_only` is now `only_local`, the name you picked. `only_local` keeps every step on this computer. `to_remote` stays.
- **change:** `local_only` from 0.16.0 still reads as `only_local`, as `quiet` does. `/wstack:mode status` asks you to rename it, and `set dev_mode local_only` exits 2 and names `only_local`.

## 0.16.0 - 2026-12-01

- **feat:** `/wstack:phone-link [page]` prints a phone link for a wStack page. With no page, it takes the newest page under `~/.wstack/pages/`. It copies the page into the answer-me-with-html pages folder and prints the `am serve` link. If `am serve` does not run, it prints the command that starts it (`am serve --tailscale --port 8765 --secret-file ~/.wstack/am-serve-secret`) and exits 3. A server without `--tailscale` also gives exit 3, because a phone cannot open a `127.0.0.1` link. It never starts the server itself. If you set the am `pages_dir` setting, the copy goes there.
- **change:** With `device: mobile` or `--mobile`, the spec, review, and decision pages each get a phone link, not a Claude artifact. If no server runs, the task tells you the start command and goes on. Remote Control for task sessions stays.
- **change:** `render-page.sh` and `phone-link.sh` find am.mjs the same way, through `scripts/lib/am_path.sh`.
- **change:** The artifact rule `skills/start-task/references/mobile.md` and the `mobile-publish` eval are gone.
- **change:** The `dev_mode` values in `wStack.yaml` are now `local_only` and `to_remote`. `local_only` keeps every step on this computer, and it replaces `quiet`. `to_remote` lets steps reach the remote (push, pull request, deploy, upload), and it replaces `work`. The default is `to_remote` Mon-Fri 9:00-18:30, else `local_only`.
- **change:** The old names `quiet` and `work` still work. `/wstack:mode status` shows the new name and asks you to rename the old one, for example `dev_mode: to_remote (wStack.yaml, old name work: rename it)`.
- **change:** `/wstack:mode set dev_mode` takes only `local_only`, `to_remote`, or `default`. It refuses `work` and `quiet` and names the new value. The quiet-mode hold message now says `/wstack-set dev_mode to_remote`. Quiet mode itself keeps its name: the flag `~/.wstack/quiet` and `/wstack:mode quiet on|off` do not change.
- **fix:** The spec tag also covers the spec frontmatter and the contract gate patch. The keys that the flow writes while the page is open (`status`, `approved_at`, `session_ids`, `paused_from`) stay out. The ship tag also covers the spec body and, for a `code` task, the commit of the task worktree. A task that waits at an ask during the update gets "no answer" for its next Reply once. Type the answer, or answer on the new page.
- **fix:** A failed hash tool makes `page-head.sh` exit 2. Before, it printed a question with an empty tag.
- **fix:** The goal on the spec page ends at the first sentence again, also before a lowercase word.
- **fix:** Approve and Deliver ask back only the comments that no earlier Reply of the task holds. answer-me-with-html restores old comments from the browser, and those are not asked again. `scripts/reply-comments.sh` finds the new comments. Change and Fix first also take only the new comments. If none is left, Claude asks what to change.
- **feat:** A typed `cancel` at the ship stop writes the retro note and cancels the task, like Cancel at the retry limit.
- **fix:** A failing loop in `tests/test_skills.sh` no longer ends the whole test file.

## 0.15.0 - 2026-12-01

- **feat:** Gate is the theme of every page that `scripts/render-page.sh` renders: spec, review, retro, decision, board, and stack report. `themes/notion.json` is gone. `--theme-file` still sets another theme.
- **feat:** `templates/page-guide.md` is the one page guide for every page. A page opens with a callout that holds the answer, and a page that needs an answer ends with an ask.
- **feat:** You approve a spec with the Reply button. `spec.html` ends with the ask "Approve this spec?". A Reply pick of Approve or a typed `approve` approves. An untouched ask never approves.
- **feat:** Every task stops at the ship ask "Ship this task?" on `review.html`, with the options Deliver, Fix first, and Hold. The new status is `awaiting-ship`, and the new stop stage is `ship`. A typed `deliver`, `fix first`, or `hold` also works. Your Deliver sets `ship_approved_at` in `report.md` and approves every target, a merge included. Claude never sets it.
- **feat:** With `decision: sleep` or `away: on`, Claude answers the ship ask. It picks Deliver for a passing task with no blocking finding, and Hold otherwise. It records a `ship` row in the Decisions table. The risk judge still judges each target that needs approval. The final reply lists every Decisions row.
- **feat:** The retro page has an ask that picks the proposals to apply. The vault note holds no ask block.
- **change:** The stack report starts with a callout "N of M scenarios pass" and shows a status cell for each scenario.
- **change:** Mobile artifacts stay as they are. Release 0.16.0 removes them.

## 0.14.6 - 2026-12-01

- **fix:** The test suite passes under `/bin/bash` 3.2. Bash 3.2 brace-expands a quoted JSON object such as `"{\"a\": 1, \"b\": 2}"` inside `"$(...)"`. Because of that, 10 cases in three test files sent split JSON and failed. Some `refused` cases passed only because the split JSON was refused too. The runner and gate tests now turn brace expansion off, and the settings test reuses its `guard_reason` helper. The shipped scripts had no such failure under bash 3.2.

## 0.14.5 - 2026-12-01

- **feat:** The env var `WSTACK_TIMEZONE` sets the zone of the default times in `wStack.yaml`, for example `Asia/Tokyo`. Set it in the `env` block of `~/.claude/settings.json` for every project, or of a project's `.claude/settings.local.json` for one project. Without it, the times stay UTC+8. An unknown zone name prints a warning and keeps UTC+8, because `date` reads an unknown zone as UTC without an error.
- **change:** The default `dev_mode` is `work` until 18:30 on Mon-Fri, not 18:00. The clock now reads minutes too.

## 0.14.4 - 2026-11-30

- **feat:** `wstack-mode.sh set <key> <value>` changes one setting of the current project's `wStack.yaml`. The value `default` comments the key out, so the time default applies again. The guard asks you before Claude runs it.
- **fix:** When quiet mode holds a step because of the schedule, the hold message says so and names the way out: `/wstack-set dev_mode work`, or your approval of `wstack-mode.sh set dev_mode work`. Before, `quiet off` was the only hint, and it cannot change the schedule. `quiet off` now says when the schedule keeps quiet on.
- **feat:** Every guard question ends with one line on what a yes does, for example "If you say yes: the step runs now and cannot be undone."

## 0.14.3 - 2026-11-30

- **fix:** A code task worktree starts at a fresh fetch of the remote default branch, not at the HEAD of the main checkout. Before, a checkout on a feature branch carried its unrelated commits into the task.
- **change:** `decision: interact` pages use answer-me-with-html `ask` blocks. You answer on the page, press Reply, and paste the reply into the chat, on a laptop and on a phone alike. The local answer server from 0.14.2 (`decision-ask.sh`) is gone, so nothing runs while a task waits. One page can hold several questions, and its title starts with the task slug, so pages of several tasks stay apart.
- **fix:** When the Goal names a ticket key, for example `CR-2887` or a Jira browse URL, the task branch is `<email local part>/<ticket key>/<slug>`, the form that ticket-key hooks read. Without a key it stays `wstack/<slug>`. `task_branch` in `spec.md` records the name, and Execute and Deliver read it. The exit-5 cleanup hint prints the real branch.

## 0.14.2 - 2026-11-30

- **feat:** With `decision: interact` on a laptop, each question opens a local page with diagrams and one button for each option, plus a field for another answer. `scripts/decision-ask.sh` serves the page on 127.0.0.1, writes the answer to a file, and stops. The task waits for that file. With `device: mobile`, the page is published as an artifact and the question goes through the picker, because a phone cannot reach a server on the laptop.

## 0.14.1 - 2026-11-30

- **fix:** Claude can read `wStack.yaml` with `cat`, `grep`, or `ls` again. The guard asks only for a Bash command that names the file and also redirects into a file or runs a program that writes files. Before, any Bash command that named the file asked.

## 0.14.0 - 2026-11-30

- **feat:** A project keeps its wStack settings in `wStack.yaml` at the repository root. `/wstack:init-service` writes the file, and git ignores it through `.git/info/exclude`. `/wstack:start-task` stops in a repository without the file and tells you to run `/wstack:init-service`. It has three keys. `device` (`laptop` or `mobile`) sets Remote Control and the artifact pages. `dev_mode` (`work` or `quiet`) turns quiet mode on for the project. `decision` (`interact` or `sleep`) turns away mode on, and in `sleep` wStack answers its own questions in a table on the review page. A key that is commented out uses its default in UTC+8: `laptop`, `work` on Mon-Fri 9:00-18:00, and `sleep` from 23:00 to 9:00. `/wstack:mode status` shows each value and its source, and `/wstack:mode init` writes the file in the current repository. A task session starts with Remote Control only when `device` is `mobile`. The guard asks before Claude changes the file.

## 0.13.8 - 2026-11-29

- **fix:** The Vault path of a template `secret` read stays readable in the report. Before, a username equal to the last path segment replaced that segment with a Vault label.
- **docs:** The slice guide says how an amd64 Chrome runs under emulation: the namespace sandbox in place of the setuid helper.

## 0.13.7 - 2026-11-29

- **fix:** A failed services start prints the compose error lines and the last redacted log lines of each app. Before, stack-up printed only "services up failed".

## 0.13.6 - 2026-11-29

- **fix:** http.har and the Pub/Sub taps keep an app name that equals a Vault value. Before, a stub path showed a Vault label there.
- **fix:** A real Vault key takes the field name that the static render named. Two Vault fields can hold one value, and the table named the first match before.

## 0.13.5 - 2026-11-29

- **fix:** Report tables keep every cell after redaction, so report.html builds again.
- **fix:** A Vault value that equals an app name, a service name, or a stub path no longer replaces those names in the evidence.
- **fix:** A key from template text stays a literal in the real table. Before, a matching Vault value made it a Vault key.
- **fix:** The static gate skips the seed placeholder of a whole-secret read. The real gate checks the real leaves.
- **fix:** A CMD of `sh -c` or `bash -c` counts as shell form in the command check.
- **feat:** For a tree on its default branch, stack-build says that the tree gets no pre-push hook.

## 0.13.4 - 2026-11-29

- **feat:** A paused job and a handover note link to each other. `/wstack:pause-work` writes a short "Where it stands" block into the linked handover note, for a person. The job folder stays the version for agents. `/wstack:continue-work` starts from a handover note too. A linked job is kept until its note is archived, and `/wstack:wrap-up-handovers` shows each linked job.
- **feat:** `stack.run(app, command, timeout, service, env)` starts a one-shot job of a slice service, for a service that only runs as a CronJob. The host checks each request, and the runner gets no Docker access.
- **feat:** `stack.stub(to_app, path, body, status)` sets a stub answer for one scenario. `stack.storage_put(bucket, path, data)` puts a file into the storage emulator.
- **fix:** The key gate runs after each render, before its table is offered. Every key that the gate stops on gets a table row.
- **fix:** A slice edit or a compose.yml edit on an up stack takes the stack down and rebuilds it.
- **fix:** The final scan no longer deletes a bundle for public text. Public service-account fields leave the secret list, text the person wrote does not count, and the report is redacted first. Each hit names its file, line, and Vault reference.
- **fix:** The command check compares shell tokens. The label `wstack.cmd: own` skips it for a worker or init container.
- **change:** The table header reads "Inputs hash", so each approved table asks for approval once more.

## 0.13.3 - 2026-11-29

- **fix:** A Secret `.yml`, `.yaml`, or `.json` entry splits into leaf keys in the render container too. The pinned yq 4.30.8 read the old pattern differently.
- **fix:** A glob `allow_real` never covers a Vault key. A Vault value needs an exact `allow_real` entry or a swap.
- **fix:** The static seed covers a Vault field read through a pipe, such as `.Data.data.webhook_url | sprig_b64enc`.
- **fix:** A static render failure prints the first consul-template or helm error line. A nil values key adds a hint about `render.values`. A real render still prints only the label.
- **fix:** Key names keep a Vault value that is a plain identifier, such as `service_account`. Values and logs stay redacted.

## 0.13.2 - 2026-11-29

- **fix:** A Secret file whose key ends in `.yml`, `.yaml`, or `.json` gives one gate key per leaf, like a ConfigMap file. Other Secret files stay one key.
- **fix:** Container env in a StatefulSet, DaemonSet, Job, or CronJob goes through the key gate and into the env file. Before, only a Deployment's env did.
- **fix:** A values template can loop over a Vault list field and read nested Vault fields such as `.Data.data.mongo.uri`. The static render seeds lists and nested maps. A short item from Vault stays a Vault key, so it needs `swap` or `allow_real`.
- **fix:** An env var with `valueFrom.secretKeyRef` or `valueFrom.configMapKeyRef` gets its value from the chart's Secret or ConfigMap.
- **fix:** `Edges: none` is a complete feature header, for a stack of one app. A run with no real edge says that it proved no cross-service call.
- **feat:** `outside:` in the root slice's `stack.yaml` keeps neighbors out of the stack. Their edges become stub edges and outside edges.
- **feat:** If exactly one env repo tree is clean and at `origin/<branch>` on `origin/HEAD`, the build picks it with no question.
- **feat:** If a slice command or entrypoint does not hold the image CMD, `stack-up` prints a warning.
- **fix:** A slice folder with neither `stack.yaml` nor `compose.yml` counts as no slice.
- **feat:** A slice can declare `cdn: { bucket: <name> }`. The stack then serves that bucket of the storage emulator over HTTPS at `${WSTACK_CDN_HOST}`, with a throwaway local CA in `/render/cdn/`.

## 0.13.1 - 2026-11-29

- **docs:** `skills/build-stack/slice.md` explains how to write a stack slice: the layout, the `stack.yaml` keys, how the containers read the rendered configuration, stubs, features, and the org deny list. `/wstack:build-stack` names it when a slice is missing or fails the lint.

## 0.13.0 - 2026-11-29

- **feat:** `/wstack:build-stack` builds a local stack of a service and its contract neighbors in Docker. It uses the real development configuration in a tmpfs volume, emulators, and stubs, and asks once for each tree and substitution table.
- **feat:** `/wstack:run-stack` runs the cross-service scenarios of the vault slice. It writes a redacted evidence bundle and a report. Only a full run with no coverage gap writes a pass stamp.
- **feat:** A git pre-push hook blocks a push of a stack branch whose tree has no pass stamp. `WSTACK_STACK_CHECK=skip` bypasses it.
- **feat:** Every published port of a stack binds 127.0.0.1 only.
- **feat:** `/wstack:mode away` lets work go on while you sleep. The `wstack:risk-judge` agent judges each risky step, a step with an undo goes on, and a step with no undo stops. `/wstack:mode report` lists every judgment.
- **feat:** `/wstack:mode quiet` holds every step that other people see, such as a push, a pull request, or a comment, while local work goes on.
- **feat:** `/wstack:pause-work` asks each background agent for a checkpoint and stops the work of the session. It writes a job folder in `~/.wstack/jobs/`. Any agent, Claude or another tool, can continue the job.
- **breaking:** `/wstack:resume-work` is now `/wstack:continue-work`. It reads job folders and the old pause notes.
- **change:** Checks that skill text made in prose are scripts now: `review-check.sh` for the review gate, `find-test-skips.sh` for allowed skips, and a shared move in the handover archive.
- **fix:** `redact-log.sh` redacts a `name=value` pair at the start of a line.
- **fix:** The handover archive moves a note by path and writes the archived text only after the move succeeds.

## 0.12.4 - 2026-11-28

- **fix:** Inline code on the contract page has a light background in light and dark mode.
- **fix:** In a part card, each "called by" and "calls" label sits 4 px above its own list and 12 px below the list before it.

## 0.12.3 - 2026-11-27

- **fix:** The contract page shows each `` `code` `` span as inline code, not with raw backticks. This covers item text, the summary, plan titles and reasons, part-card lists, and the keys under the diagrams.
- **fix:** `contract-refs.sh` and `contract-ref-shift.sh` find the clone of a repo with no Service Mapping row at `<workspace_root>/<owner>/<repo>`, and also at `<workspace_root>/<repo>` as before.
- **fix:** Both scripts check and print each distinct ref once. The `refs:` line counts distinct refs.
- **fix:** A card on the contract page has no extra space above its first line or below its last line.
- **docs:** draw-contract and the Execute step say that the page draws a `sibling: true` layer under the nested layers when side by side is wider than 1100 px.

## 0.12.2 - 2026-11-27

- **feat:** `contract-ref-shift.sh` checks cross-repo refs in the local clone of each repo. A ref whose file did not change gets a `shift:` line with the new commit to write. A ref whose file changed gets a `changed:` line.
- **fix:** The contract page keeps one centered column. Each diagram sits on the column's center line at full size, and a wider diagram extends equally on both sides. Part cards use at most two columns.
- **fix:** In the states picture, the number markers at one box side keep an 8 px gap.
- **fix:** An implements line between neighbor pill rows runs as an elbow (down, across, down), not as a slanted line.

## 0.12.1 - 2026-11-27

- **fix:** The architecture picture gives an implements pair its own lane across a wrapped pill row. A straight line no longer crosses a pill.
- **fix:** In the states picture, a lane under the boxes uses the bottom edge of a box that is the last row of its column. It no longer crosses the arrows into its source or out of its target.
- **fix:** Implements lanes from different pills nest. When the adapters and the ports are in mirrored order, no two lanes cross. In the same order, two lanes cross at most once.
- **fix:** The innermost layer box holds the lane bands under its pills.
- **fix:** Note headings escape `<` in sequence and state titles, so Obsidian shows the text.
- **fix:** `find-stale-refs.sh` finds a renamed file with a non-ASCII name.

## 0.12.0 - 2026-11-26

- **feat:** The vault note fits a phone. No line in a note code block is wider than 40 columns. The flow is an overview drawing plus one "called by" and "calls" list per part. A sequence is a numbered step list. A state lifecycle is a start line plus a key grouped by source state. The architecture is a tree plus an `Implements:` list. A cut text keeps its `…[n]` footnote under `labels:`.
- **feat:** The HTML page fits a laptop. A figure can grow to `min(1200px, calc(100vw - 32px))`. Every picture of the test fixture `tests/fixtures/contract/media-shaped-diagrams.yaml` is at most 1100 px wide. That fixture has 4 parts, 8 callers, 9 dependencies, and 37 edges. The flow is an overview picture plus one card per part. Sequence and state arrows carry numbers, and a key under the picture gives each number its text.
- **fix:** The states picture uses a ladder layout. No two arrows cross in the 10-transition lifecycle of `tests/fixtures/contract/media-shaped-diagrams.yaml`. A forward-only lifecycle is no wider than in 0.10.0, and the start arrow has its own slot.
- **fix:** The architecture picture wraps pills inside a wide layer and moves siblings under the nested group. Implements lanes are 8 px apart, and lanes from one pill leave from separate points.
- **fix:** `shape_hash` treats `sibling: false` like a missing `sibling`, so that change no longer marks a deep dive stale. Layout changes never change the hash.
- **fix:** The page counts use real plurals, such as "1 ability" and "67 abilities".
- **feat:** The new script `scripts/contract-ref-shift.sh` prints each local ref whose file changed between two commits. A rebuild of a contract can start from the current contract or from the reviewed `contract.draft.yaml` of an undone task. It reads again only the refs that changed.
- **change:** The reviewer blocks a flow that misses any service, database, queue, or other network peer in `depends_on`.
- **change:** The draw-contract skill has a note for looking at an HTML file with `playwright-cli`.

## 0.11.0 - 2026-11-26

- **feat:** An architecture layer can carry `sibling: true`. The ASCII view and the SVG view draw it beside the nested layers. The validator rejects a non-boolean value.
- **feat:** A `flow` deep dive can merge three or more callers of one part into one node. Its label gives the count. A `flow` deep dive can also merge the arrows from several parts to one dependency into one arrow from the zone around the parts. A sublabel names the merged parts. Every merged item still comes from the JSON.
- **fix:** The ASCII view cuts an arrow label over 32 display columns and ends it with `…[n]`. An arrow label is a flow edge, a sequence step, or a state transition. The full arrow labels are listed under `labels:`. A flow node name or an architecture component label ends in `…` with no footnote. The cut counts display columns. A wide character counts as two. So a wide-character name is cut at about 15 characters.
- **fix:** The states SVG gives each back arrow and each same-column arrow its own lane. No arrow crosses a box. No label overlaps a label, a box, or another arrow.
- **fix:** The `implements` lines no longer cross other pills.

## 0.10.1 - 2026-11-26

- **fix:** wStack needs mikefarah `yq` version 4.30.8 or later, not 4.22.1. The scripts use `-r` (yq 4.25.3) and `"\n"` in an expression (yq 4.30.3). 4.30.8 is the oldest yq that the full test suite passed on. On yq 4.22.1, 99 checks failed.
- **change:** A rebuild no longer archives every file of the contract folder. The task asks about each vault doc (a file such as `PRD.md` or `docs/*.md`): keep it or archive it. The spec records the answers in `## Vault docs`. Deliver writes `docs-archive.txt`, and `contract-deliver.sh write` archives the old contract files and only the listed docs. A doc that stays prints `unchanged:`.
- **fix:** `contract-deliver.sh undo` moves archived files back one by one, so an archived `docs/` merges into a live `docs/`. Before, it refused a live `docs/`. A live file with the same path still stops it with no change. It also reads archives made by 0.8.0 to 0.10.0.
- **fix:** Preflight now reports an old mikefarah `yq` as `OLD yq <version> (need 4.30.8)`. Before, a yq older than 4.30.3 was reported as `MISSING`, because it prints its version with no `v`.

## 0.10.0 - 2026-11-26

- **feat:** A service contract can hold a `diagrams` block with four subjects: the component `flow`, `sequences`, `states`, and the `architecture` layers. The validator checks its shape. `contract-refs.sh` proves every ref in it. The vault note draws the block as ASCII, and the HTML page draws it as SVG. A contract with no `diagrams` block stays valid and renders as before.
- **feat:** `/wstack:draw-contract [<service>] [<what to draw>]` draws a deep dive with the diagram-design plugin. A deep dive is one HTML file in the `diagrams/` folder next to the contract. The contract page links it. If the contract changed that part of the block after the drawing, the page marks it `stale`. A change that only moves cited lines does not make it stale. diagram-design is a soft dependency. Without it, deep dives are skipped with one line in `run-log.md`.
- **feat:** A contract task draws the `flow` deep dive at Deliver and redraws each stale one. If a contract update changes the `diagrams` block, it redraws the stale deep dives. This holds for gate step 9, "Pending items", and the retro. Undo restores the drawn files. New scripts: `scripts/contract-diagram.sh`, `scripts/contract_diagrams.py`, and `scripts/contract_diagrams_svg.py`.
- **change:** Existing contracts have no `diagrams` block. They get one through a contract task rerun with a `**change:**` line. Nothing else breaks.

## 0.9.0 - 2026-11-25

- **feat:** `/wstack:open-contract [<service>] [--note]` opens the HTML page of a service contract. With no service name, it opens the contract of the current repository. `--note` opens the vault note in Obsidian. It renders the view again first when the view is missing or older than the contract. If no contract matches, it lists the rendered contracts. A session can run it on its own when you ask to see a contract. The new script `scripts/contract-open.sh` does the work.
- **fix:** The vault note and the HTML page show no `Open questions` heading when the section has no items.
- **fix:** Deliver of a `contract` task makes the `decisions/` folder only when it copies a decision file. Before, it left an empty folder.

## 0.8.0 - 2026-11-24

- **feat:** The service contract is a YAML file, `<app_name>.contract.yaml`, with seven fixed sections. Scripts generate two views from it: a vault note, `<app_name>.md`, and an HTML page in `~/.wstack/pages/contracts/`. Every write through `contract-edit.sh` renders both views.
- **feat:** New scripts: `contract-validate.sh` checks the schema. `contract-refs.sh` proves that every ref exists at its commit. `contract-render.sh` writes the views. `contract-deliver.sh write|undo|rehearse` delivers a `contract` task, undoes it all or nothing, and rehearses both on copies. `contract-verify-draft.sh` runs the four draft checks.
- **feat:** `contract-check.sh --coverage` proves that the `sources` globs claim every tracked file. `--mapping-from <path>` lets a draft in a task folder find its dependencies.
- **feat:** Verify re-reviews an edit made after the last review. It uses the diff since that review.
- **feat:** Execute fetches another repository before it cites it.
- **feat:** Deliver's Finish gives a file tree, the repositories that did not change, and the open commands.
- **change:** Plan items live in the contract, in `planned`. The file `plan.md` is gone.
- **change:** Repository ADRs are a `team_docs` glob. A `contract` task no longer copies them into decision files.
- **change:** When a doc and the code disagree, the task writes the case to `disagreements.md`, and Deliver copies it into the report.
- **change:** The reader's patch is YAML with a `sections:` map. The task files are `contract.draft.yaml`, `contract.before.yaml`, `contract.gate-patch.yaml`, and `contract.patch.yaml`.
- **change:** `yq` version 4.22.1 or later (mikefarah) is a new required tool. `scripts/preflight.sh` checks it.
- **fix:** A rebuild keeps `<app_name>.facts.md` in place. Before, the archive step moved it into `_archive/`.
- **breaking:** Migration: rebuild each existing contract with a `contract` task. Deliver archives the old Markdown files in `_archive/<task_id>/`.

## 0.7.0 - 2026-11-23

- **feat:** `/wstack:init-service <repo-path> ...` sets up each repository you name, in order, from any folder. With no path, it sets up the current folder as before. A path that is not a git work tree is reported, and the other paths still run. The report has one block per repository.
- **feat:** `/wstack:init-service --check` checks every row of the org's service mapping table and changes nothing. For each row, it reports the repository, the `./handover` link, the ignore rule, the vault folder, and the contract state. It warns about an `app_name` that is not kebab-case, and it offers the setup for the rows that need it. The new script `scripts/handover/check-mapping.sh` does the check.
- **change:** `/wstack:init-service` asks you to approve each repository before any write, also a repository that is already mapped. The question shows the link path and the exclude file path.
- **fix:** The retro's `age_days` count is exact. `collect-week.sh` took the time of day from the clock for each date. When the clock passed a second between two dates, a task counted one day younger, and a test failed now and then.

## 0.6.1 - 2026-11-23

- **fix:** `check-page-width.sh` prints only the page width. Under bash 3.2, stopping its local server added a `Terminated: 15` job notice to the output, so a caller that read the width failed.

## 0.6.0 - 2026-11-23

- **feat:** The retro reads every finished task once, whatever its start date. It marks each task it read with `retro_read` in `spec.md`, so a long task is no longer missed.
- **feat:** After the user agrees in the retro, read tasks move to `Tasks/_archive/<week>/<task_id>/`. The move uses `obsidian move`, so Obsidian rewrites the links to the moved notes. A failed move puts the files back, and the retro tries again next week.
- **feat:** Each project with a contract keeps a facts file, `<app_name>.facts.md`, next to its contract. The retro proposes fact candidates from the exit notes and from repeated corrections. The user accepts or rejects each one, and every later task session of the project reads the accepted facts at `Confirmation`.
- **feat:** `/wstack:board` shows the size of each task's changes, for example `2 files +4 -1`, and the live monitor shows it too.
- **feat:** `/wstack:board` shows a `stalled` group: a task session in the `executing` or `verifying` stage while herdr reports it idle or done.
- **feat:** In `Verify`, a test run that reports skipped cases fails its step. A skip that the spec names with a reason is allowed. `Verify` also lists each place that still names a renamed or moved path, and the reviewer judges each one.
- **change:** `spec.html` and `review.html` live in `~/.wstack/pages/<task_id>/`, outside the vault. `build-review-page.sh` takes a required `--page <path>`.
- **change:** A code task started outside herdr puts its worktree under the herdr worktree root, at `<root>/<repo>/<branch-slug>`, not at `~/.wstack/tasks/<task_id>`.
- **change:** The spec template has a new section, `## Moves and renames`.
- **docs:** The README, the spec, and the design describe the archive, the facts file, the task pages, the board changes, and the guards.

## 0.5.0 - 2026-11-23

- **feat:** `/wstack:board` lists every open task session (RD) in groups: needs you, stopped, working, paused, finished, and other. It also writes a Notion-style snapshot page, `Board/board.html`. It offers to close the workspaces of finished tasks, and it skips a worktree that has changes.
- **feat:** `/wstack:board --watch` opens a live monitor in a herdr pane. Every 3 seconds it shows the stage of each RD, its last tool call, and the subagents that run now with their last tool call. A Bash call shows only its description, never its command text.
- **feat:** Each task records the id of every Claude session that worked on it, in `session_ids` in `spec.md`. A restart resumes the last session by its id.
- **feat:** Deliver counts tokens by session id. The new `subagent_tokens` field holds the tokens of the subagents, and `tokens_used` keeps its old meaning.
- **feat:** At Deliver, and at a cancel after the retry limit, the RD writes `retro-note.md`. The note lists slow steps, steps to turn into scripts, gaps in the spec, tool and guard friction, and surprises.
- **feat:** `/wstack:run-retro` reads the exit notes and the transcript stats of each task: tool calls, errors, repeated commands, and compactions. A repeated command keeps only its command name and the subcommand of a tool such as git. No quoted text or secret reaches the retro files. If the evidence raises a question about one task, the retro asks a read-only fork of that RD's session. It records the answer under `## RD answers`.
- **change:** An RD that opens a herdr pane opens it in its own workspace and closes it before Deliver.
- **change:** `render-page.sh` takes an optional `--theme-file <path>`.
- **docs:** The README, the spec, and CLAUDE.md describe the board, the monitor, the exit note, and the retro reopen.

## 0.4.1 - 2026-11-23

- **fix:** The contract scripts reject a block-style YAML list for `ignore` or `pending`. Before, such a list read as empty, and the check reported `fresh`. Now `contract-check.sh` and `contract-edit.sh` exit 2 and name the key. A blank line or a comment line before the first item does not hide the list.
- **fix:** `contract-check.sh` exits 2 on a missing or empty argument. Before, it exited 1, which means stale.
- **fix:** The guard no longer asks for a command that only reads a file that names a guarded command, such as `cat scripts/evidence-delete.sh`. Every part of the command must be a read-only tool. The tools are `cat`, `head`, `tail`, `grep`, `wc`, `ls`, `file`, `stat`, `diff`, and `nl`. The git commands are `diff`, `show`, `log`, `blame`, and `status`. The tool must be called by name and not by path. A git option before the subcommand other than `-C`, `--no-pager`, `-P`, or `--no-optional-locks` gets the normal check. So does a command that runs other commands, for example with `bash`, `eval`, `xargs`, or `-exec`. A backtick or a `$` expansion other than a plain `$name` also gets the normal check. A redirect with `>` also gets the normal check.
- **fix:** The guard also asks before `yarn npm publish`.
- **fix:** The Deliver contract undo also removes the empty `decisions/` and `_archive/` folders.
- **fix:** The contract tag uses the same kebab rule as `create-handover`, so the org `BreakinCode` gives `project/breakin-code/<service>`.
- **docs:** The text in `start-task/references/confirmation.md` says where the gate changes the contract (step G4 and step 9). The `contract-edit.sh` comment no longer claims it is the only writer.

## 0.4.0 - 2026-11-22

- **feat:** `/wstack:pause-work` stops work in the middle, in any session. It writes a resume note first. Then it stops the background agents, shells, and processes that this session started. The note records what it stopped and what still runs. Inside a wStack task, it also sets the task status to `paused`.
- **feat:** `/wstack:resume-work` finds the newest pause note for the current folder. It compares the git state with the note, shows the note, and goes on from the next step. It never resets or stashes. For a paused task, it prints the command that resumes the task in its own folder.
- **feat:** A new task status, `paused`, with `paused_from` in `spec.md`. `/wstack:start-task --task <task_id>` resumes a paused task, and the open-task list shows it. Notes for a session outside a task go in `~/.wstack/pauses/`.
- **feat:** `/wstack:init-service` checks the service contract as its last step. If the contract exists, it reports the status. If there is none, it offers to launch a contract task. Outside herdr, it creates the task and prints the command that starts it.
- **feat:** `/wstack:run-retro` walks contract drift. It resolves pending write-backs, fetches the base branch, and fast-forwards only a clean base branch. It asks which stale sections to update in the same question as the proposals. It writes the contract under the lock and records the undo under `## Contract`.
- **change:** `/wstack:run-retro` goes on in a week with no task folders, so the drift walk still runs.
- **change:** Outside herdr, a code task gets a worktree at `~/.wstack/tasks/<task_id>`, and you start `claude` there. A leftover `wstack/<slug>` branch stops the launch with exit 6.
- **change:** A failed launch (exit 4 or 6) sets the task to `cancelled`.
- **breaking:** The guard always asks. `WSTACK_GUARD_MODE=deny` and the `WSTACK_APPROVED=1` prefix are gone.
- **fix:** The guard also catches `git` and `gh` called by full path, and it judges each command segment. It sees a switch to the default branch behind a prefix such as `env`, `bash -c`, or `then`.
- **fix:** Web checks run playwright-cli in a scratch folder, pick a free port, and close the browser before they delete the folder. No browser and no `.playwright-cli/` folder stay behind.
- **fix:** The contract scripts handle CRLF files, accept only a hex `verified_commit`, keep file modes, and write `set-verified` in one step. `pending-add` skips duplicates. `apply` warns about a new section and takes a repeatable `--section`. If a write fails, `delete-section` exits 2.
- **fix:** The contract hook matches compound and full-path git commands, but not an echoed one.
- **fix:** The gate undo deletes the sections it added and restores `verified_commit`. A closed pull request sets its decision files to `withdrawn`, and a retried write-back adds no duplicate decisions.
- **fix:** The redactor keeps short counters, such as `max_tokens=4096`, and redacts every other secret value, including a 6-digit code and non-string JSON values.
- **fix:** The evidence step replaces old evidence lines, videos are never scaled up, and images are checked against `pr_media_max_mb`.
- **docs:** The README, the spec, and CLAUDE.md describe the new commands, the drift walk, and the `paused` status.

## 0.3.1 - 2026-11-22

- **fix:** The guard asks before a push that follows a switch to the default branch. It also asks for `git push --all`, for a push inside parentheses, and for `pnpm publish`, `yarn publish`, and `cargo publish`.
- **fix:** The redactor uses one name list for headers, URL parameters, and JSON keys. It also redacts every plain-text evidence file before upload, and it handles text with invalid UTF-8.
- **fix:** A repository in `local_evidence_only_repos` gets a pull request with no attachments, and Deliver leaves text logs out of the body.
- **fix:** A task folder of any earlier day with the same slug now counts as taken, so the new task gets a new slug.
- **fix:** A second retro in the same week writes `<week>-2.md` and keeps the first retro.

## 0.3.0 - 2026-11-22

wStack keeps a service contract for each mapped service, and checks tasks against it.

- **feat:** A contract file in the vault for each mapped service, with `plan.md` and `decisions/` beside it.
- **feat:** A drift check, `contract-check.sh`. It compares `verified_commit` with `origin/<base_branch>` and makes no network call.
- **feat:** A SessionStart hook and a PostToolUse hook. If the contract is stale, they tell the agent. Otherwise they print nothing.
- **feat:** A contract gate for `code` and `ops` tasks, before the spec is written. It writes `contract-brief.md` and a gate patch in the task folder.
- **feat:** A write-back in Deliver. The contract changes after the pull request merges. A closed pull request drops its pending item.
- **feat:** A `contract` work type that sets up or rebuilds a contract. Deliver moves old vault files into `_archive/<task_id>/`.
- **feat:** Two agents: `contract-reader` and `contract-historian`. The reviewer reports a `contract-mismatch` finding.
- **change:** A repository with no service mapping gets no contract. A `contract` task stops and says to run `/wstack:init-service`.
- **change:** Every contract write takes the lock folder `<contract>.lock`. A busy lock stops the task.

## 0.2.0 - 2026-11-21

Four skills have new names. The handover commands of obsidian-kit 2.3.1 now live in wStack.

- **change:** `retro` is now `run-retro`. The command is `/wstack:run-retro`.
- **change:** `review-page` is now `build-review-page`.
- **change:** `evidence` is now `capture-evidence`.
- **change:** `deliver` is now `deliver-task`.
- **feat:** `/wstack:init-org` (was `/obsidian-kit:handover-init-org`).
- **feat:** `/wstack:init-service` (was `/obsidian-kit:handover-init-service`).
- **feat:** `/wstack:create-handover` (was `/obsidian-kit:handover-new`).
- **feat:** `/wstack:wrap-up-handovers` (was `/obsidian-kit:handover-wrap-up`).
- **change:** In wStack, the vault path comes from the wStack `vault_path` setting, not from `OBSIDIAN_KIT_VAULT`.
- **change:** In wStack, `init-service` writes `/handover` to the local git exclude file. It never edits `.gitignore`.
- **change:** In wStack, the resolvers work inside herdr worktrees and read block-list `github_orgs`.
- **change:** In wStack, the archive root is fixed at `04Archive`.

## 0.1.1 - 2026-11-20

- **fix:** A launched task session now gets the idea text, because `new-task-folder.sh` writes it under `## Goal` in `spec.md`.

## 0.1.0 - 2026-11-19

First version. wStack 0.1.0 does the following:

- **feat:** Runs one pipeline from `/wstack:start-task`: Confirmation, Execute, Verify, and Deliver, with fix loops back to Execute and to Confirmation.
- **feat:** Launches each task in its own herdr workspace and Claude session, in a task folder in your Obsidian vault.
- **feat:** Checks the base tools with `scripts/preflight.sh` and prints an install command for each missing tool.
- **feat:** Builds a review page that fits a 375 px screen, with a sticky navbar and an Excalidraw diagram.
- **feat:** Starts a reviewer agent during Verify. It writes findings into `review.md`.
- **feat:** Records evidence, compresses it, and uploads it to a private Cloudflare R2 bucket. It attaches copies to pull requests.
- **feat:** Delivers to the targets in the spec. A merge and every other step that you cannot undo wait for your approval.
- **feat:** Supports mobile mode, which also publishes pages as Claude artifacts.
- **feat:** Runs `/wstack:retro` once a week. A retro analyst agent reads the last 7 days of task folders and proposes improvements.
- **feat:** Guards merges, pushes to the default branch, force pushes, remote branch deletes, R2 deletes, and deploys. It asks you first.
