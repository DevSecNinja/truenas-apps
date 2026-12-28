#!/usr/bin/env python3
"""Keep "At the airport" buffers in front of every upcoming TREK flight.

Standard library only. Authenticates as a TREK OAuth 2.1 machine client
(client_credentials grant) and talks to TREK's MCP endpoint through the
Internal API gateway. Each cycle reads every active trip, plans the buffers
the rules ask for and creates, updates or deletes only bookings that carry
this job's marker. Every write is one log line with ids only: no titles,
names, tokens or secrets. DRY_RUN stays on unless it is exactly "false".

Rules:
- An upcoming, not cancelled flight booking gets an airport block that ends at
  its first departure: 2 h when every airport of the booking is in the
  Schengen area, 3 h otherwise.
- A first departure from AMS also gets a 30-minute travel block that ends
  where the airport block starts.
- A flight that departs from the airport where another flight booking of the
  trip landed at most CONNECTION_WINDOW earlier is a connection: no buffer.
"""

import datetime
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import zoneinfo

# Schengen members as ISO 3166-1 alpha-2 codes (29 countries, December 2026).
# Cyprus is not a member yet: add "CY" once it joins in full.
SCHENGEN = frozenset(
    "AT BE BG CH CZ DE DK EE ES FI FR GR HR HU IS IT LI LT LU LV MT NL NO PL PT RO SE SI SK".split()
)
SCHENGEN_HOURS = 2
NON_SCHENGEN_HOURS = 3
HOME_AIRPORT = "AMS"
HOME_AIRPORT_LABEL = "Schiphol"
TRAVEL_MINUTES = 30
CONNECTION_WINDOW = datetime.timedelta(hours=6)
# A naive local time T in any zone is certainly in the future while T - 14 h
# is still ahead in UTC (UTC+14 is the largest offset in use).
MAX_UTC_OFFSET = datetime.timedelta(hours=14)

BUFFER_TYPE = "transport_other"
MARKER_RE = re.compile(r"\[auto-buffer:(airport|travel-ams):res-(\d+)\]")
REQUIRED_SCOPES = frozenset({"trips:read", "reservations:write", "geo:read"})
READ_TOOLS = frozenset({"list_trips", "get_trip_summary", "get_airport"})
WRITE_TOOLS = frozenset({"create_transport", "update_transport", "delete_transport"})
RETRY_STATUSES = {429, 502, 503, 504}
PLACEHOLDERS = {"", "GENERATE", "CHANGE_ME"}
PROTOCOL_VERSION = "2025-03-26"
UTC = datetime.timezone.utc


class CycleError(Exception):
    """A failure that ends the current cycle before any further write."""


class ToolError(CycleError):
    """TREK answered a tool call with a tool-level error (isError)."""


def env(name, default):
    value = os.environ.get(name, "").strip()
    return value if value else default


def log(**fields):
    print(" ".join(f"{key}={value}" for key, value in fields.items()), flush=True)


def marker(kind, flight_id):
    return f"[auto-buffer:{kind}:res-{flight_id}]"


# ---------------------------------------------------------------------------
# MCP client
# ---------------------------------------------------------------------------


