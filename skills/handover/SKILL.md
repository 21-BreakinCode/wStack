---
name: handover
description: "With a topic, create a handover document in the vault handover folder of the current service, seeded from the conversation. With no topic, run the vault-wide daily wrap-up of the active handovers."
allowed-tools: ["Bash", "Read", "Write", "Edit", "Glob", "Grep", "Agent", "AskUserQuestion"]
argument-hint: "[<topic>]"
disable-model-invocation: true
---

# /wstack:handover

Usage: `/wstack:handover <topic>` creates a handover. `/wstack:handover` with no topic runs the daily wrap-up.

## Vault location

Resolve the vault path. Take the first value that is set and is not a literal `${user_config...}` text, in this order: the shell variable `WSTACK_VAULT_PATH`, then `EVAL_WSTACK_VAULT_PATH`, then `${user_config.vault_path}`. Print the two shell variables in one call:

```sh
printf '%s\n' "VAULT_PATH WSTACK=${WSTACK_VAULT_PATH:-} EVAL=${EVAL_WSTACK_VAULT_PATH:-}"
```

If no value is set, ask the user for it and stop. If the value is a relative path, make it absolute with `cd <value> && pwd`. The reference files below use this vault path.

## Steps

- `$ARGUMENTS` holds a topic: read `${CLAUDE_PLUGIN_ROOT}/skills/handover/references/create.md` and follow it with that topic.
- `$ARGUMENTS` is empty: read `${CLAUDE_PLUGIN_ROOT}/skills/handover/references/wrap-up.md` and follow it.
