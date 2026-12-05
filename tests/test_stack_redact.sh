#!/usr/bin/env bash
# Redaction by value and the bundle scan (spec section 12): each secret form becomes its [vault:<path>#<field>] label,
# regex characters match literally, a 5-character value is named and left in place, a value that is part of a label
# never rewrites the label, and the scan finds a planted base64 form but not a value inside a label. The secrets list is built with the render's own secret_forms. Made-up values only, no Docker.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
work_dir="$(cd "$work_dir" && pwd -P)"

cat > "$work_dir/driver.py" <<'PY'
"""Test driver: prints one '<PASS|FAIL><TAB><label>' line per check."""
import base64, json, os, re, subprocess, sys
stack_dir, work_dir = sys.argv[1:3]
sys.path.insert(0, stack_dir)
from stack_render import _vault_values, secret_forms, secret_list_lines, MIN_SECRET_LENGTH
from stack_redact import load_secrets, redact_line, scan_bundle, scan_hits, short_values

CLI = [sys.executable, "-I", os.path.join(stack_dir, "stack_redact.py")]
TOKEN, QUOTE, SHORT = "a+b.c*xyz", 'p"w\\d+x?y', "x7q2p"
WHOLE_MAP = json.dumps({"port": SHORT, "token": TOKEN}, separators=(",", ":"))
TOKEN_LABEL, QUOTE_LABEL = "[vault:secret/example-service#token]", "[vault:secret/worker-a#quote]"
MAP_LABEL, SHORT_LABEL = "[vault:secret/example-service#*]", "[vault:secret/example-service#port]"
# values that are part of a label: a field name, and a path segment of the longer whole-map label
PASSWORD, DB_USER = "password", "example-service"
PASSWORD_LABEL, DB_USER_LABEL = "[vault:secret/worker-b#password]", "[vault:secret/example-service#db_user]"
# a value that starts with another value: only the longest form at one position redacts it whole
LONG, LONG_LABEL = TOKEN + "-made-up-tail", "[vault:secret/worker-b#long]"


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
secret_lines |= {f"vault:secret/worker-b#password\t{form}\n" for form in secret_forms(PASSWORD)}
secret_lines |= {f"vault:secret/example-service#db_user\t{form}\n" for form in secret_forms(DB_USER)}
secret_lines |= {f"vault:secret/worker-b#long\t{form}\n" for form in secret_forms(LONG)}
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
check("the longest form wins where two forms start at one position, for a list in any order",
      lambda: redact_line(f"key={LONG} url={TOKEN}", list(reversed(secrets))) == f"key={LONG_LABEL} url={TOKEN_LABEL}")
label_values_line = f"{PASSWORD}={PASSWORD} user={DB_USER} config {WHOLE_MAP}"
label_values_redacted = redact_line(label_values_line, secrets)
check("a value equal to its own field name, or to a path segment, redacts once and leaves each label intact",
      lambda: label_values_redacted == f"{PASSWORD_LABEL}={PASSWORD_LABEL} user={DB_USER_LABEL} config {MAP_LABEL}")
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
write(os.path.join(clean, "logs", "worker-b.log"), f"{label_values_redacted}\n".encode())
next_to_label = os.path.join(work_dir, "next-to-label")
write(os.path.join(next_to_label, "worker-b.log"), f"{PASSWORD_LABEL} leaked {PASSWORD} here\n".encode())
scanned = subprocess.run(CLI + ["scan", bundle, secrets_path], capture_output=True)
scan_output = (scanned.stdout + scanned.stderr).decode()
check("scan_bundle returns the file with a planted base64 form",
      lambda: scan_bundle(bundle, secrets) == [os.path.join(bundle, "logs", "worker-a.log")])
check("scan exits 1 on a hit and names the file", lambda: scanned.returncode == 1 and "worker-a.log" in scan_output)
refs_masked = scan_output
for _form, ref_label in secrets:
    refs_masked = refs_masked.replace(ref_label[1:-1], "")  # a hit line names its ref, which is label text
check("scan output holds no form outside the refs it names",
      lambda: not any(form in refs_masked for form, _ in secrets if len(form) >= 8))
check("scan exits 0 on a clean folder",
      lambda: subprocess.run(CLI + ["scan", clean, secrets_path], capture_output=True).returncode == 0)
check("the scan of redacted text whose labels hold a value is clean", lambda: scan_bundle(clean, secrets) == [])
check("the scan still finds a value next to a label",
      lambda: scan_bundle(next_to_label, secrets) == [os.path.join(next_to_label, "worker-b.log")])
check("scan of a missing folder fails closed with exit 2", lambda: subprocess.run(
      CLI + ["scan", os.path.join(work_dir, "nope"), secrets_path], capture_output=True).returncode == 2)
missing = subprocess.run(CLI + ["redact", os.path.join(work_dir, "nope.list")], input=TOKEN.encode(),
                         capture_output=True)