class Client:
    """Paced, retrying MCP client for one cycle: one token, one session."""

    def __init__(self, settings, deadline):
        self.base_url = settings["url"].rstrip("/")
        self.client_id = settings["client_id"]
        self.client_secret = settings["client_secret"]
        self.timeout = settings["timeout"]
        self.retries = settings["retries"]
        self.interval = settings["interval"]
        self.deadline = deadline
        self.last_request = 0.0
        self.token = None
        self.session = None
        self.protocol = None
        self.next_id = 0

    def _request(self, method, path, body=None, headers=None, idempotent=True):
        """Send one request with retries.

        A non-idempotent request (a write tool call) is never retried: the
        cycle stops and the next one reconciles by marker and re-plans, so a
        lost response cannot create a second booking and a delayed resend
        cannot skip the pre-write re-check.
        """
        attempt = 0
        while True:
            self._remaining(method, path)
            wait = self.last_request + self.interval - time.monotonic()
            if wait > 0:
                time.sleep(min(wait, self._remaining(method, path)))
            self.last_request = time.monotonic()
            request = urllib.request.Request(self.base_url + path, data=body, method=method)
            for key, value in (headers or {}).items():
                request.add_header(key, value)
            request.add_header("User-Agent", "trek-airport-buffers/1")
            retry_after = None
            try:
                left = self._remaining(method, path)
                with urllib.request.urlopen(request, timeout=min(self.timeout, left)) as response:
                    return response.headers, self._read(response, method, path)
            except urllib.error.HTTPError as err:
                content_type = err.headers.get("Content-Type", "") if err.headers else ""
                if err.code == 404 and "application/json" not in content_type:
                    # Traefik's plain-text 404 while TREK or its router redeploys.
                    reason = "gateway_404"
                elif err.code in (400, 401, 403):
                    raise CycleError(f"{method} {path}: HTTP {err.code} (check the machine client and its scopes)") from err
                elif err.code not in RETRY_STATUSES:
                    raise CycleError(f"{method} {path}: HTTP {err.code}") from err
                else:
                    reason = f"http_{err.code}"
                retry_after = err.headers.get("Retry-After") if err.headers else None
            except (urllib.error.URLError, OSError) as err:
                reason = type(getattr(err, "reason", err)).__name__
            if not idempotent:
                raise CycleError(f"{method} {path}: {reason} on a write; not retried, the next cycle reconciles")
            attempt += 1
            delay = min(2**attempt, 30)
            if retry_after and retry_after.isdigit():
                delay = min(int(retry_after), 60)
            if attempt > self.retries or time.monotonic() + delay > self.deadline:
                raise CycleError(f"{method} {path}: {reason} after {attempt} attempt(s)")
            log(event="retry", request=f"{method}:{path}", delay=delay, reason=reason)
            time.sleep(delay)

    def _remaining(self, method, path):
        left = self.deadline - time.monotonic()
        if left <= 0:
            raise CycleError(f"{method} {path}: cycle deadline exceeded")
        return left

    def _read(self, response, method, path):
        """Read the body in chunks, so a server that trickles bytes cannot outlast the deadline."""
        sock = getattr(getattr(response.fp, "raw", None), "_sock", None)
        chunks = []
        while True:
            left = self._remaining(method, path)
            if sock is not None and sock.fileno() != -1:
                sock.settimeout(min(self.timeout, left))
            chunk = response.read1(65536)
            if not chunk:
                break
            chunks.append(chunk)
        self._remaining(method, path)
        return b"".join(chunks)

    def authenticate(self):
        body = urllib.parse.urlencode(
            {"grant_type": "client_credentials", "client_id": self.client_id, "client_secret": self.client_secret}
        ).encode()
        _, raw = self._request(
            "POST",
            "/oauth/token",
            body,
            {"Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"},
        )
        try:
            payload = json.loads(raw)
            self.token = payload["access_token"]
            scopes = set(str(payload.get("scope", "")).split())
        except (ValueError, KeyError, TypeError) as err:
            raise CycleError("POST /oauth/token: unexpected response") from err
        missing = REQUIRED_SCOPES - scopes
        if missing:
            raise CycleError("machine client lacks scopes: " + ",".join(sorted(missing)))
        extra = scopes - REQUIRED_SCOPES
        if extra:
            log(event="warning", reason="machine_client_has_extra_scopes", extra=",".join(sorted(extra)))

    def _rpc(self, method, params=None, notify=False, idempotent=True):
        message = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            message["params"] = params
        if not notify:
            self.next_id += 1
            message["id"] = self.next_id
        headers = {
            "Authorization": "Bearer " + self.token,
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
        }
        if self.session:
            headers["Mcp-Session-Id"] = self.session
        if self.protocol:
            headers["MCP-Protocol-Version"] = self.protocol
        response_headers, raw = self._request("POST", "/mcp", json.dumps(message).encode(), headers, idempotent)
        if notify:
            return None
        if not self.session:
            self.session = response_headers.get("Mcp-Session-Id")
        reply = parse_rpc_reply(raw, response_headers.get("Content-Type", ""), message["id"])
        if "error" in reply:
            raise CycleError(f"MCP {method}: JSON-RPC error {(reply.get('error') or {}).get('code')}")
        return reply.get("result") or {}

    def open(self):
        result = self._rpc(
            "initialize",
            {
                "protocolVersion": PROTOCOL_VERSION,
                "capabilities": {},
                "clientInfo": {"name": "trek-airport-buffers", "version": "1"},
            },
        )
        if not self.session:
            raise CycleError("MCP initialize: no Mcp-Session-Id returned")
        self.protocol = result.get("protocolVersion") or PROTOCOL_VERSION
        self._rpc("notifications/initialized", notify=True)

    def close(self):
        if not self.session:
            return
        try:
            self._request("DELETE", "/mcp", None, {"Authorization": "Bearer " + self.token, "Mcp-Session-Id": self.session})
        except CycleError:
            pass  # TREK evicts idle sessions on its own.
        self.session = None

    def call(self, tool, arguments):
        if tool not in READ_TOOLS and tool not in WRITE_TOOLS:
            raise CycleError(f"tool {tool} is not allowlisted")
        result = self._rpc("tools/call", {"name": tool, "arguments": arguments}, idempotent=tool not in WRITE_TOOLS)
        if result.get("isError"):
            raise ToolError(f"tool {tool} returned an error")
        texts = [part.get("text", "") for part in result.get("content") or [] if part.get("type") == "text"]
        try:
            payload = json.loads(texts[0])
        except (IndexError, ValueError) as err:
            raise CycleError(f"tool {tool}: unexpected result") from err
        if not isinstance(payload, dict):
            raise CycleError(f"tool {tool}: unexpected result")
        return payload


