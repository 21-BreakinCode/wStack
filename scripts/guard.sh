#!/usr/bin/env bash
# Seat belt, not a wall: asks before non-undoable commands a cooperative agent might run by mistake.
set -euo pipefail

emit() {  # <decision> <reason>
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"%s","permissionDecisionReason":"%s"}}\n' "$1" "$2"
}

safe_git() {  # git that starts no program from the repo config (ruling R14)
  git -c core.fsmonitor=false -c core.hooksPath=/dev/null "$@"
}

if ! command -v jq >/dev/null 2>&1; then
  emit ask "wStack guard cannot parse the command: install jq"
  exit 0
fi
scripts_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$scripts_dir/lib/modes.sh"

input="$(cat)"
tool_name="$(printf '%s' "$input" | jq -r '.tool_name // ""' 2>/dev/null || true)"
command_text="$(printf '%s' "$input" | jq -r '.tool_input.command // ""' 2>/dev/null || true)"
cwd="$(printf '%s' "$input" | jq -r '.cwd // "."' 2>/dev/null || echo .)"
set -f  # word splitting below must not glob
records_reason="wStack: approval records change only through the approval scripts"
# The kill switch: rm ~/.wstack/guard-off to turn the guard back on. A Bash command meets it after the quiet mode check.
if [ "$tool_name" != "Bash" ] && guard_off; then exit 0; fi

