# Away mode and quiet mode

Date: 2026-11-29. Status: built overnight while the user slept. The user asked for the features, and every open design call below is marked "my call". The user reviews them in the morning.

## Intent

The user wants wStack work to keep going while they sleep. Today the wStack guard asks the user before each risky step, and a Claude Code hook ask prompts in every permission mode. So one ask stops an overnight run until morning.

The user asked for two things:

1. A judge agent that decides whether a risky step can be undone. A risky step that can be undone goes on. A step that cannot be undone, for example a database overwrite, stops. Each judgment is recorded with a level, in a file named `risk-contract.json`.
2. A mode for 偷跑. All local work goes on. Every action that other people can see waits: a Jira comment, a deploy to a remote environment, a push, a pull request.

The user also said that wStack is a personal project. Steps inside a personal project reach only the user, so they count as small impact.

## Terms

- Away mode: the guard never asks. The risk judge decides each risky step.
- Quiet mode: the English name for 偷跑 (my call). Local work goes on, and steps that other people see wait in the held list.
- Risk judge: the agent `wstack:risk-judge`. It classifies one step and records the result.
- Risk contract: the file `~/.wstack/risk-contract.json`. It holds every judgment and every held step.
- Held list: the entries of the risk contract whose decision is `hold` or `stop`.
- Reach: who an action affects. The values are `local`, `self`, `others`, and `shared`.

## Goals

- In away mode, no wStack step waits for a person.
- Every risky step in away mode has a judgment record before it runs.
- In quiet mode, no wStack step makes a change that another person can see.
- In the morning, one command prints what went on, what waited, and why.

## Non-goals

- Away mode does not replace Claude Code's own auto mode or permission rules.
- The guard stays a seat belt for a cooperative Claude, as spec section 5 of the stack design says. It is not a wall against a hostile agent.
- No new detector for `rm`, `git reset`, or `git clean`. The guard does not detect them today, and the user did not ask for it.

## Anti-goals

- Away mode never approves a consent gate. Rules 1 and 2 (tree and substitution approvals) and rule 5 (approval records) are the user's own yes. In away mode they stop and wait in the held list.
- A judgment never lets a step through that it did not see. The record is bound to the exact command text and folder.
- Quiet mode never drops a step. Each held step is recorded with its command, so the user can run it later.

## Approaches

1. Static levels in the guard only. Each guard category gets a fixed level, with no model. It is fast and testable. But it cannot judge an unknown step, and a database overwrite through a project script is exactly that case. Rejected.
2. A model inside the hook. Claude Code prompt and agent hooks return only ok or not ok, so they cannot express "hold for the user". A command hook that starts a nested Claude for each risky step is slow, costly, and hard to test. Rejected.
3. The judge outside, a script inside (picked, my call). The guard enforces with a script. When away mode meets a risky step with no judgment, the guard denies it with a reason that tells Claude to run the judge. The judge agent classifies the step and calls `risk-record.sh`. The script computes the level and the decision from the judge's answers, so the agent cannot pick a level by feel. Then Claude runs the step again, and the guard finds the record.

## Design

### Levels and decisions

`risk-record.sh` computes the level from two judge answers: can the step be undone (`yes` or `no`), and its reach.

| Level | Rule | Away mode | Quiet mode |
|---|---|---|---|
| 0 | undo yes, reach local | proceed | proceed |
| 1 | undo yes, reach self | proceed | proceed |
| 2 | undo yes, reach others | proceed | hold |
| 3 | undo no, or reach shared | stop | stop |

- Reach `self` covers a repository in `~/.wstack/personal-repos.txt`. The judge reads that file. The user said that wStack is personal, so the build adds the wStack repository to it (my call).
- Reach `shared` covers shared data, for example a database, a shared bucket, or production.

### The risk contract

`~/.wstack/risk-contract.json` is a JSON array, written atomically by `risk-record.sh` only, with mode 0600. Each entry has these fields:

- `time`, `cwd`, `command_sha` (sha256 of the folder and the command text), and `command` (the text, for a later rerun)
- `source`: `judge`, `quiet`, or `consent`
- `category`: the guard category, or `unknown`
- `undo`: `yes` or `no`, plus `undo_steps` (how to undo it)
- `reach`, `level`, `decision` (`proceed`, `hold`, or `stop`), and `reason`
- `task_id`, for a step inside a wStack task

A judgment is valid for 60 minutes (my call). After that, the guard asks for a new one.

### The guard in each mode

The guard reads two flag files: `~/.wstack/away` and `~/.wstack/quiet`. `scripts/wstack-mode.sh` sets them. The order:

1. Quiet mode. A visible step is denied, recorded with `source: quiet`, and the reason says that it waits in the held list. The visible steps are:
   - any `git push`
   - a `gh` call that writes: pr create, comment, review, edit, merge, close, and ready, issue writes, release create, and an api call with a write method or fields
   - the deploy and publish list the guard has today, and `docker push`
   - `cf r2 objects put` or delete, and Jira writes through `jira.py`
