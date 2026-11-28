import json
import os

from mitmproxy import http

STUB_DIR = "/stubs"
FAULT_FILE = "/control/fault.json"


def request(flow: http.HTTPFlow) -> None:
    path = flow.request.path.split("?")[0]
    if path.startswith("/stub/"):
        name = path[len("/stub/"):]
        if not name or ".." in name or "/" in name:
            flow.response = http.Response.make(400, b"bad stub name\n")
            return
        stub_file = os.path.join(STUB_DIR, name + ".json")
        if not os.path.isfile(stub_file):
            flow.response = http.Response.make(404, b"no such stub\n")
            return
        with open(stub_file, "rb") as handle:
            flow.response = http.Response.make(200, handle.read(), {"Content-Type": "application/json"})
        return

    # sockname is the proxy-side address of the client connection, so [1] is the listener port
    port = str(flow.client_conn.sockname[1])
    if not os.path.isfile(FAULT_FILE):
        return
    with open(FAULT_FILE) as handle:
        faults = json.load(handle)
    fault = faults.get(port)
    if fault and fault["count"] > 0:
        faults[port] = {**fault, "count": fault["count"] - 1}
        with open(FAULT_FILE, "w") as handle:
            json.dump(faults, handle)
        flow.response = http.Response.make(fault["status"], b"injected fault\n")
