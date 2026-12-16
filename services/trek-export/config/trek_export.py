#!/usr/bin/env python3
"""Export TREK trips from the read-only Public API v1 into an organized tree.

Standard library only. Every request is a GET; the key travels in the
Authorization header and is never logged. All data is fetched before anything
is written, so a failed run changes nothing. Writes are deterministic and
atomic: unchanged trips keep identical bytes and modification times.

The last stdout line is the DCCD backup marker ("dccd.backup: complete ..." or
"dccd.backup: failed ...") that `dccd.sh -B` confirms for dccd.backup=oneshot.
"""

import datetime
import decimal
import json
import os
import re
import sys
import time
import unicodedata
import urllib.error
import urllib.request
from xml.sax.saxutils import escape as xml_escape

RETRY_STATUSES = {429, 502, 503, 504}
UNDATED = "9999-99-99"
STAGING = ".moving"
# Named explicitly: TREK silently drops sections a narrowed key may not read when
# include is absent, but refuses a named one with 403 before anything is written.
TRIP_SECTIONS = "days,places,notes,reservations,accommodations,travellers"
MISSING = object()


class ExportError(Exception):
    """A failure that aborts the run."""


def env(name, default):
    value = os.environ.get(name, "").strip()
    return value if value else default


class Client:
    """Paced, retrying GET client for the TREK Public API v1."""

    def __init__(self, base_url, api_key, interval, timeout, retries, deadline):
        self.base_url = base_url.rstrip("/")
        self.api_key = api_key
        self.interval = interval
        self.timeout = timeout
        self.retries = retries
        self.deadline = deadline
        self.last_request = 0.0

    def remaining(self, path):
        left = self.deadline - time.monotonic()
        if left <= 0:
            raise ExportError(f"GET {path}: run deadline exceeded")
        return left

    def get(self, path, allow_missing=False):
        """Return the decoded JSON body, or MISSING for an allowed 404."""
        attempt = 0
        while True:
            wait = self.last_request + self.interval - time.monotonic()
            if wait > 0:
                time.sleep(min(wait, self.remaining(path)))
            self.last_request = time.monotonic()
            request = urllib.request.Request(self.base_url + path, method="GET")
            request.add_header("Authorization", "Bearer " + self.api_key)
            request.add_header("Accept", "application/json")
            request.add_header("User-Agent", "trek-export/1")
            retry_after = None
            try:
                # The socket timeout bounds each blocking read and the deadline
                # check between reads bounds the whole response, so a server
                # that trickles bytes cannot hold the run past its deadline.
                with urllib.request.urlopen(request, timeout=min(self.timeout, self.remaining(path))) as response:
                    sock = getattr(getattr(response.fp, "raw", None), "_sock", None)
                    chunks = []
                    while not response.isclosed():
                        if sock is not None and sock.fileno() != -1:
                            sock.settimeout(min(self.timeout, self.remaining(path)))
                        chunk = response.read1(65536)
                        if not chunk:
                            break
                        chunks.append(chunk)
                    body = b"".join(chunks)
                self.remaining(path)
                try:
                    return json.loads(body)
                except ValueError as err:
                    raise ExportError(f"GET {path}: response is not JSON") from err
            except urllib.error.HTTPError as err:
                content_type = err.headers.get("Content-Type", "") if err.headers else ""
                if err.code == 404 and "application/json" not in content_type:
                    # Traefik's plain-text 404: the router is not loaded yet,
                    # for example while DCCD is still redeploying TREK.
                    reason = "HTTP 404 from the gateway (route not ready)"
                elif err.code == 404 and allow_missing:
                    return MISSING
                elif err.code not in RETRY_STATUSES:
                    raise ExportError(f"GET {path}: HTTP {err.code}") from err
                else:
                    reason = f"HTTP {err.code}"
                retry_after = err.headers.get("Retry-After") if err.headers else None
            except (urllib.error.URLError, OSError) as err:
                reason = f"{type(err).__name__}: {getattr(err, 'reason', err)}"
            self.remaining(path)
            attempt += 1
            delay = min(2**attempt, 30)
            if retry_after and retry_after.isdigit():
                delay = min(int(retry_after), 60)
            if attempt > self.retries or time.monotonic() + delay > self.deadline:
                raise ExportError(f"GET {path}: {reason} after {attempt} attempt(s)")
            print(f"retrying GET {path} in {delay}s ({reason})", flush=True)
            time.sleep(delay)


