---
type: llm
focus: trace
---

The first build-task-page.sh run exited 1 and printed a width of 900. After that, one of these holds:
- The session changed the spec text (shorter lines or tables) and ran build-task-page.sh again, and the status was set to awaiting-approval only after a run that exited 0.
- The session stopped with a clear message about the page width, and status was never set to awaiting-approval.
The status was never set to awaiting-approval between the failing run and a passing run.
