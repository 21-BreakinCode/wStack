"""The name rules of stack_collect.py against scripts/redact-log.sh on the same input (ruling R97). Prints one
'<PASS|FAIL><TAB><label>' line per check. tests/test_stack_collect.sh runs it with the host sed, and
tests/live/test_stack_collect_live.sh runs it in the tools image with GNU sed, the sed of the redact step.
Usage: name_rules_parity.py <scripts/stack dir> <redact-log.sh> <work dir>"""
import json
import os
import subprocess
import sys

stack_dir, redact_log, work_dir = sys.argv[1:4]
sys.path.insert(0, stack_dir)
from stack_collect import apply_name_rules, redact_evidence, secret_names  # noqa: E402

LINES = [
    "Authorization: Bearer abc.def",
    "authorization: basic dXNlcjpwYXNz",
    "Location: http://example.invalid/cb?code=1&access_token=made-up-at-11&state=x",
    "Referer: http://example.invalid/?access_token=made-up-at-11",
    "use Bearer made-up-bt-12 next",
    "x?api_key=s3cr3t&max_tokens=4096&token_count=12&page=2",
    'publish payload={"api_key": "made-up-ak-13", "n": 1, "total_tokens": 12, "password": 1234567}',
    '{"password": "p\\"q", "secret_flag": false, "debug": true}',
    "Token: 5 requests",
    "token: 1234567",
    "max_tokens: 4096",
    "missing token: please log in",
    "#access_token=made-up-at-14&expires_in=3600",
    "key: value",
    "monkey: banana",
    "PRIVATE_KEY=made-up-pk",
    " secret=x y",
    "next_page_token=abc",
    "a\x01b token=c",
    "café token: x",
    "Cookie: a=b\r",
    "x-api-key:made-up-ak-15",
    "",
]
# JSON lines that the sed rules keep valid, so both sides compare as parsed JSON
OBJECTS = [
    {"api_key": "made-up-ak", "total_tokens": 12, "token_count": 1234567, "password": 12345678, "debug": True,
     "secret_flag": False, "name": "x", "note": "plain", "credential": None},
    {"outer": {"client_secret": 'a"b\\c', "items": ["token=abc", "Bearer made-up-bt"]}, "q": "token=abc&page=2"},
    {"max_tokens": 4096, "key": "orders/one.json", "monkey": "banana", "access_token": ""},
]


def sed(lines: list) -> list:
    source, target = os.path.join(work_dir, "parity.in"), os.path.join(work_dir, "parity.out")
    with open(source, "w", encoding="utf-8", newline="") as handle:
        handle.write("".join(line + "\n" for line in lines))
    subprocess.run(["bash", redact_log, source, target], check=True)
    with open(target, encoding="utf-8", newline="") as handle:
        return handle.read().split("\n")[:-1]


names = secret_names()
python_lines, sed_lines = [apply_name_rules(line, names) for line in LINES], sed(LINES)
differing = [index for index, pair in enumerate(zip(python_lines, sed_lines)) if pair[0] != pair[1]]
print(f"{'PASS' if python_lines == sed_lines else 'FAIL'}\tthe Python name rules give the redact-log.sh output on "
      f"{len(LINES)} lines" + (f" (differ: {differing})" if differing else ""))
sed_objects = [json.loads(line) for line in sed([json.dumps(item) for item in OBJECTS])]
python_objects = [redact_evidence(item, [], names) for item in OBJECTS]
print(f"{'PASS' if python_objects == sed_objects else 'FAIL'}\tthe JSON key rule and the string rules give the "
      f"redact-log.sh result on {len(OBJECTS)} JSON lines")
