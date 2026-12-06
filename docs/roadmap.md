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

## Watch MCP posts at night

The guard watches Bash commands only. A post through an MCP tool, such as a chat or ticket message, reaches the team and the night queue does not hold it. A hook for MCP tool calls would place each post tool in the queue rules. Failure it stops: a night message that others see.

## Remote rewrites in a me repository

The push grant in a me repository needs a named remote of that repository. A command can still point that name at another repository. One example is `git -c remote.origin.pushurl=<path> push origin main`, and `git remote set-url` in an earlier call is another. A fix: the guard drops the grant for any `-c remote.*` or `GIT_CONFIG_*` setting and ask for `git remote set-url`. Failure it stops: a push that reaches another repository with no ask.

## Risk map in the service contract

Today wStack judges the undo cost of a command, not of the files that it changes. A `risk` section in the service contract will name the paths that are hard to undo, each with a level, a reason, and an undo path. wStack proposes entries, and the user approves them in the contract gate. Confirmation then rates the task from the files that the spec plans to change. At night, wStack approves the spec only for a low rating.

## Gaps from the long-running harness research

`docs/why-and-how.md` maps the parts that exist. These gaps have no part yet. They are ranked by the failure they stop and the cost to build. Test each one on real tasks before it becomes a rule.

1. Light path by task size. Each task runs the full flow: the spec page, the reviewer, the Inbox asks, and the page build. A task of a few minutes pays for all of it. The research says that harness weight follows task length. A light path keeps the spec and the evidence lines and drops the page build and the upload for a small task. Failure it stops: harness cost on a task inside the model's solo boundary.
2. Revert to a known good commit. On a failed try, Execute patches the work again. After the second failed try, reset the task branch to the last commit that passed the checks, and try a new approach. Failure it stops: patch loops.
3. A check list that the gate can match by name. Since 0.26.2, the gate fails when the plan has more checks than evidence lines, but it does not match each line to its check. A list of checks with ids, kept as JSON in the front matter, lets the gate name the check that has no evidence line. Failure it stops: early victory with a missing check that another line hides.
4. Reviewer calibration. The reviewer prompt has no examples of real findings. Collect the findings that a later review or the user caught after a pass, and add a few as examples. Failure it stops: a lenient reviewer.
5. Stress test one part at a time. Give `/run-retro` a way to turn off one part for a few tasks and compare the retries and the findings. "Bets to test again" in `docs/why-and-how.md` lists the parts. Failure it stops: a part that stays after the model outgrew it.