check("redact without a secrets list fails with exit 2 and an empty stdout",
      lambda: missing.returncode == 2 and missing.stdout == b"")

# The bundle lost to the final scan: a GCP service-account key in Vault, and a report that shows the deny list
PRIVATE_KEY = "-----BEGIN PRIVATE KEY-----\nMIIEmadeupkeybodyAAAA\n-----END PRIVATE KEY-----\n"
SA_KEY = {"type": "service_account", "project_id": "acme-dev", "private_key_id": "0123456789abcdef",
          "private_key": PRIVATE_KEY, "client_email": "worker-a@acme-dev.iam.gserviceaccount.com",
          "client_id": "123456789012345678901", "auth_uri": "https://accounts.google.com/o/oauth2/auth",
          "token_uri": "https://oauth2.googleapis.com/token",
          "auth_provider_x509_cert_url": "https://www.googleapis.com/oauth2/v1/certs",
          "client_x509_cert_url": "https://www.googleapis.com/robot/v1/metadata/x509/worker-a%40acme-dev.iam.gserviceaccount.com",
          "universe_domain": "googleapis.com"}
VALUE_LIST = {"secret/example-service": {"sa_key": json.dumps(SA_KEY)}, "secret/worker-a": dict(SA_KEY)}
SA_REF = "vault:secret/example-service#sa_key"


def write_list(path, lines):
    with open(path, "w", encoding="utf-8", newline="") as handle:
        handle.write("".join(sorted(lines)))
    return path


old_lines = {f"{ref}\t{form}\n" for ref, value in _vault_values(VALUE_LIST) if len(value) >= MIN_SECRET_LENGTH
             for form in secret_forms(value)}
old_list = write_list(os.path.join(work_dir, "old-secrets.list"), old_lines)
report_dir = os.path.join(work_dir, "report-bundle")
report_md = ("# Stack run report\n\n## Limits\n\n| service | remote resource | status | substitute |\n|---|---|---|---|\n"
             "| (all) | dns: googleapis.com | blocked | none |\n")
write(os.path.join(report_dir, "report.md"), report_md.encode())
write(os.path.join(report_dir, "results.json"), json.dumps(
    [{"scenario": "s1", "substitutes": ["(all): dns: googleapis.com -> blocked"]}], indent=2).encode())
old_hits = scan_hits(report_dir, load_secrets(old_list))
check("repro: the universe_domain leaf of a service-account key matches the deny row in report.md and results.json",
      lambda: (os.path.join(report_dir, "report.md"), 7, SA_REF) in old_hits
      and any(path.endswith("results.json") for path, _line, _ref in old_hits))
new_list = write_list(os.path.join(work_dir, "new-secrets.list"), secret_list_lines(VALUE_LIST))
new_forms = {form for form, _label in load_secrets(new_list)}
public_fields = ("type", "universe_domain", "auth_uri", "token_uri", "auth_provider_x509_cert_url")
check("the render lists no form of a public service-account field, in a JSON field or as Vault fields",
      lambda: not any(SA_KEY[field] in new_forms for field in public_fields))
check("the render still lists the private key, its lines, and the client email",
      lambda: {"MIIEmadeupkeybodyAAAA", json.dumps(PRIVATE_KEY)[1:-1], SA_KEY["client_email"]} <= new_forms)
check("with the new list, the report with the deny row has no hit", lambda: scan_hits(report_dir, load_secrets(new_list)) == [])
public_path = os.path.join(work_dir, "public-texts.txt")
write(public_path, b"googleapis.com\nexample-local-bucket\n")
check("with the old list and a public texts file that holds the deny host, the report has no hit",
      lambda: scan_hits(report_dir, load_secrets(old_list, public_path)) == [])
check("a public text drops its encoded forms too",
      lambda: base64.b64encode(b"googleapis.com").decode() not in {f for f, _l in load_secrets(old_list, public_path)})
check("a Vault value that is not a public text stays a form when a public texts file is given",
      lambda: "MIIEmadeupkeybodyAAAA" in {f for f, _l in load_secrets(old_list, public_path)})
leak_dir = os.path.join(work_dir, "leak-bundle")
write(os.path.join(leak_dir, "report.md"), (report_md + "| worker-a | key | MIIEmadeupkeybodyAAAA |\n").encode())
leak = subprocess.run(CLI + ["scan", leak_dir, old_list, public_path], capture_output=True)
leak_output = (leak.stdout + leak.stderr).decode()
check("a real private key value in the report is a hit: exit 1, and the line names the file, line, and Vault ref",
      lambda: leak.returncode == 1
      and f"stack-redact: {os.path.join(leak_dir, 'report.md')}:8: {SA_REF}" in leak_output.splitlines())
