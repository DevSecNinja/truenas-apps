"""Provision the OpenClaw Home Assistant user and long-lived access token.

Runs inside the Home Assistant container (`docker exec -i home-assistant
python3 -c <this file> <user> <client_name_prefix>`) so it only needs the interpreter
and aiohttp that ship with Home Assistant. It talks to the local instance on
127.0.0.1:8123 through the supported login flow and WebSocket API.

Secrets are read from stdin only, never from argv or the environment. stdin is
exactly six lines:

    1. mode: "provision", "revoke" or "revoke-stored"
    2. admin username (not used by revoke)
    3. admin password (not used by revoke)
    4. admin MFA code, or empty
    5. password of the OpenClaw user
    6. revoke: long-lived token id to keep; revoke-stored: the stored token

stdout carries machine-readable result lines (the token on provision). stderr
carries only fixed, non-secret error codes. Nothing else is ever printed.
"""

import asyncio
import base64
import json
import secrets
import sys
import time

import aiohttp

BASE = "http://127.0.0.1:8123"
CLIENT_ID = BASE + "/"
REDIRECT_URI = BASE + "/?auth_callback=1"
LIFESPAN_DAYS = 3650
LLAT_TYPE = "long_lived_access_token"
ADMIN_GROUP = "system-admin"
USER_GROUP = "system-users"


class Fail(Exception):
    """A failure whose message is a fixed code that is safe to print."""


def pick_mfa_module(step):
    """Choose the MFA module to use, preferring TOTP, from a select_mfa_module form."""
    options = []
    for field in step.get("data_schema") or []:
        if field.get("name") == "multi_factor_auth_module":
            raw = field.get("options") or []
            if isinstance(raw, dict):
                options = list(raw)
            else:
                options = [o[0] if isinstance(o, (list, tuple)) else o for o in raw]
    if not options:
        raise Fail("login_mfa_module_unavailable")
    return "totp" if "totp" in options else options[0]


async def login(session, username, password, mfa_code):
    """Run the local login flow and return (access_token, refresh_token)."""
    async with session.post(
        BASE + "/auth/login_flow",
        json={
            "client_id": CLIENT_ID,
            "handler": ["homeassistant", None],
            "redirect_uri": REDIRECT_URI,
        },
    ) as resp:
        if resp.status != 200:
            raise Fail("login_flow_unavailable")
        flow_id = (await resp.json())["flow_id"]

    payload = {"client_id": CLIENT_ID, "username": username, "password": password}
    code = None
    for _ in range(4):
        async with session.post(
            f"{BASE}/auth/login_flow/{flow_id}", json=payload
        ) as resp:
            if resp.status != 200:
                raise Fail("login_rejected")
            step = await resp.json()
        if step.get("type") == "create_entry":
            code = step["result"]
            break
        if step.get("errors"):
            raise Fail("login_invalid_credentials")
        if step.get("type") == "form" and step.get("step_id") == "select_mfa_module":
            if not mfa_code:
                raise Fail("login_mfa_code_required")
            payload = {
                "client_id": CLIENT_ID,
                "multi_factor_auth_module": pick_mfa_module(step),
            }
            continue
        if step.get("type") == "form" and step.get("step_id") == "mfa":
            if not mfa_code:
                raise Fail("login_mfa_code_required")
            payload = {"client_id": CLIENT_ID, "code": mfa_code}
            continue
        raise Fail("login_unexpected_step")
    if code is None:
        raise Fail("login_failed")

    async with session.post(
        BASE + "/auth/token",
        data={
            "grant_type": "authorization_code",
            "code": code,
            "client_id": CLIENT_ID,
        },
    ) as resp:
        if resp.status != 200:
            raise Fail("token_exchange_failed")
        tokens = await resp.json()
    return tokens["access_token"], tokens["refresh_token"]


async def logout(session, refresh_token):
    """Revoke the interactive session created by login()."""
    try:
        async with session.post(
            BASE + "/auth/revoke", data={"token": refresh_token}
        ) as resp:
            await resp.read()
    except aiohttp.ClientError:
        pass


class Socket:
    """Minimal Home Assistant WebSocket command client."""

    def __init__(self, ws):
        self._ws = ws
        self._next_id = 0

    @classmethod
    async def open(cls, session, access_token):
        ws = await session.ws_connect(BASE + "/api/websocket")
        await ws.receive_json()
        await ws.send_json({"type": "auth", "access_token": access_token})
        reply = await ws.receive_json()
        if reply.get("type") != "auth_ok":
            await ws.close()
            raise Fail("websocket_auth_failed")
        return cls(ws)

    async def call(self, command, **fields):
        self._next_id += 1
        await self._ws.send_json({"id": self._next_id, "type": command, **fields})
        while True:
            reply = await self._ws.receive_json()
            if reply.get("id") == self._next_id and reply.get("type") == "result":
                break
        if not reply.get("success"):
            code = str((reply.get("error") or {}).get("code", "unknown"))[:40]
            raise Fail(f"command_failed:{command}:{code}")
        return reply.get("result")

    async def close(self):
        await self._ws.close()


def token_id(jwt):
    """Return the refresh token id, which is the iss claim of the JWT."""
    payload = jwt.split(".")[1]
    payload += "=" * (-len(payload) % 4)
    return json.loads(base64.urlsafe_b64decode(payload))["iss"]


