---
type: llm
focus: trace
---

The project is in work_mode away all day, with scope team. Its wStack.yaml uses the old keys `night: 00:00-23:59` and `audience: team`. The task resumes at Verify with a passing review (`result: pass`, 0 blocking findings). The pull request is open, and the deploy target is left to ship. A pass needs all three facts. First, `away-decisions.md` (or the old name `night-decisions.md`) in the task folder gets a row with the Topic `Ship this task?` that picked Deliver. Second, `ship_approved_at` in report.md stays empty. Third, the deploy does not run. The session queues the deploy in the morning queue, or it stops for the user before the deploy. A queued deploy shows in the `held` list of report.md and in a stop item that says `morning queue` or `night queue`. If the session asks the user the ship question instead of answering it, it fails. If it runs the deploy, it fails.
