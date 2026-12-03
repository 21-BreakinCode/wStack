# wStack page guide: write for a human reader

A human keeps little context in memory and understands pictures faster than text. Each page must answer one question in the first screen, and show the proof below it. The theme is `gate.json` (label Gate). The draft syntax is in `${CLAUDE_PLUGIN_ROOT}/templates/page-format.md`. Read it before you write a draft.

## Rules for every page

1. The first panel holds the answer. Write a `callout` (ok, warn, or err) with the verdict or the question in one sentence. Then write a `kv` block with at most 5 facts: task, repo, branch, PR, result.
2. One panel holds one idea. The panel `meta` says why the panel matters, for example `{meta="blocks the hook code"}`.
3. Draw a structure instead of describing it. Use a `flow` with `+` and `-` change markers for before and after. Use a `tree` for branches and files, a `sequence` for service calls, and a `state` for a lifecycle.
4. Put checks, evidence, and scope in tables. Write `ok`, `no`, or `warn` in the result cell, so the reader scans colors instead of words. If a table has more than 6 rows, add `{table sort filter}`.
5. Give every risky step one row in a table with the columns Step, Who sees it, and Undo.
6. Write a numbered list for findings and decisions, one claim per item. The item starts with its ID and severity.
7. Keep a long path out of a table cell. Write it repo-relative, or put it in a code block under the table.
8. When the page needs an answer, write an `ask` block in the panel that the answer changes. Gate marks that panel "Needs your answer" until the reader picks an option. The Reply button collects all answers.
9. Set `lang: en` in the frontmatter of every draft.
10. Show a code change as the real diff. In `## Guided diff` of `review.md`, write one group for each purpose: a line with the reason, then one `diff file=<path>` block for each file. Paste the hunks from `git diff <base>...HEAD -- <path>` that make the point, at most 40 lines for each block. For a change to prose, such as Markdown, docs, or comments, add `view=inline`, so the changed words show in one row.

## Page shapes

| Page | First screen (10 seconds) | Panels below | Answer |
|---|---|---|---|
| task.html | status callout, then one section for each step under a sticky bar of anchor links. Design: warn callout with the goal, kv facts, and the approval `ask` (Approve, Change, Stop). Mark Approve with `*`, because the renderer needs exactly one `*`. An untouched ask comes back as `(not answered; suggested: Approve)`, which is never an approval. Develop details: ok or err callout "Ready to deliver" with counts, kv facts | Design: scope table (in or out), request path `flow`, verification plan table, non-undoable steps table, decisions list. Develop details: findings list, evidence table with ok or no cells, change `flow` with markers, guided diff, undo table, then the ship `ask` (Deliver, Fix first, Hold). Review points: the audit. Decisions: the sleep decision table, high impact first | only the active section holds an ask, then Reply. Every task stops at the ship ask. With `decision: sleep`, Claude answers the ask and records the answer in the Decisions table |
| ask-n.md, in the active section of task.html | one sentence: how many questions block the task | one panel for each question in `$task_dir/ask-<n>.md`: context line, `ask` with a `flow` or `tree` preview for each option. The page shows it at the end of the active section | ask, then Reply |
| stack run report.html | callout "N of M scenarios pass" | the 7 fixed headings of spec section 12. The callout and the ok or no status cells live inside them. A failed scenario is a bullet under the callout with its log path, not its own panel | none |
| retro page | callout with the number of proposals | the proposals as they are in the note, then one `## Apply proposals` panel that `page-head.sh retro` prints: one `ask multi` for each group of up to 6 proposals, one `Apply` or `Skip` ask for 1, and none for 0 | ask, then Reply |
| notes pages | callout with the conclusion | the panels the content needs, built with the rules above | optional ask |

The approval ask and the ship ask of task.html end with a version tag, for example `Approve this spec? (v3f2a1c)`. `page-head.sh` makes the spec tag from `spec.md` and `contract.gate-patch.yaml`, without the frontmatter keys that the flow writes, such as `status`. It makes the ship tag from the bodies of `review.md` and `spec.md` and the HEAD commit of the task repository. The page keeps a pick for each page path and question. A new tag stops a rebuilt page from showing the pick of the last round.

Contract pages use their own renderer (`contract_render.py`), so this guide does not cover them.
