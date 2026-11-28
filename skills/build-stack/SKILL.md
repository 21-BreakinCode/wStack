---
name: build-stack
description: Plan, approve, render, and start a local Docker stack of the current service and its contract neighbors. The user starts it with /build-stack.
disable-model-invocation: true
---

# build-stack

Usage: `/wstack:build-stack [--depth N] [--down] [--forget] [--uninstall-hooks]`.

Each step runs one script and reads its exit code. The scripts make the checks. Do not repeat a check in your own words. Never run a raw `docker logs`, `exec`, `cp`, or `inspect`. For any diagnosis, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-logs.sh" <stack id> <app> [--since <time>]`.

## Config

Resolve the vault path in this order. Take the first one that is set and is not a literal `${user_config...}` text: the shell variable `WSTACK_VAULT_PATH`, then `EVAL_WSTACK_VAULT_PATH`, then `${user_config.vault_path}`. Read the shell variables with `echo "${WSTACK_VAULT_PATH:-}" "${EVAL_WSTACK_VAULT_PATH:-}"`. If no vault path is set, ask the user for it and stop. `<tree>` is the root of the current git worktree.

The state folder is `$HOME/.wstack/stacks/<stack id>`.

## A step that waits for the user

The guard asks the user on the tree approval (step 2), the substitution table (steps 3 and 4), and the hook install (step 5). In away mode the guard denies the step and records it in the held list. Then stop and tell the user which step is held. Do not retry it.

## Flags that skip the steps

Run step 1 first to get the stack id. Then:

- `--down`: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-up.sh" <stack id> --down`. Stop.
- `--uninstall-hooks`: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-hooks.sh" uninstall <stack id>`. Stop. Exit 4 means a hook file changed since the install: tell the user which file stays.
- `--forget`: run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-hooks.sh" uninstall <stack id>`, then `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-up.sh" <stack id> --forget`. Exit 4 means `hooks.json` still lists the id: show the stderr text and stop.

## Steps

1. Plan. Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-plan.sh" --vault "<vault>" --tree "<tree>" [--depth N]`. If the user gave `--depth`, pass it. Exit 0: the last line is the stack id. Exit 1: show the lint errors and stop. Exit 2: print the stderr text and stop. Exit 4: the script printed `choose <app>` blocks that list the trees of an app. Ask the user which tree to use for each app, with AskUserQuestion. Run step 1 again with one `--choose <app>=<tree path>` for each answer.
2. Trees. Read `plan.json`. If a service has `needs_approval` set to true, run the next command for it. Do the same for `env_repo`. The command is `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-confirm-tree.sh" <stack id> "<chosen_tree>"`. The guard asks the user. Exit 2: print the stderr text and stop.
3. Static table. Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-render.sh" <stack id> --static`. Exit 1: print the output and stop. Then run `python3 "${CLAUDE_PLUGIN_ROOT}/scripts/stack/stack_table.py" write <stack id> --static`. It prints `<sha256> <table file>`. Run `python3 "${CLAUDE_PLUGIN_ROOT}/scripts/stack/stack_records.py" subs-approved <stack id> <sha256>`. Exit 0: the table is approved, so print the table file. Exit 1: show the table file to the user, then run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-confirm-subs.sh" <stack id> <sha256>`.
4. Render and the second table. Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-render.sh" <stack id>`. Exit 1: print the output and stop. Then run `stack_table.py write <stack id>` without `--static`, and the same `subs-approved` check on its hash. A hash that is not approved needs a new approval: show the table file and run `stack-confirm-subs.sh` with the new hash. The key gate runs in step 6.
5. Hooks. Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-hooks.sh" install <stack id>`. The guard asks the user. Exit 4 means a refusal: show the stderr text and go on to step 6. The stack works without the hook.
6. Up. Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/stack-up.sh" <stack id>`. Exit 0: tell the user the stack id and that `/wstack:run-stack` runs the scenarios. Exit 1: a Docker error. Run `stack-logs.sh` for the failing app and show the output. Exit 3: a hard check failed. Print the lines. For a tree record problem, go back to step 2. For a table that is not approved, go back to step 4. For a key that the gate lists, tell the user to classify it in `stack.yaml` under `keys`, and stop.

Inside a wStack task, add `--task <task_id> --task-dir "$task_dir"` to the `stack-confirm-tree.sh` calls and to the `stack-up.sh` call in step 6.
