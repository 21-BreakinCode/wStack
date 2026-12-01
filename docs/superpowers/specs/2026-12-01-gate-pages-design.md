# Gate pages for a human reader (wStack 0.15.0)

Date: 2026-12-01. Status: draft for the user's approval.

## Intent

The user reads wStack pages as a human with little context in memory, often on an iPhone away from the Mac. A page must answer one question in its first screen and show the proof below it. The user approves a spec and decides the delivery on the page, with the Reply button of answer-me-with-html (am), instead of in free chat text.

Release 0.16.0 has its own design. It removes the Claude artifact path. `device: mobile` then means "give a phone link". A new command prints a Tailscale link to the newest task page.

## Goals

1. Every page that `scripts/render-page.sh` renders uses one theme, Gate.
2. Every page type follows one page guide, `templates/page-guide.md`.
3. `spec.html` has an approval ask. `review.html` has a ship ask. Every task stops at the ship ask.
4. Scripts write the first panel and the approval and ship asks of a page. A script reads a pasted Reply. Tests check both.

## Non-goals

- Contract pages. `contract_render.py` builds them, and the guide does not cover them.
- The artifact removal, the new meaning of `device: mobile`, and the phone link command. They ship in 0.16.0.
- Changes to am. wStack works with am 0.6.4 as it is.
- The retro questions about archive, facts, and contract parts. They stay in the chat. Only the proposal choice moves to an ask.

## Anti-goals

- An untouched ask counts as an approval or a delivery.
- A page whose first screen does not show what the user must decide.
- A company name in the public repository. The example drafts in `~/.answer-me-with-html/pages/wstack-preview/drafts/` name company services, so they stay out.
- A ship stop that a night run cannot pass. With `decision: sleep`, Claude answers it.

## Decisions by the user (2026-12-01)

1. Adopt the Gate theme and the page guide, not the theme alone.
2. Ship in two releases: 0.15.0 for the pages, 0.16.0 for the artifact removal and the phone link.
3. Every task stops at the ship ask of `review.html`. The options are Deliver, Fix first, and Hold.
4. With `decision: sleep`, Claude answers the ship ask itself and records the answer with the other night decisions. The final reply lists every decision that Claude made for the user. In every other mode, the ship ask waits for the user.
5. The approval ask of `spec.html` is a single choice with the suggestion mark `*` on Approve. am 0.6.4 refuses a single-choice ask without exactly one `*` (tested: `ask: mark exactly one option with * as your suggestion (found 0)`). An untouched ask comes back as `(not answered; suggested: Approve)`, and wStack never reads that as an approval.
6. Scripts own the first panel and the asks (approach 1 below).
7. Deliver on the ship ask approves every target, a merge, a deploy, or a publish included. The page shows each target, who sees it, and its undo before the user picks. The three rules that say a merge always asks change to point at the ship ask: `skills/start-task/references/execute.md:30`, `confirmation.md:117`, and the target table in `skills/deliver-task/SKILL.md`.

## Approaches

1. Scripts own the asks. A script writes the first panel of a page and its approval or ship ask from the task files. Claude writes the body panels by the guide. A second script reads the Reply. The consent asks always exist, and tests check them. Cost: two new scripts and their tests. Picked by the user.
2. Skill text only. Each draft step tells Claude to follow the guide, asks included. It is the smallest change, but a missing or wrong ask depends on Claude, and only evals catch it.
3. Scripts build whole pages. Scripts render every panel from the task files, and Claude writes no draft. It is the most consistent, but `spec.md` and `review.md` must become strict formats. It is the biggest change.

## Design

### Theme

- Copy `~/.answer-me-with-html/pages/wstack-preview/gate.json` to `themes/gate.json` at build time. Take the newest copy: it has the phone navbar (below 760 px, a 2-row tool grid at the top and Reply and Remark in a fixed bottom bar).
- If the caller passes no `--theme-file`, `render-page.sh` uses `themes/gate.json`. `--theme-file` still overrides it.
- The board stops passing `--theme-file themes/notion.json`. Delete `themes/notion.json`. Its last user is the board, and `tests/test_render_page.sh` moves to `gate.json`.
- `render-page.sh` keeps the temp `AM_HOME` for the theme. am 0.6.4 takes only a theme name from `$AM_HOME/themes`, and no other way exists.
- `build-review-page.sh` adds its own nav and `templates/mobile.css` after the render. Gate brings a phone navbar. The builder removes what Gate replaces. Pass: the review page fits at 375 px, and each nav link reaches its section.

