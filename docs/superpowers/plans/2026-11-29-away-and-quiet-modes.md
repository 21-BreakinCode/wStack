# Away Mode and Quiet Mode Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** wStack work keeps going while the user is away: a risk judge decides each risky step, and quiet mode holds every step that other people can see.

**Architecture:** Two flag files switch the modes. One Python module owns the risk contract file, and one bash script is its only writer. The guard enforces each mode with scripts only. The judge is an agent outside the hook, because a Claude Code prompt or agent hook can only allow or deny.

**Tech Stack:** bash 3.2, Python 3.9 standard library, jq, the existing `scripts/guard.sh` hook.

**Spec:** `docs/superpowers/specs/2026-11-29-away-and-quiet-modes-design.md`

## Global Constraints

- Scripts start with `#!/usr/bin/env bash` and `set -euo pipefail`, run on `/bin/bash` 3.2, and quote every path variable.
- Python uses only the standard library and runs on Python 3.9. A new module starts with `from __future__ import annotations`.
- Functions stay under 50 lines. Files stay under 800 lines.
- Tests are `tests/test_*.sh` files that source `tests/_assert.sh` and set `HOME` to a temp folder. They need no Docker and no network.
- Made-up names only in the repository (example-service, worker-a, org Acme).
- The guard runs no model, and it stays within its 10 s hook timeout.
- The guard never asks in away mode. It allows or denies.
- Docs and skill text follow simple English.
- This plan runs beside the stack plan in the same worktree (ruling R77). Commit with a pathspec: `git commit -m "<message>" -- <paths>`. If git reports an index.lock, retry.

## Shared data shapes

`~/.wstack/risk-contract.json`: a JSON array, mode 0600. Entry:

```json
{"time": "2026-11-29T01:02:03Z", "source": "judge|quiet|consent", "cwd": "/abs", "command": "<text>",
 "command_sha": "<sha256 of cwd + newline + command>", "category": "<guard category or unknown>",
 "undo": "yes|no", "undo_steps": "<text>", "reach": "local|self|others|shared",
 "level": 0, "decision": "proceed|hold|stop", "reason": "<text>", "task_id": "<id or null>"}
```

Flag files: `~/.wstack/away`, `~/.wstack/quiet`, `~/.wstack/guard-off`. Personal list: `~/.wstack/personal-repos.txt`, one absolute repo path per line.

## Review Focus

1. A judgment older than 60 minutes. Expected: the guard treats it as missing and denies with the run-the-judge reason. Test: Task F3.
2. Two sessions write the risk contract at the same time. Expected: no entry is lost. Test: Task F1, 2 writers with 20 entries each give 40 entries.
3. Quiet mode and the kill switch are both on. Expected: a visible step is still denied. Test: Task F2.
4. `grep -nE "a|gh pr merge|b" file` passes, and `bash -c "gh pr merge 1"` still asks. Test: Task F2.
5. A corrupt risk contract file. Expected: `risk-record.sh` exits 1 and keeps the file, and the guard treats the lookup as no judgment. Tests: Tasks F1 and F3.

---

### Task F1: The risk contract and the mode script

**Files:**
- Create: `scripts/lib/risk_contract.py`, `scripts/risk-record.sh`, `scripts/wstack-mode.sh`, `scripts/lib/modes.sh`
- Test: `tests/test_wstack_mode.sh`

**Interfaces:**
- Produces:
  - `scripts/lib/modes.sh`: `away_on`, `quiet_on`, and `guard_off`. Each one tests for its flag file under `$HOME/.wstack/` and returns 0 for a file that exists.
  - `risk_contract.py`: `level_for(undo: str, reach: str) -> int`, `decision_for(source: str, level: int, quiet: bool) -> str`, `command_sha(cwd: str, command: str) -> str`, `append(entry: dict) -> dict`, `lookup(cwd: str, command: str, max_age_s: int = 3600) -> dict | None` (the newest `judge` entry for that sha, or None), and `report_md(since: str | None) -> str`.
  - `risk-record.sh --source judge|quiet|consent --cwd <dir> --command <text> --category <c> [--undo yes|no --reach local|self|others|shared --undo-steps <text>] --reason <text> [--task <id>]`. It prints `<decision> level <n>` and exits 0. A bad argument exits 2. A corrupt contract file exits 1 and keeps the file.
  - `risk-record.sh lookup --cwd <dir> --command <text>` prints the decision of a fresh judgment, or `none`.
  - `wstack-mode.sh away on|off`, `quiet on|off`, `status`, `report [--since <ISO time>]`, `personal add <repo path>`.
