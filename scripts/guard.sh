#!/usr/bin/env bash
# Seat belt, not a wall: asks before non-undoable commands a cooperative agent might run by mistake.
# It reads command text only, so a command that builds its words at run time (see "Known limit" below) can get past it.
set -euo pipefail

emit() {  # <decision> <reason>
  if [ "$1" = ask ] && command -v jq >/dev/null 2>&1; then emit_json "$@"; return; fi  # expected: a probe for jq; without it the printf below emits
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"%s","permissionDecisionReason":"%s"}}\n' "$1" "$2"
}

ask_impact() {  # <reason>: one line on what a yes does, so a person can judge the prompt without reading the command
  case "$1" in
    *"cannot be undone"*) echo "If you say yes: the step runs now and cannot be undone. It can reach other people or shared systems." ;;
    *"pre-push hook"*) echo "If you say yes: git hooks in the listed repositories change on this computer. stack-hooks.sh remove undoes it." ;;
    *"skips the stack pre-push check"*) echo "If you say yes: the push goes out without the local stack check." ;;
    *"approve tree"*|*"approve these substitutions"*) echo "If you say yes: the local stack uses this tree or these values. Nothing leaves this computer." ;;
    *"mode"*|*"judgment"*|*"approval records"*) echo "If you say yes: wStack's own settings or records on this computer change. Nothing leaves this computer." ;;
    *) echo "If you say yes: the command runs as written." ;;
  esac
}

emit_json() {  # <decision> <reason>: emit, with JSON escapes for new lines and paths. An ask gets its impact line.
  local reason="$2"
  [ "$1" != ask ] || reason="${reason%$'\n'}"$'\n'"$(ask_impact "$reason")"
  jq -cn --arg decision "$1" --arg reason "$reason" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: $decision, permissionDecisionReason: $reason}}'
}

safe_git() {  # git that starts no program from the repo config (ruling R14)
  git -c core.fsmonitor=false -c core.hooksPath=/dev/null "$@"
}

# Bash 4 and later edit short text in place, with no tr start (about 5 ms each). Bash 3.2 has no ${text,,}, and its
# ${text//...} takes seconds on a long line. Bash 5 also slows down past a few kB. So bash 3.2 and long text use tr.
edit_in_place() { [ "${BASH_VERSINFO[0]}" -ge 4 ] && [ "${#1}" -lt 4096 ]; }
lower_into() {  # <variable> <text>: sets the variable to the text with ASCII upper case letters in lower case
  local lowered
  if edit_in_place "$2"; then local LC_ALL=C; printf -v "$1" '%s' "${2,,}"; return 0; fi
  lowered="$(printf '%sx' "$2" | LC_ALL=C tr '[:upper:]' '[:lower:]')"  # the x keeps trailing new lines through $( )
  printf -v "$1" '%s' "${lowered%x}"
}

