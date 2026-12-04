# Run the scenarios

Never run a raw `docker logs`, `exec`, `cp`, or `inspect`.

## Steps

1. Get the stack id: `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-build.sh" --tree "<tree>" --id`. `<tree>` is the root of the current git worktree. Exit 2 means that no stack has this tree as its root. Run "The build loop" of `${CLAUDE_PLUGIN_ROOT}/skills/stack/references/build.md`. When the loop exits 0, run this step again.
2. Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-run.sh" <stack id> [--feature <file>] [--scenario <name>]`. Pass `--feature` and `--scenario` as the user gave them, and nothing else.
3. Act on the exit code.
   - 0: the run passed. Print the report link and the result line. The link of an HTML report is the output of `bash "${CLAUDE_PLUGIN_ROOT}/scripts/page-url.sh" "<report path>"`.
   - 1: the run failed, or Docker failed. Print the report link and the result line. If the script wrote no report, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-logs.sh" <stack id> <app>` for the app that failed, and show the output.
   - 2: bad arguments, or the bundle folder is in use. Print the output and stop.
   - 3: the stack is not up, or a tree approval is missing. Run "The build loop" of `${CLAUDE_PLUGIN_ROOT}/skills/stack/references/build.md`. When the loop exits 0, run step 2 again. If step 2 exits 3 again, print the output and stop.
   - 5: an app changed since the build. Run "The build loop" of `${CLAUDE_PLUGIN_ROOT}/skills/stack/references/build.md`. The loop takes the stack down and builds it again. When the loop exits 0, run step 2 again. If step 2 exits 5 again, print the output and stop. One call rebuilds once at most.
