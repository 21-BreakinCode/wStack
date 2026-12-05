#!/usr/bin/env bash
# The recorder addon: the stub path lookup and its refusals, the fault count, and the fault file read and write.
# Plain Python 3.9 with no mitmproxy, no Docker.
set -euo pipefail
repo_root="${BASH_SOURCE[0]}"; repo_root="${repo_root%/*}"; [ "$repo_root" != "${BASH_SOURCE[0]}" ] || repo_root=.; repo_root="$(cd "$repo_root/.." && pwd)"
source "$repo_root/tests/_assert.sh"
recorder_dir="$repo_root/scripts/stack/recorder"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
work_dir="$(cd "$work_dir" && pwd -P)"

cat > "$work_dir/driver.py" <<'PY'
"""Test driver: prints one '<PASS|FAIL><TAB><label>' line per check."""
import copy, json, os, sys
recorder_dir, work_dir = sys.argv[1:3]
sys.path.insert(0, recorder_dir)
import wstack_addon
from wstack_addon import append_call, call_line, next_fault, stub_response, take_fault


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


def read(path):
    with open(path, "rb") as handle:
        return handle.read()


check("the module loads without mitmproxy", lambda: "mitmproxy" not in sys.modules)

root, outside = f"{work_dir}/stubs", f"{work_dir}/outside"
write(f"{root}/example-service/legacy-d.json", b'{"orders": 3}')
write(f"{root}/example-service/legacy-d/orders", b"plain orders")
write(f"{root}/example-service/legacy-d/report.txt", b"report")
write(f"{outside}/secret.json", b"outside")
os.symlink(f"{outside}/secret.json", f"{root}/example-service/escape.json")
os.symlink(outside, f"{root}/example-service/escape-dir")
BAD = (400, b"wstack: bad stub path", "text/plain")
NO_STUB = (404, b"wstack: no stub", "text/plain")

check("a stub file returns 200 with its body and the content type of its extension",
      lambda: stub_response("/stub/example-service/legacy-d/report.txt", root) == (200, b"report", "text/plain"))
check("the base URL of a stub edge serves its .json fixture file",
      lambda: stub_response("/stub/example-service/legacy-d", root) == (200, b'{"orders": 3}', "application/json"))
check("a file with no known type gets application/octet-stream",
      lambda: stub_response("/stub/example-service/legacy-d/orders", root)
      == (200, b"plain orders", "application/octet-stream"))
check("the query string is dropped before the lookup",
      lambda: stub_response("/stub/example-service/legacy-d/orders?page=2&x=..", root)[:2] == (200, b"plain orders"))
check("a missing stub returns 404 wstack: no stub",
      lambda: stub_response("/stub/example-service/legacy-d/missing", root) == NO_STUB)
check("a folder with no .json file returns 404", lambda: stub_response("/stub/example-service", root) == NO_STUB)
check("two dots inside a name are not a .. segment",
      lambda: stub_response("/stub/example-service/legacy-d/a..b", root) == NO_STUB)
check("a path outside /stub/ returns None",
      lambda: all(stub_response(path, root) is None for path in ("/orders", "/stubs/x", "/stub", "", "/x?/stub/a")))
bad_paths = {
    "an empty rest": "/stub/",
    "an empty rest before a query": "/stub/?name=legacy-d",
    "a .. segment": "/stub/example-service/../example-service/legacy-d.json",
    "a leading .. segment": "/stub/../outside/secret.json",
    "a trailing .. segment": "/stub/example-service/legacy-d/..",
    "a lower case %2e": "/stub/%2e%2e/outside/secret.json",
    "an upper case %2E": "/stub/%2E%2E/outside/secret.json",
    "a lower case %2f": "/stub/..%2foutside/secret.json",
    "an upper case %2F": "/stub/example-service%2Flegacy-d",
    "a backslash": "/stub/example-service\\..\\..\\outside\\secret.json",
    "a NUL": "/stub/example-service/legacy-d\x00.json",
    "a symlink to a file outside the root": "/stub/example-service/escape.json",
    "a symlink escape found by the .json lookup": "/stub/example-service/escape",
    "a symlink to a folder outside the root": "/stub/example-service/escape-dir/secret.json",
    "an absolute path after /stub/": f"/stub/{outside}/secret.json",
}
for label, path in bad_paths.items():
    check(f"400 wstack: bad stub path for {label}", lambda path=path: stub_response(path, root) == BAD)

