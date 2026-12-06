# Roadmap

Open items that no task owns yet.

## Run the plugin cases on this Mac

`tests/run-evals.sh` cannot run a case that grants Bash. The `claude plugin eval` sandbox refuses to start, because `~/.ssh` holds symbolic links. The sandbox accepts a link only at the root of `~/.ssh`. The files inside it must be plain.

Today the dotfiles link `~/.ssh/config` to the dotfiles copy, and two key names link to the default key. So the release checks of 0.15.0 and 0.22.0 ran without the plugin cases.

A fix keeps the same behavior with plain files:
- `~/.ssh/config` holds one `Include` line that names the dotfiles copy. The dotfiles bootstrap writes that file in place of the link.
- Each key alias is a hard link, or the config names the default key directly.

Do not point `HOME` at a temp folder to pass the check. That hides the check, and it does not prove that a case cannot read the real keys.

## Make the skills smaller

The skill text is 248 KB. A code task loads about 116 KB of it. Set a size budget, and rewrite the skills to fit it. `docs/decisions.md` (D-CMD) has the numbers.

## Watch MCP posts in work_mode away

The guard watches Bash commands only. A post through an MCP tool, such as a chat or ticket message, reaches the team and the morning queue does not hold it. A hook for MCP tool calls would place each post tool in the queue rules. Failure it stops: a message in work_mode away that others see.

## Remote rewrites in a scope solo repository

The push grant in a scope solo repository needs a named remote of that repository. A command can still point that name at another repository. One example is `git -c remote.origin.pushurl=<path> push origin main`, and `git remote set-url` in an earlier call is another. A fix: the guard drops the grant for any `-c remote.*` or `GIT_CONFIG_*` setting and ask for `git remote set-url`. Failure it stops: a push that reaches another repository with no ask.

## Risk map in the service contract

Today wStack judges the undo cost of a command, not of the files that it changes. A `risk` section in the service contract will name the paths that are hard to undo, each with a level, a reason, and an undo path. wStack proposes entries, and the user approves them in the contract gate. Confirmation then rates the task from the files that the spec plans to change. In work_mode away, wStack approves the spec only for a low rating.