check("the hit lines hold no value", lambda: "MIIEmade" not in leak_output and "googleapis" not in leak_output)
public_redact = subprocess.run(CLI + ["redact", old_list, public_path], input=b"dns: googleapis.com key MIIEmadeupkeybodyAAAA\n",
                               capture_output=True)
check("redact keeps a public text and still labels a secret",
      lambda: re.fullmatch(r"dns: googleapis.com key \[vault:secret/[a-z-]+#(sa_key|private_key)\]\n",
                           public_redact.stdout.decode()))

# A Vault username equal to an app name: the app name is a public text, so it stays in stub paths and logs
APP_LIST = write_list(os.path.join(work_dir, "app-secrets.list"), {
    f"vault:secret/acme/jira#{field}\t{form}\n" for field, value in (("username", "worker-a"), ("login", "worker-a-user"),
                                                                     ("account", "example-bill")) for form in secret_forms(value)})
APP_PUBLIC = os.path.join(work_dir, "app-public-texts.txt")
write(APP_PUBLIC, b"worker-a\nexample-billing\nexample-service/search.json\n")
stub_line = b"GET /stub/worker-a/example-service/search as worker-a\n"
app_redact = subprocess.run(CLI + ["redact", APP_LIST, APP_PUBLIC], input=stub_line + b"login worker-a-user\n",
                            capture_output=True)
check("a Vault value equal to a public text stays in a stub path, and a value that holds one is still labeled",
      lambda: app_redact.stdout == stub_line + b"login [vault:secret/acme/jira#login]\n")
app_bundle = os.path.join(work_dir, "app-bundle")
write(os.path.join(app_bundle, "http.har"), stub_line)
check("the scan skips a Vault value equal to a public text", lambda: scan_hits(app_bundle, load_secrets(APP_LIST, APP_PUBLIC)) == [])
check("a Vault value that a public text only holds stays a secret form",
      lambda: "example-bill" in {form for form, _l in load_secrets(APP_LIST, APP_PUBLIC)}
      and "worker-a" not in {form for form, _l in load_secrets(APP_LIST, APP_PUBLIC)})
PY

check_out="$(python3 -I "$work_dir/driver.py" "$repo_root/scripts/stack" "$work_dir" 2>&1)" || true
while IFS= read -r line; do
  case "$line" in
    PASS$'\t'*) assert "${line#*$'\t'}" true ;;
    FAIL$'\t'*) assert "${line#*$'\t'}" false ;;
    *) echo "$line" ;;
  esac
done <<< "$check_out"
assert "the driver ran 32 checks" '[ "$(printf "%s\n" "$check_out" | grep -c "^PASS\|^FAIL")" = 32 ]'
echo "== report.md keeps every table cell through the redact step of stack-run.sh"
# report_passes <file>: the passes that stack-run.sh gives the redact step of one report file
report_passes() { sed -n "s/^redact_step $1 none \([a-z]*\) .*/\1/p" "$repo_root/scripts/stack-run.sh"; }
# redact_as <passes> <in> <out>: the passes of redact_step_script in lib/stack-evidence.sh, on the host
redact_as() {
  python3 -I "$repo_root/scripts/stack/stack_redact.py" redact "$work_dir/table-secrets.list" < "$2" > "$3.value"
  if [ "$1" = value ]; then mv "$3.value" "$3"; else bash "$repo_root/scripts/redact-log.sh" "$3.value" "$3"; fi
}
table_secret="made-up-db-pass-$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
printf 'vault:secret/acme/db#password\t%s\n' "$table_secret" > "$work_dir/table-secrets.list"
printf '%s\n' '| service | remote resource | status | substitute |' '|---|---|---|---|' \
  "| worker-a | config/production.yml: db-secret/production_password: $table_secret | replaced | none |" > "$work_dir/table.md"
# cells_of <file>: the cell count of the row of worker-a
cells_of() { grep -F '| worker-a |' "$1" | awk -F'|' '{ print NF - 2 }'; }
redact_as text "$work_dir/table.md" "$work_dir/table-text.md"
assert "repro: the name rule of the text passes cuts the row of a key path that holds production_password:" \
  '[ "$(cells_of "$work_dir/table-text.md")" != 4 ]'
assert "stack-run.sh gives report.md and results.json the value pass only" \
  '[ "$(report_passes report.md)" = value ] && [ "$(report_passes results.json)" = value ]'
redact_as "$(report_passes report.md)" "$work_dir/table.md" "$work_dir/table-out.md"
assert "report.md keeps every cell of a row with a key path that holds production_password:" \
  '[ "$(cells_of "$work_dir/table-out.md")" = 4 ] && grep -qF "db-secret/production_password: [vault:secret/acme/db#password] | replaced |" "$work_dir/table-out.md"'
assert "a real Vault value in a report cell is still redacted" '! grep -qF "$table_secret" "$work_dir/table-out.md"'
finish
