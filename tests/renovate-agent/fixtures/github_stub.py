#!/usr/bin/env python3
"""Stateful stub of the GitHub issues API for the Renovate agent tests.

Usage: github_stub.py STATE_JSON PORT_FILE REQUEST_LOG

STATE_JSON holds {"issues": [...], "comments": {"<number>": [...]},
"page_size": int, "graphql": {...}}; POST /graphql returns "graphql" as is.
The issue list filters on state (open, closed or all), labels and creator.
The stub reads the state on every request and writes changes
back, so a test can seed it and inspect it afterwards. Lists are paginated
with a Link header. Every request is appended to REQUEST_LOG as JSON.
"""

import json
import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

STATE_PATH, PORT_FILE, LOG_PATH = sys.argv[1:4]
BOT = "github-actions[bot]"


def load():
    with open(STATE_PATH, encoding="utf-8") as handle:
        return json.load(handle)


def save(state):
    with open(STATE_PATH, "w", encoding="utf-8") as handle:
        json.dump(state, handle, indent=1)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, status, body, link=None):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        if link:
            self.send_header("Link", link)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def page(self, items, parsed, query):
        size = load().get("page_size", 100)
        number = int(query.get("page", "1"))
        chunk = items[(number - 1) * size : number * size]
        link = None
        if number * size < len(items):
            query = dict(query, page=str(number + 1))
            # The stub's own address, never the request's Host header.
            link = f'<http://127.0.0.1:{self.server.server_port}{parsed.path}?{urllib.parse.urlencode(query)}>; rel="next"'
        return self.reply(200, chunk, link)

    def handle_any(self):
        parsed = urllib.parse.urlsplit(self.path)
        query = dict(urllib.parse.parse_qsl(parsed.query))
        length = int(self.headers.get("Content-Length") or 0)
        payload = json.loads(self.rfile.read(length)) if length else None
        with open(LOG_PATH, "a", encoding="utf-8") as log:
            log.write(json.dumps({"method": self.command, "path": parsed.path, "query": query, "body": payload,
                                  "auth": self.headers.get("Authorization")}) + "\n")
        state = load()
        # Fixed responses for read-only endpoints (pulls, files, checks):
        # {"routes": {"/repos/o/r/pulls": [...]}}; lists are paginated.
        routes = state.get("routes") or {}
        if self.command == "GET" and parsed.path in routes:
            body = routes[parsed.path]
            if isinstance(body, dict) and "_sequence" in body:
                # A different body per request (the last one repeats).
                current = body["_sequence"][0]
                if len(body["_sequence"]) > 1:
                    body["_sequence"].pop(0)
                    save(state)
                return self.reply(200, current)
            if isinstance(body, dict) and "_pages" in body:
                # A paged object list ({"total_count", "statuses"}): one body per ?page=.
                pages = body["_pages"]
                number = int(query.get("page", "1"))
                return self.reply(200, pages[number - 1] if number <= len(pages) else {"total_count": 0})
            return self.page(body, parsed, query) if isinstance(body, list) else self.reply(200, body)
        if self.command == "POST" and parsed.path == "/graphql":
            return self.reply(200, state.get("graphql") or {"data": None})
        parts = parsed.path.strip("/").split("/")
        # /repos/o/r/issues[/N[/comments]] and /repos/o/r/issues/comments/ID
        if parts[:1] != ["repos"] or len(parts) < 4 or parts[3] != "issues":
            return self.reply(404, {"message": "Not Found"})
        rest = parts[4:]
        issues = state.setdefault("issues", [])
        comments = state.setdefault("comments", {})
        if not rest and self.command == "GET":
            label, wanted, creator = query.get("labels"), query.get("state", "open"), query.get("creator")
            items = [i for i in issues if wanted in ("all", i.get("state", "open"))
                     and (not label or label in [x["name"] for x in i.get("labels", [])])
                     and (not creator or (i.get("user") or {}).get("login") == creator)]
            return self.page(items, parsed, query)
        if not rest and self.command == "POST":
            number = max([i["number"] for i in issues] + [0]) + 1
            issue = {"number": number, "title": payload["title"], "body": payload["body"], "state": "open",
                     "user": {"login": BOT}, "labels": [{"name": n} for n in payload.get("labels", [])]}
            issues.append(issue)
            save(state)
            return self.reply(201, issue)
        if rest[:1] == ["comments"] and len(rest) == 2 and self.command == "PATCH":
            for items in comments.values():
                for comment in items:
                    if str(comment["id"]) == rest[1]:
                        comment["body"] = payload["body"]
                        save(state)
                        return self.reply(200, comment)
            return self.reply(404, {"message": "Not Found"})
        issue = next((i for i in issues if str(i["number"]) == rest[0]), None)
        if issue is None:
            return self.reply(404, {"message": "Not Found"})
        if len(rest) == 1 and self.command == "PATCH":
            if isinstance(payload.get("labels"), list):
                payload = dict(payload, labels=[{"name": n} for n in payload["labels"]])
            issue.update(payload)
            save(state)
            return self.reply(200, issue)
        if rest[1:] == ["comments"] and self.command == "GET":
            return self.page(comments.get(rest[0], []), parsed, query)
        if rest[1:] == ["comments"] and self.command == "POST":
            all_ids = [c["id"] for items in comments.values() for c in items]
            comment = {"id": max(all_ids + [1000]) + 1, "body": payload["body"], "user": {"login": BOT}}
            comments.setdefault(rest[0], []).append(comment)
            save(state)
            return self.reply(201, comment)
        return self.reply(404, {"message": "Not Found"})

    do_GET = handle_any
    do_POST = handle_any
    do_PATCH = handle_any


server = HTTPServer(("127.0.0.1", 0), Handler)
with open(PORT_FILE, "w", encoding="utf-8") as handle:
    handle.write(str(server.server_address[1]))
server.serve_forever()