case "${BASH_SOURCE[0]}" in */*) scripts_dir="${BASH_SOURCE[0]%/*}" ;; *) scripts_dir=. ;; esac  # no dirname: each program start costs about 5 ms
scripts_dir="$(cd "$scripts_dir" && pwd)"
source "$scripts_dir/lib/modes.sh"
source "$scripts_dir/lib/error_log.sh"
if ! command -v jq >/dev/null 2>&1; then  # expected: a probe for jq; the branch names the missing tool
  # Night never asks. Without jq the hook cwd is unknown, so the folder of the hook process counts.
  if settings_dir="$PWD" night_on; then emit deny "wStack guard cannot parse the command: install jq"; exit 0; fi
  emit ask "wStack guard cannot parse the command: install jq"
  exit 0
fi

input="$(cat)"  # not read -d '': it takes a pipe one byte at a time, so a large Write payload would take seconds
# One jq start reads every field (each start costs about 6 ms). A field of another type reads as its JSON text, and
# NUL and trailing new lines drop, as $( ) dropped them from one jq call per field. agent_type is set only inside a subagent.
input_fields_filter='def field: (. // "" | tostring | gsub("\u0000"; "") | sub("\n+$"; ""));
  select(type == "object") | @sh "tool_name=\(.tool_name | field) command_text=\(.tool_input.command? // "" | field)
  cwd=\(.cwd // "." | field) agent_type=\(.agent_type | field) session_id=\(.session_id | field)
  file_path=\(.tool_input.file_path? // "" | field)"'
# stderr stays out of $input_fields, so eval never reads a jq warning. Only a failure starts jq again, for its error text.
if ! input_fields="$(printf '%s' "$input" | jq -r "$input_fields_filter" 2>/dev/null)" || [ -z "$input_fields" ]; then  # fail open: no tool to judge
  input_error="$(printf '%s' "$input" | jq -e 'type == "object"' 2>&1 >/dev/null || true)"  # expected: the error text for the log line below
  input_error="guard.sh: hook input is not a JSON object, so the step went through unchecked: ${input_error:-$(printf '%s' "$input" | head -c 200)}"
  wstack_log_error "$input_error" || echo "$input_error (cannot write ~/.wstack/errors.log)" >&2  # logging must not block
  exit 0
fi
eval "$input_fields"  # @sh quotes each value, so the values stay data
settings_dir="$cwd"  # night_on and queue_on read the wStack.yaml of the step's project
set -f  # word splitting below must not glob
records_reason="wStack: approval records change only through the approval scripts"
mode_files_reason="wStack: mode files change only through wstack-mode.sh and risk-record.sh"
queue_note="It waits in the morning queue."

# Night: a step that needs the user's own yes is recorded in the morning queue and denied.
hold_for_consent() {  # <command> <category> <reason>
  local reason="$3" record_status=0 record_error
  record_error="$(bash "$scripts_dir/risk-record.sh" --source consent --cwd "$cwd" --command "$1" --category "$2" \
    --reason "night holds a step that needs the user's own yes" 2>&1 >/dev/null)" || record_status=$?  # fail open: stderr is logged below
  [ "$record_status" = 0 ] || reason="${reason//$queue_note/The record in the morning queue failed, so note this step yourself.}"
  if [ -n "$record_error" ]; then  # a failed record, or a corrupt contract moved aside
    wstack_log_error "guard.sh: risk-record.sh consent record in $cwd (exit $record_status): $record_error" \
      || echo "guard.sh: risk-record.sh consent record: $record_error" >&2  # logging must not block
  fi
  emit_json deny "${reason%$'\n'}"
}

# Night enforcement: in a session with an open wStack task at night, Claude does not ask the user.
# status decides it ("enforce: on"), so the band shows the same state. It is off with the kill switch.
if [ "$tool_name" = "AskUserQuestion" ]; then
  # Fail open: a night check that cannot run lets the ask through, but it logs why, so the band shows it.
  if ! mode_status="$({ cd "$cwd" && CLAUDE_CODE_SESSION_ID="${session_id:-${CLAUDE_CODE_SESSION_ID:-}}" \
      bash "$scripts_dir/wstack-mode.sh" status; } 2>&1)"; then
    reason="guard.sh: night check failed in $cwd: $(printf '%s' "$mode_status" | tail -1)"
    wstack_log_error "$reason" || echo "$reason (cannot write ~/.wstack/errors.log)" >&2  # logging must not block the ask
    exit 0
  fi
  if grep -qx "enforce: on" <<<"$mode_status"; then
    task_id="$(sed -n 's/^task: //p' <<<"$mode_status")"
    emit_json deny "wStack night is on for task $task_id: do not ask the user. Pick the option by \"night\" in skills/start-task/references/decisions.md, and append a row to night-decisions.md. /wstack:mode day lifts this for this repository."
  fi
  exit 0
fi

# The kill switch: rm ~/.wstack/guard-off to turn the guard back on. It comes after rule 7 (ruling RF3h), and a Bash
# command meets it after the queue check, so it never lets Claude change a mode or a queued step through.

# Rule 7: a Write or Edit of a mode file. Rule 5 (spec sections 5 and 15): a Write or Edit into an approval record folder.
if [ "$tool_name" = "Write" ] || [ "$tool_name" = "Edit" ]; then
  case "$file_path" in
    "~"|"~/"*) file_path="$HOME${file_path#\~}" ;;
    /*) ;;
    *) file_path="$cwd/$file_path" ;;
  esac
  # Collapse ".", "..", and "//" as plain text: the file may not exist yet, so realpath can fail.
  resolved_path="" IFS=/
  for part in $file_path; do
    case "$part" in ""|.) ;; ..) resolved_path="${resolved_path%/*}" ;; *) resolved_path+="/$part" ;; esac
  done
  # Ruling RF6c (6): a case-insensitive volume finds ~/.WSTACK/GUARD-OFF as ~/.wstack/guard-off.
  lower_into lower_path "$resolved_path"
  case "$lower_path" in
    */.wstack/guard-off|*/risk-contract.json|*/wstack.yaml)
      if night_on; then emit deny "$mode_files_reason"; else emit ask "$mode_files_reason"; fi
      exit 0 ;;
  esac
  guard_off && exit 0
  case "$resolved_path" in
    */.wstack/stacks/*/confirmed/*|*/.wstack/stacks/*/stamp.json)  # the pre-push hook trusts stamp.json (RF6c (5))
      if night_on; then
        hold_for_consent "$tool_name $file_path" "an approval record change" \
          "wStack night: an approval record change needs the user's own yes. $queue_note"
      else
        emit ask "$records_reason"
      fi ;;
  esac
  exit 0
fi
[ "$tool_name" = "Bash" ] || exit 0  # expected: the rules below judge only Bash commands
[ -n "$command_text" ] || exit 0  # expected: an empty command runs nothing

start='(^|[^[:alnum:]_.-])'
space='[[:space:]]+'
optional_quote='["'"'"'"'"'"']?'
# cf accepts global flags (with an optional value) between any two command words
# words that may stand in front of a command: env assignments, wrappers, shell keywords, "bash -c"
command_prefix='(([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*|env|command|sudo|nice|time|exec|eval|then|do|else|\{|!|bash|sh|zsh|-c)[[:space:]]+)*'
cf_flags='([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*'
deploy_commands=("npm publish" "gh release create" "docker push" "terraform apply" "kubectl apply" "helm install" \
  "helm upgrade" "vercel --prod" "vercel deploy --prod" "pnpm publish" "yarn publish" "yarn npm publish" "cargo publish" \
  "fly deploy" "firebase deploy" "wrangler deploy" "cf workers deploy")


# Judges the words of one "git ... push ..." segment. Returns 0 when risky, and sets push_class to push-main,
# force-push, or branch-delete. The class reads every word, so the word order never picks it. --mirror, --all, and a
# push with two kinds (a force push to the default branch) set no class: no rule places them, so the judge or the user does.
push_is_risky() {  # <words...>, starting at the word "git"
  local word bare repo_dir="$cwd" current positional=0 seen_push=0 skip_next="" refspec_is_current=0 push_kinds=""
  add_push_kind() { [[ "$push_kinds" == *" $1"* ]] || push_kinds+=" $1"; }
  push_class=""
  shift  # drop "git"
  for word in "$@"; do
    word="${word//[\'\"]/}"
    if [ -n "$skip_next" ]; then
      [ "$skip_next" = "C" ] && repo_dir="$word"
      skip_next=""; continue
    fi
    if [ "$seen_push" = 0 ]; then
      case "$word" in
        -C) skip_next="C" ;;
        -c) skip_next="c" ;;
        -*) ;;
        push) seen_push=1 ;;
        *) return 1 ;;  # another git subcommand
      esac
      continue
    fi
    case "$word" in
      --mirror|--all) add_push_kind wide; continue ;;
      --force*|-f) add_push_kind force-push; continue ;;
      --delete|-d) add_push_kind branch-delete; continue ;;
      -*)
        [[ ! "$word" =~ ^-[a-zA-Z]*f[a-zA-Z]*$ ]] || add_push_kind force-push
        [[ ! "$word" =~ ^-[a-zA-Z]*d[a-zA-Z]*$ ]] || add_push_kind branch-delete
        continue ;;
      +*) add_push_kind force-push ;;
      :*) add_push_kind branch-delete ;;
    esac
    positional=$((positional + 1))
    [ "$positional" -ge 2 ] && case "$word" in HEAD|@) refspec_is_current=1 ;; esac
    for bare in "${default_branches[@]}"; do
      case "${word#+}" in "$bare"|"refs/heads/$bare"|*":$bare"|*":refs/heads/$bare") add_push_kind push-main ;; esac
    done
  done
  [ "$seen_push" = 1 ] || return 1
  if [[ "$push_kinds" != *push-main* ]] && { [ "$positional" -le 1 ] || [ "$refspec_is_current" = 1 ]; }; then  # no refspec, HEAD, or @: pushes the current branch
    case "$repo_dir" in /*) ;; *) repo_dir="$cwd/$repo_dir" ;; esac
    current="$(safe_git -C "$repo_dir" symbolic-ref --short HEAD 2>/dev/null || true)"  # expected: a detached HEAD or no repository is no default branch
    for bare in "${default_branches[@]}"; do
      [ "$current" != "$bare" ] || add_push_kind push-main
      [ "$switches_to_default" != 1 ] || add_push_kind push-main  # an earlier segment switched to the default branch
    done
  fi
  [ -n "$push_kinds" ] || return 1
  case "$push_kinds" in *wide*|" "*" "*) ;; *) push_class="${push_kinds# }" ;; esac  # one kind names the class
  return 0
}

# Read-only exemption. Off when the whole command can run text as code or fan out to another command.
exemption_allowed=1
runs_other_commands='(^|[^[:alnum:]_.-])(bash|sh|zsh|eval|source|xargs|parallel)([^[:alnum:]_-]|$)|-exec|`|\$[^A-Za-z0-9_]|>|(^|[[:space:]])\.[[:space:]]'
[[ "$command_text" =~ $runs_other_commands ]] && exemption_allowed=0

# Succeeds when the segment only reads: a "for ... in ..." header, or a known read-only tool.
is_read_only_segment() {  # <segment>
  local -a words
  local word
  # shellcheck disable=SC2206
  words=($1)
  while [ "${#words[@]}" -gt 0 ]; do
    case "${words[0]}" in do|then|else) words=("${words[@]:1}") ;; *) break ;; esac
  done
  [ "${#words[@]}" -gt 0 ] || return 1
  word="${words[0]//[\'\"]/}"
  case "$word" in
    for) [[ "${words[*]}" =~ ^for[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]+in([[:space:]]|$) ]]; return ;;
  esac
  case "$word" in
    file) for word in "${words[@]}"; do word="${word//[\'\"\\]/}"; [[ ( "$word" == -*C* && "$word" != --* ) || "$word" == --co* ]] && return 1; done; return 0 ;;
    cat|head|tail|grep|wc|ls|stat|diff|nl) return 0 ;;
    git)
      words=("${words[@]:1}")
      while [ "${#words[@]}" -gt 0 ]; do
        case "${words[0]}" in
          -C) words=("${words[@]:2}") ;;
          --no-pager|-P|--no-optional-locks) words=("${words[@]:1}") ;;
          -*) return 1 ;;  # other global options take a separate value or set config
          diff|show|log|blame|status)  # --output=FILE writes a file
            for word in "${words[@]}"; do word="${word//[\'\"\\]/}"; [[ "$word" == --output* ]] && return 1; done
            return 0 ;;
          *) return 1 ;;
        esac
      done ;;
  esac
  return 1
}

# Sets $reason for one command segment, and $step_class to its allow_risk_move name, or empty when no rule places it.
judge_segment() {
  local segment="$1" deploy_command bare first_word
  for bare in "${default_branches[@]}"; do
    [[ "$segment" =~ ^[[:space:]]*${command_prefix}${optional_quote}([^[:space:]]*/)?git${optional_quote}${cf_flags}${space}(checkout|switch)([[:space:]]+-[^[:space:]]+)*${space}${optional_quote}${bare}${optional_quote}([^[:alnum:]_./-]|$) ]] && switches_to_default=1
  done
  if [[ "$segment" =~ ${start}gh${cf_flags}${space}pr${cf_flags}${space}merge ]]; then
    reason="a pull request merge"; step_class=merge
  elif [[ "$segment" =~ ${start}gh${space}api.*pulls/[^[:space:]]+/merge ]]; then
    reason="a pull request merge through the API"; step_class=merge
  elif [[ "$segment" =~ ${start}gh${cf_flags}${space}pr${cf_flags}${space}close.*([[:space:]]-d([[:space:]]|$)|--delete-branch) ]]; then
    reason="a pull request close with a remote branch delete"; step_class=branch-delete
  elif [[ "$segment" =~ ${start}gh${space}repo${space}delete ]]; then
    reason="a repository delete"; step_class=repo-delete
  elif [[ "$segment" =~ ${start}cf${cf_flags}${space}r2${cf_flags}${space}objects${cf_flags}${space}[a-z-]*delete ]]; then
    reason="an R2 object delete"; step_class=r2-delete
  elif [[ "$segment" =~ ${start}cf${cf_flags}${space}r2${cf_flags}${space}buckets${cf_flags}${space}delete ]]; then
    reason="an R2 bucket delete"; step_class=r2-delete
  elif [[ "$segment" =~ ${start}cf${cf_flags}${space}r2${cf_flags}${space}buckets${cf_flags}${space}jobs${cf_flags}${space}create ]]; then
    reason="an R2 bucket job (a prefixDelete job deletes objects or empties the bucket)"; step_class=r2-delete
  # evidence-delete.sh left wStack in 0.26.0, but older plugin versions in the cache still hold it.
  elif [[ "$segment" =~ ${start}[^[:space:]]*evidence-delete\.sh${optional_quote}([[:space:]]|$) && "$segment" != *"--dry-run"* ]]; then
    reason="an R2 evidence delete (evidence-delete.sh runs cf delete commands)"; step_class=r2-delete
  else
    for deploy_command in "${deploy_commands[@]}"; do
      if [[ "$segment" =~ ${start}${deploy_command// /$space} ]]; then
        reason="a deploy or publish ($deploy_command)"; step_class=deploy
        return 0
      fi
    done
    # shellcheck disable=SC2086
    set -- $segment
    while [ "$#" -gt 0 ]; do
      first_word="${1//[\'\"]/}"
      if [ "${first_word##*/}" = "git" ] && push_is_risky "$@"; then
        reason="a git push to the default branch, a force push, or a remote delete"; step_class="$push_class"
        break
      fi
      shift
    done
  fi
  return 0
}

# Prints the category of a step that other people can see, or nothing (spec "Guard rules", the queue).
# quiet_check.py reads the whole command with shlex. It prints "unreadable" when it cannot read the command.
queue_category() {  # <command text>
  printf '%s' "$1" | python3 "$scripts_dir/lib/quiet_check.py" "${deploy_commands[@]}"
}

# Rule 1 (spec section 5): the reason for a tree approval, from plan.json and git. Never fetches.
tree_approval_reason() {  # <segment>
  local word stack_id="" tree="" task_id="" seen_script=0 next="" plan app branch sha default counts status_lines state reason_text
  local -a words=()
  # xargs splits the words with their shell quotes, without running them.
  while IFS= read -r word; do words+=("$word"); done < <(printf '%s\n' "$1" | xargs printf '%s\n' 2>/dev/null || true)  # expected: quotes xargs cannot read give no words, and the reason below says it cannot read the call
  for word in ${words[@]+"${words[@]}"}; do
    if [ "$seen_script" = 0 ]; then [ "${word##*/}" = "stack-confirm-tree.sh" ] && seen_script=1; continue; fi
    case "$next" in task) task_id="$word"; next=""; continue ;; skip) next=""; continue ;; esac
    case "$word" in
      --task) next=task ;;
      --task-dir) next=skip ;;
      *) if [ -z "$stack_id" ]; then stack_id="$word"; elif [ -z "$tree" ]; then tree="$word"; fi ;;
    esac
  done
  plan="$HOME/.wstack/stacks/$stack_id/plan.json"
  # The stack id pattern below is stack_state.STACK_ID.
  [[ "$stack_id" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] && [ -n "$tree" ] && [ -f "$plan" ] || { echo "unknown tree"; return 0; }
  if ! app="$(jq -r --arg tree "$tree" '[(.services // {} | to_entries[] | select(.value.chosen_tree == $tree) | .key),
    (.env_repo // {} | select(.chosen_tree == $tree) | .app)] | .[0] // empty' "$plan" 2>&1)"; then  # fail open: the ask still shows "unknown tree"
    wstack_log_error "guard.sh: cannot read $plan for a tree approval: $app" || echo "guard.sh: cannot read $plan: $app" >&2  # logging must not block
    app=""
  fi
  [ -n "$app" ] || { echo "unknown tree"; return 0; }  # git runs only on a tree that plan.json names
  sha="$(safe_git -C "$tree" rev-parse --short HEAD 2>/dev/null || true)"  # expected: a tree that is not a repository shows as "unknown tree" next
  [ -n "$sha" ] || { echo "unknown tree"; return 0; }
  branch="$(safe_git -C "$tree" symbolic-ref --short -q HEAD 2>/dev/null || echo "(detached)")"  # expected: a detached HEAD
  default="$(safe_git -C "$tree" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null || true)"  # expected: no origin/HEAD shows as "origin/?"
  default="${default#origin/}"
  counts="$(safe_git -C "$tree" rev-list --left-right --count "origin/$default...HEAD" 2>/dev/null || echo "? ?")"  # expected: no origin branch shows as "? ahead / ? behind"
  state=dirty  # also when git status fails
  if status_lines="$(safe_git --no-optional-locks -C "$tree" status --porcelain 2>/dev/null)" && [ -z "$status_lines" ]; then state=clean; fi  # expected: a failed status shows as dirty
  reason_text="wStack stack $stack_id: approve tree $tree of $app: branch $branch, sha $sha, ${counts##*[[:space:]]} ahead / ${counts%%[[:space:]]*} behind origin/${default:-?}, $state"
  [ -z "$task_id" ] || reason_text+=$'\n'"task-scoped for task $task_id: covers later fast-forward commits on $branch until the task ends"
  printf '%s\n' "$reason_text"
}

# Rule 2 (spec section 8, rulings R33 and R58): the reason for a substitution table approval. Reads the table file only.
subs_approval_reason() {  # <segment>
  local word stack_id sha table_file table_text digest line rows=0 seen_script=0
  local -a words=() args=()
  local mismatch="wStack: table file does not match the hash"
  while IFS= read -r word; do words+=("$word"); done < <(printf '%s\n' "$1" | xargs printf '%s\n' 2>/dev/null || true)  # expected: quotes xargs cannot read give no words, and the reason below says it cannot read the call
  for word in ${words[@]+"${words[@]}"}; do
    if [ "$seen_script" = 1 ]; then args+=("$word"); elif [ "${word##*/}" = "stack-confirm-subs.sh" ]; then seen_script=1; fi
  done
  # The plain form: one call in command position with at most two literal words after it, so the guard reads
  # the words that the script gets. Any other form gets a reason that names no precondition.
  if [ "$seen_script" = 0 ] || [ "${#args[@]}" -gt 2 ] || [[ ! "$1" =~ $subs_script_call ]] \
    || [[ "$1" == *stack-confirm-subs.sh*stack-confirm-subs.sh* || "${args[*]-}" == *[\$\`]* ]]; then
    echo "wStack: a substitution approval in a form the guard cannot read. Run stack-confirm-subs.sh <id> <sha> as a plain command"
    return 0
  fi
  stack_id="${args[0]-}" sha="${args[1]-}"
  table_file="$HOME/.wstack/stacks/$stack_id/substitutions.md"
  # the pattern of stack_state.STACK_ID
  if [[ ! "$stack_id" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || [ ! -f "$table_file" ]; then echo "$mismatch"; return 0; fi
  # One read for the hash and the rows. The x keeps the trailing new lines that $( ) drops.
  table_text="$(cat "$table_file" && printf x)" || { echo "$mismatch"; return 0; }
  table_text="${table_text%x}"
  if ! digest="$(printf '%s' "$table_text" | shasum -a 256 2>&1)"; then  # fail open: the ask still shows the mismatch
    wstack_log_error "guard.sh: shasum failed on $table_file: $digest" || echo "guard.sh: shasum failed: $digest" >&2  # logging must not block
    digest=""
  fi
  [ "$digest" = "$sha  -" ] || { echo "$mismatch"; return 0; }
  printf '%s\n' "wStack stack $stack_id: approve these substitutions ($sha), full table: $table_file"
  # The prompt shows 9 lines (spike S-h). Rows 1 and 2 are the header and the separator.
  while IFS= read -r line; do
    [[ "$line" == "|"* ]] || continue
    rows=$((rows + 1))
    [ "$rows" -lt 3 ] || [ "$rows" -gt 11 ] || printf '%s\n' "${line//[[:cntrl:]]/ }"
  done <<< "$table_text"
  [ "$rows" -le 11 ] || printf '%s\n' "(+$((rows - 11)) more rows in the file)"
}

# Rule 3 (spec sections 14 and 15, ruling R128): the reason for a stack hook install or uninstall, naming each repository.
stack_hooks_reason() {  # <segment>: prints the reason, or nothing for a call that changes no hook
  local word action="" stack_id="" seen_script=0 scope listed
  local -a words=()
  while IFS= read -r word; do words+=("$word"); done < <(printf '%s\n' "$1" | xargs printf '%s\n' 2>/dev/null || true)  # expected: quotes xargs cannot read give no words, and the reason below says it cannot read the call
  for word in ${words[@]+"${words[@]}"}; do
    if [ "$seen_script" = 0 ]; then [ "${word##*/}" = "stack-hooks.sh" ] && seen_script=1; continue; fi
    if [ -z "$action" ]; then action="$word"; else stack_id="$word"; break; fi
  done
  [ "$action" != list ] || return 0  # expected: list changes no hook
  if [ "$seen_script" = 1 ] && [ -z "$action" ]; then return 0; fi  # no arguments: the script prints its usage
  case "$action" in
    install|uninstall) ;;
    *) echo "wStack: a stack-hooks.sh call that the guard cannot read: the repositories could not be listed"; return 0 ;;
  esac
  scope="stack $stack_id"; [ -n "$stack_id" ] || scope="every stack"
  # The guard's own copy of the script, in its own process group, stopped after 3 s with everything it started.
  local list_error_file list_status=0
  list_error_file="$(mktemp "${TMPDIR:-/tmp}/wstack-guard.XXXXXX")" || {
    wstack_log_error "guard.sh: mktemp failed in ${TMPDIR:-/tmp}" || echo "guard.sh: mktemp failed" >&2  # logging must not block
    list_error_file=/dev/null
  }
  listed="$(perl -e 'my $pid = fork; defined $pid or exit 1; if (!$pid) { setpgrp(0, 0); exec @ARGV or exit 127 }
      $SIG{ALRM} = sub { kill "KILL", -$pid; exit 124 }; alarm 3; waitpid($pid, 0); exit($? & 127 ? 1 : $? >> 8)' \
      -- bash "$scripts_dir/stack-hooks.sh" list "$action" ${stack_id:+"$stack_id"} 2>"$list_error_file")" || list_status=$?
  if [ "$list_status" = 0 ]; then
    listed="${listed//$'\n'/, }"
    echo "wStack $scope: $action the pre-push hook in these repositories: ${listed:-none}"
  else
    local list_error
    list_error="$(tail -n 1 "$list_error_file")"
    echo "wStack $scope: $action the pre-push hook: the repositories could not be listed (exit $list_status${list_error:+: $list_error})"
  fi
  rm -f "$list_error_file"
}

# Rule 4 folders (ruling R153): adds the target of a cd or pushd segment to $push_dirs. A target that is not a literal
# (a variable, a substitution, "-", or a stack number), or a segment that xargs cannot read, sets $unknown_folder.
# A relative target counts from the hook cwd and from the target of the cd before it.
add_cd_folder() {  # <segment>
  local words_text word dir="" seen_cd=0
  words_text="$(printf '%s\n' "$1" | xargs printf '%s\n' 2>/dev/null)" || { unknown_folder=1; return 0; }  # expected: quotes xargs cannot read count as an unknown folder
  while IFS= read -r word; do
    if [ "$seen_cd" = 0 ]; then case "$word" in cd|pushd) seen_cd=1 ;; esac; continue; fi
    case "$word" in -L|-P|-e|-@|-n|--) ;; *) dir="$word"; break ;; esac
  done <<< "$words_text"
  case "$dir" in  # a glob, a brace list, ~- and ~user expand in the shell, so the guard cannot read them (ruling R154)
    "") dir="$HOME" ;;
    *'$'*|*'`'*|-|[-+][0-9]*|*[*?[{]*) unknown_folder=1; return 0 ;;
    "~"|"~/"*) dir="$HOME${dir#\~}" ;;
    "~"*) unknown_folder=1; return 0 ;;
    /*) ;;
    *) push_dirs+="$cwd/$dir"$'\n'; dir="$last_folder/$dir" ;;
  esac
  push_dirs+="$dir"$'\n'; last_folder="$dir"
}

# Rule 4 (spec sections 14 and 15, rulings R129, R131, R153): a push that skips the stack pre-push check asks if any
# folder the command visits is a stack repository: the hook cwd, each cd or pushd target ($push_dirs), and its own -C.
bypass_push_reason() {  # <segment>: prints the reason, or nothing
  local words_text word repo_dir="" seen_git=0 next="" is_push=0 folders="$push_dirs" folder common_dir status index_error
  local index="$HOME/.wstack/stacks/index.json" unknown="a folder the guard cannot read"
  [ -f "$index" ] || return 0  # expected: no stack index means no stack repository
  # Shell-quote-aware words, as rule 1 reads them. A segment that xargs cannot read asks, with an unknown folder.
  words_text="$(printf '%s\n' "$1" | xargs printf '%s\n' 2>/dev/null)" || unknown_folder=1  # expected: quotes xargs cannot read count as an unknown folder
  while IFS= read -r word; do
    if [ -n "$next" ]; then [ "$next" = C ] && repo_dir="$word"; next=""; continue; fi
    if [ "$seen_git" = 0 ]; then [ "${word##*/}" = git ] && seen_git=1 && repo_dir=""; continue; fi
    case "$word" in -C) next=C ;; -c) next=value ;; -*) ;; push) is_push=1; break ;; *) seen_git=0 ;; esac
  done <<< "${words_text:-}"
  [ "$is_push" = 1 ] || [ "$unknown_folder" = 1 ] || return 0  # expected: not a push, so no reason
  case "$repo_dir" in
    "") ;;
    *'$'*|*'`'*) unknown_folder=1 ;;
    /*) folders+="$repo_dir"$'\n' ;;
    *) while IFS= read -r folder; do [ -z "$folder" ] || folders+="$folder/$repo_dir"$'\n'; done <<< "$push_dirs" ;;
  esac
  [ "$unknown_folder" = 0 ] || { echo "wStack: a push that skips the stack pre-push check in $unknown, a stack repository"; return 0; }
  while IFS= read -r folder; do  # only "not a key" passes, so an index that jq cannot read asks
    common_dir="$(safe_git -C "${folder:-/nonexistent}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || continue  # expected: a folder outside a repository is no stack repository
    status=0; index_error="$(jq -e --arg dir "$common_dir" 'has($dir)' "$index" 2>&1 >/dev/null)" || status=$?  # handled: exit 1 is "not a key"; any other exit asks below and is logged
    if [ "$status" != 0 ] && [ "$status" != 1 ]; then
      wstack_log_error "guard.sh: cannot read $index (jq exit $status): $index_error" \
        || echo "guard.sh: cannot read $index: $index_error" >&2  # logging must not block
    fi
    [ "$status" = 1 ] || { echo "wStack: a push that skips the stack pre-push check in $common_dir, a stack repository"; return 0; }
  done <<< "$folders"
}

# Prints the text with one segment per line, then an x that keeps trailing new lines through $( ).
# tr is linear: bash 3.2 takes seconds for ${text//[&|;()<>]/...} on a command with hundreds of separators.
split_segments() {  # <text>
  printf '%sx' "$1" | LC_ALL=C tr '&|;()<>' '\n\n\n\n\n\n\n' || printf '%sx' "${1//[&|;()<>]/$'\n'}"
}

switches_to_default=0
if edit_in_place "$command_text"; then
  separated="${command_text//[&|;()<>]/$'\n'}"
else
  separated="$(split_segments "$command_text")" && separated="${separated%x}"
fi
# The exemption holds only when every segment reads: text in one segment can reach another through a pipe or a loop variable.
if [ "$exemption_allowed" = 1 ]; then
  # A separator inside quotes splits nothing, so grep -E "a|gh pr merge" is one segment. Only this check reads the copy.
  # quiet_check.py makes it in linear time; bash 3.2 takes seconds on a long line. If the call fails, no exemption.
  # Without a quote or a backslash, or with a new line, the copy is the plain split above, so python3 does not start.
  if [[ "$command_text" == *$'\n'* || "$command_text" != *[\"\'\\]* ]]; then
    exemption_segments="$separated"
  elif ! exemption_segments="$(printf '%s' "$command_text" | python3 "$scripts_dir/lib/quiet_check.py" --exemption-segments)"; then
    exemption_allowed=0
  fi
  if [ "$exemption_allowed" = 1 ]; then
    while IFS= read -r segment; do
      [[ "$segment" =~ ^[[:space:]]*(done|fi|\})?[[:space:]]*$ ]] && continue
      is_read_only_segment "$segment" || { exemption_allowed=0; break; }
    done <<< "$exemption_segments"
  fi
  [ "$exemption_allowed" = 0 ] || exit 0  # expected: every segment is read-only, so nothing to judge
fi
# Only the rules below read the default branch and wStack.yaml, so a read-only command starts no git.
settings_cache_init "$cwd"  # night_on and queue_on below, and risk-record.sh, then find wStack.yaml without git
default_branch="$(safe_git -C "$cwd" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null || true)"  # expected: no origin/HEAD falls back to main and master below
default_branch="${default_branch#origin/}"
if [ -n "$default_branch" ]; then default_branches=("$default_branch"); else default_branches=(main master); fi
# Rulings RF3i and RF3j: only the wstack:risk-judge agent records a judgment, so Claude cannot write its own proceed.
# Another caller passes only with a read-only call or a literal consent or queue source, in the words the shell gives
# the script (quiet_check.py reads them). A judgment opens steps at night, as a mode file does, so this check comes
# before the kill switch.
# Known limit: the check reads the command text, so it finds the script name only when the text holds it. A name that
# bash builds at run time is not checked: an empty expansion inside it (risk-rec$()ord.sh), a glob, a variable, or the
# output of printf or eval. No cooperative agent writes those by mistake, so the seat belt accepts this limit.
record_check=""
if [ "$agent_type" != wstack:risk-judge ]; then  # the exact type (ruling RF6c (1))
  # Without quotes, backslashes, and $, so the text test also finds risk-rec''ord.sh.
  if edit_in_place "$command_text"; then
    unquoted_text="${command_text//[\\\"\'\$]/}"
  else
    unquoted_text="$(printf '%s' "$command_text" | LC_ALL=C tr -d "\\\\\"'\$")" || unquoted_text="$command_text"
  fi
  if [[ "$unquoted_text" == *risk-record.sh* || "$unquoted_text" == *risk_contract.py* ]]; then
    record_check="$(printf '%s' "$command_text" | python3 "$scripts_dir/lib/quiet_check.py" --record-check)" || record_check=held
  fi
fi
if [ -n "$record_check" ]; then
  if night_on; then emit deny "wStack night: only the wstack:risk-judge agent records a judgment"; exit 0; fi
  emit ask "wStack: only the wstack:risk-judge agent records a judgment"
  exit 0
fi
# The judge records its judgment with a plain risk-record.sh call: one command, no redirection, no command substitution.
# A new line inside the quoted step is part of the step, as in a commit message.
# It only writes the risk contract, so the step text quoted in it is not judged (design "The judge agent").
if [[ "$command_text" != *'`'* && "$command_text" != *'$('* \
  && "$command_text" =~ ^[[:space:]]*((bash|sh)[[:space:]]+)?${optional_quote}([^[:space:]]*/)?risk-record\.sh${optional_quote}[[:space:]] ]] \
  && record_shape="$(printf '%s' "$command_text" | python3 "$scripts_dir/lib/quiet_check.py" --single-command)" \
  && [ "$record_shape" = one ]; then
  exit 0
