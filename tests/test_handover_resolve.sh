#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
org_script="$repo_root/scripts/handover/resolve-org.sh"
service_script="$repo_root/scripts/handover/resolve-service.sh"
fixtures="$repo_root/tests/fixtures/handover"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
# Physical path, so it equals what git prints.
export HOME="$(cd "$work_dir" && pwd -P)"
export LIFEOS_ROOT="$HOME/My Vault"
mkdir -p "$LIFEOS_ROOT/01Project/Acme" "$LIFEOS_ROOT/01Project/BreakinCode"
acme_init="$LIFEOS_ROOT/01Project/Acme/handover_handler__initiation.md"
cp "$fixtures/initiation-block.md" "$acme_init"
echo '| my-svc | $HOME/Projects/Acme/my svc | Services/my-svc |' >> "$acme_init"
cat > "$LIFEOS_ROOT/01Project/BreakinCode/handover_handler__initiation.md" <<'INIT'
---
org: BreakinCode
workspace_root: $HOME/Projects/BreakinCode
github_orgs: [21-BreakinCode]
---
INIT

make_repo() {  # <path> [remote]
  mkdir -p "$1"
  git -C "$1" init -q
  git -C "$1" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
  if [ -n "${2:-}" ]; then git -C "$1" remote add origin "$2"; fi
}
org_rc() { set +e; org_out="$(cd "$1" && bash "$org_script" 2>/dev/null)"; org_status=$?; set -e; }
service_rc() { set +e; service_out="$(bash "$service_script" "$@" 2>/dev/null)"; service_status=$?; set -e; }

make_repo "$HOME/elsewhere/svc" git@github.com:acme/svc.git
org_rc "$HOME/elsewhere/svc"
assert "org from remote, block list" '[ "$org_status" = 0 ] && [ "$org_out" = Acme ]'

make_repo "$HOME/elsewhere/wstack" https://github.com/21-BreakinCode/wStack.git
org_rc "$HOME/elsewhere/wstack"
assert "org from remote, inline list" '[ "$org_out" = BreakinCode ]'

make_repo "$HOME/Projects/Acme/x"
org_rc "$HOME/Projects/Acme/x"
assert "org from workspace_root" '[ "$org_out" = Acme ]'

git -C "$HOME/Projects/Acme/x" worktree add -q "$HOME/.herdr/worktrees/x/feat" -b feat
org_rc "$HOME/.herdr/worktrees/x/feat"
assert "org inside a worktree" '[ "$org_out" = Acme ]'

make_repo "$HOME/other/y"
org_rc "$HOME/other/y"
assert "org no match" '[ "$org_status" = 1 ]'

mkdir -p "$work_dir/novault"
set +e; (cd "$HOME/other/y" && LIFEOS_ROOT="$work_dir/novault" bash "$org_script" >/dev/null 2>&1); no_vault_status=$?; set -e
assert "vault unreachable exits 3" '[ "$no_vault_status" = 3 ]'

make_repo "$HOME/Projects/Acme/my svc"
service_rc "$HOME/Projects/Acme/my svc" Acme
assert "service with a space" '[ "$service_out" = "my-svc|Services/my-svc" ]'

git -C "$HOME/Projects/Acme/my svc" worktree add -q "$HOME/.herdr/worktrees/my svc/feat" -b feat
service_rc "$HOME/.herdr/worktrees/my svc/feat" Acme
assert "service inside a worktree" '[ "$service_out" = "my-svc|Services/my-svc" ]'

make_repo "$HOME/Projects/Acme/z"
service_rc "$HOME/Projects/Acme/z" Acme
assert "service not mapped" '[ "$service_status" = 1 ]'

service_rc "$HOME/Projects/Acme/z" Nope
assert "initiation missing" '[ "$service_status" = 2 ]'

set +e; (cd "$HOME/other/y" && env -u LIFEOS_ROOT bash "$org_script" >/dev/null 2>&1); unset_org_status=$?
env -u LIFEOS_ROOT bash "$service_script" "$HOME/other/y" Acme >/dev/null 2>&1; unset_service_status=$?; set -e
assert "resolve-org LIFEOS_ROOT unset exits 3" '[ "$unset_org_status" = 3 ]'
assert "resolve-service LIFEOS_ROOT unset exits 3" '[ "$unset_service_status" = 3 ]'

parse_script="$repo_root/scripts/handover/parse-mapping.sh"
empty_rows="$(bash "$parse_script" "$fixtures/initiation-empty.md")"
acme_rows="$(bash "$parse_script" "$fixtures/initiation-acme.md" | wc -l | tr -d ' ')"
assert "parse-mapping on empty table" '[ -z "$empty_rows" ]'
assert "parse-mapping on acme fixture" '[ "$acme_rows" = 2 ]'
finish