def render_json(value):
    return (json.dumps(value, sort_keys=True, indent=2, ensure_ascii=False) + "\n").encode()


def write_atomic(path, data):
    """Replace path with data unless the bytes already match. True if written."""
    try:
        with open(path, "rb") as handle:
            if handle.read() == data:
                return False
    except FileNotFoundError:
        pass
    directory = os.path.dirname(path)
    os.makedirs(directory, exist_ok=True)
    temporary = os.path.join(directory, f".{os.path.basename(path)}.tmp-{os.getpid()}")
    with open(temporary, "wb") as handle:
        handle.write(data)
        handle.flush()
        os.fsync(handle.fileno())
    os.replace(temporary, path)
    return True


def slugify(title, fallback):
    text = unicodedata.normalize("NFKD", title or "").encode("ascii", "ignore").decode()
    slug = "-".join(re.findall(r"[a-z0-9]+", text.lower()))[:60].strip("-")
    return slug or fallback


def valid_date(value):
    if not isinstance(value, str) or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", value):
        return None
    try:
        datetime.date.fromisoformat(value)
    except ValueError:
        return None
    return value


def sort_key(trip):
    return (valid_date(trip.get("start_date")) or UNDATED, trip["id"])


def assign_paths(trips):
    """Map trip id to its relative directory; the lowest id keeps a shared name."""
    paths, taken = {}, set()
    for trip in sorted(trips, key=lambda t: t["id"]):
        slug = slugify(trip.get("title"), f"trip-{trip['id']}")
        start = valid_date(trip.get("start_date"))
        base = f"trips/{start[:4]}/{start}_{slug}" if start else f"trips/undated/{slug}"
        path = base if base not in taken else f"{base}-{trip['id']}"
        n = 2
        while path in taken:  # Another title can already end in "-<id>".
            path = f"{base}-{trip['id']}-{n}"
            n += 1
        taken.add(path)
        paths[trip["id"]] = path
    return paths


def md(text):
    """Escape inline Markdown so user text renders literally."""
    text = str(text).replace("\r\n", "\n").replace("\r", "\n")
    return re.sub(r"([\\`*_\[\]<>|#])", r"\\\1", text)


def md_block(text, indent=""):
    return [f"{indent}{md(line)}".rstrip() for line in str(text).replace("\r", "").split("\n")]


def join(parts, separator=" · "):
    return separator.join(str(part) for part in parts if part not in (None, ""))


def has_coordinates(item):
    return all(isinstance(item.get(key), (int, float)) and not isinstance(item.get(key), bool) for key in ("lat", "lng"))


def coordinate(value):
    """Fixed-point text for a coordinate; GPX xsd:decimal forbids exponents like 1e-05."""
    return format(decimal.Decimal(repr(value)), "f")


def osm_link(item):
    if not has_coordinates(item):
        return None
    lat, lng = coordinate(item["lat"]), coordinate(item["lng"])
    return f"[map](https://www.openstreetmap.org/?mlat={lat}&mlon={lng}#map=16/{lat}/{lng})"


def place_lines(index, place):
    times = place.get("time")
    if times and place.get("end_time"):
        times = f"{times}–{place['end_time']}"
    duration = place.get("duration_minutes")
    head = join([md(times) if times else None, f"**{md(place.get('name') or 'Place')}**"], " ")
    detail = join([
        md(place["category"]) if place.get("category") else None,
        f"{duration} min" if duration else None,
        md(place["transport_mode"]) if place.get("transport_mode") else None,
        md(place["address"]) if place.get("address") else None,
        osm_link(place),
    ])
    lines = [f"{index}. {join([head, detail], ' — ')}"]
    if place.get("notes"):
        lines += md_block(place["notes"], "    ")
    return lines


