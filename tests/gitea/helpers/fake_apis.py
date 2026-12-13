#!/usr/bin/env python3
"""In-memory fake of the GitHub and Gitea APIs used by mirror_sync.py.

State lives in a JSON file (FAKE_STATE) so Bats tests can seed and inspect it.
GitHub endpoints are served under /gh, Gatus under /gatus, Gitea at the root.
Usage: fake_apis.py <state.json> <port-file>
"""

import json
import sys
import threading
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlsplit

STATE_PATH = sys.argv[1]
LOCK = threading.Lock()


class Raw:
    """A literal response body; `declared` can exceed it to simulate truncation."""

    def __init__(self, data, declared=None):
        self.data = data
        self.declared = len(data) if declared is None else declared


def now(offset_hours=0.0):
    return (datetime.now(timezone.utc) + timedelta(hours=offset_hours)).strftime("%Y-%m-%dT%H:%M:%SZ")


def load():
    with open(STATE_PATH, encoding="utf-8") as handle:
        return json.load(handle)


def save(state):
    with open(STATE_PATH, "w", encoding="utf-8") as handle:
        json.dump(state, handle, indent=1)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, body=None, headers=None):
        declared = None
        if isinstance(body, Raw):
            raw, declared = body.data, body.declared
        else:
            raw = b"" if body is None else json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.send_header("Content-Length", str(len(raw) if declared is None else declared))
        self.end_headers()
        self.wfile.write(raw)

    def body(self):
        length = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(length) or b"null")

    def handle_any(self, method):
        with LOCK:
            state = load()
            state.setdefault("requests", []).append(f"{method} {urlsplit(self.path).path}")
            result = self.route(state, method)
            save(state)
        self.reply(*result)

    do_GET = lambda self: self.handle_any("GET")  # noqa: E731
    do_POST = lambda self: self.handle_any("POST")  # noqa: E731
    do_PATCH = lambda self: self.handle_any("PATCH")  # noqa: E731
    do_PUT = lambda self: self.handle_any("PUT")  # noqa: E731

    def route(self, state, method):
        url = urlsplit(self.path)
        path = url.path
        query = parse_qs(url.query)
        if path.startswith("/gh/"):
            return self.github(state, method, path[3:], query)
        if path.startswith("/gatus/"):
            state.setdefault("gatus", []).append({"path": path, **{k: v[0] for k, v in query.items()},
                                                  "auth": self.headers.get("Authorization", "")})
            return 200, {}
        return self.gitea(state, method, path, query)

    def github(self, state, method, path, query):
        gh = state["github"]
        if self.headers.get("Authorization") != f"Bearer {gh['token']}":
            return 401, {"message": "Bad credentials"}
        if gh.get("rate_limited"):
            return 403, {"message": "API rate limit exceeded"}, {"X-RateLimit-Remaining": "0",
                                                                 "X-RateLimit-Reset": "1700000000"}
        if path == "/user":
            if gh.get("truncate_user"):
                self.close_connection = True
                return 200, Raw(b'{"lo', declared=100)
            headers = {}
            if gh.get("expires_in_days") is not None:
                expiry = datetime.now(timezone.utc) + timedelta(days=gh["expires_in_days"])
                headers["github-authentication-token-expiration"] = expiry.strftime("%Y-%m-%d %H:%M:%S UTC")
            return 200, {"login": gh["login"]}, headers
        if path == "/user/repos":
            assert query.get("affiliation") == ["owner"], query
            size = gh.get("page_size", 100)
            page = int(query.get("page", ["1"])[0])
            repos = gh["repos"]
            items = repos[(page - 1) * size:page * size]
            headers = {}
            if page * size < len(repos):
                base = f"http://{self.headers['Host']}/gh/user/repos?affiliation=owner&visibility=all"
                headers["Link"] = f'<{base}&per_page={size}&page={page + 1}>; rel="next"'
            return 200, items, headers
        return 404, {"message": "not found"}

    def gitea(self, state, method, path, query):
        gt = state["gitea"]
        if path == "/api/healthz":
            return 200, {"status": "pass"}
        if self.headers.get("Authorization") != f"token {gt['token']}":
            return 401, {"message": "token is required"}
        org = gt["org"]
        repos = gt.setdefault("repos", {})
        if path == "/api/v1/user":
            return 200, {"login": "mirror-bot"}
        if path == f"/api/v1/orgs/{org}" and method == "GET":
            return (200, {"username": org}) if gt.get("org_exists") else (404, {"message": "not found"})
        if path == "/api/v1/orgs" and method == "POST":
            body = self.body()
            assert body["username"] == org and body["visibility"] == "private", body
            gt["org_exists"] = True
            return 201, {"username": org}
        if path == f"/api/v1/orgs/{org}/repos":
            if gt.get("listing_garbage"):
                return 200, Raw(b"<html>proxy error</html>")
            limit = int(query["limit"][0])
            page = int(query["page"][0])
            names = sorted(repos)
            return 200, [repos[n] for n in names[(page - 1) * limit:page * limit]]
        if path == "/api/v1/repos/migrate" and method == "POST":
            body = self.body()
            gt.setdefault("migrations", []).append({k: v for k, v in body.items() if k != "auth_password"}
                                                   | {"auth_password_matches": body.get("auth_password") ==
                                                      state["github"]["token"]})
            if body["repo_name"] in gt.get("fail_migrate", []):
                # Like Gitea 28.4.0, a failed clone leaves an empty repository
                # flagged as a mirror but without a mirror row (no interval).
                repos[body["repo_name"]] = {
                    "name": body["repo_name"], "mirror": True, "private": True, "empty": True,
                    "original_url": body["clone_addr"], "topics": [], "created_at": now(),
                }
                return 422, {"message": "Authentication failed: synthetic"}
            if body["repo_name"] in repos:
                return 409, {"message": "The repository with the same name already exists."}
            repos[body["repo_name"]] = {
                "name": body["repo_name"], "mirror": body["mirror"], "private": body["private"],
                "mirror_interval": body["mirror_interval"].replace("1h", "1h0m0s"),
                "original_url": body["clone_addr"], "topics": [], "created_at": now(),
                "mirror_last_sync_at": now(), "mirror_username": body["auth_username"],
            }
            return 201, repos[body["repo_name"]]
        prefix = f"/api/v1/repos/{org}/"
        if path.startswith(prefix):
            rest = unquote(path[len(prefix):])
            name, _, sub = rest.partition("/")
            if name not in repos:
                return 404, {"message": "not found"}
            repo = repos[name]
            if sub == "topics" and method == "PUT":
                if name in gt.get("fail_topics", []):
                    return 500, {"message": "synthetic topic failure"}
                repo["topics"] = self.body()["topics"]
                return 204, None
            if sub == "" and method == "PATCH":
                body = self.body()
                if "mirror_password" in body and name in gt.get("fail_credentials", []):
                    return 500, {"message": "synthetic credential failure"}
                gt.setdefault("patches", []).append([name, sorted(body)])
                if "private" in body:
                    repo["private"] = body["private"]
                if "mirror_interval" in body:
                    value = body["mirror_interval"]
                    repo["mirror_interval"] = "0s" if value in ("0s", "0") else value.replace("1h", "1h0m0s")
                if "mirror_password" in body:
                    repo["mirror_username"] = body.get("mirror_username")
                    repo["credential_matches"] = body["mirror_password"] == state["github"]["token"]
                    gt["credential_updates"] = gt.get("credential_updates", 0) + 1
                return 200, repo
        return 404, {"message": "not found"}


def main():
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    with open(sys.argv[2], "w", encoding="utf-8") as handle:
        handle.write(str(server.server_address[1]))
    server.serve_forever()


if __name__ == "__main__":
    main()
