# One page per task, in-session tasks, and /audit-review

Status: draft for approval. Source drawing: `LifeOS/Excalidraw/wstack-designt.excalidraw.md`.

## Intent

Two things bother the user today.

1. Each task writes several HTML pages in different places, and each vault task folder holds about 12 files. The user must remember which file holds what.
2. Each new task opens a new herdr workspace and a new terminal.

The goal is one place to look per task, and a task that starts in the terminal the user already uses. The user acts as the brain across tasks. wStack handles the scope of one task only.

## Goals

- One HTML page per task, always at the same path, with a top navbar: `Design | Develop details | Review points | Decisions`.
- One vault note per task that the user opens. Agent files move into a subfolder.
- `/start-task` runs in the current session and moves the session into its own worktree.
- A new command `/audit-review` brings pull request feedback back into the task days later, in a fresh session.
- The Decisions section is one table sorted by impact.

## Non-goals

- No orchestration of several tasks from one place. For parallel tasks, the user opens more terminals.
- No change to the logic of the four stages (`Confirmation`, `Execute`, `Verify`, `Deliver`), except where they write pages and files.
- No deploy to a dev environment in `/audit-review`. Integration testing means the CI runs on the pull request.

## Anti-goals

- A page that needs the old session context to make sense. Every page section and every `/audit-review` run builds from files and code only.
- Anything that leaves the machine (push, pull request reply) without the user's approval.

## The three loops

```
 Clarify/Design ──▶ Implement/Test ──▶ Remote review / CI
  loop ↺             loop ↺             loop ↺ (/audit-review)
     │                  │                   │
     ▼                  ▼                   ▼
   Design          Develop details      Review points     (+ Decisions)
```

Each loop repeats until it is done. Each loop writes its own section of the one page. Earlier sections stay readable through the navbar.

| Section | Filled by | Content | Ask |
|---|---|---|---|
| Design | Confirmation | Today's `spec.html` content | Approve this spec? |
| Develop details | `Execute` and `Verify` | Today's `review.html` content: findings, evidence, diagram, guided diff | Ship this task? |
| Review points | `/audit-review` | Alignment result, mismatches, review comments, CI runs | One pick per mismatch and per comment |
| Decisions | Any stage in sleep mode | The decision table | None |

If the table has no rows, the Decisions tab is hidden.

## Part 1: one task page

- Path: `$HOME/.wstack/pages/<task_id>/task.html`. It replaces `spec.html`, `review.html`, and `decision-<n>.html`.
- Each loop rebuilds the whole page from the task files, so every section shows the latest state. The page opens on the section of the current loop.
- Only the active section holds an ask. The Reply flow stays as today: the user presses Reply on the page and pastes it into the chat. The ask question keeps its version tag, so a Reply to an older page still gives `none`.
- In interact mode, a question that today goes on `decision-<n>.html` goes into the active section instead.
- The phone link (`phone-link.sh`) points at `task.html`.

Navbar approach (picked by the user): render the page with answer-me-with-html as today (`render-page.sh`, `doc` template). Then a wStack step adds a sticky top bar of anchor links, one per section. All sections stay on one page. The link that the user gets opens the page at the active section. There is no script, because am pages set a Content-Security-Policy that blocks injected scripts. A test pins the heading ids against the installed am version.

Approaches considered:

| Approach | Pros | Cons | Picked |
|---|---|---|---|
| wStack top bar on the am page | Matches the drawing. Keeps am render and Reply | About 50 lines of injected CSS and JS. An am update can break the hook | yes |
| am `doc` outline rail | No new code | Side rail, not a top bar. Phone behavior not tested | no |
| Shell page that loads each section in a frame | Sections stay separate | Reply copy breaks in frames on local files. More files again | no |

## Part 2: one vault note per task

```
Tasks/2026-12-02-foo/
  task.md        <- the user opens this
  work/
    spec.md
    run-log.md
    review.md
    report.md
    pr-body.md
    ...
```

- `task.md` holds the goal in one line and the current status. It also holds the link to `task.html`, the branch, the pull request link, and the audit state (see Part 4). Its frontmatter mirrors `status` for Obsidian views.
- All other task files move into `work/`. 31 files in the plugin name `spec.md`, `run-log.md`, or `review.md`. Each one finds the folder through one helper.
- `status` stays in `work/spec.md` as the source of truth. A script copies it into `task.md` each time it changes.

## Part 3: tasks run in the current session

```
before: /start-task idea → new herdr workspace → new claude session → work
after:  /start-task idea → git worktree add → EnterWorktree(path) → work here
```

