"""The mitmproxy addon of the stack recorder (spec sections 9 and 11). It answers each call on the stub listener from
the slices' stub files, and it applies the faults that the fault file asks for on the edge listeners. mitmdump writes
the HAR of every call (--set hardump). The module imports mitmproxy only inside the request hook, so its pure
functions run on plain Python 3.9."""
from __future__ import annotations

import asyncio
import json
import logging
import math
import mimetypes
import os
import tempfile

STUB_PORT = 18000
STUB_ROOT = "/stubs"
STUB_PREFIX = "/stub/"
FAULT_FILE = "/render/recorder/fault.json"
FAULT_KINDS = ("status", "delay", "drop")
INJECTED_HEADER = "x-wstack-injected"
INJECTED_KEY = "wstack_injected"
BAD_STUB_PATH = (400, b"wstack: bad stub path", "text/plain")
NO_STUB = (404, b"wstack: no stub", "text/plain")
REFUSED_STUB_TOKENS = ("%2e", "%2f", "\\", "\x00")

logger = logging.getLogger(__name__)


def stub_response(path: str, stub_root: str) -> tuple[int, bytes, str] | None:
    """(status, body, content type) for a /stub/<rest> path, or None for any other path. <rest> is relative to
    stub_root. The exact file wins, then <rest>.json. A request never reads a file outside stub_root."""
    path = path.split("?", 1)[0]
    if not path.startswith(STUB_PREFIX):
        return None
    rest = path[len(STUB_PREFIX):]
    if not rest or ".." in rest.split("/") or any(token in rest.lower() for token in REFUSED_STUB_TOKENS):
        return BAD_STUB_PATH
    root = os.path.realpath(stub_root)
    exact = os.path.join(root, rest)
    for candidate in (exact, exact + ".json"):
        real_path = os.path.realpath(candidate)
        if os.path.commonpath([root, real_path]) != root:
            return BAD_STUB_PATH
        if os.path.isfile(real_path):
            with open(real_path, "rb") as handle:
                return 200, handle.read(), mimetypes.guess_type(candidate)[0] or "application/octet-stream"
    return NO_STUB


def next_fault(control: dict, edge_port: int) -> tuple[dict | None, dict]:
    """(fault, new control) for one call on edge_port. The fault is {"status": <code>}, {"delay": <seconds>}, or
    {"drop": True}. A missing port, a count of 0, or a malformed entry gives (None, control). The input stays as it
    was."""
    port = str(edge_port)
    entry = control.get(port) if isinstance(control, dict) else None
    kinds = [kind for kind in FAULT_KINDS if kind in entry] if isinstance(entry, dict) else []
    if len(kinds) != 1 or set(entry) != {kinds[0], "count"}:
        return None, control
    kind, value, count = kinds[0], entry[kinds[0]], entry["count"]
    is_number = isinstance(value, (int, float)) and not isinstance(value, bool)
    valid_values = {"status": is_number and isinstance(value, int) and 200 <= value <= 599,  # 1xx is not a final answer
                    "delay": is_number and math.isfinite(value) and value >= 0,
                    "drop": value is True}
    count_is_positive = isinstance(count, int) and not isinstance(count, bool) and count > 0
    if not (count_is_positive and valid_values[kind]):
        return None, control
    return {kind: value}, {**control, port: {**entry, "count": count - 1}}


def take_fault(fault_file: str, edge_port: int) -> dict | None:
    """Read the fault file, take the next fault of edge_port, and write the new count back. This has no await, so
    no other hook runs between the read and the write. A missing or unreadable fault file means no fault."""
    try:
        with open(fault_file, encoding="utf-8") as handle:
            control = json.load(handle)
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as error:
        logger.warning("wstack: fault file %s is unreadable, so no fault: %s", fault_file, error)
        return None
    fault, new_control = next_fault(control, edge_port)
    if fault is None:
        return None
    fd, temp_path = tempfile.mkstemp(dir=os.path.dirname(fault_file), prefix=os.path.basename(fault_file) + ".")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(new_control, handle)
        os.replace(temp_path, fault_file)
    except BaseException:
        if os.path.exists(temp_path):
            os.unlink(temp_path)
        raise
    return fault


async def request(flow) -> None:
    """On the stub listener, answer every call from the stub files. On an edge listener, apply its next fault."""
    from mitmproxy import http

    port = flow.client_conn.sockname[1]
    if port == STUB_PORT:
        status, body, content_type = stub_response(flow.request.path, STUB_ROOT) or NO_STUB
        flow.response = http.Response.make(status, body, {"Content-Type": content_type})
        return
    fault = take_fault(FAULT_FILE, port)
    if fault is None:
        return
    kind, value = next(iter(fault.items()))
    if kind == "drop":
        flow.kill()
        return
    flow.metadata[INJECTED_KEY] = f"{kind}:{value}"
    if kind == "status":
        flow.response = http.Response.make(value, f"wstack: injected {value}".encode(), {"Content-Type": "text/plain"})
        return
    await asyncio.sleep(value)


def response(flow) -> None:
    """Mark an injected call in its response, so the HAR shows it."""
    injected = flow.metadata.get(INJECTED_KEY)
    if injected:
        flow.response.headers[INJECTED_HEADER] = injected
