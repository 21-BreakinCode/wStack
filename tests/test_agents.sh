#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
for agent_file in "$repo_root"/agents/*.md; do
  agent="$(basename "$agent_file" .md)"
  assert "$agent: name matches file" '[ "$(sed -n "s/^name: //p" "$agent_file")" = "$agent" ]'
  assert "$agent: model sonnet" 'grep -qx "model: sonnet" "$agent_file"'
done
reader="$repo_root/agents/contract-reader.md"
assert "reader names the check" 'grep -q "scripts/contract-check.sh" "$reader"'
assert "reader has the patch marker" 'grep -qx "=== PATCH ===" "$reader"'
assert "reader never reads decisions" 'grep -q "never reads \`decisions/\`" "$reader"'
assert "reader reads the YAML and the team_docs globs" 'grep -qF "<app_name>.contract.yaml" "$reader" && grep -qF "the files that the \`sources\` globs of \`team_docs\` match" "$reader" && ! grep -qF "@path" "$reader"'
assert "reader finds a stale dependency through the Service Mapping" 'grep -F "stale_dependencies" "$reader" | grep_all -F "Service Mapping"'
assert "reader: an empty planned list means no plan item" 'grep -qF "If \`planned\` is empty, the service has no planned item." "$reader" && ! grep -qF "plan.md" "$reader"'
assert "reader: patch can hold only remove_planned" 'grep -qF "It can hold only \`remove_planned\`." "$reader"'
assert "reader: patch covers consumers and gotchas" 'grep -qF "also covers \`consumers\` and \`gotchas\`" "$reader"'
assert "reader writes a YAML patch that carries sources" 'grep -qF "The patch is YAML with a \`sections:\` map." "$reader" && grep -qF "Each section in the map is the whole new section, with its \`sources\` list" "$reader" && grep -qF "remove_planned: [<id>, ...]" "$reader"'
assert "reader quotes a ref that holds a comma" 'grep -qF "put a ref that holds a comma in double quotes" "$reader"'
assert "historian reads team ADRs" 'grep -q "docs/adr/" "$repo_root/agents/contract-historian.md"'
historian="$repo_root/agents/contract-historian.md"
assert "historian: a missing decisions/ goes on" 'grep -F "decisions/" "$historian" | grep_all -F "If the folder does not exist"'
assert "historian: a withdrawn decision is not the reason" 'grep -F "status: withdrawn" "$historian" | grep_all -F "Skip it, or name it as withdrawn."'
assert "historian: a missing docs/adr/ goes on" 'grep -F "docs/adr/" "$historian" | grep_all -F "If the folder does not exist"'
assert "reviewer judges whether each ref shows its claim" 'grep -qx "Contract:" "$repo_root/agents/reviewer.md" && grep -qF "Does its ref show the claim?" "$repo_root/agents/reviewer.md" && grep -qF "A wrong claim is a blocking finding of kind \`spec-mismatch\`." "$repo_root/agents/reviewer.md"'
assert "reviewer: a new project needs sources and each answer as a plan item" 'grep -qF "Check that each section that needs \`sources\` has them: \`team_docs\`, \`abilities\`, \`interfaces\`, and \`depends_on\`. Also check that each answer under \`## Contract changes\` in the spec is a plan item under \`planned\`." "$repo_root/agents/reviewer.md" && ! grep -qF "has content" "$repo_root/agents/reviewer.md"'
assert "reviewer has contract-mismatch" 'grep -q "| \`contract-mismatch\` | yes |" "$repo_root/agents/reviewer.md"'
analyst="$repo_root/agents/retro-analyst.md"
assert "analyst reads retro-note.md and transcript_stats" 'grep -qF "retro-note.md" "$analyst" && grep -qF "transcript_stats" "$analyst"'
assert "analyst reads state, age_days, facts_file and needs a finished task as evidence" 'grep -qF "\`age_days\`" "$analyst" && grep -qF "\`facts_file\`" "$analyst" && grep -qF "Open tasks are context only" "$analyst" && grep -qF "at least one finished task" "$analyst"'
assert "analyst has a Questions block and no question without a session id" 'grep -qF "## Questions" "$analyst" && grep -qF "A task with an empty \`session_ids\` gets no question." "$analyst"'
assert "analyst looks for the same top_bash command in two or more tasks" 'grep -qF "The same \`top_bash\` command in two or more tasks." "$analyst"'
assert "analyst trusts the stats over a note, a log, or an answer" 'grep -qF "trust the stats and name the mismatch" "$analyst"'
assert "analyst: no proposals can still come with questions" 'grep -qF "can still have a \`## Questions\` block" "$analyst"'
assert "analyst and run-retro descriptions name the tasks that no retro read yet" 'grep "^description:" "$analyst" | grep_all -F "that no retro read yet" && grep "^description:" "$repo_root/skills/run-retro/SKILL.md" | grep_all -F "that no retro read yet" && ! grep -qF "past week" "$analyst" "$repo_root/skills/run-retro/SKILL.md"'
assert "analyst: each proposal has a target and a delete-first line, and it looks for project fixes and rules" 'grep -qF -- "- Target: <project | facts | wstack>" "$analyst" && grep -qF -- "- Delete first:" "$analyst" && grep -qF "Repeated fixes in one project." "$analyst" && grep -qF "Project rules learned again." "$analyst"'
assert "analyst proposes fact candidates with a facts file" 'grep -qF "## Fact candidates" "$analyst" && grep -qF "Facts file:" "$analyst"'
assert "reader reads the facts file and replies with Project facts" 'grep -qF ".facts.md" "$reader" && grep -qF "### Project facts" "$reader"'
assert "reviewer judges skipped cases and stale references" 'grep -qF "skipped cases" "$repo_root/agents/reviewer.md" && grep -qF "stale reference" "$repo_root/agents/reviewer.md"'
assert "reviewer audit mode writes Mismatches in audit.md with the two picks" 'grep -qx "## Audit mode" "$repo_root/agents/reviewer.md" && grep -qF "under \`## Mismatches\` in \`audit.md\`" "$repo_root/agents/reviewer.md" && grep -qF -- "- Picks: fix code to design | update design to code" "$repo_root/agents/reviewer.md"'
judge="$repo_root/agents/risk-judge.md"
assert "P9: risk-judge has the read tools and writes no file" 'grep -qx "tools: Read, Grep, Glob, Bash" "$judge" && grep -qF "Write no file." "$judge"'
assert "risk-judge reads scope (old name audience) from wStack.yaml with the Read tool and never names personal-repos" 'grep -qF "/wStack.yaml\` with the Read tool" "$judge" && grep -qF "\`scope\`" "$judge" && grep -qF "\`audience\`" "$judge" && ! grep -qF "personal-repos" "$judge"'
assert "risk-judge text has no git -C and no worktree list, and takes the main worktree from the dispatch" '! grep -qF -- "git -C" "$judge" && ! grep -qF "worktree list" "$judge" && grep -qF "main worktree: <path>" "$judge"'
assert "P9: risk-judge records through risk-record.sh --source judge --command, with no file outside the worktree" 'grep -qF "risk-record.sh" "$judge" && grep -qF -- "--source judge" "$judge" && grep -qF -- "--command '"'"'<command>'"'"'" "$judge" && ! grep -qF -- "--command-file" "$judge" && ! grep -qF "TMPDIR" "$judge"'
assert "RF6d: risk-judge gives the quoting rule for --command and says how to pick the category" \
  'grep -qF "write each \`'"'"'\` of a value as \`'"'"'\\'"'"''"'"'\`" "$judge" && grep -qF "\`<category>\` names what the step does, in the words the guard uses" "$judge"'
assert "risk-judge never runs the step or writes a mode file" 'grep -qF "Never run the step" "$judge" && grep -qF "Never write a mode file" "$judge"'
reviewer="$repo_root/agents/reviewer.md"
assert "reviewer has the blocking kind ui-rubric and design stays non-blocking" 'grep -qF "| \`ui-rubric\` | yes |" "$reviewer" && grep -qF "| \`design\` | no |" "$reviewer"'
assert "reviewer scores the four ui criteria from 1 to 5 and a score below 3 is ui-rubric" 'grep -qF "names \`rubric: ui\`" "$reviewer" && grep -qF "Each score below 3 is a blocking finding of kind \`ui-rubric\`." "$reviewer" && [ "$(grep -cE "^- (design|originality|craft|function): " "$reviewer")" -eq 4 ]'
assert "reviewer plan mode names the three weak kinds and the count line" 'grep -qx "## Plan mode" "$reviewer" && grep -qF -- "- \`cannot-fail\`:" "$reviewer" && grep -qF -- "- \`no-check\`:" "$reviewer" && grep -qF -- "- \`no-evidence\`:" "$reviewer" && grep -qx "weak_checks: 2" "$reviewer"'
assert "the kind table of review-check.sh matches reviewer.md" 'grep -qF "contract-mismatch|ui-rubric) expected=\"blocking:yes\"" "$repo_root/scripts/review-check.sh"'
assert "reviewer: the description names the plan mode dispatch" 'sed -n "s/^description: //p" "$reviewer" | grep_all -F "in plan mode before the user approves a spec"'
assert "reviewer reads the private examples file by path and goes on without it" 'grep -qx "## Past misses" "$reviewer" && grep -qF "\$HOME/.wstack/reviewer-examples.md" "$reviewer" && grep -qF "If the file is missing, go on without it." "$reviewer" && grep -qF "at most 5 findings" "$reviewer"'
assert "no reviewer example text in the repository" '[ ! -e "$repo_root/agents/reviewer-examples.md" ] && ! git -C "$repo_root" ls-files | grep_all "reviewer-examples"'
assert "analyst proposes missed findings to the examples target" 'grep -qx "## Missed findings" "$analyst" && grep -qF "kind \`missed finding\`" "$analyst" && grep -qF "Its \`Target\` is \`examples\`." "$analyst" && grep -qF -- "- Example: <kind>:" "$analyst"'
assert "analyst compares trial tasks with the tasks before" 'grep -qx "## Trials" "$analyst" && grep -qF "trial_off: <part> (trial_tasks <n>)" "$analyst" && grep -qF "kind \`trial result\`" "$analyst" && grep -qF "the mean \`run_log.retries\`, the mean \`review.blocking_findings\`" "$analyst"'
finish
