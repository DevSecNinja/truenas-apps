"""Minimal in-memory stand-in for aiohttp and Home Assistant, for tests only.

State lives in the JSON file named by FAKE_HA_STATE so that several helper
invocations see the same Home Assistant. It enforces the one-token-per-
client_name rule of Home Assistant's long-lived access tokens.
"""

import base64
import json
import os

STATE_PATH = os.environ["FAKE_HA_STATE"]
ADMIN = ("admin", "admin-password")
MFA_CODE = "123456"
FLOW = {}


def load():
    if os.path.exists(STATE_PATH):
        with open(STATE_PATH, encoding="utf-8") as handle:
            return json.load(handle)
    return {"users": [], "passwords": {}, "tokens": [], "counter": 0}


def save(state):
    with open(STATE_PATH, "w", encoding="utf-8") as handle:
        json.dump(state, handle)


class ClientError(Exception):
    pass


class ClientTimeout:
    def __init__(self, total=None):
        self.total = total


class Response:
    def __init__(self, data, status=200):
        self._data = data
        self.status = status

    async def __aenter__(self):
        return self

    async def __aexit__(self, *exc):
        return False

    async def json(self):
        return self._data

    async def read(self):
        return b""


def create_entry(user):
    return Response({"type": "create_entry", "result": f"code-{user}"})


def form(step_id, schema=None):
    return Response({"type": "form", "step_id": step_id, "data_schema": schema or []})


def login_step(body):
    state = load()
    mfa = os.environ.get("FAKE_HA_MFA") == "1"
    if "username" in body:
        user, password = body["username"], body["password"]
        known = (user, password) == ADMIN or state["passwords"].get(user) == password
        if not known:
            return Response({"type": "form", "step_id": "init", "errors": {"base": "x"}})
        FLOW["user"] = user
        if user == "admin" and mfa:
            return form(
                "select_mfa_module",
                [
                    {
                        "name": "multi_factor_auth_module",
                        "options": [["notify", "Notify"], ["totp", "TOTP"]],
                    }
                ],
            )
        return create_entry(user)
    if "multi_factor_auth_module" in body:
        assert body["multi_factor_auth_module"] == "totp"
        return form("mfa")
    if body.get("code") == MFA_CODE:
        return create_entry(FLOW["user"])
    return Response({"type": "form", "step_id": "mfa", "errors": {"base": "invalid_code"}})


class ClientSession:
    def __init__(self, timeout=None):
        self.timeout = timeout

    async def __aenter__(self):
        return self

    async def __aexit__(self, *exc):
        return False

    def post(self, url, json=None, data=None):
        path = url.split("8123", 1)[1]
        if path == "/auth/login_flow":
            return Response({"flow_id": "flow"})
        if path == "/auth/login_flow/flow":
            return login_step(json)
        if path == "/auth/token":
            user = data["code"].removeprefix("code-")
            return Response({"access_token": f"access-{user}", "refresh_token": "refresh"})
        return Response({})

    async def ws_connect(self, url):
        return Socket()


class Socket:
    def __init__(self):
        self._queue = [{"type": "auth_required"}]
        self._user = None

    async def receive_json(self):
        return self._queue.pop(0)

    async def close(self):
        return None

    async def send_json(self, message):
        if message["type"] == "auth":
            self._authenticate(message["access_token"])
            return
        state = load()
        try:
            result = self._command(state, message)
            reply = {"id": message["id"], "type": "result", "success": True, "result": result}
        except KeyError as err:
            reply = {
                "id": message["id"],
                "type": "result",
                "success": False,
                "error": {"code": str(err.args[0])},
            }
        save(state)
        self._queue.append(reply)

    def _authenticate(self, token):
        state = load()
        if token.startswith("access-"):
            self._user = token.removeprefix("access-")
        else:
            payload = token.split(".")[1]
            payload += "=" * (-len(payload) % 4)
            iss = json.loads(base64.urlsafe_b64decode(payload))["iss"]
            if any(item["id"] == iss for item in state["tokens"]):
                self._user = "openclaw"
        self._queue.append({"type": "auth_ok" if self._user else "auth_invalid"})

    def _command(self, state, message):
        kind = message["type"]
        if kind == "auth/current_user":
            return {"is_owner": self._user == "admin", "is_admin": self._user == "admin"}
        if kind == "config/auth/list":
            return state["users"]
        if kind == "config/auth/create":
            user = {
                "id": "user-openclaw",
                "name": message["name"],
                "username": None,
                "is_active": True,
                "is_owner": False,
                "system_generated": False,
                "local_only": True,
                "group_ids": message["group_ids"],
            }
            state["users"].append(user)
            return {"user": user}
        if kind == "config/auth_provider/homeassistant/create":
            state["users"][0]["username"] = message["username"]
            state["passwords"][message["username"]] = message["password"]
            return None
        if kind == "config/auth_provider/homeassistant/admin_change_password":
            state["passwords"]["openclaw"] = message["password"]
            return None
        if kind == "auth/long_lived_access_token":
            if any(item["client_name"] == message["client_name"] for item in state["tokens"]):
                raise KeyError("name_already_used")
            state["counter"] += 1
            token_id = f"token-{state['counter']}"
            state["tokens"].append(
                {
                    "id": token_id,
                    "type": "long_lived_access_token",
                    "client_name": message["client_name"],
                }
            )
            claims = base64.urlsafe_b64encode(json.dumps({"iss": token_id}).encode())
            return f"header.{claims.decode().rstrip('=')}.signature"
        if kind == "auth/refresh_tokens":
            return state["tokens"]
        if kind == "auth/delete_refresh_token":
            state["tokens"] = [
                item for item in state["tokens"] if item["id"] != message["refresh_token_id"]
            ]
            return None
        raise KeyError("unknown_command")
