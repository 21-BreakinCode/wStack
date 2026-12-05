# Sourced by inbox-post.sh and inbox-read.sh. Calls one Plannotator Inbox action.
# WSTACK_PLANNOTATOR names the plannotator binary (tests use a fake). Else plannotator on PATH.
# inbox_call <action> <json>: prints the JSON result on stdout.
# Exit 3 when plannotator is missing or the Inbox is off, with the fix on stderr. Exit 1 with the Inbox error on stderr otherwise.

inbox_install_hint='Install it: curl -fsSL https://plannotator.ai/install.sh | bash, then in Claude Code run /plugin marketplace add backnotprop/plannotator and /plugin install plannotator@plannotator, restart Claude Code, and run plannotator inbox once.'

inbox_call() {
  local action="$1" json="$2" plannotator="${WSTACK_PLANNOTATOR:-plannotator}" result error_file status=0
  if ! command -v "$plannotator" >/dev/null; then  # handled: the next line names the fix and exits 3
    echo "inbox: plannotator is not installed, so the Plannotator Inbox cannot show this. $inbox_install_hint" >&2
    return 3
  fi
  error_file="$(mktemp "${TMPDIR:-/tmp}/wstack-inbox.XXXXXX")"
  result="$(printf '%s' "$json" | "$plannotator" inbox call "$action" - 2>"$error_file")" || status=$?
  if [ "$status" -ne 0 ]; then
    case "$(head -n 1 "$error_file")" in
      inbox_not_running:*) echo "inbox: the Plannotator Inbox is off. Run plannotator inbox once to turn it on." >&2; rm -f "$error_file"; return 3 ;;
    esac
    echo "inbox: plannotator inbox call $action failed (exit $status): $(cat "$error_file")" >&2
    rm -f "$error_file"
    return 1
  fi
  rm -f "$error_file"
  printf '%s\n' "$result"
}
