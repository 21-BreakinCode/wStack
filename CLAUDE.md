# wStack

wStack is a Claude Code plugin. The repository root is the plugin root.

## 最高指導開發原則: errors speak out loud

This rule wins over every other rule in this file. An error in the wStack flow is never swallowed, so each run shows what to improve next.

- A script that finds a problem exits non-zero. Its message names the broken part and the fix. It never skips the problem in silence.
- A skill or agent that gets a non-zero exit tells the user the stderr text in its reply. Inside a task, it also writes the text in `run-log.md`.
- A hook that must not block the session (fail open) appends the error to `~/.wstack/errors.log`. The band shows the count until the user clears the file.
- `2>/dev/null`, `>/dev/null 2>&1`, `|| true`, `|| exit 0`, and `except` need a same-line comment. `# expected: <why>` marks a normal outcome, such as a probe that can find nothing. `# handled: <how>` marks an error that is re-raised, printed, or turned into a named exit. `# fail open: <why>` marks a hook that logs the error to `~/.wstack/errors.log`, and `# logging must not block` marks the fallback when that log itself cannot be written. `tests/test_error_sites.sh` fails on any site without one.
- To turn an error into a GitHub issue for the owner, follow `docs/runbook-errors.md`. It scrubs company names first, because the repository is public, and it asks the user before it posts.

## Before every commit

Run the test files that cover the change, for example `python3 tests/contract/test_contract_diagrams_svg.py` or `bash tests/test_contract_render.sh`.

## Before a merge to main

Run `bash tests/run-all.sh` once. It runs every `tests/test_*.sh` file at the top level of `tests/`, 8 at a time, and it takes about 4 minutes. More jobs run slower on this Mac (4 performance cores). It skips `tests/spikes/`.

A test that binds a port it chose first gets the line `# test-lane: serial`. A pipe into a quiet grep uses `grep_all`, and a wall-clock limit uses `time_limit_ms`. Both are in `tests/_assert.sh`.

## Test rules

- This repo is often worked on from inside the main herdr session. Run every `claude -p` and every `claude plugin eval` with `env -u HERDR_ENV -u HERDR_WORKSPACE_ID -u HERDR_TAB_ID -u HERDR_PANE_ID`.
- Herdr commands in tests target the named test session. Set `WSTACK_HERDR_SESSION=wstack-test`.
- Tests never write into `$HOME/Projects/LifeOS/`.
- Tests that touch `~/.wstack` set `HOME` to a temp directory.
- For a `claude -p` run, pass plugin config with `--settings '{"pluginConfigs":{"wstack":{"options":{...}}}}'`.
- `${user_config.*}` and `${CLAUDE_PLUGIN_ROOT}` are replaced in skill text. Skills name bundled files only as `${CLAUDE_PLUGIN_ROOT}/...`.
- `/start-task` works without the `wstack:` prefix in `claude -p` (decision S10, `bare-works`).
- `scripts/page/` is the page renderer, copied from answer-me-with-html 0.6.4 (MIT). Keep its `LICENSE` and the `vendor/` licenses. List each change to the copied code in `scripts/page/README.md`.

## Script rules

- Start every script with `#!/usr/bin/env bash` and `set -euo pipefail`.
- Scripts must run on `/bin/bash` 3.2.
- Quote every path variable.
- Python scripts use only the standard library and run on Python 3.9.

## Skill rules

- `align-contract`, `start-task`, `pause-work`, `stack`, `handover`, `run-retro`, and `mode` are user-invoked (`disable-model-invocation: true`).
- `contract` is the one skill that Claude can also start. It only reads, except for a draw that the user asks for.
- `build-task-page`, `capture-evidence`, and `deliver-task` are helper skills (`user-invocable: false`).
- A merged skill keeps the steps of each old command in its `references/` folder. A reference file cannot read `${user_config.*}`, so the skill file resolves the values and passes them on.

## Documents

- `docs/spec.md` is the spec.
- `docs/superpowers/specs/2026-11-18-wstack-design.md` is the design doc. Git ignores `docs/superpowers/`, so its specs and plans exist only on this Mac. Read them by path: search tools that follow `.gitignore` skip them.
- `docs/decisions.md` holds decisions and spike results.
- `docs/why-and-how.md` maps each wStack part to the failure it stops. When a change adds, removes, or changes a part, update the file in the same commit.
