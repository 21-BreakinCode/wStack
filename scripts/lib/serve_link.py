#!/usr/bin/env python3
"""Usage: serve_link.py <serve.json> <file name>

Prints the link of one page in the pages folder of the wStack page server (scripts/page/page.mjs serve).
Follows readServeInfo, pageToken, and pageLink of scripts/page/src/serve.js.
Exit 0 link printed, 1 no live server, 2 usage error or a bad file name.
"""
import base64
import hashlib
import hmac
import json
import os
import re
import subprocess
import sys
import time
from urllib.parse import quote

LOOPBACK_HOST = "127.0.0.1"
TOKEN_LENGTH = 22
BOOT_SLACK_MS = 5000
ORIGIN_PATTERN = re.compile(r"^https?://[^\s/?#]+$", re.IGNORECASE)


def boot_time_ms():
    """Boot time in ms since the epoch, or None when the system does not tell."""
    try:
        with open("/proc/uptime") as uptime_file:
            return (time.time() - float(uptime_file.read().split()[0])) * 1000
    except (OSError, ValueError, IndexError):  # expected: no /proc/uptime off Linux; sysctl below is the macOS way
        pass
    try:
        boottime_text = subprocess.run(["sysctl", "-n", "kern.boottime"], capture_output=True, text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):  # expected: no sysctl means the boot time is unknown (documented None)
        return None
    seconds_match = re.search(r"sec = (\d+)", boottime_text)
    return int(seconds_match.group(1)) * 1000 if seconds_match else None


def pid_alive(pid):
    if not isinstance(pid, int) or isinstance(pid, bool) or pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except OSError:  # expected: the server process is gone
        return False
    return True


def live_server(serve_json_path):
    try:
        with open(serve_json_path, encoding="utf-8") as serve_file:
            info = json.load(serve_file)
    except (OSError, ValueError):  # expected: no or unreadable serve.json means no live server, as readServeInfo in serve.js
        return None
    if not isinstance(info, dict):
        return None
    port, secret, started_at, base_url = info.get("port"), info.get("secret"), info.get("startedAt"), info.get("baseUrl")
    if not isinstance(port, int) or isinstance(port, bool):
        return None
    if not isinstance(secret, str) or not secret:
        return None
    if not isinstance(started_at, (int, float)) or isinstance(started_at, bool):
        return None
    booted_ms = boot_time_ms()
    if booted_ms is not None and started_at < booted_ms - BOOT_SLACK_MS:
        return None
    if base_url is not None and not (isinstance(base_url, str) and ORIGIN_PATTERN.match(base_url)):
        return None
    if not pid_alive(info.get("pid")):
        return None
    return {"port": port, "secret": secret, "base_url": base_url}


def page_link(server, file_name):
    digest = hmac.new(server["secret"].encode("utf-8"), ("pages/" + file_name).encode("utf-8"), hashlib.sha256).digest()
    token = base64.urlsafe_b64encode(digest).decode("ascii").rstrip("=")[:TOKEN_LENGTH]
    origin = server["base_url"] or "http://%s:%d" % (LOOPBACK_HOST, server["port"])
    return "%s/p/%s/%s" % (origin, token, quote(file_name, safe="-_.!~*'()"))


def main(argv):
    if len(argv) != 3:
        print("usage: serve_link.py <serve.json> <file name>", file=sys.stderr)
        return 2
    file_name = argv[2]
    if not file_name.endswith(".html") or re.search(r"[/\\\0]", file_name) or ".." in file_name:
        print("serve_link: not a page file name: %s" % file_name, file=sys.stderr)
        return 2
    try:
        server = live_server(argv[1])
        if server is None:
            return 1
        print(page_link(server, file_name))
    except Exception as error:  # handled: printed to stderr, exit 2; exit 1 means "no server", so an odd serve.json must not crash with exit 1
        print("serve_link: %s" % error, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