2. The kill switch. If `~/.wstack/guard-off` exists, the guard allows the rest. The user asked for this switch on 2026-11-29.
3. Away mode. A consent gate (rules 1, 2, 5) is denied and recorded with `source: consent`. Rule 6 (raw Docker output while a stack is up) is denied with its reason, because it is about secrets, not undo. Every other risky step looks up its judgment: `proceed` allows it, `hold` and `stop` deny it, and no record denies it with the text `away mode: no risk judgment for this step. Run the wstack:risk-judge agent on it, then run it again.`
4. Otherwise the guard behaves as today and asks.

Quiet mode comes first, so the kill switch never lets a visible step through while quiet mode is on (my call).

### Scripts that act on their own

The guard sees only the outer command. Two scripts make visible changes inside:

- `scripts/evidence-upload.sh` (R2 uploads): in quiet mode it uploads nothing, records one held entry, and exits 0. The evidence stays local.
- `scripts/pr-attach.sh` (pull request create): in quiet mode it creates nothing, records one held entry, and exits 4. The caller reads exit 4 as a held step.

### The judge agent

`agents/risk-judge.md`. Input: the command, the folder, and the task id of a task step. It reads what it needs with read-only tools. It never runs the step. It answers two questions, undo and reach, with an undo recipe and a reason. Then it runs `risk-record.sh` and returns the decision that the script prints.

### The mode script

`scripts/wstack-mode.sh`:

- `away on|off` and `quiet on|off` set or remove the flag files.
- `status` prints both modes and the count of held entries.
- `report [--since <ISO time>]` prints the judgments and held steps as Markdown, grouped by decision.
- `personal add <repo path>` adds a repository to the personal list.

A user-invoked skill `/wstack:mode` runs it. Claude never turns away mode on by itself. That step gives Claude more autonomy, so only the user takes it.

### Skill text

- `skills/start-task/references/execute.md`, "Stop before a non-undoable step": in away mode, run the risk judge instead of stopping. A `stop` or `hold` decision ends the run with a stop item, and the task goes on with other work where it can.
- `skills/deliver-task/SKILL.md`: in quiet mode, each visible target is recorded as held, and the report lists it.

### Also in this build

- The kill switch line in `scripts/guard.sh`, with a test. The installed plugin copies already have it, and the release keeps it.
- A false positive. `grep -nE "a|gh pr merge|b" file` asked as a pull request merge, because the guard splits segments on `|` inside quotes. Some commands run a shell on their text: `bash -c`, `eval`, `xargs`, or a backtick. For any other command, the guard blanks quoted text before it splits. For those commands, it keeps today's fail-closed split.

## Decisions after the builder check

A builder read this design and asked five questions. The user was asleep, so each answer is my call.

1. What counts as an undo. An undo is a known step that brings the prior state back in the same system. A revert commit undoes a merge. A push of the recorded old sha undoes a branch push. A redeploy of the old version undoes a deploy. A deletion of a comment undoes a comment. If data is gone or cannot come back, the step has no undo. Examples: a database overwrite with no backup, a delete with no versions, a production change that others already use. So a merge or a release in a personal repository is level 1 and goes on in away mode. This matches the user's note about wStack. A merge in a team repository is level 2. It goes on in away mode, and it waits in quiet mode. A step that starts a deploy to a shared environment has reach `shared`, so it is level 3 and stops. `execute.md` keeps its rule "a merge always asks" outside away mode.
2. How a task ends in quiet mode. Deliver records each held target in the risk contract and in a new `held` list in `report.md`. It does not put them in `targets`. The task then stops for the user with status `waiting-user` and one stop item, `quiet mode held: <targets>`. In the morning the user turns quiet mode off and resumes the task with `/wstack:start-task --task <id>`. The deliver stage then runs the held targets the normal way. There is no replay command. Outside a task, `wstack-mode.sh report` lists each held command, and the user runs it.
3. Away mode in Execute and Deliver. In away mode a `proceed` judgment stands in for the user's yes, at a non-undoable step in Execute and at an approval target in Deliver. The report names the judgment. A `hold` or `stop` decision is a stop for the user, the same as today. The task does not try to go around the held step.
4. The false-positive fix. The guard uses the blanked text only to decide the read-only exemption. Every other rule keeps today's text. So `grep -nE "a|gh pr merge|b" file` passes, and every existing fail-closed test keeps its result.
5. Who switches the modes. A new rule 7 in the guard asks on `wstack-mode.sh away on`, because only the user turns away mode on. In away mode the flag already exists, so the ask never meets an unattended run. The guard also watches three names: `.wstack/away`, `.wstack/quiet`, and `risk-contract.json`. A Bash command, Write, or Edit that names one of them outside `wstack-mode.sh` and `risk-record.sh` asks, as rule 5 does. In away mode, that case is denied instead.

## Constraints

- Scripts run on `/bin/bash` 3.2 with `set -euo pipefail`. Python uses the standard library on 3.9.
- The guard stays within its 10 s hook timeout, and it runs no model.
- Every new rule has tests in `tests/test_guard.sh` or a new `tests/test_*.sh`, with a temp `HOME`.
- Made-up names only in the repository.

## Left to the builder

- The exact JSON writer (Python or jq) behind `risk-record.sh`.
- The Markdown layout of `wstack-mode.sh report`.
- How the guard computes the sha256 (`shasum -a 256` is on macOS).
