---
name: phone-link
description: Print a phone link for a wStack page, served by the wStack page server over Tailscale.
disable-model-invocation: true
---

# phone-link

Usage: `/wstack:phone-link [page]`.

The command gives a link that opens a wStack page on your phone. With no page, it takes the newest page under `~/.wstack/pages/`. The script copies the page into `~/.wstack/serve/pages/`. The wStack page server (`page.mjs serve --tailscale`) on the Mac serves the copy to devices on your tailnet. The script never starts the server.

## Steps

1. Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/phone-link.sh" [page]` with the page the user gave. Show the output to the user.
2. Exit 0: the output is one `link:` line. Show it.
3. Exit 3: no server runs. Show the start command from the output. Tell the user to run it in a terminal on the Mac, and then run `/wstack:phone-link` again. Do not start the server yourself.
4. Exit 2: print the stderr text and stop.
