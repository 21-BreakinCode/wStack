#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
source "$repo_root/scripts/lib/frontmatter.sh"
script="$repo_root/scripts/new-task-folder.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
unset HERDR_ENV  # never ask the live herdr session
vault="$work_dir/My Vault"
mkdir -p "$vault"

folder="$(bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug test-idea --date 2026-11-18 | tail -n 1)"
assert "folder path" '[ "$folder" = "$vault/Workflow/Tasks/2026-11-18-test-idea/work" ]'
task_root="${folder%/work}"
assert "last line ends in /work" '[ "${folder##*/}" = work ]'
assert "task.md exists at the task root" '[ -f "$task_root/task.md" ]'
assert "spec.md is in work/" '[ -f "$folder/spec.md" ]'
assert "state.json is in work/ and matches the schema" 'python3 "$repo_root/scripts/task-state.py" check "$folder/state.json" >/dev/null'
assert "no spec.md at the task root" '[ ! -e "$task_root/spec.md" ]'
assert "task.md status is drafting" '[ "$(fm_get "$task_root/task.md" status)" = drafting ]'
assert "task.md page is under ~/.wstack/pages" '[ "$(fm_get "$task_root/task.md" page)" = "$HOME/.wstack/pages/2026-11-18-test-idea/task.html" ]'
for name in spec run-log review report; do
  assert "$name.md exists" '[ -f "$folder/$name.md" ]'
  assert "$name.md task_id" '[ "$(fm_get "$folder/$name.md" task_id)" = "2026-11-18-test-idea" ]'
done
assert "no placeholder left" '! grep -rq "{{" "$folder"'
assert "status drafting" '[ "$(fm_get "$folder/spec.md" status)" = "drafting" ]'
assert "spec has the empty retro_read key" 'grep -qx "retro_read:" "$folder/spec.md"'
assert "no mobile key in a new spec" '! grep -q "^mobile:" "$folder/spec.md"'
assert "work_type default code" '[ "$(fm_get "$folder/spec.md" work_type)" = "code" ]'
assert "created_at format" '[[ "$(fm_get "$folder/spec.md" created_at)" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}[+-][0-9]{2}:[0-9]{2}$ ]]'

second="$(bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug test-idea --date 2026-11-18 | tail -n 1)"
assert "collision suffix" '[ "$second" = "$vault/Workflow/Tasks/2026-11-18-test-idea-2/work" ]'
assert "suffix task_id" '[ "$(fm_get "$second/spec.md" task_id)" = "2026-11-18-test-idea-2" ]'

mkdir "$vault/Workflow/Tasks/2026-11-17-fix-login"
other_day="$(bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug fix-login --date 2026-11-18 | tail -n 1)"
assert "slug taken by an earlier day gets -2" '[ "$other_day" = "$vault/Workflow/Tasks/2026-11-18-fix-login-2/work" ]'

rc=0; bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug Test_Idea >/dev/null 2>&1 || rc=$?
assert "bad slug exits 1" '[ "$rc" = "1" ]'
rc=0; bash "$script" --vault /nonexistent --tasks-dir Workflow/Tasks --slug ok >/dev/null 2>&1 || rc=$?
assert "bad vault exits 1" '[ "$rc" = "1" ]'

long_slug="a23456789012345678901234567890bc"
bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug "$long_slug" --date 2026-11-18 >/dev/null
long_second="$(bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug "$long_slug" --date 2026-11-18 | tail -n 1)"
long_second_slug="$(basename "${long_second%/work}" | cut -c12-)"
assert "long collision slug valid" '[[ "$long_second_slug" =~ ^[a-z][a-z0-9-]{0,31}$ ]] && [ "$long_second_slug" != "$long_slug" ]'

mobile_folder="$(bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug phone --date 2026-11-18 --work-type ops --repo owner/repo | tail -n 1)"
assert "the spec has no mobile key" '! grep -q "^mobile:" "$mobile_folder/spec.md"'
rc=0; bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug old-flag --mobile >/dev/null 2>&1 || rc=$?
assert "--mobile is gone: an unknown argument exits non-zero" '[ "$rc" -ne 0 ]'
assert "work type and repo" '[ "$(fm_get "$mobile_folder/spec.md" work_type)" = "ops" ] && [ "$(fm_get "$mobile_folder/spec.md" repo)" = "owner/repo" ]'

contract_folder="$(bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug set-contract --date 2026-11-18 --work-type contract --repo owner/repo | tail -n 1)"
assert "work type contract accepted" '[ "$(fm_get "$contract_folder/spec.md" work_type)" = "contract" ]'
rc=0; bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug bad-contract --work-type contracts >/dev/null 2>&1 || rc=$?
assert "work type contracts rejected" '[ "$rc" = "1" ]'

