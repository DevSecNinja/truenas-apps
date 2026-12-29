#!/usr/bin/env python3
"""Stub VictoriaLogs and Gatus for tests/deploy-verifier/verify.bats.

Usage: stub_server.py CONFIG_JSON PORT_FILE REQUEST_LOG

CONFIG_JSON: {"errors": int, "baseline": int, "baseline_marker": str,
"gatus": [...], "logs_status": int, "logs_body": any}. logs_body replaces
a successful stats_query answer. A stats_query whose time range starts at
baseline_marker gets "baseline", any other gets "errors". Every request line
(method, path and decoded query) is appended to REQUEST_LOG as JSON.
"""

import json
import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

CONFIG_PATH, PORT_FILE, LOG_PATH = sys.argv[1:4]


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def handle_any(self):
        with open(CONFIG_PATH, encoding="utf-8") as handle:
            config = json.load(handle)
        parsed = urllib.parse.urlsplit(self.path)
        query = dict(urllib.parse.parse_qsl(parsed.query))
        with open(LOG_PATH, "a", encoding="utf-8") as log:
            log.write(json.dumps({"method": self.command, "path": parsed.path, "query": query}) + "\n")
        if parsed.path == "/select/logsql/stats_query":
            status = config.get("logs_status", 200)
            if status != 200:
                return self.reply(status, {"error": "down"})
            if "logs_body" in config:
                return self.reply(200, config["logs_body"])
            marker = config.get("baseline_marker", "")
            count = config["baseline"] if marker and f"_time:[{marker}," in query.get("query", "") else config["errors"]
            return self.reply(200, {"status": "success", "data": {"resultType": "vector", "result": [
                {"metric": {"__name__": "errors"}, "value": [0, str(count)]}]}})
        if parsed.path == "/api/v1/endpoints/statuses":
            return self.reply(200, config.get("gatus", []))
        return self.reply(404, {"error": "not found"})

    do_GET = handle_any
    do_POST = handle_any


server = HTTPServer(("127.0.0.1", 0), Handler)
with open(PORT_FILE, "w", encoding="utf-8") as handle:
    handle.write(str(server.server_address[1]))
server.serve_forever()