- Launch mode creates the task folder. For a `code` task, it then creates the worktree with the step that `launch-task.sh` uses today (fresh fetch of `origin/HEAD`, same worktree root). The session calls the `EnterWorktree` tool with that path and runs work mode directly.
- Other work types run in the current folder, as exit 3 does today.
- When the task ends, the session leaves the worktree with `ExitWorktree` and keeps it on disk. `/audit-review` enters it again by path.
- `/start-task` with no arguments lists open tasks and continues the chosen one in this session (enter its worktree, then work mode).
- Where commands run (call of the agent): the `EnterWorktree` tool accepts only a worktree of the repository that the session started in. So `/start-task`, `/start-task` with no arguments, and `/audit-review` enter a worktree only in a session opened inside that repository. Before it enters a second worktree, the session leaves the first one with `ExitWorktree`. In any other case, the command prints `cd <repo> && claude "<command>"` and stops, as exit 3 does today. ASSUME: these limits come from the tool description. The first build step tests them.
- `/pause-work` and `/continue-work` find tasks by `pwd` equal to `workspace_cwd`. That still holds inside the entered worktree.

Removed (picked by the user):

- The herdr workspace, new claude session, and Remote Control name in `launch-task.sh`.
- `resume-task.sh`.
- `/board`, including `--watch` and its snapshot page.
- The queued `[w]` herdr prefix idea.

Kept: `/pause-work`, `/continue-work`, `/mode`, `/phone-link`.

## Part 4: /audit-review

A user-invoked command (`disable-model-invocation: true`). The user runs it after the task is delivered, often 2 or 3 days later, in a fresh session. It never relies on an earlier chat.

```
/audit-review [task]
  1 no task given: list delivered tasks whose pull request is open
  2 enter the task worktree; read task.md, work/spec.md, work/review.md
  3 gh: pull request head now vs the head recorded at ship or last audit
       new commits and their authors, base branch moved, conflicts
  4 wstack:reviewer in a fresh context: does the code at the head
    still match the Design and Develop details sections?
  5 new review comments and CI runs since the last audit
  6 rebuild task.html, open on Review points
  7 the user answers on the page (Reply paste)
  8 apply: fix, test, then ask before push and before each posted reply
  9 record the audited head
 10 all green: ask "Merge now?"; loop ends when the pull request is merged or closed
```

- Mismatch rule (picked by the user): each mismatch between code and design is listed with two choices, "fix code to design" or "update design to code". The user picks per item. Nothing changes the design without the user.
- Each review comment gets a suggested action: fix, reply, or skip.
- A fix updates the Develop details section, so the page matches the code.
- Push and every posted reply wait for the user's approval and follow the push window rule of the user. In sleep mode, the audit prepares fixes and reply drafts and stops before anything leaves the machine.
- `task.md` records `pr`, `shipped_head`, and `audited_head`. Each audit looks only at what is newer than `audited_head`.
- Fix weight (picked by the user): a fix runs the tests that cover the change, then the `wstack:reviewer` agent in a fresh context, then rebuilds the page. No new evidence capture. Then the audit asks to push and to post the replies.
- Merge (picked by the user): Deliver no longer merges. The `merge` target leaves Deliver and the ship table. When reviews and CI pass, the audit asks "Merge now?". On yes, it runs `gh pr merge <n> --merge`, then deletes the R2 evidence, as Deliver does today after a merge.
- Status (call of the agent): If Deliver opens a pull request, it sets the new status `in-review`. The status stays `in-review` while audits run. A merge sets `delivered`. A pull request closed without a merge sets `cancelled`. `list-open-tasks.sh` lists `in-review` tasks. In the work-mode router, `in-review` tells the user to run `/audit-review`.
- Contract tasks (call of the agent): Deliver stores a contract patch and decision files as pending items, keyed to the pull request. A fix can change behavior, or the user can pick "update design to code". In both cases, the audit writes that patch and those decision files again before it pushes. The next contract gate then applies the new design after the merge.

## Part 5: the decision table

Today sleep mode appends rows in time order with the columns `Time | Stage | Question | Options | Picked | Why`. The new table:

| Topic | Decision | Options with pros and cons | Impact scope |
|---|---|---|---|
| Retry limit | 5, from the contract | 3: matches old code, more failures. 5: matches contract, slower failure | high: every client call, undo by config |

- Rows are sorted by impact, highest first. The Impact scope cell starts with `high`, `medium`, or `low`, then names what it touches and the undo.
- Time and stage move out of the table into `run-log.md`.
- The same table shape is used in the final report that deliver prints.

## Constraints

- Scripts run on `/bin/bash` 3.2 and Python 3.9 standard library (repo rules).
- The repository is public. No company names, services, or tickets in code, tests, fixtures, or docs.
- Tests never write into the real vault. If a test touches `~/.wstack`, it sets `HOME` to a temp folder.

## Release

Version 0.17.0 (claim of the agent: removing `/board` and the herdr launch breaks old behavior, but the plugin is before 1.0). The changelog names each removed command.

## Left to the builder

- The exact helper name for the `work/` folder and how old task folders (files at the top level) still read. The archive holds many old tasks.
- The exact DOM hook for the navbar inside am output.
- How `init-service` hands off a `contract` task now that launch exit 3 is gone.
- Which tests and evals change for the removed commands.
