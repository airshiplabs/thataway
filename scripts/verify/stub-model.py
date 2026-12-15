#!/usr/bin/env python3
"""Usage: stub-model.py <directory>

A fake OpenAI-compatible chat endpoint for the end-to-end checks. It listens
on a free loopback port, writes the port to <directory>/stub.json, and saves
every request to <directory>/requests/NNN.json.

The request's model picks the answer. "stub-500" gets HTTP 500.
"stub-script" answers from <directory>/script.json, which a check writes
before each ask: {"replies": [...], "pointedFrame": [x, y, width, height]}.
Request n of a task counts the user messages in its body and takes entry
min(n, len) - 1. An entry holds "reply" (the text to stream), "delay"
(seconds to wait first), "stall" (seconds to wait after the reply's first
word), or "status" (an HTTP status to answer, with FAILURE_BODY). In a reply, {cx} and {cy} become the centre of the pointed
area named in the system prompt, {point:X,Y} becomes the "x" and "y" members
for the pixel of top-left screen point X, Y (it needs "pointedFrame", the
pointed area's screen frame), and {control:Label} becomes the number of the
control with that label in <pointed_controls>. Any other model gets a
streamed reply that repeats the last user message, so a check can tell this
reply from an earlier one."""

import json
import os
import re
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


POINTED = re.compile(r"The user pointed at x ([\d.]+) to ([\d.]+), y ([\d.]+) to ([\d.]+) in it\.")


def system_text(body):
    content = body["messages"][0]["content"]
    return content if isinstance(content, str) else " ".join(part.get("text", "") for part in content)


def script_entry(body):
    """The script entry for this request, from the count of user messages."""
    script = json.loads((DIRECTORY / "script.json").read_text())
    replies = script["replies"]
    turn = sum(1 for message in body["messages"] if message["role"] == "user")
    return script, replies[min(turn, len(replies)) - 1]


def expand(text, script, body):
    """Fills {cx}, {cy}, {point:X,Y}, and {control:Label} from the request."""
    system = system_text(body)
    pointed = POINTED.search(system)

    def pixels():
        if not pointed:
            raise ValueError("the system prompt names no pointed area")
        return [float(value) for value in pointed.groups()]

    def point(match):
        min_x, max_x, min_y, max_y = pixels()
        x, y, width, height = script["pointedFrame"]
        px = min_x + (float(match.group(1)) - x) * (max_x - min_x) / width
        py = min_y + (float(match.group(2)) - y) * (max_y - min_y) / height
        return '"x": %d, "y": %d' % (px, py)

    def control(match):
        found = re.search(r"^(\d+)\. [a-z ]+: %s$" % re.escape(match.group(1)), system, re.MULTILINE)
        if not found:
            raise ValueError("no control labelled %s in the system prompt" % match.group(1))
        return found.group(1)

    if "{cx}" in text or "{cy}" in text:
        min_x, max_x, min_y, max_y = pixels()
        text = text.replace("{cx}", "%d" % ((min_x + max_x) / 2)).replace("{cy}", "%d" % ((min_y + max_y) / 2))
    text = re.sub(r"\{point:([-\d.]+),([-\d.]+)\}", point, text)
    return re.sub(r"\{control:([^}]+)\}", control, text)


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        number = len(list(REQUESTS.glob("*.json"))) + 1
        write_atomically(REQUESTS / ("%03d.json" % number), json.dumps({
            "number": number, "path": self.path, "headers": dict(self.headers.items()), "body": body,
        }, indent=2))

        if body["model"] == "stub-500":
            self.fail(500)
            return
        if body["model"] == "stub-script":
            script, entry = script_entry(body)
            time.sleep(entry.get("delay", 0))
            if "status" in entry:
                self.fail(entry["status"])
                return
            self.stream(expand(entry["reply"], script, body), stall=entry.get("stall", 0))
            return
        self.stream(reply_text(number, body))

    def fail(self, status):
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(FAILURE_BODY.encode())

    def stream(self, text, stall=0):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        words = text.split(" ")
        pieces = [words[0]] + [" " + word for word in words[1:]]
        try:
            for index, piece in enumerate(pieces):
                chunk = {"choices": [{"delta": {"content": piece}}]}
                self.wfile.write(("data: %s\n\n" % json.dumps(chunk)).encode())
                self.wfile.flush()
                time.sleep(stall if index == 0 else 0.04)
            self.wfile.write(b"data: [DONE]\n\n")
        except (BrokenPipeError, ConnectionResetError):
            # Wield cancelled the reply mid-stream.
            return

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