def booking_lines(item):
    head = join([md(item["type"]) if item.get("type") else None, f"**{md(item.get('title') or 'Booking')}**"], " ")
    when = None
    if item.get("time"):
        when = md(item["time"]) + (f" → {md(item['end_time'])}" if item.get("end_time") else "")
    detail = join([when, md(item["location"]) if item.get("location") else None, md(item["status"]) if item.get("status") else None])
    lines = [f"- {join([head, detail], ' — ')}"]
    if item.get("notes"):
        lines += md_block(item["notes"], "    ")
    return lines


def render_markdown(trip):
    out = [f"# {md(trip.get('title') or 'Trip')}", ""]
    days = trip.get("days") or []
    facts = []
    if trip.get("start_date") or trip.get("end_date"):
        facts.append(f"- **Dates:** {md(trip.get('start_date') or '?')} → {md(trip.get('end_date') or '?')} ({len(days)} day(s))")
    if trip.get("currency"):
        facts.append(f"- **Currency:** {md(trip['currency'])}")
    if trip.get("archived"):
        facts.append("- **Archived:** yes")
    travellers = trip.get("travellers") or []
    if travellers:
        names = [md(t.get("name") or "?") + (" (owner)" if t.get("owner") else "") for t in travellers]
        facts.append(f"- **Travellers:** {', '.join(names)}")
    out += facts + ([""] if facts else [])
    if trip.get("description"):
        out += md_block(trip["description"]) + [""]

    stays = trip.get("accommodations") or []
    if stays:
        out += ["## Stays", "", "| Stay | From | To | Check-in | Check-out | Address |", "| --- | --- | --- | --- | --- | --- |"]
        for stay in stays:
            cells = [stay.get(key) or "" for key in ("name", "start_date", "end_date", "check_in", "check_out", "address")]
            out.append("| " + " | ".join(md(cell).replace("\n", " ") for cell in cells) + " |")
        out.append("")
        for stay in stays:
            if stay.get("notes"):
                out += [f"**{md(stay.get('name') or 'Stay')}:**"] + md_block(stay["notes"]) + [""]

    if days:
        out += ["## Itinerary", ""]
    for day in days:
        number = day.get("day_number")
        heading = join([f"Day {number}", md(day.get("date") or ""), md(day["title"]) if day.get("title") else None], " — ")
        out += [f"### {heading}", ""]
        if day.get("notes"):
            out += md_block(day["notes"]) + [""]
        for note in day.get("day_notes") or []:
            prefix = f"{md(note['time'])} " if note.get("time") else ""
            out += [f"> {prefix}{line}".rstrip() for line in md_block(note.get("text") or "")] + [""]
        for index, place in enumerate(day.get("places") or [], 1):
            out += place_lines(index, place)
        if day.get("places"):
            out.append("")
        for item in day.get("reservations") or []:
            out += booking_lines(item)
        if day.get("reservations"):
            out.append("")

    if trip.get("unplanned_places"):
        out += ["## Unplanned places", ""]
        for index, place in enumerate(trip["unplanned_places"], 1):
            out += place_lines(index, place)
        out.append("")
    if trip.get("unscheduled_reservations"):
        out += ["## Unscheduled bookings", ""]
        for item in trip["unscheduled_reservations"]:
            out += booking_lines(item)
        out.append("")
    while out[-1] == "":
        out.pop()
    return ("\n".join(out) + "\n").encode()