fi
# Night with audience team (spec "Guard rules"): a step that other people can see waits in the morning queue.
queue_step() {  # <category>: records the command with --source queue and denies it
  local queue_reason="wStack night: $1 waits in the morning queue for this repository (audience team)." queue_record_status=0 queue_record_error
  queue_record_error="$(bash "$scripts_dir/risk-record.sh" --source queue --cwd "$cwd" --command "$command_text" --category "$1" \
    --reason "night queues a step that other people can see (audience team)" 2>&1 >/dev/null)" || queue_record_status=$?  # fail open: stderr is logged below
  [ "$queue_record_status" = 0 ] || queue_reason="wStack night: $1 was not saved in the morning queue, so note this step yourself."
  if [ "$queue_record_status" != 0 ] || [ -n "$queue_record_error" ]; then  # a failed record, or a corrupt contract moved aside
    wstack_log_error "guard.sh: risk-record.sh queue record in $cwd (exit $queue_record_status): $queue_record_error" \
      || echo "guard.sh: risk-record.sh queue record: $queue_record_error" >&2  # logging must not block
  fi
  emit_json deny "$queue_reason"
}
# Ruling RF6c (2): the judge's plain record call above only writes the local contract, so the queue never holds it.
# The queue comes before the kill switch, so the switch never lets a visible step through.
queued_category=""
if queue_on; then
  queued_category="$(queue_category "$command_text")" || queued_category="unreadable"  # a failed check queues the step
  [ "$queued_category" != unreadable ] || queued_category="unreadable command"