def parse_rpc_reply(raw, content_type, request_id):
    """Return the JSON-RPC reply for request_id from a JSON or SSE body."""
    text = raw.decode("utf-8", "replace")
    candidates = []
    if "text/event-stream" in content_type:
        data = []
        for line in text.splitlines() + [""]:
            if line.startswith("data:"):
                data.append(line[5:].lstrip())
            elif line == "" and data:
                candidates.append("\n".join(data))
                data = []
    else:
        candidates.append(text)
    for candidate in candidates:
        try:
            message = json.loads(candidate)
        except ValueError:
            continue
        if isinstance(message, dict) and message.get("id") == request_id:
            return message
    raise CycleError("MCP: no reply for the request")


# ---------------------------------------------------------------------------
# Planning (pure functions)
# ---------------------------------------------------------------------------


LOCAL_DATETIME_RE = re.compile(r"\d{4}-\d{2}-\d{2}[T ]\d{1,2}:\d{2}(:\d{2}(\.\d+)?)?")
LOCAL_TIME_RE = re.compile(r"\d{1,2}:\d{2}(:\d{2})?")


def parse_local(value):
    """Parse TREK's local "YYYY-MM-DDTHH:MM" (seconds optional) or return None.

    A date without a clock is not a time: TREK stores date-only flights (for
    example AirTrail imports), and reading them as midnight would invent one.
    """
    if not isinstance(value, str) or not LOCAL_DATETIME_RE.fullmatch(value.strip()):
        return None
    try:
        parsed = datetime.datetime.fromisoformat(value.strip().replace(" ", "T"))
    except ValueError:
        return None
    return parsed.replace(tzinfo=None, second=0, microsecond=0)