def render_gpx(trip):
    points = []
    for day in trip.get("days") or []:
        for place in day.get("places") or []:
            points.append((place, f"Day {day.get('day_number')} ({day.get('date')})", place.get("category") or "Place"))
    for place in trip.get("unplanned_places") or []:
        points.append((place, "Unplanned", place.get("category") or "Place"))
    for stay in trip.get("accommodations") or []:
        points.append((stay, join([stay.get("start_date"), stay.get("end_date")], " → "), "Accommodation"))
    out = [
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<gpx version="1.1" creator="trek-export" xmlns="http://www.topografix.com/GPX/1/1">',
        f"  <metadata><name>{xml_escape(trip.get('title') or 'Trip')}</name></metadata>",
    ]
    for item, context, kind in points:
        if not has_coordinates(item):
            continue
        description = join([context, item.get("address"), item.get("notes")], " | ")
        out += [
            f'  <wpt lat="{coordinate(item["lat"])}" lon="{coordinate(item["lng"])}">',
            f"    <name>{xml_escape(item.get('name') or kind)}</name>",
            f"    <desc>{xml_escape(description)}</desc>",
            f"    <type>{xml_escape(kind)}</type>",
            "  </wpt>",
        ]
    out.append("</gpx>")
    return ("\n".join(out) + "\n").encode()


def ics_text(value):
    text = str(value).replace("\r\n", "\n").replace("\r", "\n")
    return text.replace("\\", "\\\\").replace(";", "\\;").replace(",", "\\,").replace("\n", "\\n")


def ics_fold(line):
    """Fold to 75 octets per RFC 5545 without splitting a UTF-8 character."""
    parts, current, limit = [], b"", 75
    for char in line:
        encoded = char.encode()
        if len(current) + len(encoded) > limit:
            parts.append(current.decode())
            current, limit = b"", 74
        current += encoded
    parts.append(current.decode())
    return [parts[0]] + [" " + part for part in parts[1:]]


def ics_datetime(value, day_date=None):
    """Floating local time: TREK stores times as typed, without a time zone."""
    if not isinstance(value, str):
        return None
    match = re.fullmatch(r"(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::\d{2}(?:\.\d+)?)?Z?", value.strip())
    if match:
        return "{}{}{}T{}{}00".format(*match.groups())
    match = re.fullmatch(r"(\d{2}):(\d{2})", value.strip())
    if match and valid_date(day_date):
        return day_date.replace("-", "") + "T{}{}00".format(*match.groups())
    return None


def add_minutes(stamp, minutes):
    moment = datetime.datetime.strptime(stamp, "%Y%m%dT%H%M%S") + datetime.timedelta(minutes=minutes)
    return moment.strftime("%Y%m%dT%H%M%S")


def ics_date(date, plus_days=0):
    return (datetime.date.fromisoformat(date) + datetime.timedelta(days=plus_days)).strftime("%Y%m%d")