- Rules: if undo is `no` or reach is `shared`, the level is 3. Otherwise `others` is level 2, `self` is 1, and `local` is 0. Decision for `judge`: `stop` at level 3, `hold` at level 2 in quiet mode, otherwise `proceed`. A `quiet` entry is level 2 and `hold`. A `consent` entry is level 3 and `stop`. The writer takes a lock folder (`~/.wstack/risk-contract.lock`, made with `mkdir`, retried for 5 s), then writes a temp file and renames it.

- [ ] **Step 1: Write the failing test.** Assert:
  - `level_for` for each of the 5 rows of the design table, and `decision_for` for each source and mode.
  - `risk-record.sh` appends an entry with every shared-shape field, and the file mode is 0600.
  - `lookup` finds a fresh judgment, ignores one with `time` 61 minutes ago, and ignores `quiet` and `consent` entries.
  - 2 background writers with 20 entries each give 40 entries (Review Focus 2).
  - A corrupt file makes `risk-record.sh` exit 1 and leaves the file unchanged (Review Focus 5).
  - `wstack-mode.sh away on` creates the flag, `off` removes it, and `status` prints both modes and the held count.
  - `report` groups entries under `Went on`, `Held`, and `Stopped`.
  - `personal add` appends an absolute path once.
- [ ] **Step 2:** Run `bash tests/test_wstack_mode.sh`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run it under `bash` and `/bin/bash`. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: risk contract and mode switches" -- <paths>`.

### Task F2: The guard: kill switch, quiet mode, and the quoted-text fix

**Files:**
- Modify: `scripts/guard.sh`
- Test: `tests/test_guard.sh`

**Interfaces:**
- Consumes: `scripts/lib/modes.sh` and `risk-record.sh` from Task F1.
- Produces: `quiet_category <segment>` in `guard.sh`. It prints the visible-step category, or nothing.
- Order at the top of the decision: quiet mode, then the kill switch, then the rules of today.
- Quiet categories:
  - any `git push`
  - a `gh pr` create, comment, review, edit, merge, close, ready, or reopen
  - a `gh issue` write, a `gh release` write, and a `gh repo` create, delete, edit, rename, or archive
  - a `gh api` call with a write method or a field flag
  - the deploy and publish list, and `docker push`
  - `cf r2 objects` put, delete, or bulk-delete
  - a `jira.py` write. Read the ticket-plugin plugin script for its write verbs.
  - `curl` or `wget` with a write method or a data flag, to a host other than localhost
- A quiet hit denies with `wStack quiet mode: held <category>. It waits in the held list: run wstack-mode.sh report.`, after `risk-record.sh --source quiet`.

- [ ] **Step 1: Write the failing tests.** Assert:
  - With `$HOME/.wstack/guard-off`, `gh pr merge 1` passes.
  - With `$HOME/.wstack/quiet`, each quiet category gives `deny` and one new `quiet` entry. A local `git commit` and `git push --dry-run` pass.
  - Quiet mode and the kill switch together still deny `git push` (Review Focus 3).
  - `grep -nE "a|gh pr merge|b" file` passes, and `bash -c "gh pr merge 1"` still asks (Review Focus 4).
  - Every existing test keeps its result.
- [ ] **Step 2:** Run `bash tests/test_guard.sh`. Expected: FAIL on the new asserts.
- [ ] **Step 3:** Implement. The quoted-text fix blanks the content of quoted strings in one copy of the command. Only the read-only exemption reads that copy. If `runs_other_commands` matches, the guard makes no blanked copy. Every other rule reads today's text.
- [ ] **Step 4:** Run it under `bash` and `/bin/bash`. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: guard kill switch and quiet mode" -- scripts/guard.sh tests/test_guard.sh`.

### Task F3: The guard: away mode and rule 7

**Files:**
- Modify: `scripts/guard.sh`
- Test: `tests/test_guard.sh`

**Interfaces:**
- Consumes: Task F1 (`away_on`, `risk-record.sh lookup` and `--source consent`) and Task F2.
- Away mode, after the quiet check and the kill switch:
  - Rules 1, 2, and 5 deny with `wStack away mode: <rule text> needs the user's own yes. It waits in the held list.`, after `risk-record.sh --source consent`.
  - Rule 6 denies with its reason of today.
  - A risky step from `judge_segment` looks up its judgment. `proceed` emits `allow`. `hold` or `stop` denies with `wStack away mode: <decision> (level <n>): <category>`. `none` denies with `wStack away mode: no risk judgment for this step. Run the wstack:risk-judge agent on it, then run it again.`
- Rule 7, in every mode: `wstack-mode.sh away on` asks with `wStack: only the user turns away mode on`. A Bash command, Write, or Edit that names `.wstack/away`, `.wstack/quiet`, or `risk-contract.json` outside `wstack-mode.sh` and `risk-record.sh` asks with `wStack: mode files change only through wstack-mode.sh and risk-record.sh`. In away mode, that second case denies.

