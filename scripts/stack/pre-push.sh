#!/usr/bin/env bash
# wstack pre-push hook
# Blocks a push whose tree has no full pass stamp from a wStack stack.
# Self-contained: it calls no wStack script, because the plugin cache folder changes with each version.
set -euo pipefail

if ! command -v python3 >/dev/null 2>&1; then
  echo "wstack pre-push: python3 is missing, so the stack check cannot run. Bypass with WSTACK_STACK_CHECK=skip" >&2
  exit 1
fi
if [ "${WSTACK_STACK_CHECK:-}" = "skip" ]; then
  exit 0
fi

common_dir="$(git rev-parse --path-format=absolute --git-common-dir)"
zero_sha="0000000000000000000000000000000000000000"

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
    except (OSError, ValueError):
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
sys.exit(1)
' "$common_dir" "$1" "$2"
}

miss_found=0
while read -r local_ref local_sha _remote_ref _remote_sha; do
  [ "$local_sha" = "$zero_sha" ] && continue
  case "$local_ref" in refs/heads/*) ;; *) continue ;; esac
  tree_id="$(git rev-parse "${local_sha}^{tree}")"
  if ! report="$(check_branch "${local_ref#refs/heads/}" "$tree_id")"; then
    miss_found=1
    echo "wstack pre-push: no passing stack run for $local_ref" >&2
    echo "$report" >&2
  fi
done

if [ "$miss_found" -eq 0 ]; then
  exit 0
fi
if ( : </dev/tty ) 2>/dev/null; then
  printf 'push anyway? [y/N] ' >/dev/tty
  read -r answer </dev/tty || answer=""
  case "$answer" in y|Y) exit 0 ;; esac
  exit 1
fi
echo "wstack pre-push: blocked, no terminal to ask. Bypass with WSTACK_STACK_CHECK=skip" >&2
exit 1
