import http.server
import os

NAME = os.environ["NAME"]


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = ("hello from " + NAME + "\n").encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


http.server.HTTPServer(("0.0.0.0", 8000), Handler).serve_forever()
