---
name: run-stack
description: Run the cross-service scenarios against a local stack that /build-stack started, then write the report and the pass stamp. The user starts it with /run-stack.
disable-model-invocation: true
---

# run-stack

Usage: `/wstack:run-stack [--feature <file>] [--scenario <name>]`.

Never run a raw `docker logs`, `exec`, `cp`, or `inspect`.

## Steps

1. Find the stack id. Each folder name under `$HOME/.wstack/stacks/` is a stack id, and its `plan.json` holds `status`. Take the id of the stack for the current repository whose `status` is `up`. If several match, ask the user which one. If none is up, tell the user to run `/wstack:build-stack` and stop.
2. Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-run.sh" <stack id> [--feature <file>] [--scenario <name>]`. Pass `--feature` and `--scenario` as the user gave them, and nothing else.
3. Act on the exit code.
   - 0: the run passed and the script wrote the pass stamp. Print the report path and the result line.
   - 1: the run failed, or Docker failed. Print the report path and the result line. If the script wrote no report, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-logs.sh" <stack id> <app>` for the app that failed, and show the output.
   - 2: bad arguments, or the bundle folder is in use. Print the stderr text and stop.
   - 3: a tree record problem. Tell the user to run `/wstack:build-stack`. It asks for a new approval.
   - 5: an app changed since the build. Tell the user to run `/wstack:build-stack` again. It needs no new approval.
