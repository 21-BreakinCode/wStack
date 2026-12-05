#!/usr/bin/env python3
"""The host side of stack.run (spec section 11). stack-run.sh starts `watch` next to the runner. It answers each
<run id>-<n>.request.json in the jobs folder with <run id>-<n>.result.json: it checks the request, runs the job with
stack-job.sh, and keeps its redacted log as <log dir>/<run id>-<n>.log. The runner runs feature code, so it gets no
Docker access, and every request is untrusted. A refused request gets exit_code None and a one-line reason. The
printed lines hold ids, app names, and exit codes, never a command or job output. Standard library only."""
from __future__ import annotations

import json
import math
import os
import re
import signal
import stat
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from stack_compose import APP_LABEL, _services  # noqa: E402
from stack_state import STACK_ID, load_json, state_dir  # noqa: E402

USAGE = "usage: stack_jobs.py watch <stack id> <run id> <jobs dir> <log dir>"
JOB_SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "stack-job.sh")
REQUEST_SUFFIX, RESULT_SUFFIX = ".request.json", ".result.json"
MAX_TIMEOUT_S = 3600
MAX_ENV_ENTRIES = 20
ENV_NAME = re.compile(r"[A-Z_][A-Z0-9_]*")
MAX_REQUEST_BYTES = 65536
OUTPUT_LINES = 200
POLL_S = 0.5


def _labels(service: dict) -> dict:
    labels = service.get("labels") or {}
    return dict(str(label).partition("=")[::2] for label in labels) if isinstance(labels, list) else labels


def check_request(request, stack_id: str) -> tuple:
    """(service, command, timeout in whole seconds, env NAME=value list) of a valid request, else ValueError with the
    reason. Valid: the stack is up, app is one of its services, service is a compose service of the app's slice with
    the label wstack.app: <app> (or None when the slice has only one), command is a non-empty list of strings, timeout
    is a number above 0 and at most 3600, and env is None or at most 20 NAME: value strings. A NAME matches
    [A-Z_][A-Z0-9_]* and never starts with WSTACK_, so a job cannot change the wStack wiring. A value is one line."""
    if not isinstance(request, dict):
        raise ValueError("the request is not a JSON object")
    app, service, command, timeout, env = (request.get(key)
                                           for key in ("app", "service", "command", "timeout", "env"))
    plan = load_json(state_dir(stack_id) / "plan.json", {})
    if plan.get("status") != "up":
        raise ValueError(f"stack {stack_id} is not up")
    if not isinstance(app, str) or app not in (plan.get("services") or {}):
        raise ValueError("app is not a service of this stack")
    compose = load_json(state_dir(stack_id) / "compose" / f"{app}.json", {})
    slice_services = sorted(name for name, item in _services(compose).items()
                            if isinstance(item, dict) and _labels(item).get(APP_LABEL) == app)
    if service is None:
        if len(slice_services) != 1:
            raise ValueError(f"app {app} has {len(slice_services)} slice services: pass service=")
        service = slice_services[0]
    elif service not in slice_services:
        raise ValueError(f"service is not a slice service of {app}")
    if not (isinstance(command, list) and command and all(isinstance(part, str) and "\0" not in part
                                                          for part in command)):
        raise ValueError("command must be a non-empty list of strings")
    if isinstance(timeout, bool) or not isinstance(timeout, (int, float)) or not 0 < timeout <= MAX_TIMEOUT_S:
        raise ValueError(f"timeout must be a number above 0 and at most {MAX_TIMEOUT_S}")
    env = {} if env is None else env
    if not (isinstance(env, dict) and len(env) <= MAX_ENV_ENTRIES):
        raise ValueError(f"env must be an object of at most {MAX_ENV_ENTRIES} entries")
    for name, value in env.items():
        if not ENV_NAME.fullmatch(name) or name.startswith("WSTACK_"):
            raise ValueError("env names match [A-Z_][A-Z0-9_]* and never start with WSTACK_")
        if not isinstance(value, str) or any(char in value for char in "\n\r\0"):
            raise ValueError(f"env value of {name} must be a one-line string")
    return service, command, math.ceil(timeout), [f"{name}={env[name]}" for name in sorted(env)]


def _read_request(path: str):
    """The JSON of a request file. A link or any other file that is not plain is refused: the runner owns the
    folder, and a link could point at a host file."""
    if not stat.S_ISREG(os.lstat(path).st_mode):
        raise ValueError("the request is not a plain file")
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as handle:
        data = handle.read(MAX_REQUEST_BYTES + 1)
    if len(data) > MAX_REQUEST_BYTES:
        raise ValueError(f"the request is larger than {MAX_REQUEST_BYTES} bytes")
    try:
        return json.loads(data.decode("utf-8"))
    except ValueError:  # expected: re-raised with a fixed message
        raise ValueError("the request is not JSON") from None