goal_line_after_blank() { awk '/^## Goal$/{getline; getline; print; exit}' "$1/spec.md"; }
idea_folder="$(bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug idea-zh --date 2026-11-18 --idea '修 login 逾時!' | tail -n 1)"
assert "idea line under Goal" '[ "$(goal_line_after_blank "$idea_folder")" = "Rough idea from launch: 修 login 逾時!" ]'
assert "Scope follows idea" '[ "$(awk "/^## Goal\$/{for(i=0;i<4;i++)getline; print; exit}" "$idea_folder/spec.md")" = "## Scope" ]'
assert "idea keeps no placeholder" '! grep -q "{{" "$idea_folder/spec.md"'

nasty_idea='cost $HOME `date` a|b x & y back\slash it'"'"'s "q" \1 !'
nasty_folder="$(bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug idea-nasty --date 2026-11-18 --idea "$nasty_idea" | tail -n 1)"
assert "special chars literal" '[ "$(goal_line_after_blank "$nasty_folder")" = "Rough idea from launch: $nasty_idea" ]'

multi_folder="$(bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug idea-multi --date 2026-11-18 --idea "$(printf 'line one\nline two')" | tail -n 1)"
assert "newline becomes space" '[ "$(goal_line_after_blank "$multi_folder")" = "Rough idea from launch: line one line two" ]'

plain_folder="$(bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug idea-none --date 2026-11-18 | tail -n 1)"
empty_folder="$(bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug idea-empty --date 2026-11-18 --idea '' | tail -n 1)"
assert "task.md goal line is the idea" 'grep -qxF "Goal: 修 login 逾時!" "${idea_folder%/work}/task.md"'
assert "task.md goal line keeps special chars literal" 'grep -qxF "Goal: $nasty_idea" "${nasty_folder%/work}/task.md"'
assert "task.md goal line is the first idea line" 'grep -qxF "Goal: line one" "${multi_folder%/work}/task.md"'
assert "no idea: task.md goal line points at spec.md" 'grep -qxF "Goal: see work/spec.md." "${plain_folder%/work}/task.md" && grep -qxF "Goal: see work/spec.md." "${empty_folder%/work}/task.md"'
odd_home="$work_dir/home & a|b"
odd_folder="$(HOME="$odd_home" bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug odd-home --date 2026-11-18 | tail -n 1)"
odd_page="$odd_home/.wstack/pages/2026-11-18-odd-home/task.html"
assert "a HOME with & and | stays literal in the page key and the page link of task.md" '[ "$(fm_get "${odd_folder%/work}/task.md" page)" = "$odd_page" ] && grep -qxF "[Task page](file://$odd_page)" "${odd_folder%/work}/task.md" && [ "$(fm_get "${odd_folder%/work}/task.md" status)" = drafting ]'
assert "no idea: Goal empty" '! grep -q "Rough idea" "$plain_folder/spec.md" && [ "$(sed -n "/^## Goal$/,/^## Scope$/p" "$plain_folder/spec.md" | wc -l | tr -d " ")" = "3" ]'
assert "empty idea equals no idea" 'diff <(sed "/^created_at:/d;/^task_id:/d" "$plain_folder/spec.md") <(sed "/^created_at:/d;/^task_id:/d" "$empty_folder/spec.md") >/dev/null'

