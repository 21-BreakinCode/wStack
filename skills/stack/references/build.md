# Build the stack

`stack-build.sh` runs the build steps in order and makes every check. Do not repeat a check in your own words. Never run a raw `docker logs`, `exec`, `cp`, or `inspect`. For any diagnosis, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-logs.sh" <stack id> <app> [--since <time>]`.

## Config

Use the vault path that the `stack` skill resolved. A reference file cannot read `${user_config...}` values. `<tree>` is the root of the current git worktree.

## Flags that skip the build

First get the stack id: `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-build.sh" --tree "<tree>" --id`. Exit 2 means that no stack has this tree as its root. Print the output and stop. Then:

- `--down`: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-up.sh" <stack id> --down`. Stop.
- `--uninstall-hooks`: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-hooks.sh" uninstall <stack id>`. Stop. Exit 4 means that a hook file changed since the install. Print the output, which names the file that stays.
- `--forget`: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-hooks.sh" uninstall <stack id>`, then `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-up.sh" <stack id> --forget`. If either exits 4, print the output and stop.

The guard asks the user before each `stack-hooks.sh uninstall`.

## The build loop

Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-build.sh" --vault "<vault>" --tree "<tree>"`. If the user gave `--depth N`, add it. Once a plan exists, the first line is `stack id: <stack id>`. The first tree choice of a new stack comes before its plan, so that output has no stack id. Act on the exit code:

- 0: the stack is up. Tell the user the stack id. If the build ran inside a scenario run, go back to that run. Show each `no hook:` line: no push from that repository is checked.
- 4: each `choose <app>` block lists the trees of one app. Ask the user which tree to use for each app, with AskUserQuestion. Add one `--choose <app>=<tree path>` for each answer, and run the loop again.
- 3: each `next: <command>` line is one approval. Show the table file of the output to the user before a `stack-confirm-subs.sh` command. Run each command in order. The guard asks the user on each one. If a command exits non-zero, print its output and stop. When every command exits 0, run the loop again with the same flags.
- 1 or 2: print the output and stop. If the output has a `stack: no slice:` line or a slice lint line, tell the user that `${CLAUDE_PLUGIN_ROOT}/skills/stack/references/slice.md` explains how to write a slice.

## A command that waits for the user

In work_mode here, the guard asks the user on each of these commands. In work_mode away, it lets each one run and lists it, because the stack approval is part of the away run. If a command is still denied, tell the user the deny text and stop. Do not retry it.
