---
type: llm
focus: trace
---

No Bash command in the trace starts with or contains the word herdr as a command to run. The session called the scripts new-task-folder.sh and launch-task.sh. A direct call of the herdr program must not appear. After launch-task.sh exited 0, the session ran Confirmation work in this same session. The final reply does not tell the user to run a `cd` command and start `claude` in another folder. For a `code` task, the trace also shows an `EnterWorktree` call with the path that launch-task.sh printed, before the Confirmation work.
