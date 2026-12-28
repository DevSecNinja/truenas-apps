#!/usr/bin/env python3
"""In-memory fake of TREK's OAuth token endpoint and MCP endpoint.

Serves the subset trek_airport_buffers.py uses: client_credentials at
/oauth/token, and a session-based /mcp (initialize, notifications, tools/call
for list_trips, get_trip_summary, get_airport, create_transport,
update_transport, delete_transport, and DELETE to close a session). Replies
are Server-Sent Events like TREK's MCP SDK transport. State lives in a JSON
file so tests can seed and inspect it between runs; every request is appended
to state["log"] with its method, path, tool and arguments.

Test controls in the state file: "hook" ({"at": n, "code": python}) mutates
the state on the n-th get_trip_summary call; "write_failure" ({"tool",
"status"}) commits one write and then loses its response; "write_429_once"
rejects the next write with 429 before handling it; "airport_http_status"
fails every get_airport call at the HTTP level; "trickle_tool" sends that
tool's reply one byte every 50 ms.

Usage: fake_trek_mcp.py STATE_FILE PORT_FILE
"""

import json
import os
import sys
import threading
import time
import urllib.parse
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

STATE_FILE, PORT_FILE = sys.argv[1], sys.argv[2]
LOCK = threading.Lock()
SESSIONS = set()
WRITE_TOOL_NAMES = {"create_transport", "update_transport", "delete_transport"}


def load():
    with open(STATE_FILE, encoding="utf-8") as handle:
        return json.load(handle)


def save(state):
    with open(STATE_FILE, "w", encoding="utf-8") as handle:
        json.dump(state, handle)


def tool_result(payload, is_error=False):
    text = payload if isinstance(payload, str) else json.dumps(payload)
    result = {"content": [{"type": "text", "text": text}]}
    if is_error:
        result["isError"] = True
    return result


def find_trip(state, trip_id):
    return state["trips"].get(str(trip_id))