- [ ] **Step 1: Write the failing tests.** Assert:
  - In away mode, `gh pr merge 1` with no judgment denies with the run-the-judge text.
  - With a fresh `proceed` judgment it gives `allow`. With a `stop` judgment it denies. With a judgment 61 minutes old it denies with the run-the-judge text (Review Focus 1).
  - With a corrupt contract it denies with the run-the-judge text (Review Focus 5).
  - In away mode, `stack-confirm-tree.sh` denies and adds one `consent` entry.
  - In away mode, no test case gives `ask`.
  - Rule 7: `wstack-mode.sh away on` asks, `wstack-mode.sh away off` passes, `touch ~/.wstack/away` asks, and in away mode it denies. A Write to `~/.wstack/risk-contract.json` asks.
- [ ] **Step 2:** Run `bash tests/test_guard.sh`. Expected: FAIL on the new asserts.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run it under `bash` and `/bin/bash`. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: guard away mode and mode file rule" -- scripts/guard.sh tests/test_guard.sh`.

### Task F4: Quiet mode in the scripts that act on their own

**Files:**
- Modify: `scripts/evidence-upload.sh`, `scripts/pr-attach.sh`
- Test: `tests/test_evidence_r2.sh`, `tests/test_pr_attach.sh`

**Interfaces:**
- Consumes: `quiet_on` and `risk-record.sh --source quiet` from Task F1.
- `evidence-upload.sh` in quiet mode: after its input checks, it uploads nothing, records one held entry (category `r2 upload`), prints `local only: <dir>` and `quiet mode: nothing was uploaded.`, and exits 0.
- `pr-attach.sh` in quiet mode: after its input checks, it creates nothing, records one held entry (category `pull request`), prints `held: quiet mode`, and exits 4. Add exit 4 to the header comment.

- [ ] **Step 1: Write the failing tests.** Create `$HOME/.wstack/quiet`. Assert that the fake `cf` and the fake `gh` log no call. Assert the outputs and exit codes above. Assert one `quiet` entry in the contract for each script.
- [ ] **Step 2:** Run both tests. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run both under `bash` and `/bin/bash`. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: quiet mode holds evidence uploads and pull requests" -- <paths>`.

### Task F5: The judge agent, the mode skill, and the skill text

**Files:**
- Create: `agents/risk-judge.md`, `skills/mode/SKILL.md`
- Modify: `skills/start-task/references/execute.md`, `skills/deliver-task/SKILL.md`, `templates/report.md`, `CLAUDE.md`, `README.md`, `docs/spec.md`
- Test: `tests/test_agents.sh`, `tests/test_skills.sh`

**Interfaces:**
- `agents/risk-judge.md`: tools `Read, Grep, Glob, Bash`. Input: the command, the folder, and the task id of a task step. It reads `~/.wstack/personal-repos.txt`. It runs read-only commands only, and never the step itself. It answers undo, reach, undo steps, and a reason, using the undo rules of the design's "Decisions after the builder check", item 1. Then it runs `risk-record.sh --source judge ...` and returns the printed line.
- `skills/mode/SKILL.md`: `disable-model-invocation: true`. Usage `/wstack:mode away on|off`, `quiet on|off`, `status`, `report`, `personal add <path>`. It runs `${CLAUDE_PLUGIN_ROOT}/scripts/wstack-mode.sh` with the arguments and shows the output.
- `execute.md`, "Stop before a non-undoable step": in away mode, dispatch `wstack:risk-judge` instead of the stop. `proceed` stands in for the user's yes. `hold` or `stop` is a stop for the user, as today.
- `deliver-task/SKILL.md`: in away mode, an approval target goes to the judge. In quiet mode, each visible target is recorded as held and listed in the `held` frontmatter of `report.md`. The task stops with `quiet mode held: <targets>`. `pr-attach.sh` exit 4 means held.
- `templates/report.md`: add `held: []`.
- `CLAUDE.md`: add `mode` to the user-invoked skill list. `README.md` and `docs/spec.md`: one short section each that names the two modes and points to the design.

- [ ] **Step 1: Write the failing tests.** Extend `tests/test_agents.sh` and `tests/test_skills.sh` with the new agent and skill, in their existing style.
- [ ] **Step 2:** Run both. Expected: FAIL.
- [ ] **Step 3:** Write the files.
- [ ] **Step 4:** Run both, and `bash tests/test_docs.sh`. Expected: PASS.
- [ ] **Step 5:** Commit: `git commit -m "feat: risk judge agent and mode skill" -- <paths>`.
