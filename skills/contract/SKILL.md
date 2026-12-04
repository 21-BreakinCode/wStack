---
name: contract
description: Open a service contract page or its vault note, or draw one of its diagrams (flow, sequence, state lifecycle, architecture). Use when the user asks to open, show, view, draw, redraw, or visualize a service contract. With no service name, it uses the contract of the current repository.
---

# contract

Usage: `/wstack:contract [<service>] [--note]` opens a contract. `/wstack:contract [<service>] draw [<what to draw>]` draws a deep dive.

This skill only reads, except for a draw that the user asks for. To set up or align a contract, the user runs `/wstack:align-contract`.

## Config

Resolve the vault path in this order. Take the first one that is set and is not a literal `${user_config...}` text: the shell variable `WSTACK_VAULT_PATH`, then `EVAL_WSTACK_VAULT_PATH`, then `${user_config.vault_path}`. Read the shell variables with `echo "${WSTACK_VAULT_PATH:-}" "${EVAL_WSTACK_VAULT_PATH:-}"`. If no vault path is set, ask the user for it and stop. If the vault path is relative, make it absolute with `cd <value> && pwd`.

## Open

1. Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/contract-open.sh" --vault "<vault>" [--note] [<service>]` from the current folder. If the user gave `<service>` or `--note`, pass it. The script finds the contract. If the page or the note is missing or older than `<service>.contract.yaml`, the script renders it again. Then it opens it. The HTML page opens in the browser. The note opens in Obsidian.
2. Exit 0: tell the user the link that `bash "${CLAUDE_PLUGIN_ROOT}/scripts/page-url.sh" "<printed path>"` prints.
3. Exit 1: no contract matched. The script printed the rendered contracts on stderr. Show that list to the user and ask which one to open. If the list is empty, tell the user to run `/wstack:align-contract` in the repository.
4. Exit 2: print the stderr text and stop.

## Draw

When the user asks to draw, redraw, or visualize, read `${CLAUDE_PLUGIN_ROOT}/skills/contract/references/draw.md` and follow it. Use the vault path from Config for its step 1. The user's request to draw is the approval to write that deep dive.