def local_moment(value, date):
    """A full local datetime, or a time-only value on the given ISO date."""
    if isinstance(value, str) and date and LOCAL_TIME_RE.fullmatch(value.strip()):
        return parse_local(f"{date}T{value.strip()}")
    return parse_local(value)


def fmt_local(moment):
    return moment.strftime("%Y-%m-%dT%H:%M")


def zone(name):
    try:
        return zoneinfo.ZoneInfo(name) if name else None
    except (zoneinfo.ZoneInfoNotFoundError, ValueError):
        return None


def endpoint_moment(endpoint, fallback, fallback_date, airport):
    """Aware datetime of an endpoint, from its local date and time or the booking's time.

    A time-only value takes the endpoint's own date, else the date of the
    booking's trip day (fallback_date). Returns (moment, inferred), where
    inferred says the date came from the trip day, not from the booking.
    """
    tz = zone(endpoint.get("timezone")) or zone((airport or {}).get("tz"))
    if tz is None:
        return None, False
    own_date = endpoint.get("local_date")
    for value in (endpoint.get("local_time"), fallback):
        local = local_moment(value, own_date or fallback_date)
        if local is not None:
            inferred = not own_date and parse_local(value) is None
            return local.replace(tzinfo=tz), inferred
    return None, False


def arrival_after(departure, arrival, inferred):
    """The arrival as a real instant after the departure, or None.

    An arrival whose date was only inferred from the trip day lands on the
    next day when it would otherwise precede the departure (an overnight
    flight). An explicit arrival before the departure is inconsistent data
    and is ignored, so it can never mark a connection.
    """
    if arrival is None or departure is None or arrival.astimezone(UTC) > departure.astimezone(UTC):
        return arrival
    if inferred:
        nxt = (arrival.replace(tzinfo=None) + datetime.timedelta(days=1)).replace(tzinfo=arrival.tzinfo)
        if nxt.astimezone(UTC) > departure.astimezone(UTC):
            return nxt
    return None


def shift(moment, delta):
    """Move an aware datetime by real elapsed time, which is correct across DST."""
    return (moment.astimezone(UTC) + delta).astimezone(moment.tzinfo)


def city_label(code, airport):
    if code == HOME_AIRPORT:
        return HOME_AIRPORT_LABEL
    city = re.sub(r"\s*\(.*\)\s*$", "", str((airport or {}).get("city") or "")).strip()
    return city or code


def describe_flight(reservation, airports, day_dates=None):
    """Return (info, None, None) for a usable flight booking or (None, reason, partial).

    partial holds a skipped booking's route and arrival when they are known,
    so its landing still marks a connection. day_dates maps trip day ids to
    ISO dates, for time-only booking times.
    """
    day_dates = day_dates or {}
    endpoints = sorted(reservation.get("endpoints") or [], key=lambda e: e.get("sequence", 0))
    if len(endpoints) < 2:
        return None, "no_airports", None
    if any(not str(e.get("code") or "").strip() for e in endpoints):
        return None, "incomplete_route", None  # A stop without a code could be outside Schengen.
    codes = [str(e["code"]).strip().upper() for e in endpoints]
    if any(airports.get(code) is None for code in codes):
        return None, "unknown_airport", None
    start_date = day_dates.get(reservation.get("day_id"))
    end_date = day_dates.get(reservation.get("end_day_id")) or start_date
    departure, _ = endpoint_moment(endpoints[0], reservation.get("reservation_time"), start_date, airports[codes[0]])
    arrival, inferred = endpoint_moment(endpoints[-1], reservation.get("reservation_end_time"), end_date, airports[codes[-1]])
    arrival = arrival_after(departure, arrival, inferred)
    info = {
        "id": reservation["id"],
        "title": reservation.get("title") or "",
        "codes": codes,
        "departure": departure,
        "arrival": arrival,
        "schengen": all(airports[code]["country"] in SCHENGEN for code in codes),
        "label": city_label(codes[0], airports[codes[0]]),
        "day_id": reservation.get("day_id"),
    }
    if departure is None:
        return None, "no_departure_time", info  # Its arrival still marks connections.
    return info, None, None


