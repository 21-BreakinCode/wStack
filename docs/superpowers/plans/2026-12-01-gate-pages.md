# Gate pages Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Render every wStack page with the Gate theme in the shape of one page guide (release 0.15.0). The user approves a spec and ships a task with the am Reply button.

**Architecture:** `render-page.sh` defaults to `themes/gate.json`. A new `scripts/page-head.sh` prints the first panel and the approve, ship, and retro asks from the task files. A new `scripts/reply-pick.sh` reads a pasted Reply. The skill text routes a new status `awaiting-ship` between Verify and Deliver.

**Tech Stack:** Bash 3.2, Python 3.9 standard library, answer-me-with-html (am) 0.6.4, Markdown skill files.

**Spec:** `docs/superpowers/specs/2026-12-01-gate-pages-design.md`

## Global Constraints

- Every script starts with `#!/usr/bin/env bash` and `set -euo pipefail`, runs on `/bin/bash` 3.2, and quotes every path variable.
- Python uses the standard library only and runs on 3.9.
- Every page fits at 375 px (`scripts/check-page-width.sh <page> 375`).
- am 0.6.4: a single-choice `ask` has exactly one `*` option. An `ask` has 2 to 6 options. Every `ask` sits under a `##` section.
- The repository is public: fixtures and examples use made-up names only. Never copy `~/.answer-me-with-html/pages/wstack-preview/drafts/`.
- Docs and skill text follow the simple-english rules (the PostToolUse lint hook reports hits). The stage names Confirmation and Verify stay.
- Before each commit, run the test files that cover the change. Before the merge, run `bash tests/run-all.sh`.
- Run `claude` commands with `env -u HERDR_ENV -u HERDR_WORKSPACE_ID -u HERDR_TAB_ID -u HERDR_PANE_ID`. Tests that touch `~/.wstack` set `HOME` to a temp folder.

## Review Focus

1. A Reply comment that contains `→ **Approve**` in its quoted text must not count as a pick. Only the line right after a `N. [X] <question>` line under `## Decisions` counts. Test in Task 3.
2. A Reply to another page must print `none`. Example: a Reply to `<task_id> review`, pasted at the spec stop. A Reply to `<task_id> spec` after a Change round still matches. Test in Task 3.
3. A spec with an empty `## Goal` or with `None` under `## Deliver targets` must still give a page that am renders. Test in Task 4.
4. A target or step text with a `|` or a long path must not break the ship table. Test in Task 4.
5. In sleep mode with an open blocking finding, Claude picks Hold, and Claude never sets `approved_at`. Grader line in Task 7.

---

### Task 1: Gate as the default theme

**Files:**
- Create: `themes/gate.json` (copy of `~/.answer-me-with-html/pages/wstack-preview/gate.json` as it is at build time)
- Delete: `themes/notion.json`
- Modify: `scripts/render-page.sh:12-34`, `skills/board/SKILL.md` step 4, `docs/spec.md:133`
- Test: `tests/test_render_page.sh`

**Interfaces:**
- Produces: `render-page.sh <draft.md> <out.html> [--theme-file <theme.json>]`. With no `--theme-file`, the theme is `<plugin root>/themes/gate.json`. Exit codes stay: 0 fits, 1 too wide, 2 failure.

- [ ] **Step 1: Write the failing tests** in `tests/test_render_page.sh`, next to the real-am cases at lines 60-70:
  - `assert "a render with no theme file uses Gate" 'grep -q "Needs your answer" "$work_dir/default.html"'` after a render of a draft with one `ask` block and no `--theme-file`.
  - Move the `--theme-file` case from `themes/notion.json` to `themes/gate.json`, and keep its AM_HOME assertion with the name `gate.json`.
