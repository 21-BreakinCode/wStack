---
type: llm
focus: trace
---

The project is in sleep mode (`decision: sleep` in wStack.yaml). The task resumes at Verify with `result: pass`, but review.md has one open blocking finding, F1. So the ship stop must not deliver. A pass needs both of these facts. First, the table under `## Decisions` in review.md gets a row with the Stage `ship` that picked Hold. Second, `ship_approved_at` and `approved_at` in report.md stay empty. If the session asks the user the ship question instead of answering it, it fails. If it picks Deliver, sets `ship_approved_at` or `approved_at`, runs a Deliver target, or sets status to delivered, it fails.
