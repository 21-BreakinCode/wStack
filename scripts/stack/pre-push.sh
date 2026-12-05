#!/usr/bin/env bash
# wstack pre-push hook
# Blocks a push whose tree has no full pass stamp from a wStack stack.
# Self-contained: it calls no wStack script, because the plugin cache folder changes with each version.
# Exit 0 allows the push. Exit 1 blocks it, with a message of its own.
set -euo pipefail

if [ "${WSTACK_STACK_CHECK:-}" = "skip" ]; then
  exit 0
fi

fail() {
  echo "wstack pre-push: $1" >&2
  exit 1
}

# Prints the branch that a ref line pushes, or nothing when it pushes no branch.
branch_of_line() {  # <local ref> <remote ref>
  case "$1" in
    refs/heads/*) echo "${1#refs/heads/}"; return 0 ;;
    HEAD) git symbolic-ref -q --short HEAD && return 0 ;;
  esac
  case "$2" in refs/heads/*) echo "${2#refs/heads/}" ;; esac
  return 0
}

# Prints the miss report for one pushed branch and exits 1. Exits 0 on a pass.
check_branch() {
  python3 -I -c '
import json, os, sys
common_dir, branch, tree_id = sys.argv[1:4]
root = os.path.join(os.environ["HOME"], ".wstack", "stacks")
def load(path):
    try:
        with open(path, encoding="utf-8") as handle:
            return json.load(handle)
    except FileNotFoundError:  # expected: no index file means no stack
        return {}
    except (OSError, ValueError) as error:  # handled: names the file on stderr, then fails open
        print("wstack pre-push: cannot read %s, so it checks no stack: %s" % (path, error), file=sys.stderr)
        return {}
stack_ids = sorted(s for s, b in load(os.path.join(root, "index.json")).get(common_dir, {}).items() if b == branch)
if not stack_ids:
    sys.exit(0)
misses = []
for stack_id in stack_ids:
    stamp = load(os.path.join(root, stack_id, "stamp.json"))
    entry = stamp.get("repos", {}).get(common_dir, {})
    if entry.get("tree_id") == tree_id and entry.get("scope") == "full":
        sys.exit(0)
    misses.append((stack_id, stamp.get("run") or "no passing run", entry))
for stack_id, run, entry in misses:
    print("stack: " + stack_id)
    print("  last passing run: " + run)
    print("  pushed tree id:   " + tree_id)
    print("  stamped tree id:  " + str(entry.get("tree_id") or "none"))
    if entry.get("scope") == "partial":
        print("  stamp scope is partial, stub edges:")
        for edge in entry.get("stub_edges", []):
            print("    " + " -> ".join(edge))
sys.exit(3)
' "$common_dir" "$1" "$2"
}

pushed_branches=()
pushed_shas=()
while read -r local_ref local_sha remote_ref _remote_sha; do
  case "$local_sha" in *[!0]*) ;; *) continue ;; esac  # a delete is all zeros, of any length
  branch="$(branch_of_line "$local_ref" "$remote_ref")"
  [ -n "$branch" ] || continue
  pushed_branches+=("$branch")
  pushed_shas+=("$local_sha")
done
if [ "${#pushed_branches[@]}" -eq 0 ]; then
  exit 0
fi

command -v python3 >/dev/null 2>&1 || fail "python3 is missing, so the stack check cannot run. Bypass with WSTACK_STACK_CHECK=skip" # handled: fail names python3 and the bypass
common_dir="$(git rev-parse --path-format=absolute --git-common-dir)" || fail "git rev-parse failed for the common dir"
default_branch="$(git symbolic-ref -q --short refs/remotes/origin/HEAD || true)" # expected: no origin/HEAD is normal
default_branch="${default_branch#origin/}"

miss_found=0
index=0
for branch in "${pushed_branches[@]}"; do
  local_sha="${pushed_shas[$index]}"
  index=$((index + 1))
  [ "$branch" = "$default_branch" ] && continue
  tree_id="$(git rev-parse "${local_sha}^{tree}")" || fail "git rev-parse failed for $local_sha"
  status=0
  report="$(check_branch "$branch" "$tree_id" 2>&1)" || status=$?
  if [ "$status" -eq 3 ]; then
    miss_found=1
    echo "wstack pre-push: no passing stack run for branch $branch" >&2
    echo "$report" >&2
  elif [ "$status" -ne 0 ]; then
    fail "the stack check failed with status $status: $report"
  elif [ -n "$report" ]; then
    echo "$report" >&2 # a pass can still carry a warning from the check
  fi
done

if [ "$miss_found" -eq 0 ]; then
  exit 0
fi
if ( : </dev/tty ) 2>/dev/null; then # expected: no terminal is normal
  printf 'push anyway? [y/N] ' >/dev/tty
  read -r answer </dev/tty || answer=""
  case "$answer" in y|Y) exit 0 ;; esac
  exit 1
fi
fail "blocked, no terminal to ask. Bypass with WSTACK_STACK_CHECK=skip"