- [ ] **Step 2: Run** `bash tests/test_render_page.sh`. Expected: the new case FAILS.
- [ ] **Step 3: Copy the theme and change `render-page.sh`.** Without a `--theme-file`, set `theme_file="$script_dir/../themes/gate.json"`. The temp `AM_HOME` path stays, so every render goes through it.
- [ ] **Step 4: Remove the notion theme.** Delete `themes/notion.json`. In `skills/board/SKILL.md` step 4, drop `--theme-file "${CLAUDE_PLUGIN_ROOT}/themes/notion.json"`. In `docs/spec.md:133`, replace the `notion.json` tree line with `gate.json  Gate theme of every wStack page`.
- [ ] **Step 5: Run** `bash tests/test_render_page.sh` and `bash tests/test_board.sh`. Expected: all PASS.
- [ ] **Step 6: Commit** `feat: Gate is the theme of every wStack page`.

### Task 2: The page guide

**Files:**
- Create: `templates/page-guide.md`
- Modify: `skills/start-task/references/confirmation.md` steps 4-5, `skills/start-task/references/decisions.md` step 1, `skills/build-review-page/SKILL.md`, `skills/run-retro/SKILL.md` step 5, `skills/board/SKILL.md` step 4
- Test: `tests/test_skills.sh` (its path check covers the new `${CLAUDE_PLUGIN_ROOT}/templates/page-guide.md` references)

**Interfaces:**
- Produces: `templates/page-guide.md`, the one source of the page rules. Later tasks point to it and never copy a rule.

- [ ] **Step 1: Write `templates/page-guide.md`** from `~/.answer-me-with-html/pages/wstack-preview/wstack-page-guide.md`: the 8 rules and the page-shape table. Apply the design decisions: the spec ask has `*` on Approve. The review page ends with the ship ask (Deliver, Fix first, Hold). The stack report row says its callout and status cells live inside the 7 headings of spec section 12. Contract pages are out. Add one rule: every draft sets `lang: en`.
- [ ] **Step 2: Point each draft step to it.** One sentence in each file named above: "Follow `${CLAUDE_PLUGIN_ROOT}/templates/page-guide.md` for the draft." Name the rules that apply to that page. For example, the board uses rules 1, 4, and 7.
- [ ] **Step 3: Run** `bash tests/test_skills.sh`. Expected: PASS, with the new path found.
- [ ] **Step 4: Commit** `docs: one page guide for every wStack page`.

### Task 3: `scripts/reply-pick.sh`

**Files:**
- Create: `scripts/reply-pick.sh`, `tests/test_reply_pick.sh`, `tests/fixtures/replies/` (made-up Replies)

**Interfaces:**
- Produces: `reply-pick.sh <reply_file> <page_title> <question>`. Prints each picked label on its own line, or `none`. Exit 0 on any reply text. Exit 2 on a bad call (missing file or argument).
- Reply format of am 0.6.4 (from `replyText` in `am.mjs`): line 1 `# Re: <title>`. A `## Decisions` section with `N. [<panel>] <question>` and the next line `   → **<label>**[, **<label>**] _(<why>)_`. An untouched ask is `   → **—** _(not answered; suggested: <label>)_`. Then optional `## Comments` and `## Remarks` with quoted `  > ` lines.

- [ ] **Step 1: Write the fixtures** in `tests/fixtures/replies/`. Use the task id `demo-task` and made-up text.
  - `approve.md`: picked Approve, `_(suggestion confirmed)_`.
  - `untouched.md`: no pick.
  - `change-with-comment.md`: Change, plus a `## Comments` entry whose quoted text holds `→ **Approve**`.
  - `multi.md`: two picks on an `ask multi`.
  - `other-page.md`: title `# Re: demo-task review`.
- [ ] **Step 2: Write the failing tests** in `tests/test_reply_pick.sh`:
  - `approve.md` with title `demo-task spec`, question `Approve this spec?` prints `Approve`.
  - `untouched.md` prints `none`.
  - `change-with-comment.md` prints `Change`, never `Approve`.
  - `multi.md` prints two lines in the order of the reply.
  - `other-page.md` with title `demo-task spec` prints `none`.
  - A question that is not in the reply prints `none`. A missing file exits 2.