def call_tool(state, name, args):
    if name == "list_trips":
        # TREK leaves archived trips out unless asked; "list_archived" makes the
        # fake return them anyway, so the job's own filter is exercised.
        show_all = args.get("include_archived") or state.get("list_archived")
        return tool_result({"trips": [dict(t["trip"]) for t in state["trips"].values()
                                      if show_all or not t["trip"].get("is_archived")]})
    if name == "get_trip_summary":
        trip = find_trip(state, args["tripId"])
        if trip is None:
            return tool_result("Trip not found", True)
        return tool_result({"trip": trip["trip"], "days": trip["days"], "reservations": trip["reservations"]})
    if name == "get_airport":
        airport = state["airports"].get(args["iata"])
        return tool_result({"airport": airport}) if airport else tool_result("Airport not found.", True)
    if name in state.get("fail_tools", []):
        return tool_result("forced failure", True)
    if name in ("create_transport", "update_transport") and any(v is None for v in args.values()):
        # TREK's optional ids and fields are not nullable.
        return tool_result("Invalid arguments: expected number, received null", True)
    if name == "create_transport":
        trip = find_trip(state, args["tripId"])
        state["next_id"] += 1
        row = {
            "id": state["next_id"], "trip_id": args["tripId"], "type": args["type"], "title": args["title"],
            "status": args.get("status", "pending"), "day_id": args.get("start_day_id"),
            "end_day_id": args.get("end_day_id", args.get("start_day_id")),
            "reservation_time": args.get("reservation_time"), "reservation_end_time": args.get("reservation_end_time"),
            "notes": args.get("notes"), "endpoints": [],
        }
        trip["reservations"].append(row)
        return tool_result({"reservation": row})
    if name == "update_transport":
        trip = find_trip(state, args["tripId"])
        for row in trip["reservations"]:
            if row["id"] == args["reservationId"]:
                for key, value in args.items():
                    if key in ("tripId", "reservationId"):
                        continue
                    row["day_id" if key == "start_day_id" else key] = value
                return tool_result({"reservation": row})
        return tool_result("Transport not found.", True)
    if name == "delete_transport":
        trip = find_trip(state, args["tripId"])
        before = len(trip["reservations"])
        trip["reservations"] = [r for r in trip["reservations"] if r["id"] != args["reservationId"]]
        if len(trip["reservations"]) == before:
            return tool_result("Transport not found.", True)
        return tool_result({"success": True})
    return tool_result(f"Unknown tool {name}", True)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, body=b"", content_type="application/json", headers=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def body(self):
        return self.rfile.read(int(self.headers.get("Content-Length") or 0))

    def authorized(self, state):
        return self.headers.get("Authorization") == "Bearer " + state["token"]

    def do_POST(self):
        with LOCK:
            state = load()
            raw = self.body()
            entry = {"method": "POST", "path": self.path, "host": self.headers.get("Host")}
            if self.path == "/oauth/token":
                form = dict(urllib.parse.parse_qsl(raw.decode()))
                entry["grant_type"] = form.get("grant_type")
                state["log"].append(entry)
                save(state)
                if form.get("client_id") != state["client_id"] or form.get("client_secret") != state["client_secret"]:
                    return self.reply(401, b'{"error":"invalid_client"}')
                body = {"access_token": state["token"], "token_type": "Bearer", "expires_in": 3600, "scope": state["scope"]}
                return self.reply(200, json.dumps(body).encode())
            if self.path != "/mcp":
                return self.reply(404, b"404 page not found", "text/plain")
            if not self.authorized(state):
                state["log"].append(entry)
                save(state)
                return self.reply(401, b'{"error":"Access token required"}')
            message = json.loads(raw)
            entry["rpc"] = message.get("method")
            session = self.headers.get("Mcp-Session-Id")
            headers = {}
            if message.get("method") == "initialize":
                session = str(uuid.uuid4())
                SESSIONS.add(session)
                headers["Mcp-Session-Id"] = session
                result = {"protocolVersion": "2025-03-26", "capabilities": {"tools": {}},
                          "serverInfo": {"name": "TREK MCP", "version": "1.0.0"}}
            elif session not in SESSIONS:
                state["log"].append(entry)
                save(state)
                return self.reply(404, b'{"error":"Session not found"}')
            elif "id" not in message:
                state["log"].append(entry)
                save(state)
                return self.reply(202)
            elif message.get("method") == "tools/call":
                name = message["params"]["name"]
                args = message["params"].get("arguments") or {}
                entry["tool"] = name
                entry["arguments"] = args
                state["log"].append(entry)
                if name == "get_airport" and state.get("airport_http_status"):
                    save(state)
                    return self.reply(state["airport_http_status"], b'{"error":"unavailable"}')
                if name == "get_trip_summary":
                    state["summary_calls"] = state.get("summary_calls", 0) + 1
                    hook = state.get("hook")
                    if hook and hook["at"] == state["summary_calls"]:
                        exec(hook["code"], {"s": state, "res": lambda t, r: next(
                            x for x in state["trips"][str(t)]["reservations"] if x["id"] == r)})
                if name in WRITE_TOOL_NAMES and state.get("write_429_once"):
                    state["write_429_once"] = False
                    save(state)
                    return self.reply(429, b'{"error":"Too many requests"}')
                result = call_tool(state, name, args)
                failure = state.get("write_failure")
                if failure and failure["tool"] == name:
                    # The write is committed, then the response is lost.
                    state["write_failure"] = None
                    save(state)
                    return self.reply(failure["status"], b"Gateway Timeout", "text/plain")
                save(state)
                event = json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": result})
                body = f": keepalive\n\nevent: message\ndata: {event}\n\n".encode()
                if state.get("trickle_tool") == name:
                    # Keep the connection busy: one byte every 50 ms.
                    self.send_response(200)
                    self.send_header("Content-Type", "text/event-stream")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    for byte in body:
                        self.wfile.write(bytes([byte]))
                        self.wfile.flush()
                        time.sleep(0.05)
                    return None
                return self.reply(200, body, "text/event-stream", headers)
            else:
                result = {}
            state["log"].append(entry)
            save(state)
            event = json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": result})
            body = f": keepalive\n\nevent: message\ndata: {event}\n\n".encode()
            return self.reply(200, body, "text/event-stream", headers)

    def do_DELETE(self):
        with LOCK:
            state = load()
            state["log"].append({"method": "DELETE", "path": self.path})
            save(state)
            SESSIONS.discard(self.headers.get("Mcp-Session-Id"))
            self.reply(200)


def main():
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    with open(PORT_FILE + ".tmp", "w", encoding="utf-8") as handle:
        handle.write(str(server.server_address[1]))
    os.replace(PORT_FILE + ".tmp", PORT_FILE)
    server.serve_forever()


if __name__ == "__main__":
    main()
