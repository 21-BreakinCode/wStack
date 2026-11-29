# Handover notes and pause jobs, linked

Status: decided by Claude on the user's delegation, 2026-11-29. The user asked to combine the handover skills with pause and continue jobs. One idea was an agent version and a human quick-peek version of one artifact. The user was away and asked Claude to decide by their habits and release it.

## Intent

A handover note and a pause job both let a fresh context pick up work. Today they do not know about each other. A person reads the handover note in the vault, and an agent reads the job folder. The user wants one flow: pause once, and both readers get their version.

## Today

- A handover note (`/wstack:create-handover`) is a durable vault note in the service's handover folder: the TL;DR, Context, As-Is, To-Be, Acceptance Criteria, and Implementation Note sections. State lives in tags. `/wstack:wrap-up-handovers` archives, updates, or suspends notes.
- A pause job (`/wstack:pause-work`) is a folder `~/.wstack/jobs/<folder>-<time>/` with `job.md`, agent checkpoints, and copied files. It is session-only by the user's earlier choice, and `prune-jobs.sh` removes old jobs. `/wstack:continue-work` takes a job and renames it `.continued-<time>`.

## Goals

- One pause gives two views of the same state: the job folder for agents, and a short block in the handover note for a person.
- `/wstack:continue-work` starts from a handover note too.
- A job that a handover note links stays until that note is archived.
- `/wstack:wrap-up-handovers` shows the state of each linked job.

## Non-goals

- No merge of the two skills into one. A handover is a work item for another person. A job is a machine snapshot.
- No vault write on a pause that has no handover note. Session-only jobs stay session-only.
- No change to the handover file name, its tag rules, or the archive flow.

## Anti-goals

- A pause that writes into a handover note the user did not pick.
- A pruned job that a live handover note still links.
- Two sources of truth for the next step. The job holds the full state, and the note holds a short copy with a link.

## Approaches

1. Link the two (chosen). The job stays the agent version. The handover note gets a short generated block, the human view, with a link to the job. Small change, and it keeps the user's session-only choice.
2. Pause always writes a vault note. One artifact, but every pause becomes durable vault content, which reverses the session-only choice. Dropped.
3. Retire create-handover into pause-work. A handover is often written for another person before any pause, so the two jobs differ. Dropped.

## Design

1. `pause-work [--handover <note path>]`. The pause links a note in two cases. The first case is the flag. The second case is exactly one live handover note of the current service whose `branch:` frontmatter value equals the current branch. With two or more matches, the pause asks the user which one. With none, nothing changes.
2. The link has two halves:
   - `job.md` gets a line `handover: <absolute note path>` in "## Job".
   - The note gets a generated block between `<!-- wstack:pause -->` and `<!-- /wstack:pause -->`, under a `## Where it stands` heading at the end of the note: time, status in one line, the next step, and `job: <absolute job folder path>`. A later pause replaces the block. Text outside the markers never changes. The note keeps its tags.
3. `continue-work <handover note path>`. If the note holds a job link whose folder exists, continue that job as today. If the link is missing or the folder is gone, show three sections of the note as the job: the TL;DR, the To-Be, and the Acceptance Criteria. Then go on from there.
4. `continue-work` with a job that links a note replaces the note's block with "continued at <time> by <agent>".
5. `prune-jobs.sh` keeps a job whose `job.md` links a note that exists and is not archived (no archive tag, not under the archive folder).
6. `wrap-up-handovers` Phase 2 reads the block of each note and reports the linked job: paused, continued, or missing. Archiving a note does not delete the job. The next prune removes it, because the note is then archived.

## Left to the builder

- Where the block-writing code lives: a script in `scripts/handover/` beside the existing archive code is the expected home.
- How to read "archived" for a note: reuse the archive tag and folder rules that `wrap-up-handovers` already uses.
- The note frontmatter field for the branch. If create-handover writes `branch:`, use it. If not, add it to create-handover's frontmatter.
