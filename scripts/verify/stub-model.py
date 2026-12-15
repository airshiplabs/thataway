#!/usr/bin/env python3
"""Usage: stub-model.py <directory>

A fake OpenAI-compatible chat endpoint for the end-to-end checks. It listens
on a free loopback port, writes the port to <directory>/stub.json, and saves
every request to <directory>/requests/NNN.json.

The request's model picks the answer. "stub-500" gets HTTP 500. Any other
model gets a streamed reply that repeats the last user message, so a check
can tell this reply from an earlier one."""

import json
import os
import sys
import time
from http.server import BaseHTTPRequestHandler
from pathlib import Path
from socketserver import ThreadingTCPServer

DIRECTORY = Path(sys.argv[1])
REQUESTS = DIRECTORY / "requests"
FAILURE_BODY = '{"error":{"message":"stub failure on purpose"}}'


def write_atomically(path, text):
    partial = path.with_suffix(".part")
    partial.write_text(text)
    partial.rename(path)


def last_user_text(body):
    users = [message for message in body["messages"] if message["role"] == "user"]
    content = users[-1]["content"]
    if isinstance(content, str):
        return content
    return next(part["text"] for part in content if part["type"] == "text")


def reply_text(number, body):
    return 'Stub reply %d. You asked: "%s"' % (number, last_user_text(body))


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        number = len(list(REQUESTS.glob("*.json"))) + 1
        write_atomically(REQUESTS / ("%03d.json" % number), json.dumps({
            "number": number, "path": self.path, "headers": dict(self.headers.items()), "body": body,
        }, indent=2))

        if body["model"] == "stub-500":
            self.send_response(500)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(FAILURE_BODY.encode())
            return

        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        words = reply_text(number, body).split(" ")
        pieces = [words[0]] + [" " + word for word in words[1:]]
        for piece in pieces:
            chunk = {"choices": [{"delta": {"content": piece}}]}
            self.wfile.write(("data: %s\n\n" % json.dumps(chunk)).encode())
            self.wfile.flush()
            time.sleep(0.04)
        self.wfile.write(b"data: [DONE]\n\n")

    def log_message(self, format, *arguments):
        print(format % arguments, flush=True)


class Server(ThreadingTCPServer):
    """Not http.server's HTTPServer: that one looks up this Mac's host name
    when it starts, which can take over 15 s and makes macOS ask whether
    Python may find devices on the local network."""

    daemon_threads = True


if __name__ == "__main__":
    REQUESTS.mkdir(parents=True, exist_ok=True)
    server = Server(("127.0.0.1", 0), Handler)
    write_atomically(DIRECTORY / "stub.json", json.dumps({"port": server.server_address[1], "pid": os.getpid()}))
    server.serve_forever()