fi
if [ -n "$queued_category" ]; then queue_step "$queued_category"; exit 0; fi
# Rule 7 (design decision 5, rulings RF3a, RF3e to RF3h): wstack-mode.sh with an argument runs unasked only as
# status, init, or report, the whole segment in literal words. A mode or settings change names its own reason. Any other
# call is a form the guard cannot read. The mode files and the .wstack folder change only through the two mode scripts.
# Rule 7 comes before the kill switch, so the switch never lets Claude change a mode (ruling RF3h).
mode_script_call="^[[:space:]]*${command_prefix}${optional_quote}([^[:space:]]*/)?(wstack-mode|risk-record)\.sh${optional_quote}([[:space:]]|$)"
mode_call="wstack-mode\.sh${optional_quote}[[:space:]]+[^[:space:]]"
free_mode_call="^[[:space:]]*((bash|sh)[[:space:]]+)?${optional_quote}([^[:space:]]*/)?wstack-mode\.sh${optional_quote}[[:space:]]+(status|init|report([[:space:]]+--since[[:space:]]+[0-9][0-9TZ:.+-]*)?([[:space:]]+--cwd[[:space:]]+[A-Za-z0-9_./~-]+)?)[[:space:]]*$"
mode_word="${optional_quote}[[:space:]]+${optional_quote}"
settings_call="wstack-mode\.sh${mode_word}(night|day|auto|set|allow)${optional_quote}([[:space:]]|$)"
# The base names count as words only next to .wstack in the text (ruling RF3g): cd ~/.wstack && touch guard-off.
mode_file_word='(^|[^[:alnum:]_.-])(guard-off|risk-contract\.json)([^[:alnum:]_.-]|$)'
wstack_folder_move="${start}(rm|mv)[[:space:]].*\.wstack/?${optional_quote}([[:space:]]|$)"  # rm -rf ~/.wstack (RF3h)
text_outside_mode_scripts="" mode_reasons=""
add_mode_reason() { [[ "$mode_reasons" == *"$1"* ]] || mode_reasons+="$1"$'\n'; }
while IFS= read -r segment; do
  [[ "$segment" =~ $mode_script_call && "$segment" != *'`'* ]] || text_outside_mode_scripts+="$segment"$'\n'
  [[ ! "$segment" =~ $wstack_folder_move ]] || add_mode_reason "$mode_files_reason"
  if [[ "$segment" =~ $mode_call && ! "$segment" =~ $free_mode_call ]]; then
    if [[ "$segment" =~ $settings_call ]]; then add_mode_reason "wStack: only the user changes the mode or the settings of a repository"
    else add_mode_reason "wStack: the guard cannot read this wstack-mode.sh call, so only the user runs it"
    fi
  fi
