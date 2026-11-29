"""Count Vault values that occur in a log. Prints counts and field labels only, never a value.

Usage: leaks.py <value-list.json> <vault token file> <log file> <values template>
value-list.json is a JSON array with the .Data.data map of each Vault path the template reads.
A value counts as found when the log holds it raw, base64, JSON-escaped, or URL-encoded.
A multi-line value also counts when the log holds one of its lines.
A value that the values template text already holds is not Vault-only, so this check skips it.
The skip is a rule of this spike's leak check only. Redaction replaces every Vault value.
Exit 0 when no value is found, 1 otherwise.
"""
import base64
import json
import sys
import urllib.parse

MIN_LENGTH = 8


def leaves(node, label):
    if isinstance(node, dict):
        for key, value in node.items():
            yield from leaves(value, f"{label}.{key}")
    elif isinstance(node, list):
        for index, value in enumerate(node):
            yield from leaves(value, f"{label}.{index}")
    elif node is not None:
        yield label, node if isinstance(node, str) else json.dumps(node)


def encoded_forms(value):
    texts = {text for text in {value} | {line.strip() for line in value.splitlines()} if len(text) >= MIN_LENGTH}
    forms = set()
    for text in texts:
        forms |= {
            text,
            base64.b64encode(text.encode()).decode(),
            json.dumps(text)[1:-1],
            urllib.parse.quote(text, safe=""),
        }
    return forms


def main():
    with open(sys.argv[1]) as value_list_file:
        value_list = json.load(value_list_file)
    with open(sys.argv[2]) as token_file:
        token = token_file.read().strip()
    with open(sys.argv[3], errors="replace") as log_file:
        log = log_file.read()
    with open(sys.argv[4]) as template_file:
        template_text = template_file.read()
    values = [(label, value) for label, value in leaves(value_list, "path") if len(value) >= MIN_LENGTH]
    values.append(("vault-token", token))
    public_labels = [label for label, value in values if value in template_text]
    secret_values = [(label, value) for label, value in values if value not in template_text]
    hits = [label for label, value in secret_values if any(form in log for form in encoded_forms(value))]
    print(
        f"leak check: {len(secret_values)} values checked, {len(public_labels)} skipped"
        f" because the values template holds them, {len(hits)} found in log"
    )
    for label in public_labels:
        print(f"  skipped: {label}")
    for label in hits:
        print(f"  found: {label}")
    return 1 if hits else 0


if __name__ == "__main__":
    sys.exit(main())