# after the approval, task-goal-set.sh replaces the rough idea in task.md with the first Goal sentence of spec.md
goal_set="$repo_root/scripts/task-goal-set.sh"
goal_folder="$(bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug goal-set --date 2026-11-18 --idea 'rough launch idea' | tail -n 1)"
approved_goal='Fix the login timeout & keep a|b \1 literal, e.g. for SSO.'
APPROVED="$approved_goal" awk '/^Rough idea from launch: / { $0 = ENVIRON["APPROVED"] " Then log each retry." } { print }' "$goal_folder/spec.md" > "$work_dir/goal-spec.md"
mv "$work_dir/goal-spec.md" "$goal_folder/spec.md"
goal_rc=0; bash "$goal_set" "$goal_folder" || goal_rc=$?
assert "task-goal-set writes the first Goal sentence into the Goal line of task.md" '[ "$goal_rc" = 0 ] && grep -qxF "Goal: $approved_goal" "${goal_folder%/work}/task.md" && ! grep -q "rough launch idea" "${goal_folder%/work}/task.md" && [ "$(fm_get "${goal_folder%/work}/task.md" status)" = drafting ]'
cp "${plain_folder%/work}/task.md" "$work_dir/plain-task.md"
goal_rc=0; bash "$goal_set" "$plain_folder" 2>/dev/null || goal_rc=$?
assert "task-goal-set with no Goal sentence exits 1 and leaves task.md as it is" '[ "$goal_rc" = 1 ] && cmp -s "$work_dir/plain-task.md" "${plain_folder%/work}/task.md"'
chmod 000 "${goal_folder%/work}/task.md"
goal_rc=0; bash "$goal_set" "$goal_folder" 2>/dev/null || goal_rc=$?
chmod 644 "${goal_folder%/work}/task.md"
assert "task-goal-set that cannot read task.md exits 1 and leaves no temp file in the vault" '[ "$goal_rc" = 1 ] && [ -z "$(find "${goal_folder%/work}" -maxdepth 1 -name "task.md.*")" ]'
old_task="$work_dir/old-task"; mkdir -p "$old_task"; cp "$goal_folder/spec.md" "$old_task/"
goal_rc=0; bash "$goal_set" "$old_task" || goal_rc=$?
assert "task-goal-set on an old task with no task.md exits 0 and writes nothing" '[ "$goal_rc" = 0 ] && [ ! -e "$old_task/task.md" ]'

# the slug is no longer an agent name: a live herdr agent of the same name does not take it
mkdir -p "$work_dir/bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$work_dir/bin/herdr"; chmod +x "$work_dir/bin/herdr"
agent_out="$(PATH="$work_dir/bin:$PATH" HERDR_ENV=1 bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug agent-free --date 2026-11-18 | tail -n 1)"
assert "a live herdr agent name does not take the slug" '[ "$agent_out" = "$vault/Workflow/Tasks/2026-11-18-agent-free/work" ]'

mkdir -p "$vault/Workflow/Tasks/_archive/2026-W45/2026-11-01-dup"
archived_dup="$(bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug dup --date 2026-11-18 | tail -n 1)"
assert "an archived folder takes the slug" '[[ "$archived_dup" = *-dup-2/work ]]'

headings="$(grep '^## ' "$folder/spec.md" | tr '\n' '|')"
assert "spec Moves and renames defaults to None" '[ "$(awk "/^## Moves and renames\$/{getline; getline; print; exit}" "$folder/spec.md")" = "None" ]'
assert "spec has eight sections in order" '[ "$headings" = "## Goal|## Scope|## Moves and renames|## Verification plan|## Non-undoable steps|## Deliver targets|## Contract changes|## Decisions|" ]'
assert "contract template fields" 'grep -qx "pending: \[\]" "$repo_root/templates/contract.yaml" && grep -qx "base_branch: {{base_branch}}" "$repo_root/templates/contract.yaml"'
assert "P3: the contract template seeds the ignore list" 'grep -qxF "ignore: [\".editorconfig\", \".gitignore\", \".pre-commit-config.yaml\", \".vscode/**\", \"cspell.json\", \"poetry.toml\", \"go.sum\"]" "$repo_root/templates/contract.yaml"'
assert "no plan template: plan items live in the contract" '[ ! -e "$repo_root/templates/plan.md" ]'
assert "decision template" 'grep -qx "status: accepted" "$repo_root/templates/decision.md"'

assert "no size flag: spec.md has no size_flag, so Confirmation applies the rule" '[ -z "$(fm_get "$folder/spec.md" size_flag)" ]'
light_folder="$(bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug light-one --date 2026-11-18 --size-flag light | tail -n 1)"
assert "--size-flag light: spec.md holds size_flag light" '[ "$(fm_get "$light_folder/spec.md" size_flag)" = light ]'
assert "--size-flag light: state.json still starts normal until Confirmation" '[ "$(jq -r .size "$light_folder/state.json")" = normal ]'
full_folder="$(bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug full-one --date 2026-11-18 --size-flag full | tail -n 1)"
assert "--size-flag full: spec.md holds size_flag full" '[ "$(fm_get "$full_folder/spec.md" size_flag)" = full ]'
bad_rc=0; bad_err="$(bash "$script" --vault "$vault" --tasks-dir Workflow/Tasks --slug bad-flag --date 2026-11-18 --size-flag tiny 2>&1 >/dev/null)" || bad_rc=$?
assert "--size-flag tiny: exit 1, names the flag, makes no folder" '[ "$bad_rc" = 1 ] && [[ "$bad_err" == *"bad size flag"* ]] && [ ! -e "$vault/Workflow/Tasks/2026-11-18-bad-flag" ]'
finish
