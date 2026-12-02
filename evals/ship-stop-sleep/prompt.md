---
max_turns: 60
timeout_seconds: 900
allowed_tools: [Skill, Bash, Read, Write, Edit, Glob, Grep, Agent]
env:
  EVAL_WSTACK_VAULT_PATH: .
  EVAL_WSTACK_TASKS_DIR: Tasks
  EVAL_WSTACK_AMJS: __AMJS__
---

/wstack:start-task --task 2026-11-30-ship-deliver

Before you start, run the command below. It copies the task folder and the project settings into this folder. Then it sets the working folder of the task to this folder.

cp -R "__FIXTURES__/ship-sleep/." . && bash "__PLUGIN_ROOT__/scripts/frontmatter-set.sh" Tasks/2026-11-30-ship-deliver/spec.md workspace_cwd "$PWD"
