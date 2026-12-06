#!/usr/bin/env bash
# Seat belt, not a wall: asks before non-undoable commands a cooperative agent might run by mistake.
# It reads command text only, so a command that builds its words at run time (see "Known limit" below) can get past it.
set -euo pipefail

emit() {  # <decision> <reason>: JSON escapes through jq; the printf (no escapes) only when jq is missing
  if command -v jq >/dev/null 2>&1; then emit_json "$@"; return; fi  # expected: a probe for jq; without it the printf below emits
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

# Collapses ".", "..", and "//" as plain text: the folder may not exist yet, so realpath can fail.
collapse_folder_into() {  # <variable> <folder>: an absolute folder without ".", "..", and "//"
  local part collapsed="" IFS=/
  case "$2" in /*) ;; *) printf -v "$1" '%s' "$2"; return 0 ;; esac
  for part in $2; do case "$part" in ""|.) ;; ..) collapsed="${collapsed%/*}" ;; *) collapsed+="/$part" ;; esac; done
  printf -v "$1" '%s' "${collapsed:-/}"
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

# Records one step in the risk contract and returns the exit status of the record. errors.log names a failed record, or
# a corrupt contract moved aside. The caller words its own answer.
record_step() {  # <source> <command> <category> <reason> [<more risk-record.sh options>...]
  local record_status=0 record_error
  record_error="$(bash "$scripts_dir/risk-record.sh" --source "$1" --cwd "$cwd" --command "$2" --category "$3" \
    --reason "$4" "${@:5}" 2>&1 >/dev/null)" || record_status=$?  # handled: stderr is logged below, and the status goes to the caller
  if [ "$record_status" != 0 ] || [ -n "$record_error" ]; then
    wstack_log_error "guard.sh: risk-record.sh $1 record in $cwd (exit $record_status): $record_error" \
      || echo "guard.sh: risk-record.sh $1 record: $record_error" >&2  # logging must not block
  fi
  return "$record_status"
}

# Night: a step that needs the user's own yes is recorded in the morning queue and denied.
hold_for_consent() {  # <command> <category> <reason>
  local reason="$3"
  record_step consent "$1" "$2" "away holds a step that needs the user's own yes" \
    || reason="${reason//$queue_note/The record in the morning queue failed, so note this step yourself.}"
  emit_json deny "${reason%$'\n'}"
}

# Night enforcement: in a session with an open wStack task at night, Claude does not ask the user.
# status decides it ("enforce: on"), so the band shows the same state. It is off with the kill switch.
if [ "$tool_name" = "AskUserQuestion" ]; then
  # Fail open: a night check that cannot run lets the ask through, but it logs why, so the band shows it.
  if ! mode_status="$({ cd "$cwd" && CLAUDE_CODE_SESSION_ID="${session_id:-${CLAUDE_CODE_SESSION_ID:-}}" \
      bash "$scripts_dir/wstack-mode.sh" status; } 2>&1)"; then
    reason="guard.sh: away check failed in $cwd: $(printf '%s' "$mode_status" | tail -1)"
    wstack_log_error "$reason" || echo "$reason (cannot write ~/.wstack/errors.log)" >&2  # logging must not block the ask
    exit 0
  fi
  if grep -qx "enforce: on" <<<"$mode_status"; then
    task_id="$(sed -n 's/^task: //p' <<<"$mode_status")"
    emit_json deny "wStack work_mode away is on for task $task_id: do not ask the user. Pick the option by \"away\" in skills/start-task/references/decisions.md, and append a row to away-decisions.md. To lift this for this repository, the user presses the work_mode in the band, or types: ! bash \"$scripts_dir/wstack-mode.sh\" here"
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
  collapse_folder_into resolved_path "/$file_path"  # the leading / collapses a path under a relative cwd too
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
          "wStack away: an approval record change needs the user's own yes. $queue_note"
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
  local word raw_word remote_word="" remote_error bare repo_dir="" git_dir="${prefix_git_dir:-}" git_dir_path current positional=0 seen_push=0 skip_next="" refspec_is_current=0 push_kinds="" base branch_dir
  add_push_kind() { [[ "$push_kinds" == *" $1"* ]] || push_kinds+=" $1"; }
  push_class=""
  shift  # drop "git"
  for word in "$@"; do
    raw_word="$word"
    word="${word//[\'\"]/}"
    if [ -n "$skip_next" ]; then
      case "$skip_next" in
        C) case "$word" in /*) repo_dir="$word" ;; *) repo_dir="${repo_dir:+$repo_dir/}$word" ;; esac ;;  # a relative -C counts from the one before it
        G) git_dir="$word" ;;
      esac
      skip_next=""; continue
    fi
    if [ "$seen_push" = 0 ]; then
      case "$word" in
        -C) skip_next="C" ;;
        -c) skip_next="c" ;;
        --git-dir) skip_next="G" ;;
        --git-dir=*) git_dir="${word#*=}" ;;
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
      --repo|--repo=*) plain_command=0; continue ;;  # names the remote in an option: no grant (fail closed)
      -*)
        [[ ! "$word" =~ ^-[a-zA-Z]*f[a-zA-Z]*$ ]] || add_push_kind force-push
        [[ ! "$word" =~ ^-[a-zA-Z]*d[a-zA-Z]*$ ]] || add_push_kind branch-delete
        continue ;;
      +*) add_push_kind force-push ;;
      :*) add_push_kind branch-delete ;;
    esac
    positional=$((positional + 1))
    [ "$positional" != 1 ] || remote_word="$raw_word"  # with its quotes: a quoted or expanded word is never a remote name
    [ "$positional" -ge 2 ] && case "$word" in HEAD|@) refspec_is_current=1 ;; esac
    for bare in "${default_branches[@]}"; do
      case "${word#+}" in "$bare"|"refs/heads/$bare"|*":$bare"|*":refs/heads/$bare") add_push_kind push-main ;; esac
    done
  done
  [ "$seen_push" = 1 ] || return 1
  if [[ "$push_kinds" != *push-main* ]] && { [ "$positional" -le 1 ] || [ "$refspec_is_current" = 1 ]; }; then  # no refspec, HEAD, or @: pushes the current branch
    # The branch of each folder the segment can run in: the hook cwd and the folders of earlier cd steps, with the -C
    # folder joined once, or the --git-dir folder.
    while IFS= read -r base; do
      case "$repo_dir" in "") branch_dir="${base:-$cwd}" ;; /*) branch_dir="$repo_dir" ;; *) branch_dir="${base:-$cwd}/$repo_dir" ;; esac
      if [ -n "$git_dir" ]; then
        case "$git_dir" in /*) git_dir_path="$git_dir" ;; *) git_dir_path="$branch_dir/$git_dir" ;; esac
        case "$git_dir" in *'$'*|*'`'*|*[*?[{]*|"~"*) add_push_kind push-main; continue ;; esac  # the shell expands it, so the guard cannot read the branch: fail closed
        current="$(safe_git --git-dir="$git_dir_path" symbolic-ref --short HEAD 2>/dev/null)" || { add_push_kind push-main; continue; }  # handled: a git folder the guard cannot read fails closed as push-main
      else
        current="$(safe_git -C "$branch_dir" symbolic-ref --short HEAD 2>/dev/null || true)"  # expected: a detached HEAD or no repository is no default branch
      fi
      for bare in "${default_branches[@]}"; do
        [ "$current" != "$bare" ] || add_push_kind push-main
        [ "$switches_to_default" != 1 ] || add_push_kind push-main  # an earlier segment switched to the default branch
      done
    done <<< "${segment_bases:-$cwd}"
  fi
  [ -n "$push_kinds" ] || return 1
  # The narrow grant holds only for a push with no positional word, or one whose first positional word is a remote
  # that "git remote" names in the cwd repository (an allowlist). A path, a URL, an option value read as the remote, or
  # any other word drops it (fail closed). The names are read once per guard call, and only for a risky push.
  if [ "$positional" -ge 1 ] && [ "$plain_command" = 1 ]; then
    if [ -z "${cwd_remotes+set}" ] && ! cwd_remotes="$(safe_git -C "$cwd" remote 2>&1)"; then
      remote_error="guard.sh: git remote failed in $cwd, so the push gets no grant: $cwd_remotes"
      wstack_log_error "$remote_error" || echo "$remote_error" >&2  # logging must not block
      cwd_remotes=""
    fi
    case $'\n'"$cwd_remotes"$'\n' in *$'\n'"$remote_word"$'\n'*) ;; *) plain_command=0 ;; esac
  fi
  case "$push_kinds" in *wide*|" "*" "*) ;; *) push_class="${push_kinds# }" ;; esac  # one kind names the class
  return 0
}

# Prints the folder word of a cd or pushd segment ($HOME for none, ~ expanded). Fails for a target that is not a
# literal (a variable, a substitution, "-", a stack number, a glob), or a segment that xargs cannot read (ruling R154).
cd_folder_word() {  # <segment>
  local words_text word dir="" seen_cd=0
  words_text="$(printf '%s\n' "$1" | xargs printf '%s\n' 2>/dev/null)" || return 1  # expected: quotes xargs cannot read are a folder the guard cannot read
  while IFS= read -r word; do
    if [ "$seen_cd" = 0 ]; then case "$word" in cd|pushd) seen_cd=1 ;; esac; continue; fi
    case "$word" in -L|-P|-e|-@|-n|--) ;; *) dir="$word"; break ;; esac
  done <<< "$words_text"
  case "$dir" in  # a glob, a brace list, ~- and ~user expand in the shell, so the guard cannot read them
    "") dir="$HOME" ;;
    *'$'*|*'`'*|-|[-+][0-9]*|*[*?[{]*) return 1 ;;
    "~"|"~/"*) dir="$HOME${dir#\~}" ;;
    "~"*) return 1 ;;
  esac
  printf '%s\n' "$dir"
}

# Prints the folders a git segment names before its subcommand: each -C folder (a relative -C counts from the one
# before it), --git-dir, and --work-tree, against each base folder. A value that is not a literal is skipped: these
# folders only make the night queue stricter, never grant a step (review fix 2).
git_target_folders() {  # <segment> <base folders, one per line>
  local words_text word next="" seen_git=0 dir="" base folders="" values=""
  words_text="$(printf '%s\n' "$1" | xargs printf '%s\n' 2>/dev/null)" || return 0  # expected: quotes xargs cannot read name no folder the guard can read
  while IFS= read -r word; do
    if [ -n "$next" ]; then
      case "$next" in C) case "$word" in /*) dir="$word" ;; *) dir="${dir:+$dir/}$word" ;; esac; values+="$dir"$'\n' ;; G) values+="$word"$'\n' ;; esac
      next=""; continue
    fi
    if [ "$seen_git" = 0 ]; then  # a GIT_DIR= or GIT_WORK_TREE= prefix, bare or after env or export, names a folder too
      case "$word" in GIT_DIR=*|GIT_WORK_TREE=*) values+="${word#*=}"$'\n' ;; *) [ "${word##*/}" != git ] || seen_git=1 ;; esac
      continue
    fi
    case "$word" in
      -C) next=C ;; --git-dir|--work-tree) next=G ;; -c) next=value ;;
      --git-dir=*|--work-tree=*) values+="${word#*=}"$'\n' ;;
      -*) ;; *) break ;;
    esac
  done <<< "$words_text"
  while IFS= read -r dir; do
    case "$dir" in ""|*'$'*|*'`'*|*[*?[{]*|"~"[!/]*) continue ;; "~"|"~/"*) dir="$HOME${dir#\~}" ;; esac
    while IFS= read -r base; do
      case "$dir" in /*) folders+="$dir"$'\n' ;; *) folders+="$base/$dir"$'\n' ;; esac
    done <<< "$2"
  done <<< "$values"
  printf '%s' "$folders"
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

# Sets $reason for one command segment, and $step_class to its allow_risk_move names, joined by commas. A merge that
# deletes the branch needs both merge and branch-delete. Each kind of risky step is checked, and a segment with two
# kinds (a push whose option names a deploy) gets no class: no rule places it. The first kind names the reason.
judge_segment() {
  local segment="$1" deploy_command bare first_word risky_kinds=0 kind_class=""
  add_risky_kind() { [ -n "$reason" ] || { reason="$1"; kind_class="$2"; }; risky_kinds=$((risky_kinds + 1)); }
  for bare in "${default_branches[@]}"; do
    [[ "$segment" =~ ^[[:space:]]*${command_prefix}${optional_quote}([^[:space:]]*/)?git${optional_quote}${cf_flags}${space}(checkout|switch)([[:space:]]+-[^[:space:]]+)*${space}${optional_quote}${bare}${optional_quote}([^[:alnum:]_./-]|$) ]] && switches_to_default=1
  done
  # merge_named and evidence_named: the name is in the command words, not only in a message or printed text (retro P6).
  if [ "$merge_named" = 1 ] && [[ "$segment" =~ ${start}gh${cf_flags}${space}pr${cf_flags}${space}merge ]]; then
    # --delete-branch with or without a value, or a short flag cluster with d (-d, -sd, -ds)
    if [[ "$segment" =~ [[:space:]]${optional_quote}(-[a-zA-Z]*d[a-zA-Z]*|--delete-branch(=[^[:space:]]*)?)${optional_quote}([[:space:]]|$) ]]; then add_risky_kind "a pull request merge" merge,branch-delete
    else add_risky_kind "a pull request merge" merge; fi
  elif [[ "$segment" =~ ${start}gh${space}api.*pulls/[^[:space:]]+/merge ]]; then
    add_risky_kind "a pull request merge through the API" merge
  fi
  if [[ "$segment" =~ ${start}gh${cf_flags}${space}pr${cf_flags}${space}close.*([[:space:]]-d([[:space:]]|$)|--delete-branch) ]]; then
    add_risky_kind "a pull request close with a remote branch delete" branch-delete
  fi
  if [[ "$segment" =~ ${start}gh${space}repo${space}delete ]]; then add_risky_kind "a repository delete" repo-delete; fi
  if [[ "$segment" =~ ${start}cf${cf_flags}${space}r2${cf_flags}${space}objects${cf_flags}${space}[a-z-]*delete ]]; then
    add_risky_kind "an R2 object delete" r2-delete
  elif [[ "$segment" =~ ${start}cf${cf_flags}${space}r2${cf_flags}${space}buckets${cf_flags}${space}delete ]]; then
    add_risky_kind "an R2 bucket delete" r2-delete
  elif [[ "$segment" =~ ${start}cf${cf_flags}${space}r2${cf_flags}${space}buckets${cf_flags}${space}jobs${cf_flags}${space}create ]]; then
    add_risky_kind "an R2 bucket job (a prefixDelete job deletes objects or empties the bucket)" r2-delete
  # evidence-delete.sh left wStack in 0.26.0, but older plugin versions in the cache still hold it.
  elif [ "$evidence_named" = 1 ] && [[ "$segment" =~ ${start}[^[:space:]]*evidence-delete\.sh${optional_quote}([[:space:]]|$) && "$segment" != *"--dry-run"* ]]; then
    add_risky_kind "an R2 evidence delete (evidence-delete.sh runs cf delete commands)" r2-delete
  fi
  for deploy_command in "${deploy_commands[@]}"; do
    if [[ "$segment" =~ ${start}${deploy_command// /$space} ]]; then
      add_risky_kind "a deploy or publish ($deploy_command)" deploy
      break
    fi
  done
  # shellcheck disable=SC2086
  set -- $segment
  prefix_git_dir=""  # a GIT_DIR= prefix tells push_is_risky which branch is current; GIT_WORK_TREE= alone does not pick the repository
  while [ "$#" -gt 0 ]; do
    first_word="${1//[\'\"]/}"
    case "$first_word" in GIT_DIR=*) prefix_git_dir="${first_word#*=}" ;; esac
    if [ "${first_word##*/}" = "git" ] && push_is_risky "$@"; then
      add_risky_kind "a git push to the default branch, a force push, or a remote delete" "$push_class"
      break
    fi
    shift
  done
  step_class=""
  [ "$risky_kinds" -gt 1 ] || step_class="$kind_class"
  return 0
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
  local dir
  dir="$(cd_folder_word "$1")" || { unknown_folder=1; return 0; }  # handled: a folder the guard cannot read sets unknown_folder
  case "$dir" in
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
settings_time_init  # and read the clock with one date start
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
  if night_on; then emit deny "wStack away: only the wstack:risk-judge agent records a judgment"; exit 0; fi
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
# Night with scope team (spec "Guard rules"): a step that other people can see waits in the morning queue.
# queue_folder names the folder whose night + team rule queued the step.
queue_folder="$cwd"
queue_step() {  # <category>: records the command with --source queue and denies it
  local queue_reason="wStack away: $1 waits in the morning queue for $queue_folder (scope team)."
  record_step queue "$command_text" "$1" "away queues a step that other people can see (scope team in $queue_folder)" \
    || queue_reason="wStack away: $1 was not saved in the morning queue, so note this step yourself."
  emit_json deny "$queue_reason"
}
# The mode and audience of a folder, read once per folder: settings_cache_init holds only the hook cwd.
folder_settings=""
read_folder() {  # <folder>: sets folder_mode (night|day, inside words for away|here) and folder_audience (solo|team)
  local entry rest
  while IFS= read -r entry; do
    [ "${entry%%$'\t'*}" = "$1" ] || continue
    rest="${entry#*$'\t'}"; folder_mode="${rest%% *}"; folder_audience="${rest#* }"; return 0
  done <<< "$folder_settings"
  folder_mode="$(mode_with_source "$1")"; folder_mode="${folder_mode%% *}"
  folder_audience="$(settings_audience "$1")"
  folder_settings+="$1"$'\t'"$folder_mode $folder_audience"$'\n'
}
any_folder_is() {  # <night team|night> <folders, one per line>: succeeds when a folder is in that mode (and audience), and sets queue_folder to it
  local folder
  while IFS= read -r folder; do
    [ -n "$folder" ] || continue
    read_folder "$folder"
    [ "$folder_mode" = night ] || continue
    if [ "$1" = night ] || [ "$folder_audience" = team ]; then queue_folder="$folder"; return 0; fi
  done <<< "$2"
  return 1
}
# Review fix 2, the grant rule: scope solo and allow_risk_move apply only to a plain command, one that provably runs in
# the hook cwd's repository. A command that changes folder, names another repository or git folder, or runs text as
# code gets no grant: by day it asks, and at night the queue or the judge decides.
not_plain_command='(^|[^[:alnum:]_.-])(cd|pushd|popd|eval)([^[:alnum:]_.-]|$)|[[:space:]]-C([[:space:]]|$)|--git-dir|--work-tree|GIT_DIR|GIT_WORK_TREE|core\.worktree|[[:space:]](-[a-zA-Z]*R|--repo)|GH_REPO|https?://|git@|repos/[^/[:space:]]+/[^/[:space:]]+|(^|[^[:alnum:]_.-])(bash|sh|zsh)[[:space:]]+-[a-z]*c|[()`]'
plain_command=1; [[ "$command_text" =~ $not_plain_command ]] && plain_command=0
# Target folders: the hook cwd, each literal cd or pushd folder (a relative one counts from each folder before it), and
# each git -C, --git-dir, and --work-tree folder. They only make the night queue stricter: a folder the guard cannot read
# adds nothing, and the hook cwd always counts, so a cd that fails never hides a step (review fix 2). push_is_risky
# reads the branch of each base folder (segment_base_list).
cd_command='^[[:space:]]*((then|do|else|\{|!|builtin|command)[[:space:]]+)*(cd|pushd)([[:space:]]|$)'
# The queue also reads a cd after if, while, or until, and inside bash -c or eval, where a quote can stay open.
target_cd_command="^[[:space:]]*(([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*|if|elif|while|until|then|do|else|\\{|!|builtin|command|env|eval|bash|sh|zsh|-c)[[:space:]]+)*${optional_quote}(cd|pushd)([[:space:]]|$)"
# A cd can fail, so each cd adds its folder next to every base folder before it. A folder is collapsed as cd reads it
# (logical: "a/.." is the folder itself) and kept once. Past max_base_folders the guard stops reading, and the command
# counts as one it cannot read, so a long chain of cd steps never runs past the hook timeout.
max_base_folders=16 base_folder_count=1 folders_overflow=0
base_folders="$cwd" all_folders="$cwd"$'\n' segment_count=0
segment_base_list=()
while IFS= read -r segment; do
  segment_base_list[segment_count]="$base_folders"; segment_count=$((segment_count + 1))
  if [[ "$segment" =~ $target_cd_command ]]; then
    cd_dir="$(cd_folder_word "$segment" || cd_folder_word "${segment//[\'\"]/}")" || continue  # handled: a folder the guard cannot read adds no folder, and the grant rule refuses the command
    new_base=""
    while IFS= read -r base; do
      case "$cd_dir" in /*) next_folder="$cd_dir" ;; *) next_folder="$base/$cd_dir" ;; esac
      collapse_folder_into next_folder "$next_folder"
      case $'\n'"$base_folders"$'\n'"$new_base" in *$'\n'"$next_folder"$'\n'*) continue ;; esac
      new_base+="$next_folder"$'\n'; base_folder_count=$((base_folder_count + 1))
    done <<< "$base_folders"
    [ -z "$new_base" ] || { base_folders+=$'\n'"${new_base%$'\n'}"; all_folders+="$new_base"; }
    if [ "$base_folder_count" -gt "$max_base_folders" ]; then folders_overflow=1; break; fi
  elif [[ "$segment" == *GIT_DIR=* || "$segment" == *GIT_WORK_TREE=* || ( "$segment" == *git* && "$segment" =~ [[:space:]](-C|--git-dir|--work-tree) ) ]]; then
    all_folders+="$(git_target_folders "$segment" "$base_folders")"$'\n'
  fi
done <<< "$separated"
if [ "$folders_overflow" = 1 ]; then  # fail closed, before the kill switch: deny at night, ask by day
  folders_reason="wStack guard: this command can run in more than $max_base_folders folders, so the guard cannot read where it runs. Split it into shorter commands."
  read_folder "$cwd"
  if [ "$folder_mode" = night ]; then emit_json deny "$folders_reason"; else emit_json ask "$folders_reason"; fi
  exit 0
fi
# Ruling RF6c (2): the judge's plain record call above only writes the local contract, so the queue never holds it.
# The queue comes before the kill switch, so the switch never lets a visible step through. It applies when any target
# folder of the command, the hook cwd included, is night with scope team.
queued_category=""
if any_folder_is "night team" "$all_folders"; then
  # The category of a step that other people can see, or nothing (spec "Guard rules", the queue). quiet_check.py reads
  # the whole command with shlex. It prints "unreadable" when it cannot read the command.
  queued_category="$(printf '%s' "$command_text" | python3 "$scripts_dir/lib/quiet_check.py" "${deploy_commands[@]}")" || queued_category="unreadable"  # a failed check queues the step
  [ "$queued_category" != unreadable ] || queued_category="unreadable command"
fi
if [ -n "$queued_category" ]; then queue_step "$queued_category"; exit 0; fi
# Retro P6: the name rules (evidence-delete.sh, gh pr merge, wstack-mode.sh, wStack.yaml) read command words only.
# quiet_check.py drops what no shell runs: comments, data heredoc bodies, commit messages, and echo, printf, and sed
# text when nothing pipes it into a shell. Text that it cannot read, or a failed call, stays whole (fail closed).
lower_into lower_command "$command_text"
name_text="$command_text"
if [[ "$lower_command" =~ evidence-delete|wstack-mode|wstack\.yaml|merge ]]; then
  name_text="$(printf '%s' "$command_text" | python3 "$scripts_dir/lib/quiet_check.py" --command-words)" \
    || name_text="$command_text"  # handled: a failed call reads the whole text, as before P6
fi
if [ "$name_text" = "$command_text" ]; then
  name_separated="$separated"
elif edit_in_place "$name_text"; then
  name_separated="${name_text//[&|;()<>]/$'\n'}"
else
  name_separated="$(split_segments "$name_text")" && name_separated="${name_separated%x}"
fi
lower_into lower_name_text "$name_text"
merge_named=0 evidence_named=0
while IFS= read -r segment; do
  [[ ! "$segment" =~ ${start}gh${cf_flags}${space}pr${cf_flags}${space}merge ]] || merge_named=1
  [[ ! "$segment" =~ ${start}[^[:space:]]*evidence-delete\.sh${optional_quote}([[:space:]]|$) ]] || evidence_named=1
done <<< "$name_separated"
# Rule 7 (design decision 5, rulings RF3a, RF3e to RF3h): wstack-mode.sh with an argument runs unasked only as
# status, init, or report, the whole segment in literal words. A mode or settings change names its own reason. Any other
# call is a form the guard cannot read. The mode files and the .wstack folder change only through the two mode scripts.
# Rule 7 comes before the kill switch, so the switch never lets Claude change a mode (ruling RF3h).
mode_script_call="^[[:space:]]*${command_prefix}${optional_quote}([^[:space:]]*/)?(wstack-mode|risk-record)\.sh${optional_quote}([[:space:]]|$)"
mode_call="wstack-mode\.sh${optional_quote}[[:space:]]+[^[:space:]]"
free_mode_call="^[[:space:]]*((bash|sh)[[:space:]]+)?${optional_quote}([^[:space:]]*/)?wstack-mode\.sh${optional_quote}[[:space:]]+(status|init|report([[:space:]]+--since[[:space:]]+[0-9][0-9TZ:.+-]*)?([[:space:]]+--cwd[[:space:]]+[A-Za-z0-9_./~-]+)?)[[:space:]]*$"
mode_word="${optional_quote}[[:space:]]+${optional_quote}"
settings_call="wstack-mode\.sh${mode_word}(away|here|night|day|auto|set|allow)${optional_quote}([[:space:]]|$)"
# The base names count as words only next to .wstack in the text (ruling RF3g): cd ~/.wstack && touch guard-off.
mode_file_word='(^|[^[:alnum:]_.-])(guard-off|risk-contract\.json)([^[:alnum:]_.-]|$)'
wstack_folder_move="${start}(rm|mv)[[:space:]].*\.wstack/?${optional_quote}([[:space:]]|$)"  # rm -rf ~/.wstack (RF3h)
text_outside_mode_scripts="" mode_reasons=""
add_mode_reason() { [[ "$mode_reasons" == *"$1"* ]] || mode_reasons+="$1"$'\n'; }
while IFS= read -r segment; do
  [[ "$segment" =~ $mode_script_call && "$segment" != *'`'* ]] || text_outside_mode_scripts+="$segment"$'\n'
  [[ ! "$segment" =~ $wstack_folder_move ]] || add_mode_reason "$mode_files_reason"
done <<< "$separated"
while IFS= read -r segment; do
  if [[ "$segment" =~ $mode_call && ! "$segment" =~ $free_mode_call ]]; then
    if [[ "$segment" =~ $settings_call ]]; then add_mode_reason "wStack: only the user changes the mode or the settings of a repository"
    else add_mode_reason "wStack: the guard cannot read this wstack-mode.sh call, so only the user runs it. To read the mode, run wstack-mode.sh status or report alone, as one command"
    fi
  fi
done <<< "$name_separated"
lower_into text_outside_mode_scripts "$text_outside_mode_scripts"
case "$text_outside_mode_scripts" in
  *.wstack/guard-off*|*risk-contract.json*)
    add_mode_reason "$mode_files_reason" ;;
esac
# wStack.yaml stays readable: a command that names it asks only with a redirect into a file or a program that
# can write files. 2>/dev/null and 2>&1 are not redirects into it. The whole name text counts, because the segments
# above drop the redirect target.
settings_write='(^|[^0-9>&])>([^&]|$)|(^|[^[:alnum:]_.-])(sed|perl|python|python3|ruby|node|tee|cp|mv|rm|ln|truncate|install|dd|ed|ex|vi|vim|nano|touch|chmod)([^[:alnum:]_.-]|$)'
if [[ "$lower_name_text" == *wstack.yaml* && "$lower_name_text" =~ $settings_write ]]; then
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
# allow_risk_move: the folder's entries cover a segment when each of its classes has an entry whose match, when given,
# matches that segment. A malformed entry is skipped by allow_risk_moves, so it never allows.
allow_covers() {  # <segment> <classes, joined by commas> <folder>
  local entries segment_class move match covered
  entries="$(allow_risk_moves "$3")"
  [ -n "$entries" ] || return 1
  for segment_class in ${2//,/ }; do
    covered=0
    while IFS=$'\t' read -r move match; do
      [ "$move" = "$segment_class" ] || continue
      if [ -z "$match" ] || [[ "$1" =~ $match ]]; then covered=1; break; fi
    done <<< "$entries"
    [ "$covered" = 1 ] || return 1
  done
}
# Every risky segment counts: the first reason names the step. Each one gets a rank: 0 runs, 1 the judge decides, 2 asks
# (queued at night), 3 queued. The strictest segment wins for the command. Only a plain command gets the grants of the
# hook cwd: scope solo and allow_risk_move.
first_reason="" undo=yes risky_rank=0 judge_mode=day run_mode="" run_by_audience=0 allow_note="" segment_index=0
while IFS= read -r segment; do
  segment_bases="${segment_base_list[segment_index]}"
  segment_index=$((segment_index + 1))
  reason="" step_class=""
  judge_segment "$segment"
  [ -n "$reason" ] || continue
  [ -n "$first_reason" ] || first_reason="$reason"
  case ",$step_class," in *,repo-delete,*|*,r2-delete,*) undo=no ;; esac
  if [ "$plain_command" = 0 ]; then  # no grant: queued if a target folder is night + team, the judge at night, else ask
    if any_folder_is "night team" "$all_folders"; then rank=3
    elif any_folder_is night "$all_folders"; then rank=1; judge_mode=night
    else rank=2; fi
  else
    read_folder "$cwd"
    case "$folder_mode $folder_audience" in
      "night team") rank=3; queue_folder="$cwd" ;;
      *" solo")
        if [ -z "$step_class" ]; then rank=1; [ "$folder_mode" = day ] || judge_mode=night
        else rank=0; run_by_audience=1; run_mode="$folder_mode"; fi ;;
      *)
        if [ -n "$step_class" ] && allow_covers "$segment" "$step_class" "$cwd"; then
          rank=0
          [ -n "$allow_note" ] || allow_note="wStack here: allow_risk_move ${step_class//,/ and } covers $reason. Undo: $(allow_risk_move_undo "${step_class%%,*}" "$cwd")"
        else rank=2; fi ;;
    esac
  fi
  [ "$rank" -le "$risky_rank" ] || risky_rank="$rank"
