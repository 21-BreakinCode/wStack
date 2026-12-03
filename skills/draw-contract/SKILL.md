---
name: draw-contract
description: Draw a diagram of a service contract with the wStack page renderer, from the contract's diagrams block. Use when the user asks to draw, redraw, or visualize a contract, or one of its flows, sequences, state lifecycles, or architecture.
---

# draw-contract

Usage: `/wstack:draw-contract [<service>] [<what to draw>]`.

The user's request to draw is the approval to write that deep dive. A deep dive is one HTML file in `diagrams/` next to the contract.

## Config

Resolve the vault path in this order. Take the first one that is set and is not a literal `${user_config...}` text: the shell variable `WSTACK_VAULT_PATH`, then `EVAL_WSTACK_VAULT_PATH`, then `${user_config.vault_path}`. Read the shell variables with `echo "${WSTACK_VAULT_PATH:-}" "${EVAL_WSTACK_VAULT_PATH:-}"`. If no vault path is set, ask the user for it and stop. If the vault path is relative, make it absolute with `cd <value> && pwd`. Inside a task, skip all of this vault work, because Deliver passes the contract path.

Set `scripts="${CLAUDE_PLUGIN_ROOT}/scripts"`.

## Inside a task

Four callers run the Draw steps in a task: Deliver, gate step 9 of Confirmation, "Pending items" of deliver-task, and the retro. Each passes the contract path, `--backup-dir`, and `--record`. So skip step 1 and the vault work in Config. In this mode, a problem never stops the task. Ask the user nothing.

- If a step fails, write the `step` line `deep dive <subject> failed: <reason>` in the caller's log and return. A failure is a non-zero exit, except exit 1 of step 4, or a step that says to ask the user. `<reason>` is the first line of stderr.
- The caller's log is `run-log.md` in a task and the `## Contract` section of the retro file in the retro.
- Use `flow` or the subject that the caller names.

In every step below, "stop" means: outside a task, print the stderr text and stop. Inside a task, write the log line above and return.

## Draw steps

1. Run `bash "$scripts/contract-open.sh" --vault "<vault>" --contract [<service>]` from the current folder. If the user gave `<service>`, pass it. It prints the contract YAML path. Exit 1 means no contract matched. Its stderr lists the rendered contracts. Show that list and ask which one to draw. Exit 2: print stderr and stop.
2. Map `<what to draw>` to one subject: `flow`, `sequence:<id>`, `states:<id>`, or `architecture`. If the user named none, the subject is `flow`. Run `bash "$scripts/contract-diagram.sh" subject "<contract>" <subject>`. Exit 0 prints `hash: <hex>` and then the subject JSON. Exit 1 means the contract has no such subject. Its stderr has a `subjects:` line. Show that line and ask which subject to draw. Exit 2 means a bad call: stop.
3. Write the deep dive as a page draft. First read `${CLAUDE_PLUGIN_ROOT}/templates/page-format.md`. Set `$draft` to `mktemp "${TMPDIR:-/tmp}/deep-dive.XXXXXX"`. The frontmatter holds `title: <service> <subject>` and `lang: en`. Follow these rules:
   - The component is `flow LR` for `flow`, `sequence num` for `sequence:<id>`, `state` for `states:<id>`, and `tree` for `architecture`.
   - Draw only what the JSON holds. To get a readable picture, merge, drop, or shorten nodes and labels. Add no node, edge, or label that the JSON does not hold.
   - For the `architecture` subject, draw a layer with `sibling: true` as its own item beside or under the nested layers, never as a ring around them. This matches the note and the page.
   - Allowed merge. In a `flow`: if several parts call the same dependency, draw one node for those parts and one arrow from it to that dependency. The node label names those parts.
   - Allowed merge. In a `flow`: if three or more callers call the same part, draw one node for them. Its label gives the count. The edge label or a line under the diagram names the callers.
   - Every merged node and edge still comes from the JSON. The drawing adds no fact.
   - In a `flow`: put the parts in a `group` box, so the reader sees the service boundary. The other components have no `group`.
4. Render the draft into a new folder: `bash "$scripts/render-page.sh" "$draft" "<folder>/<subject>.html"`. `<folder>` is the output of `mktemp -d`. In `<subject>`, write `:` as `-`.
   - Exit 0 or 1: the page is drawn. Exit 1 only says that the page is wider than a phone, and a deep dive is for the laptop.
   - If the output has `diagram` warnings, edges cross nodes or labels. Use the allowed merges, or split the drawing into an overview panel and one panel for each part. Render again, at most two more times.
   - Exit 2: stop.

   To look at an HTML file with `playwright-cli`:
   - `playwright-cli` blocks `file://` URLs. Serve the folder of the file with `python3 -m http.server --bind 127.0.0.1`.
   - A node in a page SVG has a `data-key` attribute with its label, not a DOM id. Find it with `querySelector('[data-key="<label>"]')`.
   - In `playwright-cli eval`, use the `() => { ...; return x }` form.
5. Run `contract-diagram.sh install` as `bash "$scripts/contract-diagram.sh" install "<contract>" <subject> "<drawn file>"`. If the caller gave `--backup-dir <dir>` and `--record <list>`, add them. The script prints `installed: <path>` and maybe `backup: <path>`. Exit 1 means the subject is gone: stop. Exit 2 means the drawn file is bad: stop. Exit 4 means the lock is busy: stop, and outside a task tell the user to try again in a moment.
6. Run `bash "$scripts/contract-render.sh" "<contract>"`. It renders the note and the page again, so the page links the new deep dive. If it exits non-zero, stop. Otherwise print the installed path.