# Rule 5 (spec sections 5 and 15): a Write or Edit into an approval record folder.
if [ "$tool_name" = "Write" ] || [ "$tool_name" = "Edit" ]; then
  file_path="$(printf '%s' "$input" | jq -r '.tool_input.file_path // ""' 2>/dev/null || true)"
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
  case "$resolved_path" in */.wstack/stacks/*/confirmed/*) emit ask "$records_reason" ;; esac
  exit 0
fi
[ "$tool_name" = "Bash" ] || exit 0
[ -n "$command_text" ] || exit 0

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
# gh writes that quiet mode holds: <command group>:<verbs>:<category>
gh_writes=("pr:create|comment|review|edit|merge|close|ready|reopen:a pull request write"
  "issue:create|comment|edit|close|reopen|delete|transfer|pin|unpin|lock|unlock:an issue write"
  "release:create|delete|delete-asset|edit|upload:a release write" "repo:create|delete|edit|rename|archive|fork:a repository write"
  "workflow:run:a workflow run" "run:rerun|cancel:a workflow run change" "secret:set|delete:a secret write"
  "variable:set|delete:a variable write" "label:create|edit|delete:a label write" "gist:create|edit|delete:a gist write")
# A word that every quiet category needs. Quiet mode reads the words of a segment only when its text has one.
quiet_trigger="${start}(git|gh|cf|jira|docker|curl|wget"
for deploy_command in "${deploy_commands[@]}"; do quiet_trigger+="|${deploy_command%% *}"; done
quiet_trigger+=")"

default_branch="$(safe_git -C "$cwd" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null || true)"
default_branch="${default_branch#origin/}"
if [ -n "$default_branch" ]; then default_branches=("$default_branch"); else default_branches=(main master); fi

# Judges the words of one "git ... push ..." segment. Returns 0 when risky.
push_is_risky() {  # <words...>, starting at the word "git"
  local word bare repo_dir="$cwd" current positional=0 seen_push=0 skip_next="" refspec_is_current=0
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
      --force*|--delete|--mirror|--all|-d|-f|+*|:*) return 0 ;;
      -*) [[ "$word" =~ ^-[a-zA-Z]*[fd][a-zA-Z]*$ ]] && return 0; continue ;;
    esac
    positional=$((positional + 1))
    [ "$positional" -ge 2 ] && case "$word" in HEAD|@) refspec_is_current=1 ;; esac
    for bare in "${default_branches[@]}"; do
      case "$word" in "$bare"|"refs/heads/$bare"|*":$bare"|*":refs/heads/$bare") return 0 ;; esac
    done
  done
  [ "$seen_push" = 1 ] || return 1
  if [ "$positional" -le 1 ] || [ "$refspec_is_current" = 1 ]; then  # no refspec, HEAD, or @: pushes the current branch
    case "$repo_dir" in /*) ;; *) repo_dir="$cwd/$repo_dir" ;; esac
    current="$(safe_git -C "$repo_dir" symbolic-ref --short HEAD 2>/dev/null || true)"
    for bare in "${default_branches[@]}"; do
      [ "$current" = "$bare" ] && return 0
      [ "$switches_to_default" = 1 ] && return 0  # an earlier segment switched to the default branch
    done
  fi
  return 1
}

# Read-only exemption. Off when the whole command can run text as code or fan out to another command.
exemption_allowed=1
runs_other_commands='(^|[^[:alnum:]_.-])(bash|sh|zsh|eval|source|xargs|parallel)([^[:alnum:]_-]|$)|-exec|`|\$[^A-Za-z0-9_]|>|(^|[[:space:]])\.[[:space:]]'
[[ "$command_text" =~ $runs_other_commands ]] && exemption_allowed=0
# One token of the exemption copy: a backslash escape, a double-quoted string, or a single-quoted string.
quoted_token="^([^\\\\\"']*)(\\\\.|\"([^\"\\\\]|\\\\.)*\"|'[^']*')"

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

# Sets $reason for one command segment.
judge_segment() {
  local segment="$1" deploy_command bare first_word
  for bare in "${default_branches[@]}"; do
    [[ "$segment" =~ ^[[:space:]]*${command_prefix}${optional_quote}([^[:space:]]*/)?git${optional_quote}${cf_flags}${space}(checkout|switch)([[:space:]]+-[^[:space:]]+)*${space}${optional_quote}${bare}${optional_quote}([^[:alnum:]_./-]|$) ]] && switches_to_default=1
  done
  if [[ "$segment" =~ ${start}gh${cf_flags}${space}pr${cf_flags}${space}merge ]]; then
    reason="a pull request merge"
  elif [[ "$segment" =~ ${start}gh${space}api.*pulls/[^[:space:]]+/merge ]]; then
    reason="a pull request merge through the API"
  elif [[ "$segment" =~ ${start}gh${cf_flags}${space}pr${cf_flags}${space}close.*([[:space:]]-d([[:space:]]|$)|--delete-branch) ]]; then
    reason="a pull request close with a remote branch delete"
  elif [[ "$segment" =~ ${start}gh${space}repo${space}delete ]]; then
    reason="a repository delete"
  elif [[ "$segment" =~ ${start}cf${cf_flags}${space}r2${cf_flags}${space}objects${cf_flags}${space}[a-z-]*delete ]]; then
    reason="an R2 object delete"
  elif [[ "$segment" =~ ${start}cf${cf_flags}${space}r2${cf_flags}${space}buckets${cf_flags}${space}delete ]]; then
    reason="an R2 bucket delete"
  elif [[ "$segment" =~ ${start}cf${cf_flags}${space}r2${cf_flags}${space}buckets${cf_flags}${space}jobs${cf_flags}${space}create ]]; then
    reason="an R2 bucket job (a prefixDelete job deletes objects or empties the bucket)"
  elif [[ "$segment" =~ ${start}[^[:space:]]*evidence-delete\.sh${optional_quote}([[:space:]]|$) && "$segment" != *"--dry-run"* ]]; then
    reason="an R2 evidence delete (evidence-delete.sh runs cf delete commands)"
  else
    for deploy_command in "${deploy_commands[@]}"; do
      if [[ "$segment" =~ ${start}${deploy_command// /$space} ]]; then
        reason="a deploy or publish ($deploy_command)"
        return 0
      fi
    done
    # shellcheck disable=SC2086
    set -- $segment
    while [ "$#" -gt 0 ]; do
      first_word="${1//[\'\"]/}"
      if [ "${first_word##*/}" = "git" ] && push_is_risky "$@"; then
        reason="a git push to the default branch, a force push, or a remote delete"
        break
      fi
      shift
    done
  fi
  return 0
}

# Sets quiet_words to the shell words of one segment, read by xargs as rule 1 reads them. If xargs cannot read the
# segment (a separator cut a quote in two), quiet_words holds its plain words without quote characters, and quiet_loose=1.
read_quiet_words() {  # <segment>
  local word_lines word
  quiet_words=() quiet_loose=0
  # shellcheck disable=SC2206
  if [[ "$1" != *[\'\"\\]* ]]; then quiet_words=($1); return 0; fi
  if word_lines="$(printf '%s\n' "$1" | xargs printf '%s\n' 2>/dev/null)"; then
    while IFS= read -r word; do quiet_words+=("$word"); done <<< "$word_lines"
  else
    word="${1//[\'\"\\]/}" quiet_loose=1
    # shellcheck disable=SC2206
    quiet_words=($word)
  fi
}

# Prints the category of a step that other people can see, or nothing (design "The guard in each mode").
quiet_category() {  # <segment>
  local words_text word entry i j dry loose names_local=0 deploy_command verb_end='([^[:alnum:]_-]|$)'
  local write_method="(POST|PUT|PATCH|DELETE|post|put|patch|delete)"
  read_quiet_words "$1"; [ "${#quiet_words[@]}" -gt 0 ] || return 0
  local -a words=("${quiet_words[@]}"); loose="$quiet_loose" words_text="${words[*]}"
  for word in "${words[@]}"; do  # a quoted command, as in bash -c "git push"
    [[ "$word" == *[[:space:]]* && "${word//[\'\"\\]/}" =~ $quiet_trigger ]] || continue
    word="$(quiet_category "$word")"; [ -z "$word" ] || { echo "$word"; return 0; }
  done
  for ((i = 0; i < ${#words[@]}; i++)); do  # git, its global options, then the subcommand
    [ "${words[i]##*/}" = git ] || continue
    j=$((i + 1))
    while [ "$j" -lt "${#words[@]}" ]; do
      case "${words[j]}" in -C|-c|--git-dir|--work-tree|--namespace) j=$((j + 2)) ;; -*) j=$((j + 1)) ;; *) break ;; esac
    done
    # With a cut quote, a git call that ends after its options can hide a quoted path and then a push.
    if [ "$j" -ge "${#words[@]}" ]; then [ "$loose" = 0 ] || [ "$j" = $((i + 1)) ] || { echo "a git push"; return 0; }; continue; fi
    [ "${words[j]}" = push ] || continue
    dry=0; for word in "${words[@]:j+1}"; do case "$word" in '#'*) break ;; --dry-run|-n) dry=1 ;; esac; done
    [ "$dry" = 1 ] || { echo "a git push"; return 0; }
  done
  for entry in "${gh_writes[@]}"; do
    word="${entry#*:}"
    if [[ "$words_text" =~ ${start}gh${cf_flags}${space}${entry%%:*}${cf_flags}${space}(${word%%:*})$verb_end ]]; then echo "${entry##*:}"; return 0; fi
  done
  if [[ "$words_text" =~ ${start}gh${cf_flags}${space}api([[:space:]]|$) && "$words_text" =~ [[:space:]]((-X|--method)[[:space:]=]*${write_method}|-[fF]|--field|--raw-field|--input) ]]; then
    echo "a GitHub API write"
  elif [[ "$words_text" =~ ${start}cf${cf_flags}${space}r2${cf_flags}${space}objects${cf_flags}${space}(put|[a-z-]*delete)$verb_end ]]; then
    echo "an R2 object write"
  elif [[ "$words_text" =~ ${start}jira\.py${space}(create|update|comment|comment-edit|link|unlink)([[:space:]]|$) ]]; then
    echo "a Jira write"
  elif [[ "$words_text" =~ ${start}docker(-compose|${cf_flags}${space}(image|compose))${cf_flags}${space}push$verb_end \
    || ( "$words_text" =~ ${start}docker${cf_flags}${space}(buildx${cf_flags}${space})?build([[:space:]]|$) && "$words_text" =~ [[:space:]]--push([[:space:]=]|$) ) ]]; then
    echo "an image push"
  elif [[ ( "$words_text" =~ ${start}curl[[:space:]] && "$words_text" =~ [[:space:]](-[a-zA-Z]*[dFT]|--data|--form|--upload-file|--json|(-[a-zA-Z]*X|--request)[[:space:]=]*${write_method}) ) \
    || ( "$words_text" =~ ${start}wget[[:space:]] && "$words_text" =~ [[:space:]]--(post-|body-|method[[:space:]=]*${write_method}) ) ]]; then
    # A write to this machine only is not visible. shortcut: a bare host name without :// is not checked, add one if it matters.
    for word in "${words[@]}"; do
      if [[ "$word" =~ ^([a-z]+://)?(localhost|127\.0\.0\.1|\[::1\])(:[0-9]+)?(/|$) ]]; then names_local=1
      elif [[ "$word" == *://* ]]; then names_local=0; break; fi
    done
    [ "$names_local" = 1 ] || echo "an HTTP write"
  else
    for deploy_command in "${deploy_commands[@]}"; do
      if [[ "$segment" =~ ${start}${deploy_command// /$space} ]]; then echo "a deploy or publish ($deploy_command)"; return 0; fi
    done
  fi
}

# Rule 1 (spec section 5): the reason for a tree approval, from plan.json and git. Never fetches.
tree_approval_reason() {  # <segment>
  local word stack_id="" tree="" task_id="" seen_script=0 next="" plan app branch sha default counts status_lines state reason_text
  local -a words=()
  # xargs splits the words with their shell quotes, without running them.
  while IFS= read -r word; do words+=("$word"); done < <(printf '%s\n' "$1" | xargs printf '%s\n' 2>/dev/null || true)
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
  [[ "$stack_id" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] && [ -n "$tree" ] && [ -f "$plan" ] || { echo "unknown tree"; return 0; }
  app="$(jq -r --arg tree "$tree" '[(.services // {} | to_entries[] | select(.value.chosen_tree == $tree) | .key),
    (.env_repo // {} | select(.chosen_tree == $tree) | .app)] | .[0] // empty' "$plan" 2>/dev/null || true)"
  [ -n "$app" ] || { echo "unknown tree"; return 0; }  # git runs only on a tree that plan.json names
  sha="$(safe_git -C "$tree" rev-parse --short HEAD 2>/dev/null || true)"
  [ -n "$sha" ] || { echo "unknown tree"; return 0; }
  branch="$(safe_git -C "$tree" symbolic-ref --short -q HEAD 2>/dev/null || echo "(detached)")"
  default="$(safe_git -C "$tree" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null || true)"
  default="${default#origin/}"
  counts="$(safe_git -C "$tree" rev-list --left-right --count "origin/$default...HEAD" 2>/dev/null || echo "? ?")"
  state=dirty  # also when git status fails
  if status_lines="$(safe_git --no-optional-locks -C "$tree" status --porcelain 2>/dev/null)" && [ -z "$status_lines" ]; then state=clean; fi
  reason_text="wStack stack $stack_id: approve tree $tree of $app: branch $branch, sha $sha, ${counts##*[[:space:]]} ahead / ${counts%%[[:space:]]*} behind origin/${default:-?}, $state"
  [ -z "$task_id" ] || reason_text+=$'\n'"task-scoped for task $task_id: covers later fast-forward commits on $branch until the task ends"
  printf '%s\n' "$reason_text"
}

# Rule 2 (spec section 8, rulings R33 and R58): the reason for a substitution table approval. Reads the table file only.
subs_approval_reason() {  # <segment>
  local word stack_id sha table_file table_text digest line rows=0 seen_script=0
  local -a words=() args=()
  local mismatch="wStack: table file does not match the hash"
  while IFS= read -r word; do words+=("$word"); done < <(printf '%s\n' "$1" | xargs printf '%s\n' 2>/dev/null || true)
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
  if [[ ! "$stack_id" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || [ ! -f "$table_file" ]; then echo "$mismatch"; return 0; fi
  # One read for the hash and the rows. The x keeps the trailing new lines that $( ) drops.
  table_text="$(cat "$table_file" && printf x)" || { echo "$mismatch"; return 0; }
  table_text="${table_text%x}"
  digest="$(printf '%s' "$table_text" | shasum -a 256 2>/dev/null || true)"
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

# Prints the text with one segment per line, then an x that keeps trailing new lines through $( ).
# tr is linear: bash 3.2 takes seconds for ${text//[&|;()<>]/...} on a command with hundreds of separators.
split_segments() {  # <text>
  printf '%sx' "$1" | LC_ALL=C tr '&|;()<>' '\n\n\n\n\n\n\n' || printf '%sx' "${1//[&|;()<>]/$'\n'}"
}

switches_to_default=0
separated="$(split_segments "$command_text")" && separated="${separated%x}"
# The exemption holds only when every segment reads: text in one segment can reach another through a pipe or a loop variable.
if [ "$exemption_allowed" = 1 ]; then
  # A separator inside quotes splits nothing, so grep -E "a|gh pr merge" is one segment. Only this check reads the copy.
  # One line only: a quote in a comment or a heredoc body is plain text, and it can pair with a later quote.
  exemption_text="" rest="$command_text"
  while [[ "$rest" != *$'\n'* && "$rest" =~ $quoted_token ]]; do
    token="${BASH_REMATCH[2]}"
    [[ "$token" == \\* ]] || token="${token//[&|;()<>]/ }"
    exemption_text+="${BASH_REMATCH[1]}$token"
    rest="${rest:${#BASH_REMATCH[0]}}"
  done
  exemption_text+="$rest"
  exemption_segments="$(split_segments "$exemption_text")" && exemption_segments="${exemption_segments%x}"
  while IFS= read -r segment; do
    [[ "$segment" =~ ^[[:space:]]*(done|fi|\})?[[:space:]]*$ ]] && continue
    is_read_only_segment "$segment" || { exemption_allowed=0; break; }
  done <<< "$exemption_segments"
  [ "$exemption_allowed" = 0 ] || exit 0
fi
# Quiet mode comes before the kill switch, so the switch never lets a visible step through.
held_category="" quiet_reads=0
if quiet_on; then
  while IFS= read -r segment; do
    [[ "${segment//[\'\"\\]/}" =~ $quiet_trigger ]] || continue  # skips a subshell for each segment
    # A read starts a few processes. Past 100 reads, hold the command unread, well before the 10 s hook timeout.
    quiet_reads=$((quiet_reads + 1))
    [ "$quiet_reads" -le 100 ] || { held_category="a command too long to read in time"; break; }
    held_category="$(quiet_category "$segment")"
    [ -z "$held_category" ] || break
  done <<< "$separated"
fi
if [ -n "$held_category" ]; then
  held_reason="wStack quiet mode: held $held_category. It waits in the held list: run wstack-mode.sh report."
  bash "$scripts_dir/risk-record.sh" --source quiet --cwd "$cwd" --command "$command_text" --category "$held_category" \
    --reason "quiet mode holds a step that other people can see" >/dev/null 2>&1 \
    || held_reason="wStack quiet mode: held $held_category. The record in the held list failed, so note this step yourself."
  emit deny "$held_reason"
  exit 0
fi
guard_off && exit 0
# An approval script in command position. Rule 5 exempts such a segment. Rule 2 shows table rows only for it.
script_call_start="^[[:space:]]*${command_prefix}${optional_quote}([^[:space:]]*/)?stack-confirm-"
approval_script_call="${script_call_start}(tree|subs)\.sh${optional_quote}([[:space:]]|$)"
subs_script_call="${script_call_start}subs\.sh${optional_quote}([[:space:]]|$)"
# Rule 2 triggers on the name anywhere, so every segment that rule 5 exempts as a subs call asks (ruling R32).
stack_reasons="" subs_calls=0 subs_segment="" subs_reasons=""
while IFS= read -r segment; do
  [[ "$segment" =~ ${start}[^[:space:]]*stack-confirm-tree\.sh${optional_quote}([[:space:]]|$) ]] && stack_reasons+="$(tree_approval_reason "$segment")"$'\n'
  [[ "$segment" =~ ${start}[^[:space:]]*stack-confirm-subs\.sh${optional_quote}([[:space:]]|$) ]] && subs_calls=$((subs_calls + 1)) && subs_segment="$segment"
done <<< "$separated"
# Ruling R57: a second table would start past the 9 lines that the prompt shows, so more calls show no rows.
if [ "$subs_calls" -gt 1 ]; then
  subs_reasons="wStack: one substitution approval per command (this command has $subs_calls)"$'\n'
elif [ "$subs_calls" = 1 ]; then
  subs_reasons="$(subs_approval_reason "$subs_segment")"$'\n'
fi
# Rule 5: a command that names the record folder outside the approval scripts.
# Rule 6 (spec section 12, ruling R15): raw Docker output while a stack is up. Global flags count, as for cf.
docker_word="${cf_flags}${space}${optional_quote}"
raw_docker_command="${start}docker(${docker_word}(container|compose)${optional_quote}|-compose)?${docker_word}(logs|exec|cp|inspect|attach)${optional_quote}([^[:alnum:]_-]|$)"
compose_run_command="${start}docker(${docker_word}compose${optional_quote}|-compose)${docker_word}run${optional_quote}([^[:alnum:]_-]|$)"
text_outside_approvals="" runs_raw_docker=0
while IFS= read -r segment; do
  [[ "$segment" =~ $raw_docker_command || "$segment" =~ $compose_run_command ]] && runs_raw_docker=1
  # A backtick runs a command inside the segment, so that segment is never exempt. "$(" is split on "(" above.
  [[ "$segment" =~ $approval_script_call && "$segment" != *'`'* ]] || text_outside_approvals+="$segment"$'\n'
done <<< "$separated"
if [[ "$text_outside_approvals" == *.wstack/stacks/* && "$text_outside_approvals" == *confirmed* ]]; then
  stack_reasons+="$records_reason"$'\n'
fi
if [ "$runs_raw_docker" = 1 ]; then
  while IFS= read -r plan_file; do
    jq -e '.status == "up"' "$plan_file" >/dev/null 2>&1 || continue
    stack_reasons+="wStack: a stack is up; use scripts/stack-logs.sh for redacted logs"$'\n'
    break
  done < <(find "$HOME/.wstack/stacks" -mindepth 2 -maxdepth 2 -name plan.json 2>/dev/null)
fi
reason=""
while IFS= read -r segment; do
  judge_segment "$segment"
  [ -z "$reason" ] || break
done <<< "$separated"

if [ -n "$stack_reasons$subs_reasons" ]; then  # stack rules (1, 2, 5, 6) show their own reasons, and any other risk
  [ -z "$reason" ] || stack_reasons+="wStack guard: $reason. This step cannot be undone."$'\n'
  # Rule 2 comes last: the prompt shows 9 lines (spike S-h), so its table rows never hide another reason.
  stack_reasons+="$subs_reasons"
  jq -cn --arg reason "${stack_reasons%$'\n'}" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "ask", permissionDecisionReason: $reason}}'
  exit 0
fi
[ -n "$reason" ] || exit 0

emit ask "wStack guard: $reason. This step cannot be undone. Ask the user first."