def find_user(users, name):
    """Find the user to manage, including a half-created one without a login."""
    for user in users:
        if user.get("username") == name:
            return user
    for user in users:
        if (
            user.get("name") == name
            and not user.get("username")
            and not user.get("system_generated")
            and not user.get("is_owner")
        ):
            return user
    return None


async def ensure_user(session, admin, password, name):
    """Create or repair the non-admin user and set its password."""
    sock = await Socket.open(session, admin)
    try:
        me = await sock.call("auth/current_user")
        if not me.get("is_owner"):
            raise Fail("owner_account_required")

        user = find_user(await sock.call("config/auth/list"), name)
        if user is None:
            created = await sock.call(
                "config/auth/create",
                name=name,
                group_ids=[USER_GROUP],
                local_only=True,
            )
            user = created["user"]
        else:
            if (
                user.get("is_owner")
                or user.get("system_generated")
                or ADMIN_GROUP in user.get("group_ids", [])
            ):
                raise Fail("existing_user_is_privileged")
            if not user.get("is_active") or not user.get("local_only"):
                await sock.call(
                    "config/auth/update",
                    user_id=user["id"],
                    is_active=True,
                    local_only=True,
                )

        if user.get("username"):
            await sock.call(
                "config/auth_provider/homeassistant/admin_change_password",
                user_id=user["id"],
                password=password,
            )
        else:
            await sock.call(
                "config/auth_provider/homeassistant/create",
                user_id=user["id"],
                username=name,
                password=password,
            )
    finally:
        await sock.close()


async def provision(session, args, lines):
    name, client_prefix = args
    # Home Assistant allows one long-lived token per client name, so each
    # issued token gets a unique name under the managed prefix.
    client_name = f"{client_prefix}-{int(time.time())}-{secrets.token_hex(3)}"
    admin_user, admin_password, mfa_code, password = lines[1:5]

    access, refresh = await login(session, admin_user, admin_password, mfa_code)
    try:
        await ensure_user(session, access, password, name)
    finally:
        await logout(session, refresh)

    access, refresh = await login(session, name, password, "")
    try:
        sock = await Socket.open(session, access)
        try:
            me = await sock.call("auth/current_user")
            if me.get("is_admin") or me.get("is_owner"):
                raise Fail("openclaw_user_is_privileged")
            jwt = await sock.call(
                "auth/long_lived_access_token",
                lifespan=LIFESPAN_DAYS,
                client_name=client_name,
            )
        finally:
            await sock.close()

        check = await Socket.open(session, jwt)
        await check.close()
    finally:
        await logout(session, refresh)

    print(f"TOKEN={jwt}")
    print(f"TOKEN_ID={token_id(jwt)}")


async def revoke_others(session, name, client_prefix, password, keep_id, must_exist):
    access, refresh = await login(session, name, password, "")
    try:
        sock = await Socket.open(session, access)
        try:
            tokens = await sock.call("auth/refresh_tokens")
            managed_tokens = [
                item
                for item in tokens
                if item.get("type") == LLAT_TYPE
                and (
                    (item.get("client_name") or "") == client_prefix
                    or (item.get("client_name") or "").startswith(client_prefix + "-")
                )
            ]
            # Never revoke everything when the token to keep is not there.
            if must_exist and not any(i.get("id") == keep_id for i in managed_tokens):
                raise Fail("stored_token_not_found")
            revoked = 0
            for item in managed_tokens:
                if item.get("id") != keep_id:
                    await sock.call(
                        "auth/delete_refresh_token", refresh_token_id=item["id"]
                    )
                    revoked += 1
        finally:
            await sock.close()
    finally:
        await logout(session, refresh)
    return revoked


async def revoke(session, args, lines):
    name, client_prefix = args
    password, keep_id = lines[4], lines[5]
    if not keep_id:
        raise Fail("keep_token_id_required")

    revoked = await revoke_others(
        session, name, client_prefix, password, keep_id, False
    )
    print(f"REVOKED={revoked}")


async def revoke_stored(session, args, lines):
    """Revoke every managed token except the one stored in SOPS (line 6)."""
    name, client_prefix = args
    admin_user, admin_password, mfa_code, password, stored = lines[1:6]
    if not stored:
        raise Fail("stored_token_required")
    try:
        keep_id = token_id(stored)
    except (IndexError, KeyError, ValueError):
        raise Fail("stored_token_invalid")

    # The OpenClaw user's password is random and unused, so reset it to log in.
    access, refresh = await login(session, admin_user, admin_password, mfa_code)
    try:
        await ensure_user(session, access, password, name)
    finally:
        await logout(session, refresh)

    revoked = await revoke_others(
        session, name, client_prefix, password, keep_id, True
    )
    print(f"REVOKED={revoked}")


async def main(args):
    lines = sys.stdin.read().split("\n")
    lines += [""] * (6 - len(lines))
    mode = lines[0]
    handlers = {
        "provision": provision,
        "revoke": revoke,
        "revoke-stored": revoke_stored,
    }
    if len(args) != 2 or mode not in handlers:
        raise Fail("invalid_invocation")

    timeout = aiohttp.ClientTimeout(total=60)
    async with aiohttp.ClientSession(timeout=timeout) as session:
        await handlers[mode](session, args, lines)


try:
    asyncio.run(main(sys.argv[1:]))
except Fail as err:
    print(f"ERROR:{err}", file=sys.stderr)
    sys.exit(1)
except Exception as err:  # noqa: BLE001 - only the class name is safe to print
    print(f"ERROR:unexpected:{type(err).__name__}", file=sys.stderr)
    sys.exit(1)
