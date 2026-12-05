#!/usr/bin/env bash
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
script="$repo_root/scripts/job-copy.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
export HOME="$work_dir/home"
mkdir -p "$HOME" "$work_dir/src" "$work_dir/job" "$work_dir/job with spaces" "$work_dir/other"

printf 'line one\nAuthorization: Bearer FAKE_TOKEN_123\n' >"$work_dir/src/run.log"
out="$(/bin/bash "$script" "$work_dir/job" "$work_dir/src/run.log")"
assert "a log with a token is copied redacted" '[ -f "$work_dir/job/files/run.log" ] && ! grep -q FAKE_TOKEN_123 "$work_dir/job/files/run.log" && grep -q "line one" "$work_dir/job/files/run.log"'
assert "copied line has the tab format" '[ "$out" = "$(printf "copied\t%s\tfiles/run.log" "$work_dir/src/run.log")" ]'

printf '\000\001' >"$work_dir/src/blob.bin"
out="$(/bin/bash "$script" "$work_dir/job" "$work_dir/src/blob.bin")"
assert "a binary file is not copied" '[ ! -e "$work_dir/job/files/blob.bin" ] && [ "$out" = "$(printf "not copied\t%s\tbinary" "$work_dir/src/blob.bin")" ]'

printf 'A=1\n' >"$work_dir/src/.env"; printf 'x\n' >"$work_dir/src/worker-a.pem"
printf 'x\n' >"$work_dir/src/My_Token.txt"; printf 'x\n' >"$work_dir/src/.env.local"
out="$(/bin/bash "$script" "$work_dir/job" "$work_dir/src/.env" "$work_dir/src/worker-a.pem" "$work_dir/src/My_Token.txt" "$work_dir/src/.env.local")"
assert ".env and worker-a.pem are not copied" '[ ! -e "$work_dir/job/files/.env" ] && [ ! -e "$work_dir/job/files/worker-a.pem" ] && [ "$(grep -c "secret name" <<<"$out")" -eq 4 ]'
assert "a name with Token and .env.local are not copied" '[ ! -e "$work_dir/job/files/My_Token.txt" ] && [ ! -e "$work_dir/job/files/.env.local" ]'

mkdir -p "$work_dir/src/a" "$work_dir/src/b"
printf 'first\n' >"$work_dir/src/a/report.md"; printf 'second\n' >"$work_dir/src/b/report.md"
/bin/bash "$script" "$work_dir/job" "$work_dir/src/a/report.md" "$work_dir/src/b/report.md" >/dev/null
assert "two files named report.md get report.md and 2-report.md" 'grep -q first "$work_dir/job/files/report.md" && grep -q second "$work_dir/job/files/2-report.md"'
/bin/bash "$script" "$work_dir/job" "$work_dir/src/a/report.md" >/dev/null
assert "a third clash gets 3-" 'grep -q first "$work_dir/job/files/3-report.md"'

out="$(/bin/bash "$script" "$work_dir/job" "$work_dir/src/nope.txt")"
assert "a missing file prints not copied missing" '[ "$out" = "$(printf "not copied\t%s\tmissing" "$work_dir/src/nope.txt")" ]'

/bin/bash "$script" "$work_dir/job with spaces" "$work_dir/src/run.log" >/dev/null
assert "a job folder with spaces works" '[ -f "$work_dir/job with spaces/files/run.log" ]'

printf '#!/usr/bin/env bash\nexit 1\n' >"$work_dir/stub.sh"
rc=0; WSTACK_REDACT="$work_dir/stub.sh" /bin/bash "$script" "$work_dir/other" "$work_dir/src/run.log" >/dev/null 2>&1 || rc=$?
assert "a redaction failure exits 1" '[ "$rc" -eq 1 ]'
assert "a redaction failure leaves no partial file" '[ -z "$(find "$work_dir/other" -type f)" ]'
printf '#!/usr/bin/env bash\necho "redactor said boom" >&2\nexit 1\n' >"$work_dir/stub-reason.sh"
reason_text="$(WSTACK_REDACT="$work_dir/stub-reason.sh" /bin/bash "$script" "$work_dir/other" "$work_dir/src/run.log" 2>&1 || true)"
assert "a redaction failure names the redactor reason" '[[ "$reason_text" == *"redactor said boom"* ]]'

rc=0; /bin/bash "$script" "$work_dir/job" >/dev/null 2>&1 || rc=$?
assert "no file argument exits 2" '[ "$rc" -eq 2 ]'
finish