def is_connection(flight, flights):
    """True when another flight of the trip landed at this departure airport within the window."""
    for other in flights:
        if other["id"] == flight["id"] or other["arrival"] is None:
            continue
        if other["codes"][-1] != flight["codes"][0]:
            continue
        # Aware datetimes that share a ZoneInfo subtract as wall-clock time;
        # compare in UTC so the window is real elapsed time across DST.
        gap = flight["departure"].astimezone(UTC) - other["arrival"].astimezone(UTC)
        if datetime.timedelta(0) <= gap <= CONNECTION_WINDOW:
            return True
    return False


def desired_buffers(flight, day_ids):
    """The buffers a flight needs, keyed by marker kind."""
    hours = SCHENGEN_HOURS if flight["schengen"] else NON_SCHENGEN_HOURS
    departure = flight["departure"]
    airport_start = shift(departure, -datetime.timedelta(hours=hours))
    detail = f"({flight['title']}, departs {departure.strftime('%H:%M')})."

    def block(kind, title, start, end, summary):
        return {
            "title": title,
            "reservation_time": fmt_local(start),
            "reservation_end_time": fmt_local(end),
            "start_day_id": day_ids.get(start.date().isoformat(), flight["day_id"]),
            "end_day_id": day_ids.get(end.date().isoformat(), flight["day_id"]),
            "notes": f"{summary} {detail}\n{marker(kind, flight['id'])}",
            "start": start,
        }

    zone_word = "Schengen" if flight["schengen"] else "non-Schengen"
    wanted = {
        "airport": block(
            "airport",
            f"At the airport ({flight['label']})",
            airport_start,
            departure,
            f"Airport buffer: {hours} h before a {zone_word} flight",
        )
    }
    if flight["codes"][0] == HOME_AIRPORT:
        wanted["travel-ams"] = block(
            "travel-ams",
            f"Travel to {HOME_AIRPORT_LABEL}",
            shift(airport_start, -datetime.timedelta(minutes=TRAVEL_MINUTES)),
            airport_start,
            f"{TRAVEL_MINUTES} min travel to {HOME_AIRPORT_LABEL} before the airport buffer",
        )
    return wanted


def surely_future(naive_local, now):
    return naive_local is not None and naive_local - MAX_UTC_OFFSET > now.astimezone(UTC).replace(tzinfo=None)


def departure_zone(reservation, airports):
    """Timezone of a flight booking's first departure, whatever its status."""
    endpoints = sorted(
        (e for e in reservation.get("endpoints") or [] if e.get("code")),
        key=lambda e: e.get("sequence", 0),
    )
    if not endpoints:
        return None
    first = endpoints[0]
    return zone(first.get("timezone")) or zone((airports.get(str(first["code"]).upper()) or {}).get("tz"))


def in_future(buffer, tz, now):
    """True when a buffer has not started yet; without a zone, only when that holds in every zone."""
    start = parse_local(buffer.get("reservation_time"))
    if tz is None:
        return surely_future(start, now)
    return start is not None and start.replace(tzinfo=tz) > now