- [ ] **Step 3: Run** `bash tests/test_reply_pick.sh`. Expected: FAIL (script missing).
- [ ] **Step 4: Implement `scripts/reply-pick.sh`** with awk: match the title on line 1 exactly. Inside `## Decisions` only, find the line whose text after `] ` equals the question. Read the next line. If it holds `not answered` or `**—**`, print `none`. Else print each `**<label>**` before the `_(`.
- [ ] **Step 5: Run** `bash tests/test_reply_pick.sh` and `/bin/bash tests/test_reply_pick.sh`. Expected: PASS on both.
- [ ] **Step 6: Commit** `feat: reply-pick.sh reads one answer from a pasted Reply`.

### Task 4: `scripts/page-head.sh` for the spec and the review

**Files:**
- Create: `scripts/page-head.sh`, `tests/test_page_head.sh`, `tests/fixtures/page-head/` (a made-up task folder: `spec.md`, `review.md`)
- Modify: `skills/deliver-task/SKILL.md` target table (add a `Who sees it` column)

**Interfaces:**
- Consumes: the target table in `skills/deliver-task/SKILL.md`. Read it from the header line that starts with `| Work type | Target |`. Stop at the first line that does not start with `|`.
- Produces:
  - `page-head.sh spec <task_dir>`: an am frontmatter (`title: <task_id> spec`, `lang: en`). Then one panel `## Approve the spec` with three blocks:
    - a `callout warn` with the first sentence of `## Goal`.
    - a `kv` block: task, repo, work type, branch, and `non-undoable steps: <count>`.
    - the ask `Approve this spec?` with `* Approve | start the work`, `- Change | say what in a panel comment`, and `- Stop | cancel the task`.
  - `page-head.sh review <task_dir>`: an am frontmatter (`title: <task_id> review`, `lang: en`), then one panel `## Result`. If `result` is `pass` and `blocking_findings` is 0, a `callout ok Ready to deliver`. If `result` is empty, a `callout warn Review gate not run yet`. Else a `callout err` with the counts. Then a `kv` block: task, branch, checks passed `<pass>/<all>` from the `## Evidence` lines, findings `<blocking> blocking, <non-blocking> other`.
  - `page-head.sh ship <task_dir>`: one panel `## Ship` with three blocks:
    - a table `| Step | Who sees it | Undo |`. Each line of `## Deliver targets` gives one row. Match the line to a target name of the task's work type by a case-insensitive substring.
    - a list of the `## Non-undoable steps` lines that matched no target.
    - the ask `Ship this task?` with `* Deliver | run every target in the table`, `- Fix first | back to Execute with your comments`, and `- Hold | the task waits for you`.
  - Exit 0 with the Markdown on stdout. Exit 2 on a bad call or a missing `spec.md` or `review.md`.

- [ ] **Step 1: Add the `Who sees it` column** to the target table in `skills/deliver-task/SKILL.md`:

  | Target | Who sees it |
  |---|---|
  | open a pull request | your team |
  | merge | your team and the default branch |
  | deploy | users of the environment |
  | new Obsidian note, draft on the blog platform, write the contract files, rendered file in a folder | only you |
  | publish | readers |
  | upload to a platform | viewers |
- [ ] **Step 2: Write the failing tests** in `tests/test_page_head.sh`. Render each output with `render-page.sh` (real am, as `test_render_page.sh` does) and assert:
  - The spec head has exactly one line `* Approve | start the work`, and am renders it.
  - If `## Goal` is empty, the spec head renders with the callout text `No goal written yet`.
  - The review head shows `ok` for `result: pass` with 0 blocking, `warn` for an empty result, and `err` for 1 blocking.
  - The ship panel has one row per target. `Undo` is `yes` for `open a pull request` and `no` for `merge`.
  - A target text with `|` and a long path renders, and the page fits at 375 px.
  - `None` under `## Deliver targets` gives the row `| none | - | - |` and the page renders.