done <<< "$separated"
lower_into text_outside_mode_scripts "$text_outside_mode_scripts"
case "$text_outside_mode_scripts" in
  *.wstack/guard-off*|*risk-contract.json*)
    add_mode_reason "$mode_files_reason" ;;
esac
# wStack.yaml stays readable: a command that names it asks only with a redirect into a file or a program that
# can write files. 2>/dev/null and 2>&1 are not redirects into it. The whole text counts, because the segments
# above drop the redirect target.
settings_write='(^|[^0-9>&])>([^&]|$)|(^|[^[:alnum:]_.-])(sed|perl|python|python3|ruby|node|tee|cp|mv|rm|ln|truncate|install|dd|ed|ex|vi|vim|nano|touch|chmod)([^[:alnum:]_.-]|$)'
lower_into lower_command "$command_text"
if [[ "$text_outside_mode_scripts$lower_command" == *wstack.yaml* && "$lower_command" =~ $settings_write ]]; then
  add_mode_reason "$mode_files_reason"
fi
if [[ "$text_outside_mode_scripts" == *.wstack* && "$text_outside_mode_scripts" =~ $mode_file_word ]]; then
  add_mode_reason "$mode_files_reason"
fi
# The kill switch lets every step through, except a visible step in the morning queue and a rule 7 step.
if guard_off && [ -z "$mode_reasons" ]; then exit 0; fi
# An approval script in command position. Rule 5 exempts such a segment. Rule 2 shows table rows only for it.
script_call_start="^[[:space:]]*${command_prefix}${optional_quote}([^[:space:]]*/)?stack-confirm-"
approval_script_call="${script_call_start}(tree|subs)\.sh${optional_quote}([[:space:]]|$)"
subs_script_call="${script_call_start}subs\.sh${optional_quote}([[:space:]]|$)"
# Rule 2 triggers on the name anywhere, so every segment that rule 5 exempts as a subs call asks (ruling R32).
# consent_categories: one line for each rule that needs the user's own yes by day. At night the approvals run.
stack_reasons="" subs_calls=0 subs_segment="" subs_reasons="" consent_categories=""
add_gate() {  # <reason> <category>: a rule that needs the user's own yes (rulings R130 and RF3)
  stack_reasons+="$1"$'\n'
  [[ "$consent_categories" == *"$2"* ]] || consent_categories+="$2"$'\n'
}
# Rule 4 reads each cd and pushd only in a command that can skip the pre-push check, so other commands pay nothing.
push_dirs="$cwd"$'\n' last_folder="$cwd" unknown_folder=0
cd_command='^[[:space:]]*((then|do|else|\{|!|builtin|command)[[:space:]]+)*(cd|pushd)([[:space:]]|$)'
if [[ "$command_text" == *--no-verify* || "$command_text" == *WSTACK_STACK_CHECK* ]]; then
  while IFS= read -r segment; do
    [[ ! "$segment" =~ $cd_command ]] || add_cd_folder "$segment"
  done <<< "$separated"
