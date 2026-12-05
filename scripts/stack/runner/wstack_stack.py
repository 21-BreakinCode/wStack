"""The helper that scenario code calls: `from wstack_stack import stack` (spec section 11, rulings R69-R74). It reads
its setup from WSTACK_* variables of the runner container when a call needs them. No error text holds a response
body or message data, because they can hold a secret. Standard library only."""
from __future__ import annotations

import base64
import json as jsonlib
import mimetypes
import os
import re
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

FAULT_FILE = "/render/recorder/fault.json"
CALLS_FILE = "/render/recorder/calls.jsonl"
TAP_FILE = "/render/taps/messages.jsonl"
STUB_FILE = "/render/stubs/runtime.json"  # stack.stub entries; the recorder reads it, the render volume is in both
APP_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]*")
REFUSED_STUB_TOKENS = ("%2e", "%2f", "\\", "\x00", "?")  # the stub_response rules of wstack_addon.py, plus a query
STUB_PORT = 18000  # the stub listener of stack_compose.py and wstack_addon.py
FAULT_KINDS = ("status", "delay", "drop")
FAULT_FILE_MODE = 0o644  # the recorder runs as the mitmproxy user and must read the file
HTTP_TIMEOUT_S = 120  # shortcut: one fixed timeout per call; add an argument when a scenario needs a longer call
POLL_S = 0.5
JOBS_DIR = "/jobs"  # a host folder that stack-run.sh mounts; stack_jobs.py answers each request file in it
JOB_RESULT_MARGIN_S = 120  # compose start, the resolver lookup, and the redact step come on top of the job timeout
MAX_JOB_TIMEOUT_S = 3600


class Response:
    """One HTTP answer. It keeps the body for the scenario code. The helper never prints it (ruling R74)."""

    def __init__(self, status: int, body: bytes):
        self.status = status
        self.text = body.decode("utf-8", errors="replace")

    def json(self):
        return jsonlib.loads(self.text)


def _send(url: str, method: str = "GET", body: bytes | None = None, headers: dict | None = None) -> tuple:
    """(status, body) of one call. An error status is an answer too, so it does not raise."""
    request = urllib.request.Request(url, data=body, method=method, headers=headers or {})
    try:
        with urllib.request.urlopen(request, timeout=HTTP_TIMEOUT_S) as reply:
            return reply.status, reply.read()
    except urllib.error.HTTPError as error:  # expected: an error status is an answer too
        with error:
            return error.code, error.read()


def _api(url: str, method: str = "GET", payload: dict | None = None) -> dict:
    """The JSON answer of an emulator call. An error names the status only."""
    body = None if payload is None else jsonlib.dumps(payload).encode()
    status, data = _send(url, method, body, {"Content-Type": "application/json"} if body else {})
    if not 200 <= status < 300:
        raise RuntimeError(f"{method} {url.split('?', 1)[0]}: HTTP {status}")
    return jsonlib.loads(data or b"{}")


def _jsonl(path: str, offset: int = 0) -> list:
    """The finished lines of a JSONL file after byte offset, or [] when it does not exist yet."""
    try:
        with open(path, "rb") as handle:
            handle.seek(offset)
            text = handle.read().decode("utf-8")
    except FileNotFoundError:  # expected: no file yet means no lines
        return []
    return [jsonlib.loads(line) for line in text.split("\n")[:-1] if line]  # the last piece can be a partial line


def _size(path: str) -> int:
    try:
        return os.path.getsize(path)
    except FileNotFoundError:  # expected: no file yet means size 0
        return 0


def _write_json_file(path: str, data) -> None:
    """Replace the file in one step, so the reader (the recorder addon, stack_jobs.py) never reads half a file."""
    fd, temp_path = tempfile.mkstemp(dir=os.path.dirname(path), prefix="." + os.path.basename(path) + ".")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            os.fchmod(handle.fileno(), FAULT_FILE_MODE)
            jsonlib.dump(data, handle)
        os.replace(temp_path, path)
    except BaseException:  # expected: cleanup, then it re-raises
        if os.path.exists(temp_path):
            os.unlink(temp_path)
        raise


