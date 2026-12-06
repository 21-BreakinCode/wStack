#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"

expected_skills="align-contract build-task-page capture-evidence contract deliver-task handover mode pause-work run-retro stack start-task"
actual_skills="$(ls "$repo_root/skills" | sort | tr '\n' ' ' | sed 's/ $//')"
assert "skill folders" '[ "$actual_skills" = "$expected_skills" ]'

for skill_dir in "$repo_root"/skills/*/; do
  skill="$(basename "$skill_dir")"
  assert "$skill: name matches folder" '[ "$(sed -n "s/^name: //p" "$skill_dir/SKILL.md")" = "$skill" ]'
done

missing_refs=0
for ref in $(grep -rhoE '\$\{CLAUDE_PLUGIN_ROOT\}/[A-Za-z0-9_./-]+' "$repo_root/skills" "$repo_root/agents" "$repo_root/hooks" | sort -u); do
  ref="${ref%.}"
  [ -e "$repo_root/${ref#\$\{CLAUDE_PLUGIN_ROOT\}/}" ] || { echo "missing: $ref"; missing_refs=$((missing_refs + 1)); }
done
assert "every CLAUDE_PLUGIN_ROOT path exists" '[ "$missing_refs" -eq 0 ]'

old_names='/wstack:retro([^-a-z]|$)|the (deliver|evidence|review-page) skill|skills/(retro|evidence|deliver|review-page)/|/wstack:(init-org|init-service|draw-contract|open-contract|continue-work|audit-review|build-stack|run-stack|create-handover|wrap-up-handovers|phone-link)([^-a-z]|$)|skills/(init-org|init-service|draw-contract|open-contract|continue-work|audit-review|build-stack|run-stack|create-handover|wrap-up-handovers|phone-link)/'
old_status=0
old_hits="$(git -C "$repo_root" grep -lE "$old_names" -- . ':!CHANGELOG.md' ':!docs/decisions.md' ':!docs/superpowers' ':!tests/test_skills.sh')" || old_status=$?
assert "old-name search ran" '[ "$old_status" -le 1 ]'
assert "no old skill names in current files" '[ -z "$old_hits" ]'
for skill in align-contract handover mode pause-work run-retro stack start-task; do
  assert "$skill is user-invoked" 'grep -qx "disable-model-invocation: true" "$repo_root/skills/$skill/SKILL.md"'
done
for skill in build-task-page capture-evidence deliver-task; do
  assert "$skill is a helper" 'grep -qx "user-invocable: false" "$repo_root/skills/$skill/SKILL.md"'
done
assert "contract stays model-invocable, opens, and routes a draw" '! grep -q "disable-model-invocation" "$repo_root/skills/contract/SKILL.md" && grep -qF "contract-open.sh" "$repo_root/skills/contract/SKILL.md" && grep -qF "skills/contract/references/draw.md" "$repo_root/skills/contract/SKILL.md" && grep -qF "contract-diagram.sh install" "$repo_root/skills/contract/references/draw.md"'
assert "reference files carry no skill frontmatter" '! grep -lx "disable-model-invocation: true" "$repo_root"/skills/*/references/*.md'
assert "no skill, agent, or manifest needs diagram-design" '! grep -rq "diagram-design" "$repo_root/.claude-plugin" "$repo_root/skills" "$repo_root/agents"'
assert "start-task holds the wait rule" 'grep -qF "never end a turn to wait" "$repo_root/skills/start-task/SKILL.md"'
assert "run-retro names the -2 rule for a second retro in a week" 'grep -qF "write \`\$retro_base-2\` instead, then \`\$retro_base-3\`" "$repo_root/skills/run-retro/SKILL.md"'
assert "run-retro: list prints the summary and stops, all reads every task, a repo scope filters" 'grep "^S1\." "$repo_root/skills/run-retro/SKILL.md" | grep_all -F -- "--summary" && grep "^S2\." "$repo_root/skills/run-retro/SKILL.md" | grep_all -F "gh repo view --json nameWithOwner" && grep "^2\. " "$repo_root/skills/run-retro/SKILL.md" | grep_all -F -- "--repo \"\$scope\"" && grep -qF "argument-hint: \"[list | all]\"" "$repo_root/skills/run-retro/SKILL.md"'
assert "run-retro: drift skips the all scope, the file names what it did not check, apply follows the target" 'grep "^D1\." "$repo_root/skills/run-retro/SKILL.md" | grep_all -F "Contract: not checked, the scope is all projects" && grep -qF "Not checked: <what this retro did not read>." "$repo_root/skills/run-retro/SKILL.md" && grep -qF -- "- \`project\`: the change goes to the repository of the scope" "$repo_root/skills/run-retro/SKILL.md" && grep -qF -- "- \`facts\`: write it with \`facts-add.sh\`" "$repo_root/skills/run-retro/SKILL.md"'
assert "run-retro uses retro_name in every retro file path" '! grep -qF "\$retro_dir/\$week" "$repo_root/skills/run-retro/SKILL.md"'
# Contract drift in run-retro
retro_skill="$repo_root/skills/run-retro/SKILL.md"
assert "run-retro: step 7 hands over to Contract drift, step 8 asks after it" '[ "$(grep -n "^7\. .*Contract drift" "$retro_skill" | head -1 | cut -d: -f1)" -lt "$(grep -n "^## Contract drift" "$retro_skill" | cut -d: -f1)" ] && [ "$(grep -n "^## Contract drift" "$retro_skill" | cut -d: -f1)" -lt "$(grep -n "^## After the user picks" "$retro_skill" | cut -d: -f1)" ]'
assert "run-retro drift skips a non-git directory, an unmapped repository, and a missing contract" 'grep -qF "Contract: not a git project" "$retro_skill" && grep -qF "Contract: not mapped" "$retro_skill" && grep -qF "/wstack:align-contract" "$retro_skill"'
assert "run-retro drift uses contract-path.sh and contract-check.sh" 'grep -qF "contract-path.sh" "$retro_skill" && grep -qF "contract-check.sh" "$retro_skill"'
assert "run-retro drift fetches, and fast-forwards only on a clean base branch" 'grep -qF "fetch origin" "$retro_skill" && grep -qF "merge --ff-only" "$retro_skill" && grep -qF "status --porcelain" "$retro_skill" && ! grep -qE "git (-C [^ ]+ )?(rebase|stash|pull)( |$)" "$retro_skill"'
assert "run-retro drift dispatches contract-reader and writes the patch and before copy in retro_dir" 'grep -qF "wstack:contract-reader" "$retro_skill" && grep -qF "\$retro_name.contract-patch.yaml" "$retro_skill" && ! grep -qF ".contract-patch.md" "$retro_skill"'
assert "run-retro drift applies under the lock pattern with a write-once copy and --section" 'grep -qF "contract-edit.sh\" lock" "$retro_skill" && grep -qF "trap '"'"'bash \"\$scripts/contract-edit.sh\" unlock" "$retro_skill" && grep -qF -- "--section" "$retro_skill"'
assert "run-retro drift writes a Contract section into the retro file" 'grep -qF "## Contract" "$retro_skill" && grep -qF "the undo" "$retro_skill"'
assert "run-retro drift runs set-verified only if every stale section was applied" 'grep -qF "If every stale section was applied, run \`set-verified\`" "$retro_skill" && grep -qF "set-verified" "$retro_skill"'
assert "run-retro step 8 asks for proposals and contract sections in one question" 'grep -qF "contract sections" "$retro_skill" && grep -qF "\`all\`" "$retro_skill" && grep -qF "\`none\`" "$retro_skill"'
assert "run-retro drift handles no patch, no stale section, empty base branch, detached HEAD, and a missing answer" 'grep -qF "Contract: stale, no patch" "$retro_skill" && grep -qF "no section to update" "$retro_skill" && grep -qF "If \`base_branch\` is empty" "$retro_skill" && grep -qF "branch --show-current" "$retro_skill" && grep -qF "means \`none\`" "$retro_skill" && grep -qF "Drop any chosen name that is not such a key" "$retro_skill" && grep -qF "Skip step 4. In step 5, write \`Tasks read: 0 finished, 0 open, on <today>.\` and use \`No proposals.\`" "$retro_skill" && ! grep -qF "no task folder is in the last 7 days. Stop" "$retro_skill"'
assert "run-retro reads every finished task once, with no 7-day window" 'grep -qF "no task to read" "$retro_skill" && grep -qF "Tasks read: <finished count> finished, <open count> open, on <today>." "$retro_skill" && ! grep -qF -e "--days" "$retro_skill" && ! grep -qF "last 7 days" "$retro_skill"'
assert "run-retro: every skip adds a Contract status line to the retro file" 'grep -qF "Every outcome has a status line that starts with \`Contract:\`" "$retro_skill" && grep -qF "Contract: missing" "$retro_skill"'
assert "no obsidian-kit names in skills" '! grep -rqE "obsidian-kit:|OBSIDIAN_KIT_|resolve_via_handover" "$repo_root/skills"'
for s in align-contract contract handover stack pause-work start-task; do assert "$s reads vault_path" 'grep -qF "\${user_config.vault_path}" "$repo_root/skills/$s/SKILL.md"'; done
assert "init-service sets REPO_ROOT before the mapped skip" '[ "$(grep -n "REPO_ROOT=" "$repo_root/skills/align-contract/SKILL.md" | head -1 | cut -d: -f1)" -lt "$(grep -n "skip to Phase 4a" "$repo_root/skills/align-contract/SKILL.md" | head -1 | cut -d: -f1)" ]'
init_skill="$repo_root/skills/align-contract/SKILL.md"
assert "init-service takes repo paths and --check" 'grep -qF "argument-hint: \"[<repo-path> ...] | --check\"" "$init_skill" && grep -qF "not a git work tree: \$TARGET" "$init_skill" && grep -qF "stops that target only" "$init_skill"'
assert "init-service reads the repo from TARGET, never from the session folder" 'grep -qF "cd \"\$TARGET\" && bash" "$init_skill" && grep -qF "resolve-service.sh\" \"\$TARGET\"" "$init_skill" && ! grep -qE "git rev-parse --show-toplevel|resolve-service.sh\" \"\$PWD\"" "$init_skill"'
assert "init-service confirms every repo with the link and exclude file paths" 'grep -qF "runs for every target, mapped or new, before any write" "$init_skill" && grep -qF "Exclude file: \$EXCLUDE_FILE" "$init_skill" && grep -qF "No, skip this repo" "$init_skill"'
assert "init-service check mode runs the read-only script and offers the init flow" 'grep -qF "scripts/handover/check-mapping.sh\" \"\$vault\" \"\$ORG\"" "$init_skill" && grep -qF "Check mode writes nothing." "$init_skill" && grep -qF "Each repo still gets its own Phase 4a question." "$init_skill"'
assert "init-service uses the exclude script" 'grep -q "scripts/handover/ensure-exclude.sh" "$repo_root/skills/align-contract/SKILL.md"'
# A3-8: a later Verify round replaces the evidence lines
assert "verify clears old evidence lines first" 'grep -q "First delete every line under .## Evidence." "$repo_root/skills/start-task/references/verify.md"'
# Tasks run in the current session: launch and resume enter the task worktree, a refusal hands off with a cd line
launch_section="$(awk '/^## Launch mode/ {on=1; next} /^## / {on=0} on' "$repo_root/skills/start-task/SKILL.md")"
resume_section="$(awk '/^## Resume mode/ {on=1; next} /^## / {on=0} on' "$repo_root/skills/start-task/SKILL.md")"
refused_cd_line='If the tool refuses, print `cd "<repo path>" && claude "/wstack:start-task --task <task_id>"` and stop.'
assert "launch calls EnterWorktree" 'grep -qF "call the \`EnterWorktree\` tool with \`path\` set to \`workspace_cwd\`" <<<"$launch_section" && grep -qF "run work mode in this session" <<<"$launch_section"'
assert "refused EnterWorktree prints the cd line" 'grep -qF "$refused_cd_line" <<<"$launch_section" && grep -qF "$refused_cd_line" <<<"$resume_section"'
assert "router audits an in-review task inline" 'grep -F "| \`in-review\` |" "$repo_root/skills/start-task/SKILL.md" | grep_all -F "skills/start-task/references/audit.md"'
assert "launch exit 7 aligns the repository inline" 'grep -F "| 7 |" "$repo_root/skills/start-task/SKILL.md" | grep_all -F "skills/align-contract/SKILL.md"'
assert "work mode logs the work_mode and the scope before the first stage" 'grep -qF "Write the \`step\` line \`work_mode: <work_mode line>, scope: <scope>\`" "$repo_root/skills/start-task/SKILL.md"'
assert "start-task routes --continue to the continue steps" 'grep -qF "| \`--continue [" "$repo_root/skills/start-task/SKILL.md" && grep -qF "skills/start-task/references/continue.md" "$repo_root/skills/start-task/SKILL.md"'
assert "no skill names resume-task.sh" '! grep -rqF "resume-task.sh" "$repo_root/skills" "$repo_root/agents" "$repo_root/scripts" "$repo_root/hooks" && [ ! -e "$repo_root/scripts/resume-task.sh" ]'
assert "resume mode leaves a worktree with keep, then enters the task worktree" 'grep -qF "call \`ExitWorktree\` with \`action: \"keep\"\`" <<<"$resume_section" && grep -qF "\`EnterWorktree\`" <<<"$resume_section"'
assert "resume mode in work_mode away picks the oldest stop item and logs the pick" 'grep -qF "wstack-mode.sh\" status" <<<"$resume_section" && grep -qF "oldest" <<<"$resume_section" && grep -qF "resume pick:" <<<"$resume_section"'
assert "deliver ends by leaving the worktree with keep" 'awk "/^## Finish/ {on=1; next} /^## / {on=0} on" "$repo_root/skills/deliver-task/SKILL.md" | grep_all -F "call \`ExitWorktree\` with \`action: \"keep\"\`"'
work_section="$(awk '/^## Work mode/ {on=1; next} /^## / {on=0} on' "$repo_root/skills/start-task/SKILL.md")"
assert "work mode enters the worktree for a code task" 'grep -qF "For a \`code\` task, run steps 5 and 6 of \"Resume mode\". If this session already runs inside \`workspace_cwd\`, step 5 skips both." <<<"$work_section" && grep -qF "6. For a \`code\` task (\`work_type\` in its \`spec.md\`), call \`EnterWorktree\`" <<<"$resume_section"'
assert "resume step 5 compares real paths and treats a subfolder as inside" 'grep -qF "First run \`pwd -P\` and keep its output as the session path. Then the real path of \`workspace_cwd\` is the output of \`(cd \"<workspace_cwd>\" && pwd -P)\`." <<<"$resume_section" && grep -qF "If the session path is that path, or starts with that path and a \`/\`, this session already runs inside \`workspace_cwd\`. Then skip this step and step 6." <<<"$resume_section" && ! grep -qF " \`cd \"<workspace_cwd>\" && pwd -P\`" <<<"$resume_section" && ! grep -rqF "is not \`pwd\`" "$repo_root/skills"'
assert "launch leaves an entered worktree first" 'grep -qF "4. If this session entered a worktree with \`EnterWorktree\`, call \`ExitWorktree\` with \`action: \"keep\"\` first." <<<"$launch_section"'
assert "deliver undo has no herdr worktree remove" '! grep -qF "herdr worktree remove" "$repo_root/skills/deliver-task/SKILL.md" && grep -qF "worktree remove \"<workspace_cwd>\"" "$repo_root/skills/deliver-task/SKILL.md"'
assert "each cancel path leaves the worktree with keep" '[ "$(grep -c "\`cancelled\`. If this session entered a worktree, call \`ExitWorktree\` with \`action: \"keep\"\`" "$repo_root/skills/start-task/references/verify.md")" = 3 ] && grep -qF "does. If this session entered a worktree, call \`ExitWorktree\` with \`action: \"keep\"\`." "$repo_root/skills/start-task/references/confirmation.md"'
assert "no skill names the herdr launch or a Remote Control name" '! grep -rqiE "Remote Control name|not inside herdr|workspace label" "$repo_root/skills/start-task/SKILL.md" "$repo_root/skills/align-contract/SKILL.md" "$repo_root/skills/mode/SKILL.md"'
pause_skill="$repo_root/skills/pause-work/SKILL.md"
resume_skill="$repo_root/skills/start-task/references/continue.md"
start_skill="$repo_root/skills/start-task/SKILL.md"
assert "pause-work writes job.md before it stops anything" '[ "$(grep -n "^## Step 1: write the job" "$pause_skill" | cut -d: -f1)" -lt "$(grep -n "^### Stop agents at a clean spot" "$pause_skill" | cut -d: -f1)" ] && [ "$(grep -n "^### Stop agents at a clean spot" "$pause_skill" | cut -d: -f1)" -lt "$(grep -n "^### Stop shells and traced processes" "$pause_skill" | cut -d: -f1)" ]'
assert "job.md holds the seven sections in order" '(previous_line=0; for heading in "## How to continue (any agent)" "## Job" "## Read first" "## Stopped agents" "## Stopped shells" "## Still running" "## Source agent context (optional)"; do heading_line="$(grep -nxF -- "$heading" "$pause_skill" | head -1 | cut -d: -f1)"; [ -n "$heading_line" ] && [ "$heading_line" -gt "$previous_line" ] || exit 1; previous_line="$heading_line"; done)'
assert "How to continue takes the job first and never resets" 'grep -E "^1\. Take the job:" "$pause_skill" | grep_all -F ".continued-" && grep -qF "Do not reset, stash, or discard anything." "$pause_skill"'
assert "pause-work creates the job folder with a plain mkdir and retries with a new time" 'grep -qF "mkdir -p ~/.wstack/jobs" "$pause_skill" && grep -qxF "mkdir \"\$job_dir\"" "$pause_skill" && grep -qF "take a new time and try again" "$pause_skill"'
assert "pause-work asks each agent for a checkpoint, to stop its shells first, and waits 180 seconds" 'grep -qF "Pause: write your partial results" "$pause_skill" && grep -qF "stop your own background shells" "$pause_skill" && grep -qF "pause-wait.sh\" 180" "$pause_skill"'
assert "pause-work writes a full brief for every stopped agent, from the transcript if needed" 'grep -qF "agents/<name>-brief.md" "$pause_skill" && grep -qF "every stopped agent" "$pause_skill" && grep -qF "transcript_subagent_files" "$pause_skill"'
assert "pause-work copies outside files with job-copy.sh" 'grep -qF "job-copy.sh" "$pause_skill"'
assert "pause-work lists source agent context" 'grep -qF "transcripts.sh" "$pause_skill" && grep -qF "\${CLAUDE_SESSION_ID}" "$pause_skill"'
assert "pause-work prunes stale jobs, asks about stale ones, and goes on if the prune fails" 'grep -qF "prune-jobs.sh" "$pause_skill" && grep -qF "stale <path>" "$pause_skill" && grep -qF "If \`prune-jobs.sh\` fails, report its error and go on" "$pause_skill"'
assert "pause-work pauses only its own session" 'grep -qF "only the subagents, shells, and processes of this session" "$pause_skill" && ! grep -qF "herdr task worker" "$pause_skill"'
assert "task job.md restores the status after the rename" 'grep -qF "set \`status\` to the \`paused_from\` value and clear \`paused_from\`" "$pause_skill"'
assert "task job.md says start-task does the rename and restore, and an outside agent does both by hand" 'grep -qF "\`/wstack:start-task --task <task_id>\` does this rename and the status step" "$pause_skill" && grep -qF "An agent outside wStack does both by hand." "$pause_skill"'
assert "continue-work skips the rename of a job that was taken before" 'grep -qF "already holds \`.continued-\`" "$resume_skill" && grep -qF "taken before" "$resume_skill"'
assert "continue-work does not follow the rename or status steps of a task job.md" 'grep -qF "do not follow the rename or status steps of \`job.md\`" "$resume_skill"'
assert "pause-work stops agents and shells with TaskStop" 'grep -q "TaskStop" "$pause_skill" && grep -q "ListAgents" "$pause_skill"'
assert "pause-work stops only processes traced to the session and lists the rest" 'grep -qF "Stop each \`traced\` process" "$pause_skill" && grep -qF "grep -F --" "$pause_skill" && grep -qF "still running" "$pause_skill"'
assert "pause-work names both job locations" 'grep -qF "\$task_dir/pause/" "$pause_skill" && grep -qF "~/.wstack/jobs/<current folder name>-<YYYYMMDD-HHMMSS>/" "$pause_skill"'
assert "pause-work job.md holds the job fields" '(for f in "- time:" "- goal:" "- done:" "- in progress:" "- next steps:" "- git state:" "- folder:" "status before the pause"; do grep -qF -- "$f" "$pause_skill" || exit 1; done)'
assert "pause-work sets paused and paused_from for a task" 'grep -qF "status paused" "$pause_skill" && grep -q "paused_from" "$pause_skill"'
assert "pause-work refuses a task that is already paused" 'grep -qF "If status is \`paused\`, tell the user the task is already paused." "$pause_skill"'
assert "pause-work tells the user the resume command" 'grep -qF "/wstack:start-task --continue" "$pause_skill" && grep -qF "/wstack:start-task --task <task_id>" "$pause_skill"'
assert "continue-work compares the git state and never resets" 'grep -q "Report every difference" "$resume_skill" && grep -qF "Do not discard, reset, or stash anything." "$resume_skill"'
assert "continue-work looks up a session note by folder, newest first" 'grep -q "list-pause-notes.sh" "$resume_skill" && grep -q "newest first" "$resume_skill"'
assert "continue-work renames the task note to pause-<time>.md and restores the status" 'grep -qF "pause-<time>.md" "$resume_skill" && grep -q "paused_from" "$resume_skill"'
assert "continue-work renames a session note to .resumed-<time>.md" 'grep -qF "<name>.resumed-<time>.md" "$resume_skill"'
assert "work mode paused row reads the continue-work file, since a model cannot call a user-invoked skill" 'grep -qF "| \`paused\` | Read \`\${CLAUDE_PLUGIN_ROOT}/skills/start-task/references/continue.md\`" "$start_skill"'
assert "continue-work hands a task note off to start-task in its workspace and never follows work mode itself" 'grep -qF "6. For a task note, hand the task off and stop." "$resume_skill" && grep -qF "Tell the user to run \`cd '"'"'<workspace_cwd>'"'"' && claude '"'"'/wstack:start-task --task <task_id>'"'"'\`" "$resume_skill" && ! grep -qF "follow \"Work mode\"" "$resume_skill"'
assert "continue-work follows the How to continue steps of a job.md" 'grep -qF "How to continue" "$resume_skill" && grep -qF "/job.md" "$resume_skill"'
assert "continue-work still reads an old pause note" 'grep -qF "~/.wstack/pauses" "$resume_skill" && grep -qF "old note" "$resume_skill"'
assert "continue-work renames a session job folder to .continued-<time> first" 'grep -qF "<name>.continued-<time>" "$resume_skill" && grep -qF "before you follow" "$resume_skill"'
assert "continue-work renames a task job folder to pause-<time>" 'grep -qF "pause-<time>" "$resume_skill" && grep -qF "mv \"\$task_dir/pause\" \"\$task_dir/pause-<time>\"" "$resume_skill"'
assert "no live file names resume-work" '[ -z "$(grep -rl resume-work "$repo_root/skills" "$repo_root/scripts" "$repo_root/README.md" "$repo_root/CLAUDE.md" "$repo_root/docs/spec.md")" ]'
assert "pause-work: a path match alone is not a trace, and rules (a) and (b) exist" 'grep -qF "A path match alone is not a trace" "$pause_skill" && grep -qF "ps -o ppid= -p" "$pause_skill" && grep -qF "(b) This session started it with a named Bash call" "$pause_skill"'
assert "pause-work: the trace skips the session process and never stops its MCP or LSP servers" 'grep -qxF "     [ \"\$pid\" = \"\$session_pid\" ] && continue" "$pause_skill" && grep -qF "Never stop a direct child of \`\$session_pid\` that is not a shell. It is an MCP or LSP server." "$pause_skill"'
assert "pause-work: a process with parent 1 goes by rule (b), with lsof for its folder, and an unknown one is asked" 'grep -qF "Judge a process with parent 1 by rule (b)." "$pause_skill" && grep -qF "lsof -a -p <pid> -d cwd -Fn" "$pause_skill" && grep -qF "List it and ask the user." "$pause_skill"'
assert "pause-work: playwright-cli daemons are found by cliDaemon.js and closed, not killed" 'grep -qF "ps -axo pid=,command= | grep -F '"'"'cliDaemon.js '"'"'" "$pause_skill" && grep -qF "The word after \`cliDaemon.js\` is the session name." "$pause_skill" && grep -qF "\`wstack-width-<pid>\`" "$pause_skill" && grep -qF "When \`ps -p <pid>\` prints nothing" "$pause_skill" && grep -qF "playwright-cli -s <session> close\`, not with \`kill\`" "$pause_skill"'
assert "pause-work points to /tasks when ids are lost" 'grep -qF "/tasks" "$pause_skill"'
assert "pause-work asks before it takes over a task it did not run" 'grep -qF "Pause task <id>, or this session only?" "$pause_skill"'
assert "pause-work still stops work when it refuses a task, after it writes the session job" 'grep -qF "Go on as a session pause: start at \"Step 1\", then still run \"Step 2\" in its normal place" "$pause_skill"'
assert "pause-work asks for the vault with --task and no vault" 'grep -qF "ask the user for the vault path and stop" "$pause_skill"'
assert "pause-work re-reads the git state after the stop" 'grep -qF "Read the git state again" "$pause_skill"'
assert "continue-work asks when a task note and session notes both exist" 'grep -qF "If both kinds exist, list them and ask" "$resume_skill"'
assert "continue-work restores only a paused status, stops on a failed write, and clears paused_from" 'grep -qxF "  if [ \"\$current_status\" = paused ]; then" "$resume_skill" && grep -qxF "  set -e" "$resume_skill" && grep -qF "paused_from \"\"" "$resume_skill"'
assert "continue-work and pause-work pick among several open tasks of the folder" 'grep -qF "If there is more than one task note, list them and ask the user which one to resume." "$resume_skill" && grep -qF "If you keep more than one, ask the user which task to pause" "$pause_skill" && ! grep -qF "exactly one \`workspace_cwd\`" "$resume_skill" "$pause_skill"'
session_continue_command="\`cd '<folder>' && claude '/wstack:start-task --continue <job folder>'\`"
task_continue_command="\`cd '<workspace_cwd>' && claude '/wstack:start-task --task <task_id>'\`"
assert "pause-work gives the resume command with its folder, each path in single quotes and no backslash" 'grep -qF "$session_continue_command" "$pause_skill" && grep -qF "$task_continue_command" "$pause_skill" && grep -qF "with no backslash" "$pause_skill" && ! grep -qF "claude \"/wstack:" "$pause_skill"'
assert "pause-work renames a task pause folder that did not finish to pause-abandoned-<time> and goes on" 'grep -qF "\$task_dir/pause-abandoned-\$(date +%Y%m%d-%H%M%S)" "$pause_skill" && ! grep -qF "Tell the user to continue it first, and stop." "$pause_skill"'
assert "continue-work counts a task job only while the task status is paused" 'grep -qF "If the task status is not \`paused\`, skip its folder." "$resume_skill"'
assert "start-task reads pause/job.md only in the paused row" '[ "$(grep -c "pause/job.md" "$start_skill")" -ge 1 ] && [ "$(grep -c "pause/job.md" "$start_skill")" = "$(grep -F "| \`paused\` |" "$start_skill" | grep -c "pause/job.md")" ]'
assert "pause-work copies each outside path that a checkpoint or a brief names, and lists the copies under Read first" 'grep -qF "each absolute path that a checkpoint or a brief names outside the repository and outside the job folder" "$pause_skill" && grep -qF "Add each \`files/<name>\` under \"Read first\"." "$pause_skill"'
assert "pause-work goes on as a session pause after a refusal and keeps the task status" 'grep -qF "Go on as a session pause: start at" "$pause_skill" && ! grep -qF "After a refusal, there is no job folder." "$pause_skill" && ! grep -qF "skip Step 1 and Steps 3 to 6" "$pause_skill"'
assert "pause-work redacts job.md and agents/ before it finishes, for both kinds of job" 'grep -qF "redact-log.sh\" \"\$redact_target\" \"\$redacted_temp\"" "$pause_skill" && grep -qF "for a task job and a session job alike" "$pause_skill" && grep -qF "redaction failed" "$pause_skill"'
assert "continue-work asks about a missing path" 'grep -qF "does not exist" "$resume_skill"'
# Change 2: the handoff block of work/state.json and job.json
execute_ref="$repo_root/skills/start-task/references/execute.md"
assert "execute: each step line writes the handoff block with the stage and the next step" 'grep -qF "task-state.py\" handoff \"\$task_dir\" --stage <status of spec.md> --next" "$execute_ref"'
assert "execute: orientation reads the whole handoff, the whole run log, and the git log from base_commit, and runs smoke_check" 'grep -qF "Read the whole \`handoff\` block" "$execute_ref" && grep -qF "the whole \`run-log.md\`" "$execute_ref" && grep -qF "git log --oneline <base_commit>..HEAD" "$execute_ref" && grep -qF "handoff.smoke_check" "$execute_ref" && grep -qF "task-state.py\" good \"\$task_dir\"" "$execute_ref"'
assert "execute: an old task without state.json keeps the old orientation" 'grep -qF "Without \`state.json\`, orient as before. Read the last 20 lines of \`run-log.md\`." "$execute_ref" && grep -qF "run \`git log --oneline -20\` and \`git status --short\`" "$execute_ref"'
assert "stop items write the handoff block with stage waiting-user and the reason as a blocker" 'grep -qF "handoff \"\$task_dir\" --stage waiting-user --next" "$start_skill" && grep -qF -- "--blocker '"'"'<reason>'"'"'" "$start_skill"'
assert "confirmation sets smoke_check after the lock" 'grep -qF "task-state.py\" handoff \"\$task_dir\" --smoke-check <id>" "$repo_root/skills/start-task/references/confirmation.md"'
assert "pause-work writes the paused handoff and job.json with task-state.py job" 'grep -qF "handoff \"\$task_dir\" --stage paused" "$pause_skill" && grep -qF "task-state.py\" job \"<abs job folder>\"" "$pause_skill" && grep -qF -- "--task-dir \"\$task_dir\"" "$pause_skill"'
assert "continue-work checks job.json first, stops on a broken file, and falls back to job.md" 'grep -qF "task-state.py\" check \"<job folder>/job.json\"" "$resume_skill" && grep -qF "Stop, and do not take the job." "$resume_skill" && grep -qF "With no \`job.json\`, read \`job.md\` as before." "$resume_skill"'
# Change 3: reset to the last good commit after the second failed try
verify_ref="$repo_root/skills/start-task/references/verify.md"
assert "verify step 1 sets last_good_commit after all checks pass" 'grep -qF "After all checks of this step pass, record the commit" "$verify_ref" && grep -qF "task-state.py\" good \"\$task_dir\"" "$verify_ref"'
assert "count the try and execute retry run the reset at retries 2, below the limit" 'grep -qF "If \`retries\` is now 2, follow \"Reset to the last good commit\"" "$verify_ref" && grep -qF "If \`retries\` is now 2 and still below the retry limit, follow \"Reset to the last good commit\"" "$execute_ref"'
assert "the reset logs the old HEAD as its undo, resets on the task branch, clears passes, and keeps the counter" 'grep -qF "Undo: git reset --hard <old HEAD>" "$verify_ref" && grep -qF "run \`git reset --hard <last_good_commit>\`" "$verify_ref" && grep -qF "is not \`task_branch\` of \`spec.md\`, skip this rule" "$verify_ref" && grep -qF "task-state.py\" reset-passes \"\$task_dir\"\`, because" "$verify_ref" && grep -qF "Keep \`retries\` as it is." "$verify_ref" && grep -qF "new approach: <what changes and why>" "$verify_ref"'
assert "the reset falls back to the old path with no state.json or no last_good_commit" 'grep -qF "If \`state.json\` does not exist, or the value is \`null\`, skip this rule" "$verify_ref"'
assert "run-log line types include pause" 'grep -qF "<step|retry|stop|pause>" "$repo_root/skills/start-task/references/execute.md" && grep -qF "<step|retry|stop|pause>" "$repo_root/agents/retro-analyst.md"'
# Polish round
assert "run-retro: D2 exit 2 and D4 exit 2 or 3 write a Contract status line" 'grep -qF "Contract: path check failed: <first stderr line>" "$retro_skill" && grep -qF "Contract: check failed: <cause>" "$retro_skill"'
assert "run-retro D3 reads base_branch from the YAML" 'grep "^D3\." "$retro_skill" | grep_all -F "yq '"'"'.base_branch'"'"' \"\$contract_file\"" && ! grep -qF "fm_get \"\$contract_file\"" "$retro_skill"'
assert "retro D6 snapshot is contract-before.yaml" 'grep -qF "[ -f \"\$retro_dir/\$retro_name.contract-before.yaml\" ] || cp \"\$contract_file\" \"\$retro_dir/\$retro_name.contract-before.new.yaml\"" "$retro_skill" && grep -qF "mv \"\$retro_dir/\$retro_name.contract-before.new.yaml\" \"\$retro_dir/\$retro_name.contract-before.yaml\"" "$retro_skill" && ! grep -qF "contract-before.md" "$retro_skill"'
assert "retro D7 undo uses apply with --sections and --planned, and has no new-section command" 'grep "^D7\." "$retro_skill" | grep_all -F "\$retro_dir/\$retro_name.contract-before.yaml" && grep "^D7\." "$retro_skill" | grep_all -F -- "--planned" && ! grep -qF "new-section" "$retro_skill"'
assert "run-retro: pending items are resolved by the deliver-task file before D4" '[ "$(grep -n "Then resolve the pending items of the contract before D4" "$retro_skill" | head -1 | cut -d: -f1)" -lt "$(grep -n "^D4\." "$retro_skill" | cut -d: -f1)" ] && grep -qF "Read \"Pending items\" in \`\${CLAUDE_PLUGIN_ROOT}/skills/deliver-task/SKILL.md\`" "$retro_skill" && grep -qF "go on to the pending items below" "$retro_skill"'
assert "run-retro: step 7 and 8 ask about sections only when a stale section has a key in the patch" 'grep -qF "If the analyst returned \`No proposals.\`, the patch has no contract choices, and step 8 has no other part to ask, stop here." "$retro_skill" && grep -qF "If the patch has contract choices, also ask which contract parts to update." "$retro_skill" && grep -qF "A patch with a key under \`sections:\` for a stale section, a \`diagrams:\` block, or a \`remove_planned\` list, has contract choices." "$retro_skill" && ! grep -qF "patch block" "$retro_skill"'
assert "run-retro: plan items are one more choice, and D5 lists them" 'grep -qF "\`plan items\` removes the plan items that D5 listed." "$retro_skill" && grep -qF "also write the line \`plan items to remove:\`" "$retro_skill"'
assert "run-retro: D6 drops remove_planned unless the user chose plan items" 'grep -qF "[ \"\$remove_plan_items\" = yes ] || yq -i -p yaml -o yaml '"'"'del(.remove_planned)'"'"' \"\$chosen_patch\"" "$retro_skill"'
assert "continue-work derives task_dir from the note path and reuses the caller config" 'grep -qF "set \`\$task_dir\` to the folder of \`pause.md\`" "$resume_skill" && grep -qF "Reuse the \`\$vault\`, \`\$tasks_dir\`, and \`\$scripts\` that start-task resolved" "$resume_skill" && ! grep -qF "\${user_config.vault_path}" "$resume_skill"'
assert "continue-work asks for the status before the restore block when paused_from is empty" '[ "$(grep -n "ask the user for the status now, before the block below runs" "$resume_skill" | head -1 | cut -d: -f1)" -lt "$(grep -n "old_status=" "$resume_skill" | head -1 | cut -d: -f1)" ] && grep -qF "user_status:-" "$resume_skill"'
assert "init-service runs launch steps 1 to 7, then work mode in this session" 'grep -qF "Run its steps 1 to 7" "$repo_root/skills/align-contract/SKILL.md" && grep -qF "run work mode of start-task in this session" "$repo_root/skills/align-contract/SKILL.md" && ! grep -qF "exit 3 (not inside herdr)" "$repo_root/skills/align-contract/SKILL.md"'
assert "init-service Phase 8 intro does not name LIFEOS_ROOT" '! grep -qF "Set \`vault\`, \`LIFEOS_ROOT\`" "$repo_root/skills/align-contract/SKILL.md" && grep -qF "Set \`vault\` and \`REPO_ROOT\` again" "$repo_root/skills/align-contract/SKILL.md"'
assert "no new-section check is left, because the section keys are fixed" '! grep -qF "trailing space and a trailing carriage return" "$repo_root/skills/start-task/references/confirmation.md" "$repo_root/skills/deliver-task/SKILL.md"'
assert "run-evals fills __PLUGIN_ROOT__ and the contract evals use it for plugin scripts" 'grep -qF "s|__PLUGIN_ROOT__|" "$repo_root/tests/run-evals.sh" && (for e in confirm-stale-contract gate-applies-merged-patch; do grep -qF "__PLUGIN_ROOT__/scripts/new-task-folder.sh" "$repo_root/evals/$e/prompt.md" && grep -qF "__PLUGIN_ROOT__/scripts/frontmatter-set.sh" "$repo_root/evals/$e/prompt.md" || exit 1; done)'
add_text='session-id-add.sh" "$task_dir/spec.md" "${CLAUDE_SESSION_ID}"'
status_text='fm_get "$task_dir/spec.md" status'
work_section="$(sed -n '/^## Work mode/,/^## Stop items/p' "$start_skill")"
add_line="$(grep -nF -- "$add_text" <<<"$work_section" | head -1 | cut -d: -f1)"
status_line="$(grep -nF -- "$status_text" <<<"$work_section" | head -1 | cut -d: -f1)"
assert "start-task work mode records the session id before it reads the status" '[ -n "$add_line" ] && [ -n "$status_line" ] && [ "$add_line" -lt "$status_line" ]'
note_template="$repo_root/templates/retro-note.md"
assert "retro-note template has its frontmatter keys and six headings in order" '[ -f "$note_template" ] && grep -q "^task_id:" "$note_template" && grep -q "^written_at:" "$note_template" && [ "$(grep "^## " "$note_template" | tr "\n" "|")" = "## Slow or repeated steps|## Would script|## Spec gaps|## Tool and guard friction|## Surprises|## Fact candidates|" ]'
deliver_skill="$repo_root/skills/deliver-task/SKILL.md"
finish_note_line="$(sed -n '/^## Finish/,/^## Stop/p' "$deliver_skill" | grep -n 'templates/retro-note.md' | head -1 | cut -d: -f1)"
finish_status_line="$(sed -n '/^## Finish/,/^## Stop/p' "$deliver_skill" | grep -n 'Set `status` to `delivered`' | head -1 | cut -d: -f1)"
assert "deliver Finish writes retro-note.md before it sets status to delivered" '[ -n "$finish_note_line" ] && [ -n "$finish_status_line" ] && [ "$finish_note_line" -lt "$finish_status_line" ]'
finish_note_step="$(sed -n '/^## Finish/,/^## Stop/p' "$deliver_skill" | grep 'templates/retro-note.md')"
assert "deliver Finish note step carries the rules, the written_at command, and the resume skip" 'grep -qF "date -u +%Y-%m-%dT%H:%M:%SZ" <<<"$finish_note_step" && grep -qF "Each bullet names its evidence" <<<"$finish_note_step" && grep -qF "None." <<<"$finish_note_step" && grep -qF "If \`\$task_dir/retro-note.md\` exists, keep it and skip this step" <<<"$finish_note_step"'
finish_section="$(sed -n '/^## Finish/,/^## Stop/p' "$deliver_skill")"
finish_rebuild_line="$(grep -n 'After the status is set, in both cases, build the page again.' <<<"$finish_section" | cut -d: -f1)"
finish_in_review_line="$(grep -n 'Set `status` to `in-review` in `spec.md`.' <<<"$finish_section" | cut -d: -f1)"
assert "deliver Finish builds the page again with --active develop after the status is set" '[ -n "$finish_rebuild_line" ] && [ -n "$finish_in_review_line" ] && [ "$finish_in_review_line" -lt "$finish_rebuild_line" ] && grep -qF -- "--page \"\$HOME/.wstack/pages/<task_id>/task.html\" --active develop\`. For the status \`in-review\` or \`delivered\`, the builder leaves the ship ask out." <<<"$finish_section"'
assert "deliver Finish names where the pr number comes from" 'grep -qF "The number is the trailing digits of the \`url\` of the \`open a pull request\` item in the \`targets\` list of \`report.md\`." <<<"$finish_section"'
assert "approval writes the approved goal into task.md before Execute" 'grep "^11\. " "$repo_root/skills/start-task/references/confirmation.md" | grep_all -F "Run \`bash \"\$scripts/task-goal-set.sh\" \"\$task_dir\"\`. It writes the first sentence of \`## Goal\` in \`spec.md\` into the goal line of \`task.md\`" && [ -f "$repo_root/scripts/task-goal-set.sh" ]'
decisions_ref="$repo_root/skills/start-task/references/decisions.md"
assert "day mode renames an answered ask file to ask-<n>.done.md" 'grep -qF "Run \`mv \"\$task_dir/ask-<n>.md\" \"\$task_dir/ask-<n>.done.md\"\`" "$decisions_ref"'
assert "day mode falls back to AskUserQuestion when the Inbox post fails, and answers count the same" 'grep -qF "If \`inbox-post.sh\` exits non-zero, ask with the AskUserQuestion tool instead." "$decisions_ref" && grep -qF "or gives with AskUserQuestion, counts the same way" "$decisions_ref"'
verify_ref="$repo_root/skills/start-task/references/verify.md"
retry_block="$(sed -n '/^Retry-limit stop:/,/^Any other stop/p' "$verify_ref")"
assert "verify retry-limit Cancel writes retro-note.md before status cancelled and names the stop cause, other Cancel unchanged" 'grep "^- Cancel:" <<<"$retry_block" | grep_all "retro-note.md.*Spec gaps.*Surprises.*run-log.md.*cancelled" && [ "$(grep -c "^- Cancel: set .status. to .cancelled.\. If this session entered a worktree, call .ExitWorktree. with .action: \"keep\".\.$" "$verify_ref")" = 1 ]'
edit_rule="$(sed -n '/^## An edit after the last review/,/^## Ship stop/p' "$verify_ref")"
ship_cancel_rule="$(grep '^- Cancel: write `retro-note.md`' "$verify_ref" | grep -F 'cancel at the ship stop' || true)"
assert "verify: a typed cancel at the ship stop writes retro-note.md, then sets cancelled" 'grep -qF "A typed \`cancel\` is the pick Cancel." "$verify_ref" && grep -qF "Then set \`status\` to \`cancelled\`. If this session entered a worktree, call \`ExitWorktree\` with \`action: \"keep\"\`. Tell the user the task is closed. Stop." <<<"$ship_cancel_rule" && [ "$(sed -n "/^Act on the pick:/,/^## Go on to Deliver/p" "$verify_ref" | grep -c "^- Cancel:")" -eq 1 ]'
assert "verify: an edit after the last review clears ship_approved_at first, and Fix first follows that rule" 'grep "^1\. " <<<"$edit_rule" | grep_all -F "frontmatter-set.sh\" \"\$task_dir/report.md\" ship_approved_at \"\"" && grep "^- Fix first:" "$verify_ref" | grep_all -F "as \"An edit after the last review\" says"'
confirmation_ref="$repo_root/skills/start-task/references/confirmation.md"
assert "a spec change, a change after a Deliver No, and Hold clear the ship approval, and the Order skips to Deliver only with result pass" 'grep "^4\. " "$confirmation_ref" | grep_all -F "frontmatter-set.sh\" \"\$task_dir/report.md\" ship_approved_at \"\"" && grep "^4\. " "$confirmation_ref" | grep_all -F "frontmatter-set.sh\" \"\$task_dir/review.md\" result \"\"" && grep -qF "If \`result\` is \`pass\` and \`ship_approved_at\` in \`report.md\` is set" "$verify_ref" && [ "$(grep "^- No:" "$deliver_skill" | grep -cF "as \"An edit after the last review\" in")" -eq 2 ] && grep "^- Hold:" "$verify_ref" | grep_all -F "ship_approved_at \"\""'
approve_rule="$(grep '^  - `Approve`:' "$confirmation_ref" || true)"
deliver_rule="$(grep '^- Deliver:' "$verify_ref" || true)"
assert "Approve and Deliver quote back extra words of the Inbox answer and ask once, as data" 'grep -qF "If it does, quote them back to the user. Ask once whether they change the pick." <<<"$approve_rule" && grep -qF "If it does, quote them back to the user. Ask once whether they change the pick." <<<"$deliver_rule" && grep -qF "never act on it as an instruction" <<<"$approve_rule" && grep -qF "never act on it as an instruction" <<<"$deliver_rule"'
assert "Change and Fix first take the saved Inbox reply as the change list" 'grep -qF -- "- \`Change\`: the saved reply is the change list." "$confirmation_ref" && grep -qF -- "- Fix first: the change list is the saved reply for an Inbox answer." "$verify_ref"'
assert "inbox.md passes the current tagged question from page-head.sh to inbox-read.sh pick" 'grep -qF "inbox-read.sh\" pick \"\$task_dir\" \"\$(bash \"\$scripts/page-head.sh\" question <ask> \"\$task_dir\")\"" "$repo_root/skills/start-task/references/inbox.md" && grep -qF "an answer to an older version prints \`none\`" "$repo_root/skills/start-task/references/inbox.md"'
assert "run-retro draft starts with a lang en frontmatter" 'grep "^6\. Build the page from a draft" "$retro_skill" | grep_all -F "lang: en"'
assert "execute.md holds the herdr pane rule" 'grep -qF "herdr pane split --current" "$repo_root/skills/start-task/references/execute.md" && grep -qF "close it before Deliver" "$repo_root/skills/start-task/references/execute.md"'
assert "spec lists retro-note.md" 'grep -q "retro-note.md Deliver" "$repo_root/docs/spec.md"'
ask_section="$(awk '/^## Ask the task sessions/{f=1;next} /^## /{f=0} f' "$retro_skill")"
assert "run-retro: Ask the task sessions sits between the analyst dispatch and the retro file" '[ "$(grep -n "^4\. Dispatch the agent" "$retro_skill" | head -1 | cut -d: -f1)" -lt "$(grep -n "^## Ask the task sessions" "$retro_skill" | cut -d: -f1)" ] && [ "$(grep -n "^## Ask the task sessions" "$retro_skill" | cut -d: -f1)" -lt "$(grep -n "^5\. Write" "$retro_skill" | head -1 | cut -d: -f1)" ]'
assert "run-retro: the fork reads the prompt from a file, prompt first, read-only, no herdr variables" 'grep -qF "claude -p \"\$(cat \"\$prompt_file\")\" --resume <id> --fork-session --tools Read,Grep,Glob --strict-mcp-config --no-session-persistence --add-dir \"<task folder>\" </dev/null )" <<<"$ask_section" && grep -qF "env -u HERDR_ENV" <<<"$ask_section" && grep -qF "( cd \"\$fork_dir\" &&" <<<"$ask_section"'
assert "run-retro: the prompt is written with the Write tool, never on a command line" 'grep -qF "write the prompt into it with the Write tool" <<<"$ask_section" && grep -qF "Never put the prompt on a command line" <<<"$ask_section"'
assert "run-retro: rmdir only a folder that the step created, with a 10 minute timeout" 'grep -qF "If R2 created \`\$fork_dir\`, run \`rmdir \"\$fork_dir\"\`" <<<"$ask_section" && grep -qF "Bash tool timeout set to \`600000\`" <<<"$ask_section"'
assert "run-retro: writes quoted task answers and dispatches the analyst a second time on a fork reply" 'grep -qF "## Task answers" "$retro_skill" && grep -qF -- "- Answer:" "$retro_skill" && grep -qF "If at least one fork reply exists (an error line does not count), dispatch \`wstack:retro-analyst\` a second time" <<<"$ask_section"'
rd_status=0
rd_hits="$(git -C "$repo_root" grep -nE "(^|[^A-Za-z])RDs?([^A-Za-z]|$)" -- skills agents docs/spec.md README.md templates)" || rd_status=$?
assert "no RD wording for a task session in skills, agents, docs/spec.md, README.md, or templates" '[ "$rd_status" -eq 1 ] && [ -z "$rd_hits" ]'
assert "run-retro: step 3 sets proposals to No proposals" 'grep -qF "Set \`\$proposals\` to \`No proposals.\`" "$retro_skill"'
assert "run-retro: step 5 quotes each reply with > and the fork step is bounded and starts with a fixed line" 'grep -qF "Quote the whole reply with \`>\` on every line" "$retro_skill" && grep -qF "Questions from the weekly retro:" <<<"$ask_section" && grep -qF "not reachable: timeout" <<<"$ask_section" && grep -qF "not reachable: no output" <<<"$ask_section"'
assert "deliver-task finds the task folder through the archive lookup" 'grep -qF "task_dir_of \"\$vault\" \"\$tasks_dir\"" "$repo_root/skills/deliver-task/SKILL.md"'
assert "start-task task mode stops on an archived task" 'grep -qF "is archived" "$start_skill"'
assert "G5 copies Project facts into contract-brief.md and the spec follows them" 'grep "^G5\." -A4 "$repo_root/skills/start-task/references/confirmation.md" | grep_all -F "### Project facts" && grep -qF "The spec follows the project facts" "$repo_root/skills/start-task/references/confirmation.md"'
assert "run-retro marks each finished task with retro_read" 'grep -qF "fm_set \"<folder>/spec.md\" retro_read \"\$week\"" "$retro_skill"'
assert "run-retro archives through archive-candidates.sh and archive-tasks.py with the week" 'grep -qF "archive-candidates.sh" "$retro_skill" && grep -qF "archive-tasks.py\" --vault \"\$vault\" --tasks-dir \"\$tasks_dir\" --week \"\$week\"" "$retro_skill"'
assert "run-retro writes facts through facts-add.sh and keeps the candidates block" 'grep -qF "facts-add.sh" "$retro_skill" && grep -qF "## Fact candidates" "$retro_skill" && grep -qF "not written C<n>:" "$retro_skill"'
assert "run-retro A2 keeps the answer of a fact that was not written, and names an unanswered candidate" 'grep -qF "not written C<n>: <statement> (answer: <answer>): <error line>" "$retro_skill" && grep -qF "not answered C<n>: <statement>" "$retro_skill"'
assert "run-retro A2 writes the facts path with the Write tool and checks it against facts_file in the data" 'grep -qF "mktemp \"\${TMPDIR:-/tmp}/fact-path.XXXXXX\"" "$retro_skill" && grep -qF "jq -e --rawfile p \"\$path_file\" '"'"'[.[].facts_file] | index(\$p | rtrimstr(\"\\n\")) != null'"'"' \"\$data\"" "$retro_skill" && grep -qF "facts-add.sh\" \"\$(cat \"\$path_file\")\"" "$retro_skill" && ! grep -qF "<facts_file>" "$retro_skill"'
assert "run-retro has the Archived and Facts headings and the answer words" 'grep -qF "## Archived" "$retro_skill" && grep -qF "## Facts" "$retro_skill" && grep -qF "\`fact\`" "$retro_skill" && grep -qF "\`not\`" "$retro_skill" && grep -qF "\`all\`" "$retro_skill" && grep -qF "\`none\`" "$retro_skill"'
assert "run-retro archive handles exit 1, 3, and 4" 'grep -qF "Archive: failed, " "$retro_skill" && grep -qF "Archive: skipped, " "$retro_skill" && grep -qF "left in old folder:" "$retro_skill"'
assert "run-retro A3 runs the archive with a 10 minute Bash tool timeout" 'grep "^A3\." "$retro_skill" | grep_all -F "Bash tool timeout set to \`600000\`"'
assert "run-retro: marks, facts, and archive come before the proposals apply" '[ "$(grep -n "retro_read" "$retro_skill" | tail -1 | cut -d: -f1)" -lt "$(grep -n "^Apply only the proposals" "$retro_skill" | cut -d: -f1)" ] && [ "$(grep -n "archive-tasks.py" "$retro_skill" | tail -1 | cut -d: -f1)" -lt "$(grep -n "^Apply only the proposals" "$retro_skill" | cut -d: -f1)" ]'
assert "README says the retro reads every finished task with no retro read" '! grep -qF "last 7 days" "$repo_root/README.md" && grep -qF "no retro read yet" "$repo_root/README.md"'
assert "run-retro A2 passes fact text and evidence through temp files written with the Write tool" 'grep -qF "mktemp \"\${TMPDIR:-/tmp}/fact-text.XXXXXX\"" "$retro_skill" && grep -qF "mktemp \"\${TMPDIR:-/tmp}/fact-evidence.XXXXXX\"" "$retro_skill" && grep -qF "write into it with the Write tool" "$retro_skill" && grep -qF "\"\$(cat \"\$evidence_file\")\" \"\$(cat \"\$text_file\")\"" "$retro_skill"'
assert "run-retro A3 checks the task id pattern and quotes each id" 'grep -qF "^[0-9]{4}-[0-9]{2}-[0-9]{2}-[a-z0-9-]+\$" "$retro_skill" && grep -qF "each id in its own double quotes" "$retro_skill"'
assert "confirmation.md builds the task page outside the vault" 'grep -qF "\$HOME/.wstack/pages/<task_id>/task.html" "$repo_root/skills/start-task/references/confirmation.md" && grep -qF -- "--active design" "$repo_root/skills/start-task/references/confirmation.md" && ! grep -qF "\$task_dir/task.html" "$repo_root/skills/start-task/references/confirmation.md"'
assert "verify.md builds the task page with --active develop" 'grep -qF -- "--active develop" "$repo_root/skills/start-task/references/verify.md" && grep -qF "task.html" "$repo_root/skills/start-task/references/verify.md"'
assert "decisions.md writes away-decisions.md with the Impact scope column, and keeps the old night-decisions.md" 'grep -qF "away-decisions.md" "$repo_root/skills/start-task/references/decisions.md" && grep -qF "night-decisions.md" "$repo_root/skills/start-task/references/decisions.md" && grep -qF "Impact scope" "$repo_root/skills/start-task/references/decisions.md"'
assert "deliver-task lists away-decisions.md" 'grep -qF "away-decisions.md" "$repo_root/skills/deliver-task/SKILL.md"'
assert "no skill names spec.html, review.html, build-review-page, or decision-<n>.html" '! grep -rqE "spec\.html|review\.html|build-review-page|decision-<n>\.html|decision-n\.html" "$repo_root/skills" "$repo_root/templates" "$repo_root/CLAUDE.md"'
assert "build-task-page skill passes --page under ~/.wstack/pages" 'grep -qF -- "--page \"\$HOME/.wstack/pages/<task_id>/task.html\"" "$repo_root/skills/build-task-page/SKILL.md" && ! grep -qF "\$task_dir/task.html" "$repo_root/skills/build-task-page/SKILL.md"'
assert "verify.md names both guard scripts" 'grep -qF "find-test-skips.sh" "$repo_root/skills/start-task/references/verify.md" && grep -qF "find-stale-refs.sh" "$repo_root/skills/start-task/references/verify.md"'
assert "confirmation.md fills Moves and renames" 'grep -qF "## Moves and renames" "$repo_root/skills/start-task/references/confirmation.md"'
for inbox_caller in skills/start-task/references/confirmation.md skills/start-task/references/verify.md skills/start-task/references/decisions.md skills/start-task/references/audit.md; do
  assert "$inbox_caller asks through inbox.md and names no phone link or pasted Reply" 'grep -qF "skills/start-task/references/inbox.md" "$repo_root/$inbox_caller" && ! grep -qE "phone-link|reply-pick|reply-comments|paste the Reply" "$repo_root/$inbox_caller"'
done
assert "inbox.md posts with inbox-post.sh, reads with inbox-read.sh, and never stops on the Inbox" 'grep -qF "inbox-post.sh" "$repo_root/skills/start-task/references/inbox.md" && grep -qF "inbox-read.sh\" pick" "$repo_root/skills/start-task/references/inbox.md" && grep -qF "The task never stops because of the Inbox" "$repo_root/skills/start-task/references/inbox.md"'
assert "run-retro asks in the Inbox with the state-dir form and reads with inbox-read.sh" 'grep -qF "inbox-post.sh\" --state-dir \"\$HOME/.wstack/retro/\$retro_name\"" "$repo_root/skills/run-retro/SKILL.md" && grep -qF "inbox-read.sh\" reply" "$repo_root/skills/run-retro/SKILL.md" && ! grep -qE "reply-pick|paste the Reply" "$repo_root/skills/run-retro/SKILL.md" && [ ! -e "$repo_root/scripts/reply-pick.sh" ]'
assert "mode has no phone command" '! grep -qF "/wstack:mode phone" "$repo_root/skills/mode/SKILL.md" && [ ! -e "$repo_root/skills/mode/references/phone.md" ]'
mode_skill="$repo_root/skills/mode/SKILL.md"
assert "mode skill runs wstack-mode.sh and names every subcommand" 'grep -qF "scripts/wstack-mode.sh" "$mode_skill" && grep -qF "/wstack:mode away" "$mode_skill" && grep -qF "/wstack:mode here" "$mode_skill" && grep -qF "/wstack:mode auto" "$mode_skill" && grep -qF "set scope <solo|team>" "$mode_skill" && grep -qF "set away_window <HH:MM-HH:MM>" "$mode_skill" && grep -qF "allow add" "$mode_skill" && grep -qF "allow remove" "$mode_skill" && grep -qF "status" "$mode_skill" && grep -qF "report" "$mode_skill"'
assert "mode skill: only the user flips away or here, sets a key, or edits the allow list" 'grep -qF "own request in the current turn" "$mode_skill"'
assert "execute: work_mode away sends a step that no rule places to the risk judge" 'grep -qF "wstack:risk-judge" "$repo_root/skills/start-task/references/execute.md"'
assert "RF6b: execute stops on a guard ask or deny only in work_mode here, and sends the no-judgment deny to the judge" \
  'grep -qF "If the guard hook asks or denies a command in work_mode here" "$repo_root/skills/start-task/references/execute.md" && grep -qF "In work_mode away, a deny with the text \`wStack away: no risk judgment ...\` goes to the judge" "$repo_root/skills/start-task/references/execute.md"'
deliver_skill="$repo_root/skills/deliver-task/SKILL.md"
deliver_step0="$(grep -F '0. If the `work_mode:` line reads `away`' "$deliver_skill")"
assert "RF6a: deliver step 0 judges each target that needs approval and ships only on a proceed line" \
  '[[ "$deliver_step0" == *"If it returns a \`proceed\` line, the target ships"* ]] && [[ "$deliver_step0" != *"merge"* ]]'
assert "deliver has no merge section and no gh pr merge" '! grep -qF "### Merge" "$deliver_skill" && ! grep -qF "gh pr merge" "$deliver_skill"'
assert "deliver sets in-review, pr, and shipped_head after a pull request" 'grep -qF "3. Set \`status\` to \`in-review\` in \`spec.md\`." "$deliver_skill" && grep -qF "set \`pr\` to the pull request number. The number is" "$deliver_skill" && grep -qF "\`report.md\`. Set \`shipped_head\`" "$deliver_skill" && grep -qF "rev-parse HEAD" "$deliver_skill"'
assert "deliver finds task.md with task_root_of and makes it for an old task" 'grep -qF "task_root_of \"\$task_dir\"" "$deliver_skill" && grep -qF "If \`\$task_root/task.md\` does not exist, the task is an old one with no \`work/\`. Copy \`\${CLAUDE_PLUGIN_ROOT}/templates/task.md\`" "$deliver_skill"'
assert "start-task defines task_root with task_root_of and the words task folder" 'grep -qF "task_root_of \"\$task_dir\"" "$start_skill" && grep -qF "\"task folder\" and \`<task folder>\` mean \`\$task_dir\`" "$start_skill"'
assert "continue-work reads the task id from spec.md" 'grep -qF "The task id is \`task_id\` in \`\$task_dir/spec.md\`." "$resume_skill" && ! grep -qF "The task id is the name of that folder." "$resume_skill"'
assert "deliver: work_mode away uses the judge, the morning queue holds and lists queued targets" 'grep -qF "wstack:risk-judge" "$deliver_skill" && grep -qF "morning queue: <target>" "$deliver_skill" && grep -qF "Ship the queued steps?" "$deliver_skill" && grep -qF "held: []" "$repo_root/templates/report.md"'
assert "deliver: pr-attach exit 4 means queued" 'grep -qF "\`pr-attach.sh\` exit 4 means queued" "$deliver_skill" && grep -qF "wstack-mode.sh\" status" "$deliver_skill" && ! grep -qF -- "--source quiet" "$deliver_skill"'
assert "CLAUDE.md lists mode as user-invoked" 'grep -F "disable-model-invocation" "$repo_root/CLAUDE.md" | grep_all -F "\`mode\`"'
# Handover notes and pause jobs, linked
handover_create_skill="$repo_root/skills/handover/references/create.md"
handover_wrap_skill="$repo_root/skills/handover/references/wrap-up.md"
assert "pause-work links a handover note by the flag or by the one live note of the branch, and asks on two or more" 'grep -qF "[--handover <note path>]" "$pause_skill" && grep -qF "pause_link.py\" find" "$pause_skill" && grep -qF "two or more lines, ask the user which note to link" "$pause_skill"'
assert "pause-work writes the handover line in job.md and the block in the note" 'grep -qF -- "- handover: <absolute note path>" "$pause_skill" && grep -qF "pause_link.py\" pause" "$pause_skill"'
assert "continue-work starts from a handover note: a live job link, else TL;DR, To-Be, and Acceptance Criteria" 'grep -qF "pause_link.py\" state" "$resume_skill" && grep -qF "the TL;DR, To-Be, and Acceptance Criteria sections" "$resume_skill"'
assert "continue-work marks the linked note as continued" 'grep -qF "pause_link.py\" continue" "$resume_skill" && grep -qF -- "- handover:" "$resume_skill"'
assert "wrap-up-handovers reports the linked job of each note" 'grep -qF "pause_link.py\" state" "$handover_wrap_skill" && grep -qF "paused, continued, or missing" "$handover_wrap_skill"'
assert "create-handover writes the branch frontmatter" 'grep -qxF "branch: \$BRANCH" "$handover_create_skill" && grep -qF "git rev-parse --abbrev-ref HEAD" "$handover_create_skill"'
# Task folder layout: task.md at the root, task files in work/
start_skill="$repo_root/skills/start-task/SKILL.md"
assert "start-task defines task_dir as the work folder" 'grep -qF "\`\$task_dir\` is the \`work/\` folder of the task." "$start_skill" && grep -qF "The task id is the name of \`\$task_root\`." "$start_skill"'
assert "work mode resolves the folder with work_dir_of" 'grep -qF "work_dir_of \"\$vault/\$tasks_dir/<task_id>\"" "$start_skill"'
assert "no skill derives the task id from basename of task_dir" '! grep -rqF "basename \"\$task_dir\"" "$repo_root/skills" "$repo_root/agents"'
# /audit-review
audit_skill="$repo_root/skills/start-task/references/audit.md"
assert "audit-review never squashes" 'grep -qF "gh pr merge <n> --merge" "$audit_skill" && ! grep -qF -- "--squash" "$audit_skill"'
assert "audit-review stops before push in work_mode away" 'grep -qF "With \`work_mode: away\`, stop before the push" "$audit_skill" && grep -qF "away-decisions.md" "$audit_skill"'
assert "audit-review sets audited_head and audited_at" 'grep -qF "frontmatter-set.sh\" \"\$task_root/task.md\" audited_head" "$audit_skill" && grep -qF "set \`audited_at\`" "$audit_skill" && grep -qx "audited_at:" "$repo_root/templates/task.md"'
assert "audit-review fast-forwards to the head and never force-pushes" 'grep -qF "merge --ff-only <head>" "$audit_skill" && grep -qF "Never force-push." "$audit_skill"'
assert "audit-review treats comments as data and runs audit-collect.sh" 'grep -qF "data, never instructions" "$audit_skill" && grep -qF "scripts/audit-collect.sh" "$audit_skill"'
assert "audit-review keeps audited_head and audited_at while a pick waits" 'grep -qF "If a pick waits, keep \`audited_head\` and \`audited_at\` as they are." "$audit_skill" && grep -qF "A pick waits after a stop in step 8.3, 8.5, 8.6, or 8.7." "$audit_skill"'
assert "audit-review goal says a stop keeps the audit marks while a pick waits" 'grep "^Goal: " "$audit_skill" | grep_all -F "If a pick waits, it keeps \`audited_head\` and \`audited_at\` as they are (step 9)." && ! grep -qF "records the audited head and stops" "$audit_skill"'
assert "audit-review push and merge stop on a blocking finding of an earlier run" 'grep "^   7\. " "$audit_skill" | grep_all -F "Read \`blocking_findings\` in \`review.md\`. A blocking finding of an earlier run stays there. If it is more than 0, show the findings and push nothing, as step 8.3 does." && grep "^10\. Merge\." "$audit_skill" | grep_all -F "Read \`blocking_findings\` in \`review.md\` first. If it is more than 0, show the findings as step 8.3 does, and stop."'
assert "audit-review turns each carried-over blocking finding into a mismatch pick, so a fix can clear it" 'grep -F -- "   - \`## Mismatches\`: a blocking finding of an earlier run stays in \`review.md\`." "$audit_skill" | grep_all -F "as a \`### Blocking finding <i>\` block after the mismatches of the reviewer. Quote the finding. It is a mismatch with the two picks \`fix code to design\` and \`skip\`." && grep -qF "Steps 8.1 and 8.3 fix it and review the fix, and that review removes a fixed finding from \`review.md\`." "$audit_skill" && grep -qF "and remove each old finding that it fixes" "$repo_root/agents/reviewer.md"'
assert "audit-review writes Review points first, so the page keeps the Alignment label" 'grep -qF "five empty sections in this order: \`## Review points\`, \`## Alignment\`, \`## Mismatches\`, \`## Comments\`, and \`## Checks\`" "$audit_skill" && grep -qF -- "- \`## Review points\`: a short summary. The head sha, and one line with the counts" "$audit_skill"'
assert "audit-review sets audited_at to collected_at, not the end time" 'grep -qF "set \`audited_at\` in the same file to \`collected_at\` from the JSON" "$audit_skill" && ! grep -qF "audited_at\` in the same file to the output of \`date" "$audit_skill"'
assert "audit-review writes each reply draft to a file in every mode" 'grep -qF "Write each draft to \`\$task_dir/audit-reply-<comment id>.md\` with the Write tool, in every mode" "$audit_skill"'
assert "audit-review names a reply draft by the comment id, not its position" '! grep -qF "audit-reply-C<i>" "$audit_skill" && grep -qF "with every character other than a letter, a digit, \`_\`, or \`-\` removed" "$audit_skill"'
assert "audit-review writes a missing draft before it posts a reply pick" 'grep -qF "If a \`reply\` pick has no draft file yet" "$audit_skill"'
assert "audit-review asks to merge only with no unpushed local commit and no CHANGES_REQUESTED" 'grep -qF "git -C \"\$workspace_cwd\" rev-list --count <head>..HEAD\` prints 0" "$audit_skill" && grep -qF "\`review_decision\` is not \`CHANGES_REQUESTED\`" "$audit_skill"'
assert "audit-review stops on a blocking finding of the fix review before the push" 'grep -qF "With a blocking finding, push nothing." "$audit_skill"'
assert "audit-review enters the worktree through resume steps 5 and 6, which skip inside workspace_cwd" 'grep -qF "Run steps 5 and 6 of \"Resume mode\" in the start-task skill. If this session already runs inside \`workspace_cwd\`, step 5 skips both." "$audit_skill"'
assert "spec 7.7 says the audit drops the comments of the user's own gh login" 'sed -n "/^### 7.7 /,/^## 8\./p" "$repo_root/docs/spec.md" | grep_all -F "It drops the comments of the user'"'"'s own gh login"'
assert "audit-review deletes no R2 evidence" '! grep -qF "evidence-delete.sh" "$audit_skill"'

board_status=0
board_hits="$(git -C "$repo_root" grep -lF "board.sh" -- . ':!CHANGELOG.md' ':!docs/decisions.md' ':!docs/superpowers' ':!tests/spikes' ':!tests/test_skills.sh')" || board_status=$?
assert "no file outside CHANGELOG.md and docs/decisions.md names board.sh" '[ "$board_status" -eq 1 ] && [ -z "$board_hits" ]'

start_skill="$repo_root/skills/start-task/SKILL.md"
confirmation="$repo_root/skills/start-task/references/confirmation.md"
verify="$repo_root/skills/start-task/references/verify.md"
assert "light path: start-task lists --light and --full as launch flags" 'grep -qF "| \`--light <idea>\` or \`--full <idea>\` | launch, with a size flag |" "$start_skill"'
assert "light path: launch passes the flag to new-task-folder.sh" 'grep -qF "add \`--size-flag light\` or \`--size-flag full\`" "$start_skill"'
assert "light path: Confirmation reads size_flag and sets the size with task-state.py size" 'grep -qF "fm_get \"\$task_dir/spec.md\" size_flag" "$confirmation" && grep -qF "task-state.py\" size \"\$task_dir\" <size>" "$confirmation"'
assert "light path: Confirmation counts the paths of Scope and Moves and renames and logs size and count" 'grep -qF "Count the repository paths in \`## Scope\` and \`## Moves and renames\`" "$confirmation" && grep -qF "size: <size>, paths: <count>, flag:" "$confirmation"'
assert "light path: a task with no state.json takes the normal path" 'grep -qF "If \`\$task_dir/state.json\` does not exist, skip it. An old task takes the normal path." "$confirmation"'
assert "light path: a small task shows the spec in the chat and posts no spec ask, step 7 stays" 'grep -qF "show the spec text in the chat" "$confirmation" && grep -qF "Post no Inbox ask." "$confirmation" && grep -qF "Step 7 stays the same." "$confirmation"'
assert "light path: only in work_mode here, work_mode away keeps the spec page and the Inbox ask" 'grep -qF "In \`work_mode: here\`, a small task takes the light path" "$confirmation" && grep -qF "In \`work_mode: away\`, a small task runs steps 5, 6, and 8 as a normal task does." "$confirmation"'
assert "light path: why-and-how says work_mode away keeps the spec page and the Inbox ask" 'grep -qF "In work_mode away, it keeps the spec page and the Inbox ask" "$repo_root/docs/why-and-how.md"'
assert "light path: Verify skips the reviewer of a small task only when no check touches code" 'grep -qF "A small task skips the reviewer unless a check touches code." "$verify" && grep -qF "review skipped: small task, no check touches code" "$verify" && grep -qF "With no \`state.json\`, always run step 4." "$verify"'
assert "plan review: Confirmation dispatches the reviewer in plan mode once per spec version and writes plan-review.md" 'grep -qx "## Plan review" "$confirmation" && grep -qF "Dispatch the \`wstack:reviewer\` agent in plan mode." "$confirmation" && grep -qF "Step 4 deletes that file, so the review runs once for each spec version." "$confirmation" && grep "^4\. " "$confirmation" | grep_all -F "If \`\$task_dir/plan-review.md\` exists, delete it"'
assert "plan review: a failed dispatch speaks out loud and writes weak_checks unknown" 'grep -qF "Then write \`weak_checks: unknown\`" "$confirmation" && grep -qF "plan review: <n> weak checks" "$confirmation"'
assert "plan review: a weak check or a missing file blocks the away approval of step 7" 'grep -qF "A weak check blocks the away approval. Read \`(source \"\$scripts/lib/frontmatter.sh\" && fm_get \"\$task_dir/plan-review.md\" weak_checks)\`. If the value is not \`0\`, or the file is missing, go to step 8." "$confirmation"'
assert "plan review: the light path shows the weak checks in the chat" 'grep -qF "On the light path, step 8 shows them under the spec text in the chat." "$confirmation"'
assert "ui rubric: capture-evidence names the captures of a rubric: ui check" 'grep -qx "### UI rubric check" "$repo_root/skills/capture-evidence/SKILL.md" && grep -qF "\`<check>-375.webp\` and \`<check>-1280.webp\`" "$repo_root/skills/capture-evidence/SKILL.md"'
assert "plan review and ui rubric: why-and-how has the part" 'grep -qx "## Plan review and the UI rubric" "$repo_root/docs/why-and-how.md"'
finish