fi
while IFS= read -r segment; do
  if [[ "$segment" =~ ${start}[^[:space:]]*stack-confirm-tree\.sh${optional_quote}([[:space:]]|$) ]]; then
    add_gate "$(tree_approval_reason "$segment")" "a tree approval"
  fi
  [[ "$segment" =~ ${start}[^[:space:]]*stack-confirm-subs\.sh${optional_quote}([[:space:]]|$) ]] && subs_calls=$((subs_calls + 1)) && subs_segment="$segment"
  if [[ "$segment" =~ ${start}[^[:space:]]*stack-hooks\.sh${optional_quote}([[:space:]]|$) ]]; then
    gate_reason="$(stack_hooks_reason "$segment")"
    [ -z "$gate_reason" ] || add_gate "$gate_reason" "a stack hook change"
  fi
  if [[ "$segment" == *push* ]] && [[ "$segment" == *--no-verify* || "$command_text" == *WSTACK_STACK_CHECK* ]]; then
    gate_reason="$(bypass_push_reason "$segment")"
    [ -z "$gate_reason" ] || add_gate "$gate_reason" "a push that skips the stack check"
  fi
done <<< "$separated"
# Ruling R57: a second table would start past the 9 lines that the prompt shows, so more calls show no rows.
if [ "$subs_calls" -gt 1 ]; then
  subs_reasons="wStack: one substitution approval per command (this command has $subs_calls)"$'\n'
