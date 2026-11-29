---
name: run-stack
description: Run the cross-service scenarios against a local stack that /build-stack started, then write the report and the pass stamp. The user starts it with /run-stack.
disable-model-invocation: true
---

# run-stack

Usage: `/wstack:run-stack [--feature <file>] [--scenario <name>]`.

Never run a raw `docker logs`, `exec`, `cp`, or `inspect`.

## Steps

1. Get the stack id: `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-build.sh" --tree "<tree>" --id`. `<tree>` is the root of the current git worktree. Exit 2 means that no stack has this tree as its root. Tell the user to run `/wstack:build-stack`, and stop.
2. Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-run.sh" <stack id> [--feature <file>] [--scenario <name>]`. Pass `--feature` and `--scenario` as the user gave them, and nothing else.
3. Act on the exit code.
   - 0: the run passed. Print the report path and the result line.
   - 1: the run failed, or Docker failed. Print the report path and the result line. If the script wrote no report, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-logs.sh" <stack id> <app>` for the app that failed, and show the output.
   - 2: bad arguments, or the bundle folder is in use. Print the output and stop.
   - 3: the stack is not up, or a tree approval is missing. Tell the user to run `/wstack:build-stack`.
   - 5: an app changed since the build. Read `${CLAUDE_PLUGIN_ROOT}/skills/build-stack/SKILL.md`. Get the vault path as its "Config" section says, then run its "The build loop". The loop takes the stack down and builds it again. When the loop exits 0, run step 2 again. If step 2 exits 5 again, print the output and stop. One call rebuilds once at most.
