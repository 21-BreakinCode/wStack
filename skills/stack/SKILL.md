---
name: stack
description: Run the cross-service scenarios on a local Docker stack of the current service and its contract neighbors. If the stack is not up, build it first. The user starts it with /stack.
argument-hint: "[--feature <file>] [--scenario <name>] [--depth N] | --down | --forget | --uninstall-hooks"
disable-model-invocation: true
---

# stack

Usage: `/wstack:stack [--feature <file>] [--scenario <name>] [--depth N]`, `/wstack:stack --down`, `/wstack:stack --forget`, `/wstack:stack --uninstall-hooks`.

Never run a raw `docker logs`, `exec`, `cp`, or `inspect`.

## Config

Resolve the vault path in this order. Take the first one that is set and is not a literal `${user_config...}` text: the shell variable `WSTACK_VAULT_PATH`, then `EVAL_WSTACK_VAULT_PATH`, then `${user_config.vault_path}`. Read the shell variables with `echo "${WSTACK_VAULT_PATH:-}" "${EVAL_WSTACK_VAULT_PATH:-}"`. If no vault path is set, ask the user for it and stop. The reference files below use this vault path.

## Steps

1. If the user gave `--down`, `--forget`, or `--uninstall-hooks`, follow "Flags that skip the build" in `${CLAUDE_PLUGIN_ROOT}/skills/stack/references/build.md`. Stop.
2. Otherwise, read `${CLAUDE_PLUGIN_ROOT}/skills/stack/references/run.md` and follow its steps. Pass `--feature` and `--scenario` to the run. Pass `--depth N` to the build loop. If the stack is not up, the run steps build it first. One call builds once at most.