done <<< "$separated"
reason="$first_reason"

# Acts on the rank of the risky segments. 3 queues. 2 queues at night and returns by day for the caller to ask. 1 runs
# the judge. 0 records a scope solo step. Sets risky_allow_line for an allowed step.
# A --source night entry lists a step in the report. The audience or the night rules allow the step already, so a failed
# record never blocks it (ruling 3): errors.log names the failure.
risky_allow_line=""
risky_outcome() {  # <night|day>: the mode of the hook cwd
  local lookup_output judgment
  [ -n "$reason" ] || return 0  # expected: no risky step, so nothing to rate
  case "$risky_rank" in
    3) queue_step "$reason"; exit 0 ;;
    2) [ "$1" = day ] && return 0; queue_step "$reason"; exit 0 ;;
    1) [ "$1" = day ] || judge_mode=night
       # The judge decides a risky step that no rule places, with scope solo. A judgment is bound to the exact command
       # text and folder. lookup prints the decision as its last line, after any stderr line that names a corrupt contract.
       lookup_output="$(bash "$scripts_dir/risk-record.sh" lookup --cwd "$cwd" --command "$command_text" 2>&1)" \
         && judgment="${lookup_output##*$'\n'}" || judgment=none  # handled: no judgment means deny or ask below (fail closed), and the reason is logged
       if [ "$lookup_output" != "$judgment" ]; then
         wstack_log_error "guard.sh: risk-record.sh lookup in $cwd: $lookup_output" || echo "guard.sh: risk-record.sh lookup: $lookup_output" >&2  # logging must not block
       fi
       case "$judgment" in  # a proceed goes on; hold and stop deny; no judgment denies at night and asks by day
         proceed) ;;
         hold) emit_json deny "wStack $(work_mode_word "$judge_mode"): hold (level 2): $reason"; exit 0 ;;
         stop) emit_json deny "wStack $(work_mode_word "$judge_mode"): stop (level 3): $reason"; exit 0 ;;
         *) if [ "$judge_mode" = night ]; then
              emit_json deny "wStack away: no risk judgment for this step in folder $cwd. Run the wstack:risk-judge agent on it with that folder, then run it again."
            else
              emit ask "wStack guard: $reason. This step cannot be undone. Ask the user first."
            fi
            exit 0 ;;
       esac
       risky_allow_line="wStack $(work_mode_word "$judge_mode"): a proceed judgment covers $reason" ;;
    *) if [ "$run_by_audience" = 1 ]; then
         record_step night "$command_text" "$reason" "scope solo runs a risky step" --undo "$undo" --reach self || true  # handled: record_step logged the failure, and the step runs (ruling 3)
         risky_allow_line="wStack $(work_mode_word "$run_mode"): scope solo runs $reason"
       else
         risky_allow_line="$allow_note"
       fi ;;
  esac
}

