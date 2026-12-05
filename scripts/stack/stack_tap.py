"""Pub/Sub tap (spec sections 10 and 12): copies every message of every topic in the local emulator project into a
JSONL file for the evidence. Each topic gets its own tap subscription, so the real subscribers still get every message.

usage: stack_tap.py --emulator <host:port> --project <project> --out <jsonl> --interval <seconds>

Every pass lists the topics, creates wstack-tap-<topic> once per topic, pulls, writes one line per message, and acks.
A line is {"topic", "tap_started", "received", "data_b64", "attributes"}. Message data can be a secret, so it goes
only into the JSONL file. The output holds topic names and counts only.
"""
from __future__ import annotations

import argparse
import http.client
import json
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone

TAP_PREFIX = "wstack-tap-"
MAX_MESSAGES = 100
TIMEOUT_S = 30
# errors that skip a topic or a pass, and the next pass tries again; http.client.HTTPException is not an OSError
PASS_ERRORS = (OSError, ValueError, KeyError, http.client.HTTPException)


def _call(url: str, method: str = "GET", body=None) -> dict:
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(url, data=data, method=method, headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=TIMEOUT_S) as response:
        return json.loads(response.read() or b"{}")


def _now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def _topics(base: str) -> list:
    names, token = [], ""
    while True:
        page = _call(f"{base}/topics" + (f"?{urllib.parse.urlencode({'pageToken': token})}" if token else ""))
        names += [topic["name"].rsplit("/", 1)[1] for topic in page.get("topics", [])]
        token = page.get("nextPageToken")
        if not token:
            return names


def _create_tap(base: str, project: str, topic: str) -> None:
    try:
        _call(f"{base}/subscriptions/{TAP_PREFIX}{topic}", "PUT", {"topic": f"projects/{project}/topics/{topic}"})
    except urllib.error.HTTPError as error:  # handled: 409 means the tap exists; every other code re-raises
        if error.code != 409:  # 409: the tap exists from an earlier run of this script
            raise


def _drain(base: str, topic: str, tap_started: str, out: str) -> int:
    """Pulls until the tap is empty. Returns the message count."""
    subscription = f"{base}/subscriptions/{TAP_PREFIX}{topic}"
    count = 0
    while True:
        # returnImmediately: without it, an empty pull on the emulator blocks for more than 30 s
        pulled = _call(f"{subscription}:pull", "POST", {"maxMessages": MAX_MESSAGES, "returnImmediately": True})
        received = pulled.get("receivedMessages", [])
        if not received:
            return count
        now = _now()
        rows = [{"topic": topic, "tap_started": tap_started, "received": now,
                 "data_b64": item["message"].get("data", ""), "attributes": item["message"].get("attributes", {})}
                for item in received]
        with open(out, "a", encoding="utf-8") as handle:
            handle.writelines(json.dumps(row) + "\n" for row in rows)
        # write before ack: a failed ack gives a duplicate line, never a lost one
        _call(f"{subscription}:acknowledge", "POST", {"ackIds": [item["ackId"] for item in received]})
        count += len(received)


def tap_once(emulator: str, project: str, out: str, taps: dict) -> dict:
    """One pass over every topic. taps is {topic: tap start time}. Returns the new map. An error on one topic does
    not stop the others, and it prints the error type and HTTP status only."""
    base = f"http://{emulator}/v1/projects/{project}"
    try:
        topics = _topics(base)
    except PASS_ERRORS as error:  # handled: prints the error type and status to stderr
        print(f"stack_tap: cannot list topics: {type(error).__name__} {getattr(error, 'code', '')}", file=sys.stderr)
        return taps
    new_taps = taps
    for topic in topics:
        try:
            if topic not in new_taps:
                _create_tap(base, project, topic)
                new_taps = {**new_taps, topic: _now()}
                print(f"stack_tap: tap on {topic}")
            count = _drain(base, topic, new_taps[topic], out)
        except PASS_ERRORS as error:  # handled: prints the error type and status to stderr
            print(f"stack_tap: {topic}: {type(error).__name__} {getattr(error, 'code', '')}", file=sys.stderr)
            if getattr(error, "code", None) == 404:  # the tap is gone (emulator restart): the next pass creates it
                new_taps = {name: started for name, started in new_taps.items() if name != topic}
            continue
        if count:
            print(f"stack_tap: {topic}: {count} messages")
    return new_taps


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Copy every Pub/Sub message of the local project into a JSONL file.")
    parser.add_argument("--emulator", required=True, help="host:port of the Pub/Sub emulator")
    parser.add_argument("--project", required=True)
    parser.add_argument("--out", required=True, help="the JSONL file to append to")
    parser.add_argument("--interval", type=float, default=5.0, help="seconds between passes")
    args = parser.parse_args(argv)
    taps = {}
    while True:
        taps = tap_once(args.emulator, args.project, args.out, taps)
        sys.stdout.flush()
        time.sleep(args.interval)


if __name__ == "__main__":
    sys.exit(main())
