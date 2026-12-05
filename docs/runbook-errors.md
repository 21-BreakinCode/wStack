# Runbook: report a wStack error as an issue

wStack never swallows an error (see the top rule in `CLAUDE.md`). This runbook turns each error into a GitHub issue, so the owner can pick it up later.

## Where errors show

- The band shows `errors: <n>` in red. The count is the number of lines in `~/.wstack/errors.log`. A hook that must not block the session writes there.
- A script that stops a task prints its error in the reply, and the task writes it in `run-log.md` as a `stop` line.
- `wstack-mode.sh status` prints the same `errors:` line.

## Report one

Claude or the user runs these steps. Each step that posts or deletes needs the user's yes.

1. Draft the issue: `bash "<plugin root>/scripts/error-issue-draft.sh" > /tmp/wstack-issue.md`. Its first line is `title: <title>`. For a `run-log.md` stop, copy the stop line into the `## Error log` block of the draft by hand.
2. Fill `## What failed` with one sentence: what you did, and what went wrong.
3. Scrub the draft. The repository 21-BreakinCode/wStack is public. Remove every company name, service name, ticket key, private repository path, email address, and token. Replace each with a neutral word such as `<service>` or `<repo>`. Then search the draft for each of these names once more.
4. Show the scrubbed draft to the user, and ask the user to approve the post. Without a yes, stop here and keep the draft.
5. Post it: `gh issue create --repo 21-BreakinCode/wStack --label bug --title "<title>" --body-file <draft without the title line>`. The command prints the issue link. Give the link to the user.
6. Clear the reported lines: move them to `~/.wstack/errors.reported.log` with the issue link, so the band count goes back to 0. Ask the user first, because it changes what the band shows.

## When the owner picks it up

1. Reproduce the error with a test that fails first, as in every wStack fix.
2. Fix the cause, not the symptom. A fix that skips the problem in silence breaks the top rule.
3. Close the issue from the commit with `fixes #<number>`.