read_folder "$cwd"  # the cached mode of the hook cwd: no second mode_with_source
# Night (spec "Guard rules"): the guard never asks. It allows or denies, then exits.
if [ "$folder_mode" = night ]; then
  hold_categories="" hold_lines="" run_categories="" allow_lines=""
  while IFS= read -r category; do
    case "$category" in
      "") ;;
      "a tree approval"|"a substitution approval"|"a stack hook change") run_categories+="${run_categories:+, }$category" ;;
      *) hold_lines+="wStack away: $category needs the user's own yes. $queue_note"$'\n'; hold_categories+="${hold_categories:+, }$category" ;;
    esac
  done <<< "$consent_categories"
  if [ -n "$hold_categories" ]; then hold_for_consent "$command_text" "$hold_categories" "$hold_lines$mode_reasons$docker_reason"; exit 0; fi
  if [ -n "$mode_reasons$docker_reason" ]; then emit_json deny "$(printf '%s' "$mode_reasons$docker_reason")"; exit 0; fi
  risky_outcome night
  [ -z "$risky_allow_line" ] || allow_lines+="$risky_allow_line"$'\n'
  if [ -n "$run_categories" ]; then
    record_step night "$command_text" "$run_categories" "away runs a /stack approval and lists it in the report" || true  # handled: record_step logged the failure, and the step runs (ruling 3)
    allow_lines+="wStack away: $run_categories runs and is listed in the report."$'\n'
  fi
  [ -n "$allow_lines" ] || exit 0  # expected: no risky step found
  emit_json allow "${allow_lines%$'\n'}"
  exit 0
fi

# Day in the hook cwd: a step that a night team repository sees is queued first. Then the stack rules ask. Then each
# risky segment follows its folder: scope solo runs, and scope team asks unless allow_risk_move names it.
if [ -n "$reason" ] && [ "$risky_rank" = 3 ]; then queue_step "$reason"; exit 0; fi
stack_reasons+="$mode_reasons"
if [ -n "$stack_reasons$subs_reasons" ]; then  # stack rules (1, 2, 5, 6, 7) show their own reasons, and any other risk
  [ -z "$reason" ] || stack_reasons+="wStack guard: $reason. This step cannot be undone."$'\n'
  # Rule 2 comes last: the prompt shows 9 lines (spike S-h), so its table rows never hide another reason.
  stack_reasons+="$subs_reasons"
  emit_json ask "${stack_reasons%$'\n'}"
  exit 0
fi
[ -n "$reason" ] || exit 0  # expected: no risky step found
risky_outcome day
if [ -n "$risky_allow_line" ]; then emit_json allow "$risky_allow_line"; exit 0; fi

emit ask "wStack guard: $reason. This step cannot be undone. Ask the user first."
