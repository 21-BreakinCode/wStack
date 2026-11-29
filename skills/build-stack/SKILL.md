---
name: build-stack
description: Plan, approve, render, and start a local Docker stack of the current service and its contract neighbors. The user starts it with /build-stack.
disable-model-invocation: true
---

# build-stack

Usage: `/wstack:build-stack [--depth N] [--down] [--forget] [--uninstall-hooks]`.

`stack-build.sh` runs the build steps in order and makes every check. Do not repeat a check in your own words. Never run a raw `docker logs`, `exec`, `cp`, or `inspect`. For any diagnosis, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-logs.sh" <stack id> <app> [--since <time>]`.

## Config

Resolve the vault path in this order. Take the first one that is set and is not a literal `${user_config...}` text: the shell variable `WSTACK_VAULT_PATH`, then `EVAL_WSTACK_VAULT_PATH`, then `${user_config.vault_path}`. Read the shell variables with `echo "${WSTACK_VAULT_PATH:-}" "${EVAL_WSTACK_VAULT_PATH:-}"`. If no vault path is set, ask the user for it and stop. `<tree>` is the root of the current git worktree.

## Flags that skip the build

First get the stack id: `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-build.sh" --tree "<tree>" --id`. Exit 2 means that no stack has this tree as its root. Print the output and stop. Then:

- `--down`: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-up.sh" <stack id> --down`. Stop.
- `--uninstall-hooks`: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-hooks.sh" uninstall <stack id>`. Stop. Exit 4 means that a hook file changed since the install. Print the output, which names the file that stays.
- `--forget`: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-hooks.sh" uninstall <stack id>`, then `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-up.sh" <stack id> --forget`. If either exits 4, print the output and stop.

The guard asks the user before each `stack-hooks.sh uninstall`.

## The build loop

Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-build.sh" --vault "<vault>" --tree "<tree>"`. If the user gave `--depth N`, add it. Once a plan exists, the first line is `stack id: <stack id>`. The first tree choice of a new stack comes before its plan, so that output has no stack id. Act on the exit code:

- 0: the stack is up. Tell the user the stack id, and that `/wstack:run-stack` runs the scenarios. Show each `no hook:` line: no push from that repository is checked.
- 4: each `choose <app>` block lists the trees of one app. Ask the user which tree to use for each app, with AskUserQuestion. Add one `--choose <app>=<tree path>` for each answer, and run the loop again.
- 3: each `next: <command>` line is one approval. Show the table file of the output to the user before a `stack-confirm-subs.sh` command. Run each command in order. The guard asks the user on each one. If a command exits non-zero, print its output and stop. When every command exits 0, run the loop again with the same flags.
- 1 or 2: print the output and stop. If the output has a `stack: no slice:` line or a slice lint line, tell the user that `${CLAUDE_PLUGIN_ROOT}/skills/build-stack/slice.md` explains how to write a slice.

## A command that waits for the user

In away mode, the guard denies each command that it asks on, and records it in the held list. Then stop and tell the user which command is held. Do not retry it.