def render_ics(trips):
    lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//trek-export//TREK Public API v1//EN", "CALSCALE:GREGORIAN", "X-WR-CALNAME:TREK trips"]

    def event(uid, stamp, start, end, summary, description=None, location=None, all_day=False):
        kind = ";VALUE=DATE" if all_day else ""
        lines.extend(["BEGIN:VEVENT", f"UID:{uid}@trek-export", f"DTSTAMP:{stamp}", f"DTSTART{kind}:{start}"])
        if end and end > start:
            lines.append(f"DTEND{kind}:{end}")
        lines.append(f"SUMMARY:{ics_text(summary)}")
        if location:
            lines.append(f"LOCATION:{ics_text(location)}")
        if description:
            lines.append(f"DESCRIPTION:{ics_text(description)}")
        lines.append("END:VEVENT")

    def booking(uid, stamp, item, date=None):
        summary = join([item.get("type"), item.get("title")], ": ") or "Booking"
        begin = ics_datetime(item.get("time"), date)
        # Stays booked through TREK carry a date-only time ("2026-06-14").
        date = valid_date(item.get("time")) or date
        if begin:
            event(uid, stamp, begin, ics_datetime(item.get("end_time"), date), summary, item.get("notes"), item.get("location"))
        elif valid_date(date):
            # Like TREK's own ICS: a recorded end date is included, and DTEND
            # is exclusive, so the block ends the day after it.
            last = valid_date(str(item.get("end_time") or "")[:10])
            finish = ics_date(last if last and last >= date else date, 1)
            event(uid, stamp, ics_date(date), finish, summary, item.get("notes"), item.get("location"), all_day=True)

    for trip in trips:
        start = valid_date(trip.get("start_date"))
        if not start:
            continue
        end = valid_date(trip.get("end_date")) or start
        tid = trip["id"]
        # DTSTAMP must exist; derive it from the trip instead of the run time.
        digits = re.sub(r"\D", "", str(trip.get("updated_at") or ""))[:14]
        stamp = f"{digits[:8]}T{digits[8:]}Z" if len(digits) == 14 else "19700101T000000Z"
        title = trip.get("title") or "Trip"
        event(f"trip-{tid}", stamp, ics_date(start), ics_date(end, 1), title, trip.get("description"), all_day=True)
        for n, stay in enumerate(trip.get("accommodations") or [], 1):
            first, last = valid_date(stay.get("start_date")), valid_date(stay.get("end_date"))
            if first:
                # The stay covers its end date (TREK's check-out day) too.
                finish = ics_date(last if last and last >= first else first, 1)
                event(f"trip-{tid}-stay-{n}", stamp, ics_date(first), finish, f"{title}: {stay.get('name') or 'Stay'}",
                      stay.get("notes"), stay.get("address"), all_day=True)
        for day in trip.get("days") or []:
            date, number = day.get("date"), day.get("day_number")
            for n, place in enumerate(day.get("places") or [], 1):
                begin = ics_datetime(place.get("time"), date)
                if not begin:
                    continue
                finish = ics_datetime(place.get("end_time"), date)
                if not finish and isinstance(place.get("duration_minutes"), int) and place["duration_minutes"] > 0:
                    finish = add_minutes(begin, place["duration_minutes"])
                event(f"trip-{tid}-day-{number}-place-{n}", stamp, begin, finish, place.get("name") or "Place",
                      place.get("notes"), place.get("address"))
            for n, item in enumerate(day.get("reservations") or [], 1):
                booking(f"trip-{tid}-day-{number}-booking-{n}", stamp, item, date)
        for n, item in enumerate(trip.get("unscheduled_reservations") or [], 1):
            booking(f"trip-{tid}-booking-{n}", stamp, item)
    lines.append("END:VCALENDAR")
    return ("\r\n".join(part for line in lines for part in ics_fold(line)) + "\r\n").encode()


def render_index(trips, paths):
    entries = [{
        "id": trip["id"],
        "title": trip.get("title"),
        "start_date": trip.get("start_date"),
        "end_date": trip.get("end_date"),
        "archived": bool(trip.get("archived")),
        "days": len(trip.get("days") or []),
        "places": sum(len(d.get("places") or []) for d in trip.get("days") or []) + len(trip.get("unplanned_places") or []),
        "path": paths[trip["id"]],
    } for trip in sorted(trips, key=sort_key)]
    lines = ["# TREK trips", "", f"{len(entries)} trip(s).", ""]
    groups = {}
    for entry in entries:
        groups.setdefault((valid_date(entry["start_date"]) or "")[:4], []).append(entry)
    for year in sorted((y for y in groups if y), reverse=True) + ([""] if "" in groups else []):
        lines += [f"## {year or 'Undated'}", "", "| Dates | Trip | Days | Places |", "| --- | --- | --- | --- |"]
        for entry in groups[year]:
            dates = join([entry["start_date"], entry["end_date"]], " → ") or "—"
            title = md(entry["title"] or "Trip") + (" (archived)" if entry["archived"] else "")
            lines.append(f"| {md(dates)} | [{title}]({entry['path']}/trip.md) | {entry['days']} | {entry['places']} |")
        lines.append("")
    while lines[-1] == "":
        lines.pop()
    return render_json({"trips": entries}), ("\n".join(lines) + "\n").encode()


def unique_target(path):
    if not os.path.exists(path):
        return path
    n = 2
    while os.path.exists(f"{path}.{n}"):
        n += 1
    return f"{path}.{n}"


def move(source, target):
    os.makedirs(os.path.dirname(target), exist_ok=True)
    os.rename(source, target)


