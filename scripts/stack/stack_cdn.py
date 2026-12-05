#!/usr/bin/env python3
"""The cdn infra service (spec section 9). It makes a throwaway CA and a server certificate for the cdn host, writes
the CA certificate and a bundle of the system CAs plus that CA to the out folder, and answers GET and HEAD on
https://<host>/<object path> with that object of one bucket of the gcs emulator. Runs in the tools container.
Standard library and the openssl CLI only. The keys stay in a private temp folder, and the CA key is deleted
once it signed the server certificate."""
from __future__ import annotations

import argparse
import http.client
import http.server
import os
import re
import shutil
import ssl
import subprocess
import sys
import tempfile
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from stack_slice import CDN_BUCKET  # noqa: E402

HOST_NAME = re.compile(r"[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*")
PASSED_HEADERS = ("Content-Type", "Content-Length")
DAYS = "30"
OPENSSL_CONFIG = """[req]
distinguished_name = dn
prompt = no
[dn]
CN = wStack local CA
[ca_ext]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
[server_ext]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:{host}
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
"""


def make_certificates(host: str, private_dir: str) -> tuple:
    """(CA cert path, server cert path, server key path) in private_dir. The CA key is gone on return."""
    def path(name):
        return os.path.join(private_dir, name)

    def openssl(*args):
        subprocess.run(["openssl", *args], check=True, capture_output=True)

    with open(path("openssl.cnf"), "w", encoding="utf-8") as handle:
        handle.write(OPENSSL_CONFIG.format(host=host))
    openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", DAYS, "-config", path("openssl.cnf"),
            "-extensions", "ca_ext", "-keyout", path("ca.key"), "-out", path("ca.pem"))
    openssl("req", "-new", "-newkey", "rsa:2048", "-nodes", "-config", path("openssl.cnf"), "-subj", f"/CN={host}",
            "-keyout", path("server.key"), "-out", path("server.csr"))
    openssl("x509", "-req", "-in", path("server.csr"), "-CA", path("ca.pem"), "-CAkey", path("ca.key"),
            "-set_serial", "0x" + os.urandom(8).hex(), "-days", DAYS, "-extfile", path("openssl.cnf"),
            "-extensions", "server_ext", "-out", path("server.pem"))
    os.remove(path("ca.key"))
    return path("ca.pem"), path("server.pem"), path("server.key")


def _write_atomic(path: str, text: str) -> None:
    with open(path + ".tmp", "w", encoding="utf-8") as handle:
        handle.write(text)
    os.replace(path + ".tmp", path)


def _system_bundle() -> str:
    paths = ssl.get_default_verify_paths()
    for candidate in (paths.cafile, paths.openssl_cafile):
        if candidate and os.path.isfile(candidate):
            with open(candidate, encoding="utf-8") as handle:
                return handle.read()
    return ""


def handler_class(upstream: str, bucket: str):
    """A request handler that maps /<object path> to the storage JSON API media download of that object. The
    query is dropped. The path-style /<bucket>/<object> of the emulator answers only its public host name."""
    target = urllib.parse.urlsplit(upstream)
    prefix = f"/storage/v1/b/{urllib.parse.quote(bucket, safe='')}/o/"

    class CdnHandler(http.server.BaseHTTPRequestHandler):
        def _answer(self, send_body: bool) -> None:
            object_name = urllib.parse.unquote(urllib.parse.urlsplit(self.path).path.lstrip("/"))
            if not object_name:
                self.send_error(404)
                return
            connection = http.client.HTTPConnection(target.hostname, target.port or 80, timeout=30)
            try:
                # GET also for HEAD, so the Content-Length is the object's
                connection.request("GET", prefix + urllib.parse.quote(object_name, safe="") + "?alt=media")
                response = connection.getresponse()
            except OSError:  # expected: answers 502 to the client
                connection.close()
                self.send_error(502)
                return
            try:
                self.send_response(response.status)
                for name in PASSED_HEADERS:
                    if response.getheader(name) is not None:
                        self.send_header(name, response.getheader(name))
                self.end_headers()
                if send_body:
                    shutil.copyfileobj(response, self.wfile)
            finally:
                connection.close()

        def do_GET(self):  # noqa: N802
            self._answer(True)

        def do_HEAD(self):  # noqa: N802
            self._answer(False)

    return CdnHandler


def main(argv: list) -> int:
    parser = argparse.ArgumentParser(description="the wStack cdn: HTTPS in front of one gcs emulator bucket")
    for name in ("--upstream", "--bucket", "--host", "--out"):
        parser.add_argument(name, required=True)
    parser.add_argument("--port", type=int, required=True)
    args = parser.parse_args(argv)
    if not CDN_BUCKET.fullmatch(args.bucket) or not HOST_NAME.fullmatch(args.host):
        print("stack_cdn: bad bucket or host name", file=sys.stderr)
        return 2
    os.makedirs(args.out, exist_ok=True)
    for name in ("ca.pem", "ca-bundle.pem"):  # an old bundle must not pass the healthcheck early
        if os.path.exists(os.path.join(args.out, name)):
            os.remove(os.path.join(args.out, name))
    private_dir = tempfile.mkdtemp(prefix="wstack-cdn-")
    ca_cert, server_cert, server_key = make_certificates(args.host, private_dir)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(server_cert, server_key)
    server = http.server.ThreadingHTTPServer(("0.0.0.0", args.port), handler_class(args.upstream, args.bucket))
    server.socket = context.wrap_socket(server.socket, server_side=True)
    with open(ca_cert, encoding="utf-8") as handle:
        ca_text = handle.read()
    _write_atomic(os.path.join(args.out, "ca.pem"), ca_text)
    system = _system_bundle()
    # written last: the healthcheck reads it, and the server is listening by now
    _write_atomic(os.path.join(args.out, "ca-bundle.pem"), system + ("" if system.endswith("\n") or not system else "\n")
                  + ca_text)
    print(f"stack_cdn: serving bucket {args.bucket} at https://{args.host}:{args.port}", flush=True)
    server.serve_forever()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
