#!/usr/bin/env python3
"""In-memory fake of the TREK Public API v1 used by trek_export.py.

State lives in a JSON file so Bats tests can seed and mutate it between runs:
  key      the accepted API key (Authorization: Bearer or X-API-Key)
  trips    {"<id>": full v1 trip payload}; the list endpoint derives summaries
  bucket   GET /api/v1/bucket-list body
  stats    GET /api/v1/stats body
  fail     {"<path>": [status, ...]} consumed one per request (Retry-After: 0)
  detail_override  {"<id>": body} served with 200 instead of the trip payload
  scopes   optional list of granted sections; a named ?include= section outside it is a 403
  trickle  {"<path>": seconds} sends that path's 200 body one byte per interval
An injected 404 is plain text, like Traefik's answer when no router matches.
Every request is appended to calls as "METHOD path".
Usage: fake_trek_api.py <state.json> <port-file>
"""

import json
import re
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

STATE_PATH = sys.argv[1]
LOCK = threading.Lock()
SUMMARY_FIELDS = ("id", "title", "description", "start_date", "end_date", "currency", "archived", "updated_at")


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, body, headers=None):
        self.reply_raw(status, json.dumps(body).encode(), "application/json", headers)

    def reply_raw(self, status, raw, content_type, headers=None, trickle=0.0):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        if not trickle:
            self.wfile.write(raw)
            return
        for index in range(len(raw)):
            self.wfile.write(raw[index:index + 1])
            self.wfile.flush()
            time.sleep(trickle)

    def handle_any(self):
        with LOCK:
            with open(STATE_PATH, encoding="utf-8") as handle:
                state = json.load(handle)
            state.setdefault("calls", []).append(f"{self.command} {self.path}")
            queued = state.get("fail", {}).get(self.path.split("?")[0]) or []
            injected = queued.pop(0) if queued else None
            with open(STATE_PATH, "w", encoding="utf-8") as handle:
                json.dump(state, handle, indent=1)
        if injected == 404:
            return self.reply_raw(404, b"404 page not found\n", "text/plain; charset=utf-8")
        if injected:
            return self.reply(injected, {"error": "injected"}, {"Retry-After": "0"})
        if self.command != "GET":
            return self.reply(404, {"error": "Not found"})
        auth = self.headers.get("Authorization", "")
        key = auth[7:] if auth.startswith("Bearer ") else self.headers.get("X-API-Key", "")
        if key != state["key"]:
            return self.reply(401, {"error": "Invalid API token", "code": "API_TOKEN_INVALID"})
        trips = state.get("trips", {})
        if self.path == "/api/v1/trips":
            summaries = [{k: t.get(k) for k in SUMMARY_FIELDS} for t in trips.values()]
            return self.reply(200, {"trips": sorted(summaries, key=lambda t: t["id"], reverse=True)})
        match = re.fullmatch(r"/api/v1/trips/(\d+)(?:\?include=([a-z,]+))?", self.path)
        if match:
            granted = state.get("scopes")
            for section in (match.group(2) or "").split(","):
                if section and granted is not None and section not in granted:
                    return self.reply(403, {"error": "Forbidden", "code": "API_SCOPE_FORBIDDEN", "required_scope": section})
            overrides = state.get("detail_override", {})
            if match.group(1) in overrides:
                return self.reply(200, overrides[match.group(1)])
            trip = trips.get(match.group(1))
            return self.reply(200, trip) if trip else self.reply(404, {"error": "Trip not found"})
        if self.path == "/api/v1/bucket-list":
            return self.reply(200, state.get("bucket", {"items": []}))
        if self.path == "/api/v1/stats":
            delay = state.get("trickle", {}).get(self.path, 0.0)
            return self.reply_raw(200, json.dumps(state.get("stats", {})).encode(), "application/json", trickle=delay)
        return self.reply(404, {"error": "Not found"})

    do_GET = do_POST = do_PUT = do_DELETE = handle_any


def main():
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    with open(sys.argv[2], "w", encoding="utf-8") as handle:
        handle.write(str(server.server_address[1]))
    server.serve_forever()


if __name__ == "__main__":
    main()