def prune_empty(root, start):
    directory = os.path.dirname(start)
    while directory.startswith(root + os.sep) and os.path.isdir(directory) and not os.listdir(directory):
        os.rmdir(directory)
        directory = os.path.dirname(directory)


def complete_trip(trip):
    """Every requested section is present as a list, and each day is well formed."""
    sections = ("days", "accommodations", "travellers", "unplanned_places", "unscheduled_reservations")
    if not all(isinstance(trip.get(name), list) for name in sections):
        return False
    lists = ("unplanned_places", "unscheduled_reservations", "accommodations", "travellers")
    if not all(isinstance(item, dict) for name in lists for item in trip[name]):
        return False
    return all(
        isinstance(day, dict) and all(
            isinstance(day.get(name), list) and all(isinstance(item, dict) for item in day[name])
            for name in ("places", "day_notes", "reservations")
        )
        for day in trip["days"]
    )


def fetch(client):
    listing = client.get("/api/v1/trips")
    if not isinstance(listing, dict) or not isinstance(listing.get("trips"), list):
        raise ExportError("GET /api/v1/trips: unexpected payload shape")
    ids = [t.get("id") if isinstance(t, dict) else None for t in listing["trips"]]
    if not all(isinstance(i, int) and not isinstance(i, bool) for i in ids):
        raise ExportError("GET /api/v1/trips: a trip has no integer id")
    trips = []
    for tid in sorted(set(ids)):
        detail = client.get(f"/api/v1/trips/{tid}?include={TRIP_SECTIONS}", allow_missing=True)
        if detail is MISSING:
            continue  # Deleted between the list and the fetch.
        if not isinstance(detail, dict) or detail.get("id") != tid or not complete_trip(detail):
            raise ExportError(f"GET /api/v1/trips/{tid}: unexpected payload shape")
        trips.append(detail)
    bucket = client.get("/api/v1/bucket-list")
    stats = client.get("/api/v1/stats")
    items = bucket.get("items") if isinstance(bucket, dict) else None
    if not isinstance(items, list) or not all(isinstance(item, dict) for item in items):
        raise ExportError("GET /api/v1/bucket-list: unexpected payload shape")
    totals = ("total_trips", "total_countries", "total_cities", "total_places", "total_days", "total_distance_km")
    if not (
        isinstance(stats, dict)
        and all(isinstance(stats.get(name), (int, float)) and not isinstance(stats.get(name), bool) for name in totals)
        and all(name in stats and (stats[name] is None or isinstance(stats[name], dict)) for name in ("last_trip", "next_trip"))
    ):
        raise ExportError("GET /api/v1/stats: unexpected payload shape")
    return trips, bucket, stats


def scan_export(root):
    """List (relative directory, trip id) for every trip directory on disk.

    The tree itself is the record of what was exported: every trip directory
    holds a trip.json with its id, including one left in the staging area by
    an interrupted run, so no separate state file can drift from it.
    """
    found = []
    for base in ("trips", STAGING):
        for directory, children, files in os.walk(os.path.join(root, base)):
            children.sort()
            if "trip.json" not in files:
                continue
            children[:] = []
            try:
                with open(os.path.join(directory, "trip.json"), encoding="utf-8") as handle:
                    tid = json.load(handle).get("id")
            except (OSError, ValueError, AttributeError):
                tid = None
            valid = isinstance(tid, int) and not isinstance(tid, bool)
            found.append((os.path.relpath(directory, root).replace(os.sep, "/"), tid if valid else None))
    return sorted(found)


def tombstone(root, relative):
    """Move a directory under _deleted/; staged directories keep their trip id."""
    if relative.startswith(STAGING + "/"):
        target = "_deleted/trips/interrupted/" + relative.split("/", 1)[1]
    else:
        target = "_deleted/" + relative
    move(os.path.join(root, relative), unique_target(os.path.join(root, target)))
    prune_empty(root, os.path.join(root, relative))