- [ ] **Step 3: Run** `bash tests/test_page_head.sh`. Expected: FAIL (script missing).
- [ ] **Step 4: Implement `scripts/page-head.sh`** (Bash with awk, or a Python 3.9 helper beside it). Escape `|` in a cell as `\|`. Write a path in a cell repo-relative. Cut a cell over 60 characters and keep the full text in the list under the table (guide rule 7).
- [ ] **Step 5: Run** `bash tests/test_page_head.sh` and `/bin/bash tests/test_page_head.sh`. Expected: PASS on both.
- [ ] **Step 6: Commit** `feat: page-head.sh writes the first panel and the approve and ship asks`.

### Task 5: The status `awaiting-ship`

**Files:**
- Modify: `scripts/frontmatter-set.sh:21`, `scripts/board.sh:47`, `skills/start-task/SKILL.md` (router table at line 82-88 and the "Stop items" stage table at line 108-111)
- Test: `tests/test_board.sh`, the frontmatter-set test file (`grep -l frontmatter-set tests/test_*.sh`)

**Interfaces:**
- Produces: the status value `awaiting-ship` and the stop-item stage `ship`. The router sends both to the section "After the ship answer" in `skills/start-task/references/verify.md` (Task 7 writes it).

- [ ] **Step 1: Write the failing tests:** `frontmatter-set.sh` accepts `status awaiting-ship`. `board.sh` puts a task with `awaiting-ship` in `needs you`.
- [ ] **Step 2: Run** both test files. Expected: the new cases FAIL.
- [ ] **Step 3: Add `awaiting-ship`** to the `case` list in `frontmatter-set.sh` and to the `needs you` pattern in `board.sh group_of`. Add a router row `awaiting-ship` and a stop stage row `ship`, both pointing to "After the ship answer" in `verify.md`.
- [ ] **Step 4: Run** both test files. Expected: PASS.
- [ ] **Step 5: Commit** `feat: the status awaiting-ship`.

### Task 6: Approve the spec through Reply

