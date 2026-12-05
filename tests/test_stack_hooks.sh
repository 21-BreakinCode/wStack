#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"; mkdir -p "$HOME/.wstack/stacks"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
hook="$repo_root/scripts/stack/pre-push.sh"
installer="$repo_root/scripts/stack-hooks.sh"
stacks="$HOME/.wstack/stacks"
zero_sha="0000000000000000000000000000000000000000"

make_repo() {  # <name> <branch> -> repo on <branch> with one commit; main exists
  git init -q -b main "$work_dir/$1"
  echo content > "$work_dir/$1/file.txt"
  git -C "$work_dir/$1" add file.txt
  git -C "$work_dir/$1" commit -q -m first
  git -C "$work_dir/$1" checkout -q -b "$2"
  echo more >> "$work_dir/$1/file.txt"
  git -C "$work_dir/$1" commit -q -am second
}
common_of() { git -C "$1" rev-parse --path-format=absolute --git-common-dir; }
detached() { perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' -- "$@"; }  # no controlling terminal, so /dev/tty never opens
run_hook() {  # <repo> <stdin text> -> exit status; output in $hook_output
  hook_output="$(cd "$1" && printf '%s\n' "$2" | detached env -u WSTACK_STACK_CHECK /bin/bash "$hook" origin url 2>&1)" && return 0 || return $?
}
ref_line() { printf 'refs/heads/%s %s refs/heads/%s %s\n' "$2" "$(git -C "$1" rev-parse "$2")" "$2" "$zero_sha"; }

# --- hook ---
make_repo repo-a feature-a
common_a="$(common_of "$work_dir/repo-a")"
tree_a="$(git -C "$work_dir/repo-a" rev-parse 'feature-a^{tree}')"
printf '{"%s": {"example-service-1": "feature-a"}}' "$common_a" > "$stacks/index.json"
mkdir -p "$stacks/example-service-1"
write_stamp() {  # <scope> <tree id>
  printf '{"run": "2026-11-29T01:02:03Z", "repos": {"%s": {"app": "worker-a", "tree_id": "%s", "branch": "feature-a", "scope": "%s", "stub_edges": [["worker-a", "client-c"]]}}}' \
    "$common_a" "$2" "$1" > "$stacks/example-service-1/stamp.json"
}

git -C "$work_dir/repo-a" branch other-branch
status=0; run_hook "$work_dir/repo-a" "$(ref_line "$work_dir/repo-a" other-branch)" || status=$?
assert "an unrelated branch passes" '[ "$status" -eq 0 ]'

write_stamp full "$tree_a"
status=0; run_hook "$work_dir/repo-a" "$(ref_line "$work_dir/repo-a" feature-a)" || status=$?
assert "a tree id in a full stamp passes" '[ "$status" -eq 0 ]'

write_stamp partial "$tree_a"
status=0; run_hook "$work_dir/repo-a" "$(ref_line "$work_dir/repo-a" feature-a)" || status=$?
assert "a partial stamp is a miss" '[ "$status" -eq 1 ]'
assert "the miss lists the stub edge" 'grep -qF "worker-a -> client-c" <<< "$hook_output"'
assert "the miss names the stack id and the run time" 'grep -qF example-service-1 <<< "$hook_output" && grep -qF 2026-11-29T01:02:03Z <<< "$hook_output"'
assert "the miss shows the pushed and stamped tree ids" '[ "$(grep -cF "$tree_a" <<< "$hook_output")" -ge 2 ]'
assert "a miss with no terminal names the bypass" 'grep -qF WSTACK_STACK_CHECK=skip <<< "$hook_output"'

write_stamp full "0000000000000000000000000000000000000001"
status=0; run_hook "$work_dir/repo-a" "$(ref_line "$work_dir/repo-a" feature-a)" || status=$?
assert "a different stamped tree id is a miss" '[ "$status" -eq 1 ]'
rm "$stacks/example-service-1/stamp.json"
status=0; run_hook "$work_dir/repo-a" "$(ref_line "$work_dir/repo-a" feature-a)" || status=$?
assert "no stamp file is a miss that says no passing run" '[ "$status" -eq 1 ] && grep -qF "no passing run" <<< "$hook_output"'

delete_line="$(printf 'refs/heads/feature-a %s refs/heads/feature-a %s' "$zero_sha" "$(git -C "$work_dir/repo-a" rev-parse feature-a)")"
status=0; run_hook "$work_dir/repo-a" "$delete_line" || status=$?
assert "a delete ref passes" '[ "$status" -eq 0 ]'

tag_line="$(printf 'refs/tags/v1 %s refs/tags/v1 %s' "$(git -C "$work_dir/repo-a" rev-parse feature-a)" "$zero_sha")"
status=0; run_hook "$work_dir/repo-a" "$tag_line" || status=$?
assert "a ref outside refs/heads/ passes (R108)" '[ "$status" -eq 0 ]'

two_refs="$(ref_line "$work_dir/repo-a" other-branch)
$(ref_line "$work_dir/repo-a" feature-a)"
status=0; run_hook "$work_dir/repo-a" "$two_refs" || status=$?
assert "two refs, one unrelated and one a miss, exit 1" '[ "$status" -eq 1 ]'

hook_input="$work_dir/refs.txt"; ref_line "$work_dir/repo-a" feature-a > "$hook_input"
run_with_tty() {  # <answer> -> exit status
  (cd "$work_dir/repo-a" && (sleep 1; printf "%s\n" "$1"; sleep 1) | script -q /dev/null /bin/bash -c "/bin/bash '$hook' origin url < '$hook_input'") >/dev/null 2>&1
}
status=0; run_with_tty y || status=$?
assert "a miss with a terminal and answer y exits 0" '[ "$status" -eq 0 ]'
status=0; run_with_tty n || status=$?
assert "a miss with a terminal and answer n exits 1" '[ "$status" -eq 1 ]'

# R107: no python3 -> one line that names the bypass, exit 1
no_python_bin="$work_dir/no-python-bin"; mkdir -p "$no_python_bin"
for tool in git dirname cat; do ln -s "$(command -v "$tool")" "$no_python_bin/$tool"; done
status=0; hook_output="$(cd "$work_dir/repo-a" && printf '%s\n' "$(ref_line "$work_dir/repo-a" feature-a)" | env -u WSTACK_STACK_CHECK PATH="$no_python_bin" /bin/bash "$hook" 2>&1)" || status=$?
assert "no python3 and a branch line: exit 1 with one line naming the bypass (R107, R124)" '[ "$status" -eq 1 ] && [ "$(wc -l <<< "$hook_output" | tr -d " ")" -eq 1 ] && grep -qF WSTACK_STACK_CHECK=skip <<< "$hook_output"'

# R124: the bypass and non-branch lines pass without python3
no_python_run() {  # <stdin text> [env assignment] -> exit status
  printf '%s\n' "$1" | env -u WSTACK_STACK_CHECK ${2:+"$2"} PATH="$no_python_bin" /bin/bash "$hook" >/dev/null 2>&1
}
cd "$work_dir/repo-a"
status=0; no_python_run "$(ref_line "$work_dir/repo-a" feature-a)" WSTACK_STACK_CHECK=skip || status=$?
assert "no python3: WSTACK_STACK_CHECK=skip passes (R124)" '[ "$status" -eq 0 ]'
status=0; no_python_run "$tag_line" || status=$?
assert "no python3: a tag-only push passes (R124)" '[ "$status" -eq 0 ]'
status=0; no_python_run "$delete_line" || status=$?
assert "no python3: a delete passes (R124)" '[ "$status" -eq 0 ]'
cd "$repo_root"

# R123: a push of HEAD, or of a sha to a branch name, is checked as that branch
head_line="HEAD $(git -C "$work_dir/repo-a" rev-parse feature-a) refs/heads/feature-a $zero_sha"
git -C "$work_dir/repo-a" checkout -q feature-a
status=0; run_hook "$work_dir/repo-a" "$head_line" || status=$?
assert "a HEAD ref on the stack branch is a miss (R123)" '[ "$status" -eq 1 ]'
sha_line="$(git -C "$work_dir/repo-a" rev-parse feature-a) $(git -C "$work_dir/repo-a" rev-parse feature-a) refs/heads/feature-a $zero_sha"
status=0; run_hook "$work_dir/repo-a" "$sha_line" || status=$?
assert "a sha pushed to a stack branch name is a miss (R123)" '[ "$status" -eq 1 ]'
git init -q --bare -b main "$work_dir/remote.git"
git -C "$work_dir/repo-a" remote add origin "$work_dir/remote.git"
mkdir -p "$common_a/hooks"; cp "$hook" "$common_a/hooks/pre-push"
status=0; (cd "$work_dir/repo-a" && detached git push -q origin HEAD) >/dev/null 2>&1 || status=$?
assert "a real git push origin HEAD is blocked (R123)" '[ "$status" -ne 0 ] && ! git -C "$work_dir/remote.git" rev-parse -q --verify refs/heads/feature-a >/dev/null'
rm "$common_a/hooks/pre-push"

# R125: a push of the default branch (origin/HEAD) passes
git -C "$work_dir/repo-a" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
printf '{"%s": {"example-service-1": "main"}}' "$common_a" > "$stacks/index.json"
status=0; run_hook "$work_dir/repo-a" "$(ref_line "$work_dir/repo-a" main)" || status=$?
assert "a push of the default branch passes (R125)" '[ "$status" -eq 0 ]'
git -C "$work_dir/repo-a" symbolic-ref --delete refs/remotes/origin/HEAD
status=0; run_hook "$work_dir/repo-a" "$(ref_line "$work_dir/repo-a" main)" || status=$?
assert "the same push is a miss when origin/HEAD is not set (R125 control)" '[ "$status" -eq 1 ]'
printf '{"%s": {"example-service-1": "feature-a"}}' "$common_a" > "$stacks/index.json"

# R127: a delete of 64 zeros passes, and a hook error exits 1, not 128
long_zero_sha="$(printf '%064d' 0)"
status=0; run_hook "$work_dir/repo-a" "refs/heads/feature-a $long_zero_sha refs/heads/feature-a $(git -C "$work_dir/repo-a" rev-parse feature-a)" || status=$?
assert "a delete with a 64-zero sha passes (R127)" '[ "$status" -eq 0 ]'
status=0; run_hook "$work_dir/repo-a" "refs/heads/feature-a 1234567890123456789012345678901234567890 refs/heads/feature-a $zero_sha" || status=$?
assert "a git error in the hook exits 1 with its own message (R127)" '[ "$status" -eq 1 ] && grep -qF "wstack pre-push:" <<< "$hook_output"'

# an unreadable index.json is named on stderr, and the push still passes (fail open)
printf 'not json' > "$stacks/index.json"
status=0; run_hook "$work_dir/repo-a" "$(ref_line "$work_dir/repo-a" feature-a)" || status=$?
assert "a corrupt index.json is named, and the push passes" '[ "$status" -eq 0 ] && grep -qF "wstack pre-push: cannot read" <<< "$hook_output" && grep -qF index.json <<< "$hook_output"'
printf '{"%s": {"example-service-1": "feature-a"}}' "$common_a" > "$stacks/index.json"

# --- installer ---
make_plan() {  # <stack id> then triples: <app> <repo> <branch> (default branch main)
  local stack_id="$1" services="" app repo branch sep=""
  shift
  while [ "$#" -gt 0 ]; do
    app="$1"; repo="$work_dir/$2"; branch="$3"; shift 3
    services="$services$sep\"$app\": {\"common_dir\": \"$(common_of "$repo")\", \"chosen_tree\": \"$repo\", \"trees\": [{\"path\": \"$repo\", \"branch\": \"$branch\", \"default_branch\": \"main\"}]}"
    sep=","
  done
  mkdir -p "$stacks/$stack_id"
  printf '{"stack_id": "%s", "services": {%s}}' "$stack_id" "$services" > "$stacks/$stack_id/plan.json"
}
hooks_dir() { echo "$(common_of "$work_dir/$1")/hooks"; }

make_repo repo-pc feature-pc; make_repo repo-none feature-none; make_repo repo-main feature-main
make_repo repo-odd feature-odd; make_repo repo-detached feature-det; make_repo repo-zzhp feature-hp
git -C "$work_dir/repo-main" checkout -q main
git -C "$work_dir/repo-detached" checkout -q --detach
git -C "$work_dir/repo-zzhp" config core.hooksPath "$work_dir/elsewhere"
printf '#!/usr/bin/env bash\n# File generated by pre-commit\nexit 0\n' > "$(hooks_dir repo-pc)/pre-push"
printf '#!/bin/sh\necho custom hook\n' > "$(hooks_dir repo-odd)/pre-push"
cp "$(hooks_dir repo-pc)/pre-push" "$work_dir/pc-before"; cp "$(hooks_dir repo-odd)/pre-push" "$work_dir/odd-before"

make_plan stack-one worker-a repo-pc feature-pc worker-b repo-none feature-none client-c repo-main main legacy-d repo-detached HEAD
# R128: list prints the repositories that install or uninstall would change, and writes nothing.
expected_dirs="$(printf '%s\n' "$(common_of "$work_dir/repo-none")" "$(common_of "$work_dir/repo-pc")" | sort)"
status=0; output="$(bash "$installer" list install stack-one 2>&1)" || status=$?
assert "list install prints the common dirs in the R106 scope (R128)" '[ "$status" -eq 0 ] && [ "$output" = "$expected_dirs" ]'
assert "list install writes no hook and no hooks.json (R128)" '[ ! -e "$(hooks_dir repo-none)/pre-push" ] && [ ! -e "$stacks/hooks.json" ]'
status=0; bash "$installer" list install no-such-stack >/dev/null 2>&1 || status=$?
assert "list install of an unknown stack id exits 2 (R128)" '[ "$status" -eq 2 ]'
status=0; output="$(bash "$installer" list uninstall stack-one 2>&1)" || status=$?
assert "list uninstall with no hooks.json prints nothing (R128)" '[ "$status" -eq 0 ] && [ -z "$output" ]'
for args in "list" "list bogus" "list install" "list install a b" "list uninstall a b"; do
  status=0; bash "$installer" $args >/dev/null 2>&1 || status=$?
  assert "bad list arguments exit 2: $args (R128)" '[ "$status" -eq 2 ]'
done
status=0; output="$(bash "$installer" install stack-one 2>&1)" || status=$?
assert "install exits 0" '[ "$status" -eq 0 ]'
assert "a pre-commit pre-push gets pre-push.legacy" 'cmp -s "$hook" "$(hooks_dir repo-pc)/pre-push.legacy" && [ -x "$(hooks_dir repo-pc)/pre-push.legacy" ]'
assert "the pre-commit pre-push is not touched" 'cmp -s "$work_dir/pc-before" "$(hooks_dir repo-pc)/pre-push"'
assert "no pre-push installs as pre-push" 'cmp -s "$hook" "$(hooks_dir repo-none)/pre-push"'
assert "a service on its default branch gets no hook (R106)" '[ ! -e "$(hooks_dir repo-main)/pre-push" ]'
assert "a detached chosen tree gets no hook (R106)" '[ ! -e "$(hooks_dir repo-detached)/pre-push" ]'
assert "hooks.json holds the file, sha256, and stack ids (R110)" \
  '[ "$(python3 -c "import json,sys; d=json.load(open(sys.argv[1])); e=d[sys.argv[2]]; print(e[\"file\"]==sys.argv[3] and e[\"stacks\"]==[\"stack-one\"] and len(e[\"sha256\"])==64)" "$stacks/hooks.json" "$(common_of "$work_dir/repo-none")" "$(hooks_dir repo-none)/pre-push")" = True ]'

make_plan stack-two worker-b repo-none feature-none
bash "$installer" install stack-two >/dev/null
assert "a second stack adds its id and writes no file (R110)" \
  '[ "$(python3 -c "import json,sys; print(*json.load(open(sys.argv[1]))[sys.argv[2]][\"stacks\"])" "$stacks/hooks.json" "$(common_of "$work_dir/repo-none")")" = "stack-one stack-two" ]'
assert "list uninstall prints the common dirs that hooks.json holds for the id (R128)" \
  '[ "$(bash "$installer" list uninstall stack-two)" = "$(common_of "$work_dir/repo-none")" ] && [ "$(bash "$installer" list uninstall stack-one)" = "$expected_dirs" ]'
assert "list uninstall with no id prints every common dir in hooks.json (R128)" '[ "$(bash "$installer" list uninstall)" = "$expected_dirs" ]'

bash "$installer" uninstall stack-one >/dev/null
assert "uninstall of one id keeps the file while another id remains (R110)" '[ -f "$(hooks_dir repo-none)/pre-push" ]'
assert "uninstall of the last id deletes the file and removes the legacy (R110)" \
  'bash "$installer" uninstall stack-two >/dev/null && [ ! -e "$(hooks_dir repo-none)/pre-push" ] && [ ! -e "$(hooks_dir repo-pc)/pre-push.legacy" ]'
assert "uninstall restores the earlier pre-commit file exactly" 'cmp -s "$work_dir/pc-before" "$(hooks_dir repo-pc)/pre-push"'
assert "hooks.json is empty after the last uninstall" '[ "$(python3 -c "import json,sys; print(len(json.load(open(sys.argv[1]))))" "$stacks/hooks.json")" = 0 ]'

# R156 (amends R112): install skips a refused repository with a "no hook: <repo>: <reason>" line, and exits 0.
repo_of() { local common; common="$(common_of "$work_dir/$1")"; echo "${common%/.git}"; }
has_entry() { python3 -c 'import json, sys; sys.exit(0 if sys.argv[2] in json.load(open(sys.argv[1])) else 1)' "$stacks/hooks.json" "$(common_of "$work_dir/$1")"; }
make_plan stack-odd worker-a repo-odd feature-odd
status=0; output="$(bash "$installer" install stack-odd 2>&1)" || status=$?
assert "install over an unknown hook skips it: exit 0 and a no hook line with the file path (R156)" \
  '[ "$status" -eq 0 ] && [ "$output" = "no hook: $(repo_of repo-odd): $(hooks_dir repo-odd)/pre-push is not a wStack or pre-commit hook" ] && ! has_entry repo-odd'
assert "the unknown hook is unchanged" 'cmp -s "$work_dir/odd-before" "$(hooks_dir repo-odd)/pre-push"'
{ printf '#!/usr/bin/env bash\nmake lint || exit 1\n'; cat "$hook"; } > "$work_dir/mixed-hook"
cp "$work_dir/mixed-hook" "$(hooks_dir repo-odd)/pre-push"
status=0; output="$(bash "$installer" install stack-odd 2>&1)" || status=$?
bash "$installer" uninstall >/dev/null 2>&1 || true
assert "R161: a hook that holds the marker but is not the wStack hook gets no hook, no record, and no delete" \
  '[ "$status" -eq 0 ] && [ "$output" = "no hook: $(repo_of repo-odd): $(hooks_dir repo-odd)/pre-push holds the wStack marker but is not the wStack hook" ] && ! has_entry repo-odd && cmp -s "$work_dir/mixed-hook" "$(hooks_dir repo-odd)/pre-push"'
cp "$work_dir/odd-before" "$(hooks_dir repo-odd)/pre-push"

make_plan stack-legacy worker-a repo-pc feature-pc
printf '# other legacy\n' > "$(hooks_dir repo-pc)/pre-push.legacy"
status=0; output="$(bash "$installer" install stack-legacy 2>&1)" || status=$?
assert "an existing foreign pre-push.legacy is skipped with exit 0 and a no hook line (R156)" \
  '[ "$status" -eq 0 ] && grep -qF "no hook: $(repo_of repo-pc): $(hooks_dir repo-pc)/pre-push.legacy exists" <<< "$output" && [ "$(cat "$(hooks_dir repo-pc)/pre-push.legacy")" = "# other legacy" ]'
rm "$(hooks_dir repo-pc)/pre-push.legacy"

make_plan stack-hp worker-a repo-zzhp feature-hp
status=0; output="$(bash "$installer" install stack-hp 2>&1)" || status=$?
assert "core.hooksPath set: the install skips it, exits 0, and prints the value (R111, R156)" \
  '[ "$status" -eq 0 ] && grep -qF "no hook: $(repo_of repo-zzhp): core.hooksPath is set to $work_dir/elsewhere" <<< "$output" && [ ! -e "$work_dir/elsewhere" ]'

make_plan stack-mixed worker-b repo-none feature-none worker-a repo-zzhp feature-hp
common_hp="$(common_of "$work_dir/repo-zzhp")"
status=0; output="$(bash "$installer" list refused stack-mixed 2>&1)" || status=$?
odd_output="$(bash "$installer" list refused stack-odd 2>&1)"
assert "list refused names each refusing repository with its reason, and writes nothing (R155)" \
  '[ "$status" -eq 0 ] && [ "$output" = "$common_hp	core.hooksPath is set to $work_dir/elsewhere in $common_hp, so git ignores $common_hp/hooks" ] && [ "$odd_output" = "$(common_of "$work_dir/repo-odd")	$(hooks_dir repo-odd)/pre-push is not a wStack or pre-commit hook" ] && [ ! -e "$(hooks_dir repo-none)/pre-push" ]'
status=0; bash "$installer" list refused >/dev/null 2>&1 || status=$?
assert "list refused with no stack id exits 2 (R155)" '[ "$status" -eq 2 ]'
assert "list install leaves the refusing repository out (R156)" '[ "$(bash "$installer" list install stack-mixed)" = "$(common_of "$work_dir/repo-none")" ]'
status=0; output="$(bash "$installer" install stack-mixed 2>&1)" || status=$?
assert "a refusal writes nothing for the refusing repository, and the others get the hook (R112, amended by R156)" \
  '[ "$status" -eq 0 ] && cmp -s "$hook" "$(hooks_dir repo-none)/pre-push" && has_entry repo-none && ! has_entry repo-zzhp && [ ! -e "$(hooks_dir repo-zzhp)/pre-push" ] && [ ! -e "$work_dir/elsewhere" ] && grep -qF "no hook: $(repo_of repo-zzhp): core.hooksPath is set" <<< "$output" && grep -qF "install $(hooks_dir repo-none)/pre-push" <<< "$output"'

status=0; bash "$installer" install no-such-stack >/dev/null 2>&1 || status=$?
assert "unknown stack id exits 2 (R112)" '[ "$status" -eq 2 ]'
status=0; bash "$installer" bogus >/dev/null 2>&1 || status=$?
assert "bad arguments exit 2 (R112)" '[ "$status" -eq 2 ]'
status=0; bash "$installer" uninstall no-such-stack >/dev/null 2>&1 || status=$?
assert "uninstall of an unknown stack id exits 2 (R112)" '[ "$status" -eq 2 ]'

make_plan stack-sha worker-b repo-none feature-none
bash "$installer" install stack-sha >/dev/null
echo "# edited by hand" >> "$(hooks_dir repo-none)/pre-push"
status=0; output="$(bash "$installer" uninstall 2>&1)" || status=$?
assert "uninstall keeps a changed file, prints its path, exits 4 (R110)" \
  '[ "$status" -eq 4 ] && [ -f "$(hooks_dir repo-none)/pre-push" ] && grep -qF "$(hooks_dir repo-none)/pre-push" <<< "$output"'

# R126: a dangling symlink counts as present, and install never writes through it
make_repo repo-link feature-link
ln -s "$work_dir/link-target-missing" "$(hooks_dir repo-link)/pre-push"
make_plan stack-link worker-a repo-link feature-link
status=0; output="$(bash "$installer" install stack-link 2>&1)" || status=$?
assert "a dangling pre-push symlink: skipped with exit 0, and nothing written through it (R126, R156)" \
  '[ "$status" -eq 0 ] && [ ! -e "$work_dir/link-target-missing" ] && grep -qF "no hook: $(repo_of repo-link): $(hooks_dir repo-link)/pre-push is not a wStack or pre-commit hook" <<< "$output" && ! has_entry repo-link'
rm "$(hooks_dir repo-link)/pre-push"
printf '# File generated by pre-commit\n' > "$(hooks_dir repo-link)/pre-push"
ln -s "$work_dir/legacy-target-missing" "$(hooks_dir repo-link)/pre-push.legacy"
status=0; bash "$installer" install stack-link >/dev/null 2>&1 || status=$?
assert "a dangling pre-push.legacy symlink: skipped with exit 0, nothing written through it (R126, R156)" \
  '[ "$status" -eq 0 ] && [ ! -e "$work_dir/legacy-target-missing" ] && ! has_entry repo-link'

# R127: the installer exits 2 when its plan read fails
mkdir -p "$stacks/stack-bad"; printf 'not json' > "$stacks/stack-bad/plan.json"
status=0; bash "$installer" install stack-bad >/dev/null 2>&1 || status=$?
assert "a malformed plan.json makes install exit 2 (R127)" '[ "$status" -eq 2 ]'

finish