elif [ "$subs_calls" = 1 ]; then
  subs_reasons="$(subs_approval_reason "$subs_segment")"$'\n'
fi
[ "$subs_calls" = 0 ] || consent_categories+="a substitution approval"$'\n'
# Rule 5: a command that names the record folder outside the approval scripts.
# Rule 6 (spec section 12, ruling R15): raw Docker output while a stack is up. Global flags count, as for cf.
docker_word="${cf_flags}${space}${optional_quote}"
raw_docker_command="${start}docker(${docker_word}(container|compose)${optional_quote}|-compose)?${docker_word}(logs|exec|cp|inspect|attach)${optional_quote}([^[:alnum:]_-]|$)"
compose_run_command="${start}docker(${docker_word}compose${optional_quote}|-compose)${docker_word}run${optional_quote}([^[:alnum:]_-]|$)"
text_outside_approvals="" runs_raw_docker=0 docker_reason=""
while IFS= read -r segment; do
  [[ "$segment" =~ $raw_docker_command || "$segment" =~ $compose_run_command ]] && runs_raw_docker=1
  # A backtick runs a command inside the segment, so that segment is never exempt. "$(" is split on "(" above.
  [[ "$segment" =~ $approval_script_call && "$segment" != *'`'* ]] || text_outside_approvals+="$segment"$'\n'
