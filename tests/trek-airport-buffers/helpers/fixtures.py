"""Synthetic TREK fixtures for the airport buffers tests.

The base state mirrors the shape of two real trips (ids, times and the six
hand-made buffers 218-223), with synthetic titles and no personal data.
"""

import json

AIRPORTS = {
    "AMS": {"iata": "AMS", "city": "Amsterdam", "country": "NL", "tz": "Europe/Amsterdam"},
    "CPH": {"iata": "CPH", "city": "Copenhagen", "country": "DK", "tz": "Europe/Copenhagen"},
    "HAN": {"iata": "HAN", "city": "Hanoi (Soc Son)", "country": "VN", "tz": "Asia/Bangkok"},
    "ATL": {"iata": "ATL", "city": "Atlanta", "country": "US", "tz": "America/New_York"},
    "AKL": {"iata": "AKL", "city": "Auckland", "country": "NZ", "tz": "Pacific/Auckland"},
    "HNL": {"iata": "HNL", "city": "Honolulu", "country": "US", "tz": "Pacific/Honolulu"},
    "FRA": {"iata": "FRA", "city": "Frankfurt am Main", "country": "DE", "tz": "Europe/Berlin"},
    "CDG": {"iata": "CDG", "city": "Paris", "country": "FR", "tz": "Europe/Paris"},
    "JFK": {"iata": "JFK", "city": "New York", "country": "US", "tz": "America/New_York"},
}


def endpoint(seq, role, code, date, time):
    tz = AIRPORTS[code]["tz"] if code in AIRPORTS else None
    return {"role": role, "sequence": seq, "name": code, "code": code, "timezone": tz,
            "local_time": time, "local_date": date}


def flight(fid, day_id, stops, title=None, status="confirmed"):
    """stops: [(code, date, time), ...] in route order; first is departure, last arrival."""
    roles = ["from"] + ["stop"] * (len(stops) - 2) + ["to"]
    eps = [endpoint(i, roles[i], *stop) for i, stop in enumerate(stops)]
    return {"id": fid, "type": "flight", "status": status, "title": title or f"TEST{fid}",
            "day_id": day_id, "end_day_id": day_id,
            "reservation_time": f"{stops[0][1]}T{stops[0][2]}",
            "reservation_end_time": f"{stops[-1][1]}T{stops[-1][2]}",
            "notes": "synthetic flight", "endpoints": eps}


def buffer(bid, day_id, start, end, notes, title, status="confirmed", btype="transport_other"):
    return {"id": bid, "type": btype, "status": status, "title": title, "day_id": day_id, "end_day_id": day_id,
            "reservation_time": start, "reservation_end_time": end, "notes": notes, "endpoints": []}


def days(first_id, dates):
    return [{"id": first_id + i, "date": d, "day_number": i + 1} for i, d in enumerate(dates)]


def trip(tid, dates, first_day, reservations, archived=0, owner=1):
    return {"trip": {"id": tid, "title": f"Trip {tid}", "start_date": dates[0], "end_date": dates[-1],
                     "is_archived": archived, "is_owner": owner},
            "days": days(first_day, dates), "reservations": reservations}


def base_state():
    copenhagen = trip(54, ["2026-12-24", "2026-12-25", "2026-12-26", "2026-12-27"], 326, [
        flight(207, 326, [("AMS", "2026-12-24", "07:40"), ("CPH", "2026-12-24", "09:00")], "KL1267 AMS → CPH"),
        flight(208, 329, [("CPH", "2026-12-27", "19:20"), ("AMS", "2026-12-27", "20:50")], "KL1276 CPH → AMS"),
        buffer(218, 326, "2026-12-24T05:40", "2026-12-24T07:40",
               "Airport buffer: 2 h before a Schengen flight (KL1267 AMS → CPH, departs 07:40).\n"
               "[auto-buffer:airport:res-207]", "At the airport (Schiphol)"),
        buffer(222, 326, "2026-12-24T05:10", "2026-12-24T05:40",
               "30 min travel to Schiphol before the airport buffer (KL1267 AMS → CPH, departs 07:40).\n"
               "[auto-buffer:travel-ams:res-207]", "Travel to Schiphol"),
        buffer(219, 329, "2026-12-27T17:20", "2026-12-27T19:20",
               "Airport buffer: 2 h before a Schengen flight (KL1276 CPH → AMS, departs 19:20).\n"
               "[auto-buffer:airport:res-208]", "At the airport (Copenhagen)"),
    ])
    vietnam_dates = [f"2027-01-{d:02d}" for d in range(23, 32)] + [f"2027-02-{d:02d}" for d in range(1, 19)]
    vietnam = trip(53, vietnam_dates, 299, [
        flight(205, 299, [("AMS", "2027-01-23", "16:00"), ("HAN", "2027-01-24", "09:10")], "VN82 AMS → HAN"),
        flight(206, 325, [("HAN", "2027-02-18", "06:30"), ("AMS", "2027-02-18", "14:00")], "VN83 HAN → AMS"),
        buffer(220, 299, "2027-01-23T13:00", "2027-01-23T16:00",
               "Airport buffer: 3 h before a non-Schengen flight (VN82 AMS → HAN, departs 16:00).\n"
               "[auto-buffer:airport:res-205]", "At the airport (Schiphol)"),
        buffer(221, 299, "2027-01-23T12:30", "2027-01-23T13:00",
               "30 min travel to Schiphol before the airport buffer (VN82 AMS → HAN, departs 16:00).\n"
               "[auto-buffer:travel-ams:res-205]", "Travel to Schiphol"),
        buffer(223, 325, "2027-02-18T03:30", "2027-02-18T06:30",
               "Airport buffer: 3 h before a non-Schengen flight (VN83 HAN → AMS, departs 06:30).\n"
               "[auto-buffer:airport:res-206]", "At the airport (Hanoi)"),
    ])
    return {
        "client_id": "synthetic-client",
        "client_secret": "trekcs_synthetic_secret_value",
        "token": "trekoa_synthetic_token_value",
        "scope": "trips:read reservations:write geo:read",
        "airports": AIRPORTS,
        "trips": {"54": copenhagen, "53": vietnam},
        "next_id": 1000,
        "log": [],
    }


def strip_buffers(state):
    for t in state["trips"].values():
        t["reservations"] = [r for r in t["reservations"] if r["type"] == "flight"]


def res(state, trip_id, rid):
    return next(r for r in state["trips"][str(trip_id)]["reservations"] if r["id"] == rid)


def writes(state):
    return [e for e in state["log"] if e.get("tool") in ("create_transport", "update_transport", "delete_transport")]


if __name__ == "__main__":
    import sys

    json.dump(base_state(), open(sys.argv[1], "w", encoding="utf-8"))