# stack.stub: runtime stubs in the render volume come before the slice stub files
runtime_file = f"{work_dir}/render/stubs/runtime.json"
answer = wstack_addon.answer_stub
check("with no runtime stub file, the slice stub file answers",
      lambda: answer("/stub/example-service/legacy-d/report.txt", runtime_file, root) == (200, b"report", "text/plain"))
write(runtime_file, json.dumps({
    "legacy-d/report.txt": {"status": 503, "body_b64": "bWFkZS11cCBydW50aW1l", "content_type": "text/plain"},
    "legacy-d/orders/1": {"status": 200, "body_b64": "eyJpZCI6IDF9", "content_type": "application/json"},
    "legacy-d/../outside/secret.json": {"status": 200, "body_b64": "eA==", "content_type": "text/plain"}}).encode())
check("a runtime stub answers before the slice stub file of the same path, with its status",
      lambda: answer("/stub/example-service/legacy-d/report.txt", runtime_file, root)
      == (503, b"made-up runtime", "text/plain"))
check("a runtime stub answers any caller of that app, and the query string is dropped",
      lambda: answer("/stub/worker-b/legacy-d/orders/1?page=2", runtime_file, root)
      == (200, b'{"id": 1}', "application/json"))
check("a path with no runtime stub falls back to the slice stub files",
      lambda: answer("/stub/example-service/legacy-d/orders", runtime_file, root)
      == (200, b"plain orders", "application/octet-stream")
      and answer("/stub/example-service/legacy-d", runtime_file, root) == (200, b'{"orders": 3}', "application/json"))
check("a bad path stays 400 even when a runtime key matches it",
      lambda: answer("/stub/example-service/legacy-d/../outside/secret.json", runtime_file, root) == BAD)
check("a path outside /stub/ gets no stub answer", lambda: answer("/orders", runtime_file, root) is None)
write(runtime_file, b"{not json")
check("an unreadable runtime stub file falls back to the slice stub files",
      lambda: answer("/stub/example-service/legacy-d/report.txt", runtime_file, root) == (200, b"report", "text/plain"))
write(runtime_file, json.dumps({"legacy-d/report.txt": {"status": "x"}}).encode())
check("a malformed runtime entry falls back to the slice stub files",
      lambda: answer("/stub/example-service/legacy-d/report.txt", runtime_file, root) == (200, b"report", "text/plain"))

control = {"18001": {"status": 503, "count": 2}, "18002": {"delay": 1, "count": 1}}
snapshot = copy.deepcopy(control)
first, after_first = next_fault(control, 18001)
second, after_second = next_fault(after_first, 18001)
third, after_third = next_fault(after_second, 18001)
check("count 2 gives the status fault twice", lambda: first == second == {"status": 503})
check("the third call gives no fault", lambda: third is None)
check("the control state ends with count 0", lambda: after_third["18001"] == {"status": 503, "count": 0})
check("next_fault never changes its input dict", lambda: control == snapshot and after_first["18001"]["count"] == 1)
check("another port keeps its entry", lambda: after_third["18002"] == {"delay": 1, "count": 1})
check("a delay fault is valid", lambda: next_fault({"18003": {"delay": 0.5, "count": 1}}, 18003)[0] == {"delay": 0.5})
check("a drop fault is valid", lambda: next_fault({"18004": {"drop": True, "count": 1}}, 18004)[0] == {"drop": True})
check("a missing port gives no fault and the control unchanged",
      lambda: next_fault(control, 18009) == (None, control) and control == snapshot)
malformed = {
    "count 0": {"status": 503, "count": 0},
    "two faults": {"status": 503, "delay": 1, "count": 1},
    "no fault": {"count": 1},
    "an unknown fault": {"reset": True, "count": 1},
    "an extra key": {"status": 503, "count": 1, "note": "x"},
    "no count": {"status": 503},
    "a negative count": {"status": 503, "count": -1},
    "a text count": {"status": 503, "count": "1"},
    "a boolean count": {"status": 503, "count": True},
    "a float count": {"status": 503, "count": 1.0},
    "a text status": {"status": "503", "count": 1},
    "a status below 200": {"status": 101, "count": 1},
    "a status above 599": {"status": 600, "count": 1},
    "a text delay": {"delay": "2", "count": 1},
    "a negative delay": {"delay": -1, "count": 1},
    "an infinite delay": {"delay": float("inf"), "count": 1},
    "a drop that is not true": {"drop": False, "count": 1},
    "an entry that is not an object": [503, 1],
}
for label, entry in malformed.items():
    bad_control = {"18001": entry}
    check(f"{label} gives no fault and the control unchanged",
          lambda bad_control=bad_control: next_fault(bad_control, 18001) == (None, bad_control))