done <<< "$separated"
if [[ "$text_outside_approvals" == *.wstack/stacks/* \
  && ( "$text_outside_approvals" == *confirmed* || "$text_outside_approvals" == *stamp.json* ) ]]; then
  add_gate "$records_reason" "an approval record change"
fi
if [ "$runs_raw_docker" = 1 ]; then
  while IFS= read -r plan_file; do
    plan_status=0; plan_error="$(jq -e '.status == "up"' "$plan_file" 2>&1 >/dev/null)" || plan_status=$?  # handled: exit 1 is "not up"; any other exit is logged
    if [ "$plan_status" != 0 ]; then
      [ "$plan_status" = 1 ] || wstack_log_error "guard.sh: cannot read $plan_file (jq exit $plan_status): $plan_error" \
        || echo "guard.sh: cannot read $plan_file: $plan_error" >&2  # logging must not block
      continue
    fi
    docker_reason="wStack: a stack is up; use scripts/stack-logs.sh for redacted logs"$'\n'
    stack_reasons+="$docker_reason"
    break
  done < <(find "$HOME/.wstack/stacks" -mindepth 2 -maxdepth 2 -name plan.json 2>/dev/null)  # expected: no stacks folder means no stack is up
fi
# Every risky segment counts: the first reason names the step, and the class of each segment decides the audience and
# allow_risk_move rules. A segment with no class is one that no rule places.
first_reason="" first_class="" risky_segments="" unplaced=0 undo=yes
while IFS= read -r segment; do
  reason="" step_class=""
  judge_segment "$segment"
  [ -n "$reason" ] || continue
  [ -n "$first_reason" ] || { first_reason="$reason"; first_class="$step_class"; }
  [ -n "$step_class" ] || unplaced=1
  case "$step_class" in repo-delete|r2-delete) undo=no ;; esac
  risky_segments+="$step_class $segment"$'\n'
done <<< "$separated"
reason="$first_reason"
audience="$(settings_audience "$cwd")"

# A --source night entry lists a step in the report. The audience or the night rules allow the step already, so a failed
# record never blocks it (ruling 3): errors.log names the failure.
record_night() {  # <category> <reason> [<undo>]
  local record_status=0 record_error undo_args=()
  [ -z "${3-}" ] || undo_args=(--undo "$3" --reach self)
  record_error="$(bash "$scripts_dir/risk-record.sh" --source night --cwd "$cwd" --command "$command_text" --category "$1" \
    ${undo_args[@]+"${undo_args[@]}"} --reason "$2" 2>&1 >/dev/null)" || record_status=$?  # fail open: the step is allowed, and errors.log names the failure below
  if [ "$record_status" != 0 ] || [ -n "$record_error" ]; then
    wstack_log_error "guard.sh: risk-record.sh night record in $cwd (exit $record_status): $record_error" \
      || echo "guard.sh: risk-record.sh night record: $record_error" >&2  # logging must not block
  fi
}
# The judge decides a risky step that no rule places, with audience me. A judgment is bound to the exact command text
# and folder. lookup prints the decision as its last line, after any stderr line that names a corrupt contract.
judge_step() {  # <night|day>: returns on proceed. Denies on hold or stop. With no judgment, denies at night and asks by day.
  local lookup_output judgment
  lookup_output="$(bash "$scripts_dir/risk-record.sh" lookup --cwd "$cwd" --command "$command_text" 2>&1)" \
    && judgment="${lookup_output##*$'\n'}" || judgment=none  # handled: no judgment means deny or ask below (fail closed), and the reason is logged
  if [ "$lookup_output" != "$judgment" ]; then
    wstack_log_error "guard.sh: risk-record.sh lookup in $cwd: $lookup_output" || echo "guard.sh: risk-record.sh lookup: $lookup_output" >&2  # logging must not block
  fi
  case "$judgment" in
    proceed) return 0 ;;
    hold) emit_json deny "wStack $1: hold (level 2): $reason" ;;
    stop) emit_json deny "wStack $1: stop (level 3): $reason" ;;
    *) if [ "$1" = night ]; then
         emit_json deny "wStack night: no risk judgment for this step in folder $cwd. Run the wstack:risk-judge agent on it with that folder, then run it again."
       else
         emit ask "wStack guard: $reason. This step cannot be undone. Ask the user first."
       fi ;;
  esac
  exit 0
}
# allow_risk_move by day in a team repository: every risky segment needs an entry for its class, and the entry's match,
# when given, must match that segment. A malformed entry is skipped by allow_risk_moves, so it never allows.
allow_covers_all() {
  local entries line segment_class segment move match covered
  entries="$(allow_risk_moves "$cwd")"
  [ -n "$entries" ] || return 1
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    segment_class="${line%% *}" segment="${line#* }" covered=0
    while IFS=$'\t' read -r move match; do
      [ "$move" = "$segment_class" ] || continue
      if [ -z "$match" ] || [[ "$segment" =~ $match ]]; then covered=1; break; fi
    done <<< "$entries"
    [ "$covered" = 1 ] || return 1
  done <<< "$risky_segments"
}

# Night (spec "Guard rules"): the guard never asks. It allows or denies, then exits.
night_decision() {
  local category hold_categories="" hold_lines="" run_categories="" allow_lines=""
  while IFS= read -r category; do
    case "$category" in
      "") ;;
      "a tree approval"|"a substitution approval"|"a stack hook change") run_categories+="${run_categories:+, }$category" ;;
      *) hold_lines+="wStack night: $category needs the user's own yes. $queue_note"$'\n'; hold_categories+="${hold_categories:+, }$category" ;;
    esac
  done <<< "$consent_categories"
  if [ -n "$hold_categories" ]; then hold_for_consent "$command_text" "$hold_categories" "$hold_lines$mode_reasons$docker_reason"; exit 0; fi
  if [ -n "$mode_reasons$docker_reason" ]; then emit_json deny "$(printf '%s' "$mode_reasons$docker_reason")"; exit 0; fi
  if [ -n "$reason" ]; then
    if [ "$audience" = team ]; then queue_step "$reason"; exit 0; fi
    if [ "$unplaced" = 1 ]; then
      judge_step night
      allow_lines+="wStack night: a proceed judgment covers $reason"$'\n'
    else
      record_night "$reason" "audience me runs a risky step at night" "$undo"
      allow_lines+="wStack night: audience me runs $reason"$'\n'
    fi
  fi
  if [ -n "$run_categories" ]; then
    record_night "$run_categories" "night runs a /stack approval and lists it in the report"
    allow_lines+="wStack night: $run_categories runs and is listed in the report."$'\n'
  fi
  [ -n "$allow_lines" ] || exit 0  # expected: no risky step found
  emit_json allow "${allow_lines%$'\n'}"
  exit 0
}
if night_on; then night_decision; fi

# Day: the stack rules ask, then audience me runs a risky step, and audience team asks unless allow_risk_move names it.
stack_reasons+="$mode_reasons"
if [ -n "$stack_reasons$subs_reasons" ]; then  # stack rules (1, 2, 5, 6, 7) show their own reasons, and any other risk
  [ -z "$reason" ] || stack_reasons+="wStack guard: $reason. This step cannot be undone."$'\n'
  # Rule 2 comes last: the prompt shows 9 lines (spike S-h), so its table rows never hide another reason.
  stack_reasons+="$subs_reasons"
  emit_json ask "${stack_reasons%$'\n'}"
  exit 0
fi
[ -n "$reason" ] || exit 0  # expected: no risky step found
if [ "$audience" = me ]; then
  if [ "$unplaced" = 1 ]; then judge_step day; emit_json allow "wStack day: a proceed judgment covers $reason"; exit 0; fi
  record_night "$reason" "audience me runs a risky step by day" "$undo"
  emit_json allow "wStack day: audience me runs $reason"
  exit 0
fi
if [ "$unplaced" = 0 ] && allow_covers_all; then
  emit_json allow "wStack day: allow_risk_move $first_class covers $reason. Undo: $(allow_risk_move_undo "$first_class" "$cwd")"
  exit 0
fi

emit ask "wStack guard: $reason. This step cannot be undone. Ask the user first."