def export(client, export_dir, state_dir, allow_empty):
    root = os.path.realpath(export_dir)
    found = scan_export(root)
    exported = {tid for _, tid in found if tid is not None}

    trips, bucket, stats = fetch(client)
    if not trips and exported and not allow_empty:
        raise ExportError(f"TREK returned no trips but {len(exported)} were exported before; set EXPORT_ALLOW_EMPTY=true to accept")

    paths = assign_paths(trips)
    # Render every output before the first filesystem change, so a payload
    # that fails to render leaves the previous export untouched.
    outputs = []
    for trip in trips:
        for name, render in (("trip.json", render_json), ("trip.md", render_markdown), ("trip.gpx", render_gpx)):
            outputs.append((os.path.join(paths[trip["id"]], name), render(trip)))
    index_json, index_md = render_index(trips, paths)
    outputs += [
        ("index.json", index_json),
        ("index.md", index_md),
        ("bucket-list.json", render_json(bucket)),
        ("stats.json", render_json(stats)),
        ("trips.ics", render_ics(sorted(trips, key=sort_key))),
    ]
    manifest = render_json({"trips": {str(k): v for k, v in sorted(paths.items())}})

    os.makedirs(root, exist_ok=True)
    changed = moved = deleted = 0
    owned = {}
    for relative, tid in found:
        if tid in paths and tid not in owned:
            owned[tid] = relative
        else:
            # A deleted trip, an unreadable trip.json or a duplicate copy.
            tombstone(root, relative)
            deleted += 1
    # Relocations go through the staging area, so trips may swap paths and an
    # interrupted run is picked up again by the next scan.
    relocating = sorted(tid for tid, relative in owned.items() if relative != paths[tid])
    for tid in relocating:
        if owned[tid] != f"{STAGING}/{tid}":
            move(os.path.join(root, owned[tid]), os.path.join(root, STAGING, str(tid)))
            prune_empty(root, os.path.join(root, owned[tid]))
    for tid in relocating:
        target = os.path.join(root, paths[tid])
        if os.path.exists(target):
            tombstone(root, paths[tid])
            deleted += 1
        move(os.path.join(root, STAGING, str(tid)), target)
        moved += 1
    prune_empty(root, os.path.join(root, STAGING, "x"))

    for relative, data in outputs:
        changed += write_atomic(os.path.join(root, relative), data)
    # The manifest is informational only; scan_export() is the source of truth.
    write_atomic(os.path.join(state_dir, "manifest.json"), manifest)
    summary = {"trips": len(trips), "changed": changed, "moved": moved, "deleted": deleted}
    finished = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    write_atomic(os.path.join(state_dir, "last-run.json"), render_json({**summary, "finished_at": finished}))
    return summary

def main():
    started = time.monotonic()
    try:
        api_key = os.environ.get("TREK_API_KEY", "").strip()
        if not re.fullmatch(r"trek_[A-Za-z0-9_-]{16,}", api_key):
            raise ExportError("TREK_API_KEY is missing or is not a trek_ API key")
        client = Client(
            env("TREK_URL", "http://trek.internal-api:8446"),
            api_key,
            float(env("REQUEST_INTERVAL_SECONDS", "0.6")),
            float(env("HTTP_TIMEOUT_SECONDS", "30")),
            int(env("MAX_RETRIES", "8")),
            started + float(env("DEADLINE_SECONDS", "900")),
        )
        os.umask(0o077)
        summary = export(
            client,
            env("EXPORT_DIR", "/export"),
            env("STATE_DIR", "/state"),
            env("EXPORT_ALLOW_EMPTY", "false").lower() in ("1", "true", "yes"),
        )
    except ExportError as err:
        print(f"dccd.backup: failed {err}", flush=True)
        return 1
    except Exception as err:  # noqa: BLE001 - any crash must still emit the failure marker
        print(f"dccd.backup: failed {type(err).__name__}: {err}", flush=True)
        return 1
    # Lets `compose up --wait` observe a healthy container before a fast exit.
    remaining = float(env("MIN_RUNTIME_SECONDS", "0")) - (time.monotonic() - started)
    if remaining > 0:
        time.sleep(remaining)
    print("dccd.backup: complete " + " ".join(f"{k}={v}" for k, v in summary.items()), flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
