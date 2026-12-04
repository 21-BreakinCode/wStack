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