def _tail(path: str) -> str:
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            lines = handle.read().splitlines(keepends=True)
    except FileNotFoundError:  # expected: no log file gives empty output
        return ""
    return "".join(lines[-OUTPUT_LINES:])


def remove_job_container(container: str) -> None:
    """Remove a job container. docker's stderr can quote Vault values, so a failure prints a fixed line instead."""
    removed = subprocess.run(["docker", "rm", "-f", container],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)  # handled: the exit code is checked below
    if removed.returncode != 0:
        print(f"stack_jobs: could not remove the job container {container} (docker exit {removed.returncode})", file=sys.stderr)


def run_job(stack_id: str, request_id: str, log_dir: str, service: str, command: list, timeout_s: int,
            env_args: list) -> dict:
    """Run one checked job through stack-job.sh. On timeout, remove the job container, so compose run ends."""
    container, log_name = f"wstack-{stack_id}-job-{request_id}", f"{request_id}.log"
    process = subprocess.Popen(["bash", JOB_SCRIPT, stack_id, log_dir, container, log_name, service, *env_args, "--",
                                *command],
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, text=True)  # handled: the job writes to its log file and returns its status on stdout; stderr can quote Vault values
    is_timed_out = False
    try:
        try:
            status_text, _ = process.communicate(timeout=timeout_s)
        except subprocess.TimeoutExpired:  # expected: a timeout is a normal outcome, flagged by is_timed_out
            is_timed_out = True
            remove_job_container(container)
            status_text, _ = process.communicate()
    except BaseException:  # handled: SIGTERM from stack-run.sh: the job container is removed, then the signal is re-raised
        remove_job_container(container)
        process.kill()
        raise
    log_path = os.path.join(log_dir, log_name)
    result = {"output": _tail(log_path)}
    if os.path.exists(log_path):
        result["log"] = f"logs/jobs/{log_name}"
    status_line = (status_text.strip().splitlines() or [""])[-1]
    if is_timed_out:
        return {**result, "exit_code": None,
                "output": result["output"] + f"stack.run: timed out after {timeout_s} s: the job container was removed"}
    match = re.fullmatch(r"exit ([0-9]{1,3})", status_line)
    if match:
        return {**result, "exit_code": int(match.group(1))}
    return {**result, "exit_code": None, "output": f"stack.run: the job did not run: {status_line or 'no status'}"}


def _write_result(path: str, result: dict) -> None:
    """os.replace swaps the name itself, so a link the runner put at the result path never redirects the write."""
    fd, temp_path = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".result.")
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        os.fchmod(handle.fileno(), 0o644)
        json.dump(result, handle)
    os.replace(temp_path, path)


def handle_request(stack_id: str, run_id: str, jobs_dir: str, log_dir: str, name: str) -> str:
    """Answer one request file and remove it. Returns the line to print."""
    request_id = name[:-len(REQUEST_SUFFIX)]
    request_path = os.path.join(jobs_dir, name)
    app = None
    try:
        if not re.fullmatch(re.escape(run_id) + r"-[0-9]{1,6}", request_id):
            raise ValueError("the request file name is not <run id>-<n>.request.json of this run")
        request = _read_request(request_path)
        service, command, timeout_s, env_args = check_request(request, stack_id)
        app = request["app"]
        result = run_job(stack_id, request_id, log_dir, service, command, timeout_s, env_args)
    except (ValueError, OSError) as error:  # handled: the refusal goes into the result file
        result = {"exit_code": None, "output": f"stack.run refused: {error}"}
    except Exception as error:  # expected: a bad request never stops the loop
        result = {"exit_code": None, "output": f"stack.run refused: {type(error).__name__}"}
    _write_result(os.path.join(jobs_dir, request_id + RESULT_SUFFIX), result)
    if os.path.lexists(request_path):
        os.unlink(request_path)
    if app is None:
        return f"stack-run: job {request_id}: refused"
    exit_code = result["exit_code"]
    return f"stack-run: job {request_id}: {app} " + ("no exit code" if exit_code is None else f"exit {exit_code}")


def watch(stack_id: str, run_id: str, jobs_dir: str, log_dir: str) -> int:
    """Answer requests until SIGTERM. The helper waits for each result, so requests come one at a time."""
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    while True:
        for name in sorted(os.listdir(jobs_dir)):
            if name.endswith(REQUEST_SUFFIX):
                print(handle_request(stack_id, run_id, jobs_dir, log_dir, name), flush=True)
        time.sleep(POLL_S)


def main(argv: list) -> int:
    if len(argv) != 5 or argv[0] != "watch" or not STACK_ID.fullmatch(argv[1]):
        print(USAGE, file=sys.stderr)
        return 2
    return watch(*argv[1:5])


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
