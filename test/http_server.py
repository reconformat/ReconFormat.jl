# Copyright (c) 2026 CAE Tech Limited
# SPDX-License-Identifier: MIT
"""A local HTTP server for the URL source tests, run in CI only (never start it on a
developer's machine unasked).

Serves the files under ROOT, in a mode chosen by the first path segment:

    /range/NAME     honours single-range Range headers (206; 416 past the end)
    /norange/NAME   ignores Range and sends the whole file (200), as some servers do
    /short/NAME     honours Range but sends at most 1000 bytes per answer
    /nototal/NAME   honours Range, with an unknown total ("bytes a-b/*")
    /changing/NAME  honours Range, with a new ETag on every answer (the file "changes")
    /badrange/NAME  answers 206 with a Content-Range one byte later than asked
    /status/CODE    answers with that status and no body

Every answer has an ETag (except /status), and HEAD is answered as GET without the body.
Prints the port it listens on, then serves until killed.

    python test/http_server.py ROOT [PORT]
"""
import http.server
import itertools
import os
import re
import sys

ROOT = os.path.abspath(sys.argv[1])
RANGE = re.compile(r"^bytes=(\d+)-(\d*)$")
COUNTER = itertools.count()


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_HEAD(self):
        self.answer(head=True)

    def do_GET(self):
        self.answer(head=False)

    def answer(self, head):
        mode, _, name = self.path.lstrip("/").partition("/")
        if mode == "status":
            self.send_response(int(name))
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        path = os.path.abspath(os.path.join(ROOT, name))
        modes = ("range", "norange", "short", "nototal", "changing", "badrange")
        if mode not in modes or not path.startswith(ROOT) or not os.path.isfile(path):
            self.send_error(404)
            return
        with open(path, "rb") as f:
            data = f.read()
        etag = '"%d-%d"' % (len(data), next(COUNTER) if mode == "changing" else 0)
        match = RANGE.match(self.headers.get("Range", "")) if mode != "norange" else None
        if match:
            start = int(match.group(1))
            end = min(int(match.group(2)) if match.group(2) else len(data) - 1, len(data) - 1)
            if mode == "short":
                end = min(end, start + 999)
            if start >= len(data):
                self.send_response(416)
                self.send_header("Content-Range", "bytes */%d" % len(data))
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            body = data[start:end + 1]
            shown = start + 1 if mode == "badrange" else start
            total = "*" if mode == "nototal" else str(len(data))
            self.send_response(206)
            self.send_header("Content-Range", "bytes %d-%d/%s" % (shown, end, total))
        else:
            body = data
            self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Accept-Ranges", "none" if mode == "norange" else "bytes")
        self.send_header("ETag", etag)
        self.end_headers()
        if not head:
            self.wfile.write(body)

    def log_message(self, *args):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[2]) if len(sys.argv) > 2 else 0), Handler)
print(server.server_address[1], flush=True)
server.serve_forever()