def plan_trip(summary, airports, now):
    """Return (actions, skipped) for one trip summary. Never plans a write to an unmarked booking."""
    trip_id = summary["trip"]["id"]
    days = [d for d in summary.get("days") or [] if d.get("date") and d.get("id")]
    day_ids = {d["date"]: d["id"] for d in days}
    day_dates = {d["id"]: d["date"] for d in days}
    reservations = summary.get("reservations") or []
    zone_by_flight = {r["id"]: departure_zone(r, airports) for r in reservations if r.get("type") == "flight"}

    buffers = {}
    for r in reservations:
        match = MARKER_RE.search(r.get("notes") or "") if r.get("type") == BUFFER_TYPE else None
        if match:
            buffers.setdefault((int(match.group(2)), match.group(1)), []).append(r)

    flights, skipped, landings = {}, [], []
    for r in reservations:
        if r.get("type") != "flight" or r.get("status") == "cancelled":
            continue
        info, reason, partial = describe_flight(r, airports, day_dates)
        if info is None:
            skipped.append((r["id"], reason))
            if partial is not None:
                landings.append(partial)
        else:
            flights[r["id"]] = info
    landings += flights.values()
    unreadable = {flight_id for flight_id, _ in skipped}
    wanted_by_flight = {
        flight_id: desired_buffers(flight, day_ids)
        for flight_id, flight in flights.items()
        if flight["departure"] > now and not is_connection(flight, landings)
    }

    def delete(buffer, flight_id, kind, reason):
        return {"op": "delete", "trip": trip_id, "flight": flight_id, "kind": kind, "buffer": buffer["id"], "reason": reason}

    actions = []
    for (flight_id, kind), found in sorted(buffers.items()):
        if flight_id in unreadable:
            continue  # The flight cannot be evaluated: hands off, duplicates included.
        flight = flights.get(flight_id)
        if flight is not None and flight["departure"] <= now:
            continue
        tz = zone_by_flight.get(flight_id)
        keep, *duplicates = sorted(found, key=lambda b: b["id"])
        for duplicate in duplicates:
            if duplicate.get("status") != "cancelled" and in_future(duplicate, tz, now):
                actions.append(delete(duplicate, flight_id, kind, "duplicate"))
        if keep.get("status") == "cancelled":
            continue  # Cancelled by the owner: the per-buffer opt-out.
        wanted = wanted_by_flight.get(flight_id, {}).get(kind)
        if wanted is None:
            if flight is not None:
                reason = "connection" if flight_id not in wanted_by_flight else "not_needed"
            elif flight_id in zone_by_flight:
                reason = "flight_cancelled"
            else:
                reason = "flight_gone"
            if in_future(keep, tz, now):
                actions.append(delete(keep, flight_id, kind, reason))
            continue
        if not in_future(keep, tz, now) or wanted["start"] <= now:
            continue  # The buffer has started: leave it as it is.
        changes = {f: wanted[f] for f in ("reservation_time", "reservation_end_time", "notes") if (keep.get(f) or "") != wanted[f]}
        # Unset day ids are never sent (TREK's ids are not nullable), so they are not a change.
        if wanted["start_day_id"] is not None and keep.get("day_id") != wanted["start_day_id"]:
            changes["start_day_id"] = wanted["start_day_id"]
        if wanted["end_day_id"] is not None and keep.get("end_day_id") != wanted["end_day_id"]:
            changes["end_day_id"] = wanted["end_day_id"]
        if changes:
            actions.append({"op": "update", "trip": trip_id, "flight": flight_id, "kind": kind, "buffer": keep["id"], "changes": changes})

    for flight_id, wanted in sorted(wanted_by_flight.items()):
        for kind, fields in wanted.items():
            if (flight_id, kind) not in buffers and fields["start"] > now:
                actions.append({"op": "create", "trip": trip_id, "flight": flight_id, "kind": kind, "fields": fields})
    return actions, skipped


# ---------------------------------------------------------------------------
# Cycle
# ---------------------------------------------------------------------------


def action_key(action):
    """Identity of a planned write: operation, target and exact payload."""
    payload = action.get("changes") or {k: v for k, v in (action.get("fields") or {}).items() if k != "start"}
    return (
        action["op"], action["flight"], action["kind"], action.get("buffer"), action.get("reason"),
        json.dumps(payload, sort_keys=True),
    )