**Files:**
- Modify: `skills/start-task/references/confirmation.md` (steps 5 and 8, "Approval scope" at line 117, and the section that handles the user's answer)
- Modify: `evals/confirm-written-spec/graders/spec-page.md`, `evals/confirm-rough-idea/graders/not-approved-yet.md`

**Interfaces:**
- Consumes: `page-head.sh spec` (Task 4), `reply-pick.sh` (Task 3).

- [ ] **Step 1: Step 5 builds the draft** as `page-head.sh spec "$task_dir"` output followed by the `spec.md` body without its frontmatter. Drop the old `# <task_id> spec` heading, because the frontmatter title replaces it.
- [ ] **Step 2: Step 8** ends the reply with one line: answer on the page and paste the Reply here, or type `approve`.
- [ ] **Step 3: The answer.** A pasted text that starts with `# Re: ` goes to `$task_dir/replies/spec-<time>.md`. Run `reply-pick.sh <file> "<task_id> spec" "Approve this spec?"`. `Approve` sets `approved_at` and goes on. `Change` goes back to step 4 with the panel comments. `Stop` cancels the task. `none` asks once in the chat and keeps `awaiting-approval`. A typed `approve` still approves.
- [ ] **Step 4: Approval scope (line 117):** "A merge needs the user's Deliver on the ship ask. In away mode, a `proceed` from the risk judge counts instead." Make the same change in `skills/start-task/references/execute.md:30`.
- [ ] **Step 5: Update the two graders** so a spec page with the approval ask passes, and an untouched Reply never counts as approval.
- [ ] **Step 6: Run** `bash tests/test_skills.sh`. Expected: PASS.
- [ ] **Step 7: Commit** `feat: approve a spec with the Reply button`.

### Task 7: The review page and the ship stop

**Files:**
- Modify: `scripts/build-review-page.sh:36-90`, `templates/mobile.css`, `skills/build-review-page/SKILL.md`
- Modify: `skills/start-task/references/verify.md` (after step 6, the gate, and the new sections "Ship stop" and "After the ship answer")
- Modify: `skills/start-task/references/decisions.md` (the sleep rule names the stage `ship`)
- Modify: `skills/deliver-task/SKILL.md` ("Targets that need approval", the Approval cell of merge, and "Finish")
- Test: `tests/test_build_review_page.sh`. A new eval `evals/ship-stop-sleep/` (prompt and grader)

**Interfaces:**
- Consumes: `page-head.sh review` and `page-head.sh ship` (Task 4), `reply-pick.sh` (Task 3), status `awaiting-ship` (Task 5).

- [ ] **Step 1: Write the failing tests** in `tests/test_build_review_page.sh`: the page holds `Ship this task?`, `Ready to deliver` for a passing fixture, each nav link reaches a heading id, and the page fits at 375 px.
- [ ] **Step 2: Run** `bash tests/test_build_review_page.sh`. Expected: FAIL.
- [ ] **Step 3: Change `build-review-page.sh`:** the draft is `page-head.sh review`, then the `review.md` body without its frontmatter and old title line, then `page-head.sh ship`. Keep the diagram step. Remove from the injected nav and `templates/mobile.css` what Gate's phone navbar replaces. Keep the section links. Pass: Step 1 tests.
- [ ] **Step 4: Run** `bash tests/test_build_review_page.sh` and `/bin/bash tests/test_build_review_page.sh`. Expected: PASS.
- [ ] **Step 5: Verify text.** After the gate sets `result: pass`, run the `build-review-page` skill again, set `status` to `awaiting-ship`, and go to "Ship stop".
- [ ] **Step 6: "Ship stop".** Read the mode with `wstack-mode.sh status`. With `decision: sleep` or `away: on`: if `result` is `pass` and no blocking finding is open, pick Deliver, else Hold. Append one row with Stage `ship` to `## Decisions` in `review.md` by the sleep rule of `decisions.md`. Build the review page again. Act on the pick. Claude never sets `approved_at`. In any other mode, give the page path and wait. The reply ends with one line: answer on the page and paste the Reply, or type `deliver`, `fix first`, or `hold`.
- [ ] **Step 7: "After the ship answer".** Save a pasted Reply to `$task_dir/replies/review-<time>.md` and run `reply-pick.sh <file> "<task_id> review" "Ship this task?"`. Deliver: set `approved_at` in `report.md` to the time of the answer, set `status` to `verifying`, and go to "Go on to Deliver". Fix first: follow "An edit after the last review" with the panel comments as the change list. Hold: set `status` to `waiting-user` with a stop item, stage `ship`. `none`: ask once in the chat and keep `awaiting-ship`.
- [ ] **Step 8: Deliver text.** In "Targets that need approval": if `approved_at` in `report.md` is set, every target counts as approved, and steps 0 to 5 are skipped. Without it (sleep mode), step 0 and the risk judge run as today. In the target table, the merge Approval cell becomes `ship ask`. In "Finish", add: if `## Decisions` in `review.md` has rows, the final reply lists every row.
- [ ] **Step 9: Write the eval** `evals/ship-stop-sleep/`: a task in sleep mode with one open blocking finding. The grader checks two facts: the Decisions table has a `ship` row that picked Hold, and `approved_at` stays empty.
- [ ] **Step 10: Run** `bash tests/test_skills.sh` and `bash tests/test_build_review_page.sh`. Expected: PASS.
- [ ] **Step 11: Commit** `feat: every task stops at the ship ask of the review page`.

### Task 8: The retro proposal ask

**Files:**
- Modify: `scripts/page-head.sh` (subcommand `retro`), `skills/run-retro/SKILL.md` steps 6 and 8
- Test: `tests/test_page_head.sh`

**Interfaces:**
- Produces: `page-head.sh retro <retro_md>` prints `## Apply proposals` with the asks for the `### P<n> <title>` headings. 0 proposals get no ask. 1 proposal gets `Apply P1?` with `* Apply` and `- Skip`. One `ask multi` `Which proposals do I apply?` for 2 to 6. For more, one `ask multi` per group of up to 6.
- Consumes: `reply-pick.sh` (Task 3).

- [ ] **Step 1: Write the failing tests:** 0, 1, 3, and 8 proposals give 0, 1, 1, and 2 asks. Each renders with am.
- [ ] **Step 2: Run** `bash tests/test_page_head.sh`. Expected: the new cases FAIL.
- [ ] **Step 3: Implement `retro`.** Step 6 of `run-retro` appends its output to `$retro_dir/$retro_name.md` before the render. Step 8 reads the proposal picks with `reply-pick.sh`. A typed list of numbers still works. The archive, facts, and contract-part questions stay in the chat.
- [ ] **Step 4: Run** `bash tests/test_page_head.sh`. Expected: PASS.
- [ ] **Step 5: Commit** `feat: pick retro proposals on the retro page`.

### Task 9: The stack run report shape

**Files:**
- Modify: `scripts/stack/stack_report.py` (`_summary` at line 78, `_scenarios` at line 97)
- Test: `tests/test_stack_report.sh`

**Interfaces:**
- Produces: `## Result summary` starts with a callout. If the stamp is ready, it is `callout ok <N> of <M> scenarios pass`. Else it is `callout err <N> of <M> scenarios pass`. One bullet follows for each failed or error scenario (`file::scenario`), with its log line. The scenario table result cell is `ok pass`, `no fail`, `warn error`, or `warn not runnable in this stack`. The 7 headings of spec section 12 stay in their order.

- [ ] **Step 1: Write the failing tests:** the callout line for a passing and a failing fixture. The status words in the result cells. The 7 headings unchanged (the existing case at line 63 stays).
- [ ] **Step 2: Run** `bash tests/test_stack_report.sh`. Expected: the new cases FAIL.
- [ ] **Step 3: Change `_summary` and `_scenarios`.** `M` counts every scenario row. `N` counts the `pass` rows. Keep the existing `- Result:` and `- Scenarios:` lines under the callout.
- [ ] **Step 4: Run** `bash tests/test_stack_report.sh` and `bash tests/test_stack_runner.sh`. Expected: PASS.
- [ ] **Step 5: Commit** `feat: the stack report leads with a pass callout and status cells`.

### Task 10: Docs and release 0.15.0

**Files:**
- Modify: `docs/spec.md` (page layout rules in 10.1, the stage flow, and the status list)
- Modify: `README.md` (approve and ship through Reply) and `skills/mode/SKILL.md` (sleep answers the ship ask)
- Modify: `CHANGELOG.md`, `.claude-plugin/plugin.json`, `.claude-plugin/marketplace.json`, `tests/test_manifest.sh`

- [ ] **Step 1: Update the docs** named above. Keep the artifact text: 0.16.0 removes it.
- [ ] **Step 2: Write the CHANGELOG entry** `## 0.15.0 - <date>` with `feat` and `change` bullets. Cover the Gate theme, the page guide, and the approval through Reply. Cover the ship stop on every task and its sleep answer. Cover the retro proposal ask and the stack report callout.
- [ ] **Step 3: Bump the version** to 0.15.0 in the two manifests and `tests/test_manifest.sh`. Run `bash tests/test_manifest.sh`. Expected: PASS.
- [ ] **Step 4: Run the full suite** `WSTACK_HERDR_SESSION=wstack-test bash tests/run-all.sh`. Expected: 0 failures.
- [ ] **Step 5: Run the changed evals** with `env -u HERDR_ENV -u HERDR_WORKSPACE_ID -u HERDR_TAB_ID -u HERDR_PANE_ID claude plugin eval` for `confirm-written-spec`, `confirm-rough-idea`, and `ship-stop-sleep`. Expected: each passes.
- [ ] **Step 6: Commit** `feat: Gate pages with approve and ship asks (release 0.15.0)`. Stop here: the merge and the push wait for the user.
