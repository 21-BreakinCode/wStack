#!/usr/bin/env bash
# Redaction by value and the bundle scan (spec section 12): each secret form becomes its [vault:<path>#<field>] label,
# regex characters match literally, a 5-character value is named and left in place, and the scan finds a planted
# base64 form. The secrets list is built with the render's own secret_forms. Made-up values only, no Docker.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
work_dir="$(cd "$work_dir" && pwd -P)"

cat > "$work_dir/driver.py" <<'PY'
"""Test driver: prints one '<PASS|FAIL><TAB><label>' line per check."""
import base64, json, os, subprocess, sys
stack_dir, work_dir = sys.argv[1:3]
sys.path.insert(0, stack_dir)
from stack_render import secret_forms
from stack_redact import load_secrets, redact_line, scan_bundle, short_values

CLI = [sys.executable, "-I", os.path.join(stack_dir, "stack_redact.py")]
TOKEN, QUOTE, SHORT = "a+b.c*xyz", 'p"w\\d+x?y', "x7q2p"
WHOLE_MAP = json.dumps({"port": SHORT, "token": TOKEN}, separators=(",", ":"))
TOKEN_LABEL, QUOTE_LABEL = "[vault:secret/example-service#token]", "[vault:secret/worker-a#quote]"
MAP_LABEL, SHORT_LABEL = "[vault:secret/example-service#*]", "[vault:secret/example-service#port]"


def check(label, condition):
    try:
        ok = bool(condition())
    except Exception as error:  # a check that raises is a failed check, with the reason in its label
        ok, label = False, f"{label} (raised {type(error).__name__}: {error})"
    print(f"{'PASS' if ok else 'FAIL'}\t{label}")


def write(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as handle:
        handle.write(data)


secret_lines = {f"vault:secret/example-service#token\t{form}\n" for form in secret_forms(TOKEN)}
secret_lines |= {f"vault:secret/worker-a#quote\t{form}\n" for form in secret_forms(QUOTE)}
secret_lines |= {f"vault:secret/example-service#*\t{form}\n" for form in secret_forms(WHOLE_MAP)}
secret_lines.add(f"vault:secret/example-service#port\t{SHORT}\n")
secrets_path = os.path.join(work_dir, "secrets.list")
write(secrets_path, "".join(sorted(secret_lines)).encode())
secrets = load_secrets(secrets_path)
token_b64 = base64.b64encode(TOKEN.encode()).decode()
token_url = "a%2Bb.c%2Axyz"

check("load_secrets reads every line as a (form, label) pair", lambda: len(secrets) == len(secret_lines)
      and (TOKEN, TOKEN_LABEL) in secrets and (SHORT, SHORT_LABEL) in secrets)
check("load_secrets puts the longest form first",
      lambda: [len(form) for form, _ in secrets] == sorted((len(form) for form, _ in secrets), reverse=True))
check("the raw, base64, and URL-encoded forms become the label",
      lambda: redact_line(f"raw={TOKEN} b64={token_b64} url={token_url}\n", secrets)
      == f"raw={TOKEN_LABEL} b64={TOKEN_LABEL} url={TOKEN_LABEL}\n")
check("the JSON-escaped form becomes the label",
      lambda: redact_line(json.dumps({"q": QUOTE}), secrets) == '{"q": "%s"}' % QUOTE_LABEL)
check("the whole-map text becomes one label, not one label per field",
      lambda: redact_line(f"config {WHOLE_MAP}", secrets) == f"config {MAP_LABEL}")
check("regex characters match literally", lambda: redact_line("aab.ccxyz abXcxyz", secrets) == "aab.ccxyz abXcxyz")
check("the 5-character value is not replaced", lambda: redact_line(f"port={SHORT}", secrets) == f"port={SHORT}")
check("short_values names the 5-character value", lambda: short_values(secrets) == [SHORT_LABEL])

redacted = subprocess.run(CLI + ["redact", secrets_path], input=b"\xff " + TOKEN.encode() + b"\r\nport=x7q2p\n",
                          capture_output=True)
check("redact copies stdin to stdout with labels, bytes and line ends kept",
      lambda: redacted.returncode == 0 and redacted.stdout == b"\xff " + TOKEN_LABEL.encode() + b"\r\nport=x7q2p\n")

bundle = os.path.join(work_dir, "bundle")
write(os.path.join(bundle, "report.md"), f"{TOKEN_LABEL} and port {SHORT}\n".encode())
write(os.path.join(bundle, "logs", "worker-a.log"), f"start config={token_b64} ok\n".encode())
clean = os.path.join(work_dir, "clean")
write(os.path.join(clean, "report.md"), f"{TOKEN_LABEL} and port {SHORT}\n".encode())
scanned = subprocess.run(CLI + ["scan", bundle, secrets_path], capture_output=True)
scan_output = (scanned.stdout + scanned.stderr).decode()
check("scan_bundle returns the file with a planted base64 form",
      lambda: scan_bundle(bundle, secrets) == [os.path.join(bundle, "logs", "worker-a.log")])
check("scan exits 1 on a hit and names the file", lambda: scanned.returncode == 1 and "worker-a.log" in scan_output)
check("scan output holds no form", lambda: not any(form in scan_output for form, _ in secrets if len(form) >= 8))
check("scan exits 0 on a clean folder",
      lambda: subprocess.run(CLI + ["scan", clean, secrets_path], capture_output=True).returncode == 0)
check("scan of a missing folder fails closed with exit 2", lambda: subprocess.run(
      CLI + ["scan", os.path.join(work_dir, "nope"), secrets_path], capture_output=True).returncode == 2)
missing = subprocess.run(CLI + ["redact", os.path.join(work_dir, "nope.list")], input=TOKEN.encode(),
                         capture_output=True)
check("redact without a secrets list fails with exit 2 and an empty stdout",
      lambda: missing.returncode == 2 and missing.stdout == b"")
PY

check_out="$(python3 -I "$work_dir/driver.py" "$repo_root/scripts/stack" "$work_dir" 2>&1)" || true
while IFS= read -r line; do
  case "$line" in
    PASS$'\t'*) assert "${line#*$'\t'}" true ;;
    FAIL$'\t'*) assert "${line#*$'\t'}" false ;;
    *) echo "$line" ;;
  esac
done <<< "$check_out"
assert "the driver ran 15 checks" '[ "$(printf "%s\n" "$check_out" | grep -c "^PASS\|^FAIL")" = 15 ]'
finish