def still_planned(client, trip_id, action, airports, clock):
    """Re-read the trip and confirm that a fresh plan still holds this exact action.

    The clock is sampled after the read, so a slow read cannot approve a write
    to a buffer that started meanwhile.
    """
    fresh = client.call("get_trip_summary", {"tripId": trip_id})
    if (fresh.get("trip") or {}).get("is_archived"):
        return False
    current, _ = plan_trip(fresh, airports, clock())
    return action_key(action) in {action_key(a) for a in current}


def apply(client, action, dry_run):
    op = action["op"]
    fields = {"trip": action["trip"], "flight": action["flight"], "kind": action["kind"]}
    if op == "update":
        fields["buffer"] = action["buffer"]
        fields["changed"] = ",".join(sorted(action["changes"]))
    elif op == "delete":
        fields["buffer"] = action["buffer"]
        fields["reason"] = action["reason"]
    if dry_run:
        log(action="would-" + op, dry_run="true", **fields)
        return
    if op == "create":
        wanted = action["fields"]
        arguments = {
            "tripId": action["trip"],
            "type": BUFFER_TYPE,
            "title": wanted["title"],
            "status": "confirmed",
            "start_day_id": wanted["start_day_id"],
            "end_day_id": wanted["end_day_id"],
            "reservation_time": wanted["reservation_time"],
            "reservation_end_time": wanted["reservation_end_time"],
            "notes": wanted["notes"],
        }
        # TREK's day ids are optional but not nullable: omit unset ones.
        result = client.call("create_transport", {k: v for k, v in arguments.items() if v is not None})
        fields["buffer"] = (result.get("reservation") or {}).get("id", "?")
    elif op == "update":
        arguments = {"tripId": action["trip"], "reservationId": action["buffer"]}
        arguments.update({k: v for k, v in action["changes"].items() if v is not None})
        client.call("update_transport", arguments)
    else:
        client.call("delete_transport", {"tripId": action["trip"], "reservationId": action["buffer"]})
    log(action=op, dry_run="false", **fields)


def load_airports(client, summary, cache):
    """Fill the per-cycle cache with the airports of a trip's flights.

    An airport TREK does not know, or one without a two-letter country code,
    is cached as None for this cycle, so its flights are skipped instead of
    being guessed as Schengen or non-Schengen.
    """
    for r in summary.get("reservations") or []:
        if r.get("type") != "flight":
            continue
        for endpoint in r.get("endpoints") or []:
            code = str(endpoint.get("code") or "").strip().upper()
            if not re.fullmatch(r"[A-Z0-9]{3}", code) or code in cache:
                continue
            try:
                airport = client.call("get_airport", {"iata": code}).get("airport")
            except ToolError:
                airport = None  # TREK does not know the code.
            country = str((airport or {}).get("country") or "").strip().upper() if isinstance(airport, dict) else ""
            cache[code] = dict(airport, country=country) if re.fullmatch(r"[A-Z]{2}", country) else None