check("a control that is not an object gives no fault", lambda: next_fault([1], 18001) == (None, [1]))

fault_dir = f"{work_dir}/render/recorder"
os.makedirs(fault_dir)
fault_file = f"{fault_dir}/fault.json"
check("a missing fault file gives no fault and creates no file",
      lambda: take_fault(fault_file, 18001) is None and os.listdir(fault_dir) == [])
write(fault_file, b"{not json")
check("an unreadable fault file gives no fault and stays as it was",
      lambda: take_fault(fault_file, 18001) is None and read(fault_file) == b"{not json")
write(fault_file, b"[1, 2]")
check("a fault file that is not an object gives no fault", lambda: take_fault(fault_file, 18001) is None)
write(fault_file, json.dumps({"18001": {"status": 503, "count": 1}}).encode())
check("a fault file entry gives its fault", lambda: take_fault(fault_file, 18001) == {"status": 503})
check("the fault file then holds count 0",
      lambda: json.loads(read(fault_file)) == {"18001": {"status": 503, "count": 0}})
check("the write leaves no temp file in the folder", lambda: os.listdir(fault_dir) == ["fault.json"])
check("the next call gives no fault", lambda: take_fault(fault_file, 18001) is None)

class Flow:  # the parts of a mitmproxy flow that the call log reads
    def __init__(self, path, injected=None):
        self.client_conn = type("Conn", (), {"sockname": ("172.18.0.2", 18001)})()
        self.request = type("Request", (), {"method": "POST", "path": path})()
        self.metadata = {"wstack_injected": injected} if injected else {}


calls_file = f"{fault_dir}/calls.jsonl"
line = call_line(Flow("/orders/7?token=made-up-secret", "status:503"), 503)
entry = json.loads(line)
check("a call line is one JSON line", lambda: line.endswith("\n") and line.count("\n") == 1)
check("a call line holds the port, method, path, status, injected, and time",
      lambda: sorted(entry) == ["injected", "method", "path", "port", "status", "time"]
      and (entry["port"], entry["method"], entry["path"], entry["status"], entry["injected"])
      == (18001, "POST", "/orders/7", 503, "status:503"))
check("a call line has no query string", lambda: "made-up-secret" not in line and "token" not in line)
check("the time is UTC ISO 8601", lambda: entry["time"].endswith("+00:00") and entry["time"][4] == "-")
check("a call with no fault has injected null and a dropped call has status 0",
      lambda: {**json.loads(call_line(Flow("/x"), 0)), "time": 0} == {
          "port": 18001, "method": "POST", "path": "/x", "status": 0, "injected": None, "time": 0})
append_call(calls_file, line)
append_call(calls_file, call_line(Flow("/y"), 200))
check("append_call adds one line per call", lambda: len(read(calls_file).decode().splitlines()) == 2)
check("the call log is readable by another user", lambda: oct(os.stat(calls_file).st_mode & 0o777) == "0o644")
error_log = f"{work_dir}/error-calls.jsonl"
wstack_addon.CALLS_FILE = error_log
answered = Flow("/z")
answered.response = object()
wstack_addon.error(answered)
check("the error hook logs nothing for a flow that has a response", lambda: not os.path.exists(error_log))
unanswered = Flow("/z", "drop")
unanswered.response = None
wstack_addon.error(unanswered)
check("the error hook logs one line with status 0 for a flow with no response",
      lambda: [(row["path"], row["status"], row["injected"]) for row in map(json.loads, read(error_log).decode().splitlines())]
      == [("/z", 0, "drop")])
check("a call log that cannot be written does not raise",
      lambda: append_call(f"{work_dir}/missing-folder/calls.jsonl", line) is None)
PY

driver_status=0
driver_out="$(python3 -I "$work_dir/driver.py" "$recorder_dir" "$work_dir" 2>&1)" || driver_status=$?
while IFS= read -r line; do
  case "$line" in
    PASS$'\t'*) assert "${line#*$'\t'}" true ;;
    FAIL$'\t'*) assert "${line#*$'\t'}" false ;;
    *) echo "$line" ;;
  esac
done <<< "$driver_out"
assert "the driver ran to the end" '[ "$driver_status" = 0 ]'
finish