### Page guide

- `templates/page-guide.md` holds the 8 rules and the page shapes of the preview guide, with today's decisions: Approve carries `*`, and the review page ends with the ship ask. Contract pages stay out.
- Each draft step names the guide and the rules that apply to it. The steps are `confirmation.md` steps 4 and 5, `decisions.md` step 1, the `build-review-page` skill, `run-retro` steps 5 and 6, and `board` step 4. The guide is the one source. A step never copies a rule.
- `scripts/stack/stack_report.py` writes the stack run report in the guide shape. The report starts with a callout `N of M scenarios pass`. A scenario table with `ok` or `no` cells follows. Each failed scenario gets one bullet with its log line under the callout. It gets no panel of its own, because spec section 12 fixes the 7 headings of the report (Claude's call while planning). The redact step and the scan stay as they are.

### First panel and asks: `scripts/page-head.sh`

One script, Bash 3.2 or Python 3.9 standard library, with one subcommand per page. It prints Markdown that goes at the top of the draft. The body follows it.

- `spec <task_dir>`: a `warn` callout with the first sentence of `## Goal`. A `kv` block with at most 5 facts: task, repo, work type, branch, and the count of non-undoable steps. Then a panel with the approval ask:
  - `* Approve | start the work`
  - `- Change | say what in a panel comment`
  - `- Stop | cancel the task`
- `review <task_dir>`: if `result` is `pass` and `blocking_findings` is 0, an `ok` callout "Ready to deliver". Else an `err` callout with the counts. A `kv` block: task, branch, checks passed, and the finding counts. At the end of the page, the ship panel: a table with one row for each line of `## Deliver targets` and `## Non-undoable steps` (Step, Who sees it, Undo), then the ship ask:
  - `* Deliver | run every target in the table`
  - `- Fix first | back to Execute with your comments`
  - `- Hold | the task waits for you`
- `retro <retro_md>`: an `ask multi` with one option for each `### P<n>` proposal heading.

Decision pages keep the asks that Claude writes today, because each question and its options come from the task. The guide adds a first line that says how many questions block the task.

### Reading a Reply: `scripts/reply-pick.sh`

`reply-pick.sh <reply file> <question>` prints the picked option, one line for each pick of an `ask multi`, or `none`. A line `(not answered; suggested: X)` prints `none`. Claude writes the pasted text to `$task_dir/replies/<page>-<time>.md` and runs the script. The reply is data: the script never runs anything from it. Panel comments stay in the file for Claude to read.

The builder captures a real Reply from am 0.6.4, from the browser or from the reply code in `am.mjs`. The builder keeps it as a test fixture with made-up names.

### Flow changes

```
Confirm ──spec.html ask──> Execute ──> Verify ──review.html──> SHIP STOP ──Deliver──> Deliver
   ^  Change                  ^                                   │  │
   └──────────────────────────┼──────────── Fix first ────────────┘  │
                              │                         Hold: waits ─┘
```

- Confirmation step 8 sets `status` to `awaiting-approval` and gives the page path. The reply ends with one line: answer on the page and paste the Reply here, or type `approve`. A typed `approve` still works, so laptop work does not change (Claude's call). On a Reply: Approve sets `approved_at` and goes on. Change goes back to step 4 with the panel comments. Stop cancels the task. `none` asks once more in the chat and keeps waiting.
- If `result` is `pass` after step 6, Verify sets the new status `awaiting-ship`. The start-task router sends it to a new section "After the ship answer" in `verify.md`.
- `decision: sleep`, or `away: on`: Claude does not ask. If `result` is `pass` and no blocking finding is open, it picks Deliver. Else it picks Hold. It appends one row to the `## Decisions` table of `review.md`, as `decisions.md` "sleep" says. The risk judge still judges each target that needs approval, as Deliver step 0 says today.
- Any other mode: the task waits for the Reply.
  - Deliver: every target in the ship table counts as approved. Deliver sets `approved_at` in `report.md` once, to the time of the ship answer, and asks no second yes or no. `awaiting-deliver-approval` stays only for a target that the risk judge holds in away mode.
  - Fix first: `status` goes to `executing`. The panel comments become the fix list in `run-log.md`. Execute, then Verify, then a new review page, then the ship stop again. The shared retry counter and `retry_limit` apply.
  - Hold: `status` goes to `waiting-user` with a stop item, stage `ship`. The board shows the task under "needs you".
- If `## Decisions` in `review.md` has one or more rows, the final reply of a task lists every row.
- `scripts/board.sh` puts `awaiting-ship` in the "needs you" group. Every other reader of the status list gets the new value: the router table and `frontmatter-set.sh`.

### Board and retro

- The board draft follows the guide. A callout names the first task that waits for the user. Then each group gets one table, with the stage cell as an `ok`, `warn`, or `no` status word.
- The retro page gets the proposal ask from `page-head.sh retro`. Step 8 reads the proposal picks with `reply-pick.sh`. The archive, facts, and contract-part questions stay in the chat.

## Calls made by Claude after the builder check

The user can change each of these while reading.

1. `spec.md` and `review.md` keep their formats, because scripts read their lines: `find-stale-refs.sh`, `find-test-skips.sh`, the target match in `deliver-task`, and `review-check.sh`. A page draft is the `page-head.sh` output followed by the body of the vault file, as today. Only the free-text sections follow the guide: Goal, Scope, the prose of the verification plan, and Decisions.
2. The ship table has one row for each line of `## Deliver targets`. The target table in `deliver-task` gets a "Who sees it" column, and `page-head.sh` reads Who sees it and Undo from there. A non-undoable step that is not a target goes in a list under the table. A step in both sections gets one row.
3. Verify builds `review.html` again after `review-check.sh gate` sets `result` to `pass`, and again after a sleep ship decision. Then the page shows the final state and the night decision.
4. A typed answer works at the ship stop too: `deliver`, `fix first`, or `hold`, as a typed `approve` works for the spec. In 0.15.0 a mobile page is still an artifact, and its Reply button is not tested there.
5. Retro proposals: 0 proposals get no ask. 1 proposal gets an ask with Apply and Skip. 2 to 6 proposals get one `ask multi`. More get several asks of up to 6 options each. am 0.6.4 refuses an ask with fewer than 2 or more than 6 options.
6. `reply-pick.sh` also takes the page title and prints `none` for a Reply to another page. Every page draft sets `lang: en`, so the Reply labels stay in English.
7. The approval and ship questions end with a version tag from the body of `spec.md` or `review.md` without the frontmatter, for example `Approve this spec? (v3f2a1c)`. am 0.6.4 restores a pick by page path and question text, so without the tag a rebuilt page shows the pick of the last round. `page-head.sh question spec|ship` prints the current question for `reply-pick.sh`, and a Reply to an older page gives `none` (Claude's call, after the final review).

## Constraints

- Scripts run on `/bin/bash` 3.2. Python uses the standard library only and runs on 3.9. No new dependency.
- Every page fits at 375 px (`check-page-width.sh`).
- am 0.6.4 rules: exactly one `*` in a single-choice ask, and every `ask` sits under a `##` section.
- The repository is public. Test fixtures and examples use made-up names only.

## Tests

- `tests/test_render_page.sh`: a render with no `--theme-file` uses Gate. Check a Gate-only rule in the page, such as the text `Needs your answer`.
- New `tests/test_page_head.sh`: the spec head has exactly one ask with `* Approve`. The review head shows `ok` or `err` by the counts and has one table row for each target. The retro head has one option for each proposal.
- New `tests/test_reply_pick.sh`: Approve, Change, `none` for `(not answered; suggested: Approve)`, several picks of an `ask multi`, and a Reply for another page title.
- `tests/test_board.sh`: `awaiting-ship` is in "needs you".
- `tests/test_build_review_page.sh`: the page has the ship ask and fits at 375 px.
- The stack report tests: the callout and the `ok` and `no` cells.

## Left to the builder

- The exact `kv` facts of each page, at most 5.
- What to remove from the review page nav and `templates/mobile.css` once Gate is in.
- How to capture the Reply fixture.
- Bash or Python for each new script.

## Release

0.15.0. The CHANGELOG gets `feat` and `change` bullets. Update `docs/spec.md` (page layout rules, the stage flow, the new status), `README.md` (approval and shipping through Reply), and `skills/mode/SKILL.md` (sleep answers the ship ask).

## Next: 0.16.0

A separate design. Its open questions are these:

- the command name
- a copy into the am pages folder, or the Gate theme installed in `~/.answer-me-with-html/themes` (a dotfiles folder, so the user decides)
- the Tailscale state on the Mac
- a launchd agent for `am serve`
