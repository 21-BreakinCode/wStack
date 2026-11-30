#!/usr/bin/env python3
"""Serves one decision page on 127.0.0.1 and waits for the user's answer.

Usage: decision_server.py --page <html> --answer <file> --option <text> [--option <text>]... [--timeout <s>]
Prints the page URL on the first line. Adds one button for each option and a free-text field to the page. The first
valid POST writes the answer to <file> (option text, or "other: <text>") and stops the server. Exit 0 answered,
1 timed out, 2 bad call.
"""
from __future__ import annotations

import argparse
import html
import os
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs

MAX_BODY_BYTES = 10_000


def answer_form(options: list[str]) -> str:
    buttons = "".join(
        f'<button name="answer" value="{html.escape(option, quote=True)}">{html.escape(option)}</button>'
        for option in options
    )
    return (
        '<form method="post" action="/answer" style="position:sticky;bottom:0;display:flex;flex-wrap:wrap;gap:8px;'
        'padding:12px 16px;background:#1d2023;border-top:1px solid #444">'
        f"{buttons}"
        '<input name="other" placeholder="Other answer" style="flex:1;min-width:160px;padding:8px">'
        '<button name="answer" value="other">Send other</button></form>'
    )


def page_with_form(page_html: str, options: list[str]) -> bytes:
    form = answer_form(options)
    marker = page_html.lower().rfind("</body>")
    merged = page_html + form if marker < 0 else page_html[:marker] + form + page_html[marker:]
    return merged.encode("utf-8")


def parse_answer(body: bytes, options: list[str]) -> str | None:
    fields = parse_qs(body.decode("utf-8", errors="replace"))
    picked = (fields.get("answer") or [""])[0]
    if picked in options:
        return picked
    other_text = " ".join((fields.get("other") or [""])[0].split())
    if picked == "other" and other_text:
        return f"other: {other_text}"
    return None


def write_atomically(path: str, text: str) -> None:
    folder = os.path.dirname(os.path.abspath(path))
    fd, temp_path = tempfile.mkstemp(dir=folder, prefix=".answer.")
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        handle.write(text + "\n")
    os.replace(temp_path, path)


def serve(page: bytes, answer_path: str, options: list[str], timeout_s: float) -> int:
    answered = threading.Event()

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, format, *args) -> None:  # noqa: A002 (base class name). Keeps the terminal quiet.
            del format, args

        def reply(self, status: int, body: bytes) -> None:
            self.send_response(status)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self) -> None:
            if answered.is_set():
                self.reply(410, b"<p>This decision is already answered.</p>")
                return
            self.reply(200, page)

        def do_POST(self) -> None:
            length = int(self.headers.get("Content-Length") or 0)
            if self.path != "/answer" or not 0 < length <= MAX_BODY_BYTES or answered.is_set():
                self.reply(400, b"<p>Not accepted.</p>")
                return
            answer = parse_answer(self.rfile.read(length), options)
            if answer is None:
                self.reply(400, b"<p>Pick an option, or type an answer next to Send other.</p>")
                return
            write_atomically(answer_path, answer)
            answered.set()
            self.reply(200, f"<p>Sent: {html.escape(answer)}. You can close this tab.</p>".encode("utf-8"))

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    print(f"http://127.0.0.1:{server.server_address[1]}/", flush=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    got_answer = answered.wait(timeout_s)
    server.shutdown()
    return 0 if got_answer else 1


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--page", required=True)
    parser.add_argument("--answer", required=True)
    parser.add_argument("--option", action="append", required=True)
    parser.add_argument("--timeout", type=float, default=86400)
    args = parser.parse_args()
    options = [" ".join(option.split()) for option in args.option]
    if not os.path.isfile(args.page) or any(not option or option == "other" for option in options):
        print("decision_server: the page must exist and every option must be non-empty and not 'other'", file=sys.stderr)
        return 2
    with open(args.page, encoding="utf-8") as handle:
        page = page_with_form(handle.read(), options)
    return serve(page, args.answer, options, args.timeout)


if __name__ == "__main__":
    sys.exit(main())
