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

## Risk map in the service contract

Today wStack judges the undo cost of a command, not of the files that it changes. A `risk` section in the service contract will name the paths that are hard to undo, each with a level, a reason, and an undo path. wStack proposes entries, and the user approves them in the contract gate. Confirmation then rates the task from the files that the spec plans to change. With `decision: sleep`, wStack approves the spec only for a low rating.

## Page answers without a paste

Today the user presses Reply on the task page and pastes the text into the chat. The plannotator plugin (MIT) sends the answer back to the session as a new prompt with `$.prompt.submit` from its mod. wStack has a mod (`hooks/register.tsx`) and a page server (`scripts/lib/serve_link.py`), so it can do the same. Then the paste step and most of the stale-reply checks go away.

## Gaps from the long-running harness research

`docs/why-and-how.md` maps the parts that exist. These gaps have no part yet. They are ranked by the failure they stop and the cost to build. Test each one on real tasks before it becomes a rule.

1. Light path by task size. Each task runs the full flow: the spec page, the reviewer, the evidence upload, and the page build. A task of a few minutes pays for all of it. The research says that harness weight follows task length. A light path keeps the spec and the evidence lines and drops the page build and the upload for a small task. Failure it stops: harness cost on a task inside the model's solo boundary.
2. Revert to a known good commit. On a failed try, Execute patches the work again. After the second failed try, reset the task branch to the last commit that passed the checks, and try a new approach. Failure it stops: patch loops.
3. A check list that the gate can match. The verification plan is Markdown, and the gate counts evidence lines but does not match them to the checks. A list of checks with ids, kept as JSON in the front matter, lets the gate fail when a check has no evidence line. The plan lock of 0.25.1 already stops an edit of the plan. Failure it stops: early victory with a missing check.
4. Reviewer calibration. The reviewer prompt has no examples of real findings. Collect the findings that a later review or the user caught after a pass, and add a few as examples. Failure it stops: a lenient reviewer.
5. Stress test one part at a time. Give `/run-retro` a way to turn off one part for a few tasks and compare the retries and the findings. "Bets to test again" in `docs/why-and-how.md` lists the parts. Failure it stops: a part that stays after the model outgrew it.