def run_cycle(settings):
    now = settings["now"]()
    airport_cache = {}  # Per cycle: a TREK upgrade can change its airport data.
    client = Client(settings, time.monotonic() + settings["deadline"])
    client.authenticate()
    client.open()
    try:
        trips = client.call("list_trips", {}).get("trips") or []
        # Only the owner's own, non-archived trips. Every trip is read, whatever
        # its dates: a booked flight can fall outside the trip's date range.
        active = sorted(
            (t for t in trips if not t.get("is_archived") and t.get("is_owner")),
            key=lambda t: t["id"],
        )
        plans = []
        for trip in active:
            summary = client.call("get_trip_summary", {"tripId": trip["id"]})
            if (summary.get("trip") or {}).get("is_archived"):
                continue
            load_airports(client, summary, airport_cache)
            actions, skipped = plan_trip(summary, airport_cache, now)
            for flight_id, reason in skipped:
                log(action="skip", trip=trip["id"], flight=flight_id, reason=reason)
            if actions:
                plans.append((trip["id"], actions))

        planned = [a for _, actions in plans for a in actions]
        deletes = sum(1 for a in planned if a["op"] == "delete")
        if len(planned) > settings["max_writes"] or deletes > settings["max_deletes"]:
            raise CycleError(
                f"circuit breaker: {len(planned)} writes ({deletes} deletes) exceed "
                f"{settings['max_writes']} ({settings['max_deletes']}); nothing written"
            )
        written = removed = 0
        for trip_id, actions in plans:
            for action in actions:
                # Only actions planned above are ever written, so the limits hold;
                # each one must survive a fresh plan made right before its write.
                if not settings["dry_run"] and not still_planned(client, trip_id, action, airport_cache, settings["now"]):
                    log(action="drop", trip=trip_id, flight=action["flight"], kind=action["kind"], reason="changed_since_plan")
                    continue
                apply(client, action, settings["dry_run"])
                written += 1
                removed += action["op"] == "delete"
        log(cycle="ok", dry_run=str(settings["dry_run"]).lower(), trips=len(active), writes=written, deletes=removed)
    finally:
        client.close()


def load_settings():
    client_id = os.environ.get("TREK_MCP_CLIENT_ID", "").strip()
    client_secret = os.environ.get("TREK_MCP_CLIENT_SECRET", "").strip()
    if client_id in PLACEHOLDERS or client_secret in PLACEHOLDERS:
        raise SystemExit("ERROR: TREK_MCP_CLIENT_ID and TREK_MCP_CLIENT_SECRET must be populated")
    if not client_secret.startswith("trekcs_"):
        raise SystemExit("ERROR: TREK_MCP_CLIENT_SECRET must be a TREK client secret (trekcs_...)")
    fixed = os.environ.get("NOW", "").strip()  # Test hook: a fixed ISO 8601 instant.
    fixed_now = datetime.datetime.fromisoformat(fixed).astimezone(UTC) if fixed else None
    return {
        "url": env("TREK_URL", "http://trek.internal-api:8446"),
        "client_id": client_id,
        "client_secret": client_secret,
        "dry_run": os.environ.get("DRY_RUN", "true") != "false",  # Only exactly "false" writes.
        "interval_seconds": float(env("INTERVAL_SECONDS", "3600")),
        "retry_seconds": float(env("RETRY_SECONDS", "300")),
        "heartbeat": env("HEARTBEAT_FILE", "/tmp/trek-airport-buffers.heartbeat"),
        "run_once": env("RUN_ONCE", "false").lower() == "true",
        "max_writes": int(env("MAX_WRITES", "20")),
        "max_deletes": int(env("MAX_DELETES", "5")),
        "timeout": float(env("HTTP_TIMEOUT_SECONDS", "30")),
        "retries": int(env("MAX_RETRIES", "4")),
        # 200 requests per minute, under TREK's default 300 per minute per client;
        # every trip is read each cycle.
        "interval": float(env("REQUEST_INTERVAL_SECONDS", "0.3")),
        "deadline": float(env("CYCLE_DEADLINE_SECONDS", "600")),
        "now": (lambda: fixed_now) if fixed_now else (lambda: datetime.datetime.now(UTC)),
    }


def main():
    settings = load_settings()
    log(event="start", dry_run=str(settings["dry_run"]).lower(), interval=int(settings["interval_seconds"]))
    while True:
        try:
            run_cycle(settings)
            with open(settings["heartbeat"], "w", encoding="utf-8") as handle:
                handle.write(datetime.datetime.now(UTC).isoformat() + "\n")
            ok, pause = True, settings["interval_seconds"]
        except CycleError as err:
            log(cycle="failed", reason=json.dumps(str(err)))
            ok, pause = False, settings["retry_seconds"]
        if settings["run_once"]:
            return 0 if ok else 1
        time.sleep(pause)


if __name__ == "__main__":
    sys.exit(main())