def _listener_port(edge: str) -> int:
    """The recorder port of "<from>-><to>", from WSTACK_RECORDER_PORTS (ruling R70)."""
    ports = jsonlib.loads(os.environ["WSTACK_RECORDER_PORTS"])
    if edge not in ports:
        raise KeyError(f"no recorder listener for edge {edge}")
    return ports[edge]


class _Stack:
    def __init__(self):
        self.injected = False  # the runner resets it before each scenario (ruling R73)
        self._offsets = {}  # file path -> its size when the scenario started (ruling R157)
        self.jobs = []  # the stack.run calls of this scenario, for the report
        self._stubs = {}  # the stack.stub entries of this scenario
        self._job_count = 0

    def _start_scenario(self) -> None:
        """The runner calls this before each scenario (ruling R157): no fault of an earlier scenario stays, and
        calls() and wait_message read only the lines written after this point."""
        self.injected = False
        self.jobs = []
        self._stubs = {}
        stub_file = os.environ.get("WSTACK_STUB_FILE", STUB_FILE)
        if os.path.exists(stub_file):
            os.remove(stub_file)
        fault_file = os.environ.get("WSTACK_FAULT_FILE", FAULT_FILE)
        if os.path.exists(fault_file):
            _write_json_file(fault_file, {})
        self._offsets = {path: _size(path) for path in (os.environ.get("WSTACK_CALLS_FILE", CALLS_FILE),
                                                        os.environ.get("WSTACK_TAP_FILE", TAP_FILE))}

    @property
    def run_id(self) -> str:
        return os.environ["WSTACK_RUN_ID"]

    def http(self, app: str, method: str, path: str, json=None, files=None, headers=None) -> Response:
        """Call app through its runner listener, WSTACK_URL_<APP>. files is {field: (file name, bytes)}."""
        if json is not None and files:
            raise ValueError("http: pass json or files, not both")
        base = os.environ[f"WSTACK_URL_{app.upper().replace('-', '_')}"]
        body, content_type = None, None
        if files:
            boundary = uuid.uuid4().hex
            body = b"".join(
                (f'--{boundary}\r\nContent-Disposition: form-data; name="{field}"; filename="{name}"\r\n'
                 f"Content-Type: {mimetypes.guess_type(name)[0] or 'application/octet-stream'}\r\n\r\n").encode()
                + data + b"\r\n" for field, (name, data) in files.items()) + f"--{boundary}--\r\n".encode()
            content_type = f"multipart/form-data; boundary={boundary}"
        elif json is not None:
            body, content_type = jsonlib.dumps(json).encode(), "application/json"
        status, data = _send(base + path, method, body,
                             {**({"Content-Type": content_type} if content_type else {}), **(headers or {})})
        return Response(status, data)

    def publish(self, topic: str, data: bytes) -> str:
        """Publish one message through the emulator REST API and return its id. The runner is not an app, so its
        message always stands in for a real publisher, and the scenario is injected (ruling R72)."""
        self.injected = True
        url = (f"http://{os.environ['WSTACK_PUBSUB_HOST']}/v1/projects/{os.environ['WSTACK_PROJECT']}"
               f"/topics/{urllib.parse.quote(topic, safe='')}:publish")
        return _api(url, "POST", {"messages": [{"data": base64.b64encode(data).decode()}]})["messageIds"][0]

    def wait_message(self, topic: str, match, timeout: float) -> dict:
        """The first tap line of topic that match(line) accepts. The line holds the message as data_b64."""
        deadline = time.monotonic() + timeout
        while True:
            tap_file = os.environ.get("WSTACK_TAP_FILE", TAP_FILE)
            for line in _jsonl(tap_file, self._offsets.get(tap_file, 0)):
                if line.get("topic") == topic and match(line):
                    return line
            if time.monotonic() >= deadline:
                raise TimeoutError(f"wait_message: no matching message on {topic} within {timeout} s")
            time.sleep(POLL_S)

    def storage_list(self, bucket: str) -> list:
        """The object names in bucket, across all list pages (ruling R73)."""
        url = f"http://{os.environ['WSTACK_GCS_HOST']}/storage/v1/b/{urllib.parse.quote(bucket, safe='')}/o"
        names, token = [], None
        while True:
            page = _api(url + (f"?{urllib.parse.urlencode({'pageToken': token})}" if token else ""))
            names = names + [item["name"] for item in page.get("items") or []]
            token = page.get("nextPageToken")
            if not token:
                return names

    def storage_put(self, bucket: str, path: str, data: bytes) -> None:
        """Upload data to bucket/path in the storage emulator. A missing bucket is created first. A non-2xx answer
        raises with the status only."""
        if not isinstance(data, bytes):
            raise TypeError("storage_put: data must be bytes")
        host = os.environ["WSTACK_GCS_HOST"]
        create_url = f"http://{host}/storage/v1/b?{urllib.parse.urlencode({'project': os.environ['WSTACK_PROJECT']})}"
        status, _body = _send(create_url, "POST", jsonlib.dumps({"name": bucket}).encode(),
                              {"Content-Type": "application/json"})
        if not (200 <= status < 300 or status == 409):  # 409: the bucket exists
            raise RuntimeError(f"storage_put: create bucket: HTTP {status}")
        query = urllib.parse.urlencode({"uploadType": "media", "name": path}, quote_via=urllib.parse.quote)
        status, _body = _send(f"http://{host}/upload/storage/v1/b/{urllib.parse.quote(bucket, safe='')}/o?{query}",
                              "POST", data, {"Content-Type": "application/octet-stream"})
        if not 200 <= status < 300:
            raise RuntimeError(f"storage_put: upload: HTTP {status}")

    def calls(self, edge: str) -> list:
        """The call log lines of one edge (ruling R70). mitmproxy writes the HAR only on a stop, so this reads the
        call log that the recorder addon appends to."""
        port = _listener_port(edge)
        calls_file = os.environ.get("WSTACK_CALLS_FILE", CALLS_FILE)
        return [line for line in _jsonl(calls_file, self._offsets.get(calls_file, 0))
                if str(line.get("port")) == str(port)]

    def inject(self, edge: str, fault: dict, count: int) -> None:
        """Set the fault of edge's port for its next count calls, and keep the other entries (ruling R71). fault is
        {"status": <code>}, {"delay": <seconds>}, or {"drop": True}."""
        port = _listener_port(edge)
        if port == STUB_PORT:
            raise ValueError("stub edges have no fault listener")
        is_count = isinstance(count, int) and not isinstance(count, bool) and count > 0
        if not (isinstance(fault, dict) and len(fault) == 1 and set(fault) <= set(FAULT_KINDS) and is_count):
            raise ValueError(f"inject: fault must be one of {FAULT_KINDS} with a count of 1 or more")
        self.injected = True
        fault_file = os.environ.get("WSTACK_FAULT_FILE", FAULT_FILE)
        # shortcut: a fault the addon takes between this read and the replace comes back; add a lock if calls
        # are still in flight when a scenario injects
        try:
            with open(fault_file, encoding="utf-8") as handle:
                control = jsonlib.load(handle)
        except FileNotFoundError:  # expected: no fault file yet means no faults
            control = {}
        _write_json_file(fault_file, {**control, str(port): {**fault, "count": count}})

    def run(self, app: str, command: list, timeout: float = 600, service: str | None = None,
            env: dict | None = None) -> dict:
        """Run a one-shot job of app on the host: docker compose run of its slice service (service, or the only one)
        with command, a list of strings. env is {NAME: value}, passed as -e NAME=value. The host checks the request. It returns {"exit_code": int or None, "output":
        the last 200 lines, redacted}. exit_code is None when the host refused the request or the job timed out, and
        output then says which."""
        self._job_count += 1
        request_id = f"{self.run_id}-{self._job_count}"
        jobs_dir = os.environ.get("WSTACK_JOBS_DIR", JOBS_DIR)
        result_path = os.path.join(jobs_dir, request_id + ".result.json")
        _write_json_file(os.path.join(jobs_dir, request_id + ".request.json"),
                         {"app": app, "service": service, "command": command, "timeout": timeout, "env": env})
        is_valid_timeout = isinstance(timeout, (int, float)) and not isinstance(timeout, bool) \
            and 0 < timeout <= MAX_JOB_TIMEOUT_S
        limit = JOB_RESULT_MARGIN_S + (timeout if is_valid_timeout else 0)
        deadline = time.monotonic() + limit
        while not os.path.exists(result_path):
            if time.monotonic() >= deadline:
                raise TimeoutError(f"stack.run: no result from the host within {limit} s")
            time.sleep(POLL_S)
        with open(result_path, encoding="utf-8") as handle:
            result = jsonlib.load(handle)
        # env names only: a value can be a token, and stack.jobs goes into results.json and the report
        self.jobs = self.jobs + [{"app": app, "command": command, "env": sorted(env) if isinstance(env, dict) else [],
                                  "exit_code": result.get("exit_code"), "log": result.get("log")}]
        return {"exit_code": result.get("exit_code"), "output": result.get("output", "")}

    def stub(self, to_app: str, path: str, body, status: int = 200) -> None:
        """Make the recorder answer ${WSTACK_URL_<TO_APP>}/<path> with body (bytes, str, or a JSON dict or list) and
        status, for this scenario only. It comes before the slice's stubs/ files. It does not mark the scenario
        injected: it stands in for an app outside the stack, like a stub file."""
        is_path = isinstance(path, str) and bool(path) and not path.startswith("/") and ".." not in path.split("/") \
            and not any(token in path.lower() for token in REFUSED_STUB_TOKENS)
        is_status = isinstance(status, int) and not isinstance(status, bool) and 200 <= status <= 599
        is_app = isinstance(to_app, str) and APP_NAME.fullmatch(to_app)
        if not (is_path and is_status and is_app and isinstance(body, (bytes, str, dict, list))):
            raise ValueError("stub: to_app is an app name, path is relative with no .., %2e, %2f, \\, NUL, or ?, "
                             "status is 200 to 599, and body is bytes, str, dict, or list")
        if isinstance(body, (dict, list)):
            data, content_type = jsonlib.dumps(body).encode(), "application/json"
        else:
            data = body.encode() if isinstance(body, str) else body
            content_type = mimetypes.guess_type(path)[0] or "application/octet-stream"
        self._stubs = {**self._stubs, f"{to_app}/{path}": {
            "status": status, "body_b64": base64.b64encode(data).decode(), "content_type": content_type}}
        stub_file = os.environ.get("WSTACK_STUB_FILE", STUB_FILE)
        os.makedirs(os.path.dirname(stub_file), exist_ok=True)
        _write_json_file(stub_file, self._stubs)

    def wait_until(self, check, timeout: float, interval: float = 1.0) -> None:
        """Return when check() is true. A check that raises counts as false. After timeout, raise TimeoutError with
        the text of the last exception."""
        deadline = time.monotonic() + timeout
        last_error = None
        while True:
            try:
                if check():
                    return
            except Exception as error:  # expected: the check can fail until the condition holds
                last_error = error
            if time.monotonic() >= deadline:
                detail = f"; last error: {type(last_error).__name__}: {last_error}" if last_error else ""
                raise TimeoutError(f"wait_until: not true within {timeout} s{detail}")
            time.sleep(interval)


stack = _Stack()
