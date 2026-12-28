#!/usr/bin/env bats
# Exercises services/trek-airport-buffers/config/trek_airport_buffers.py
# against an in-memory fake of TREK's OAuth token and MCP endpoints
# (tests/trek-airport-buffers/helpers). No network, containers or real
# credentials are used; all trip data is synthetic.

setup() {
    command -v python3 >/dev/null || skip "python3 is not installed"
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
        bash "${REPO_ROOT}/tests/setup_libs.sh"
    fi
    load "${REPO_ROOT}/tests/libs/bats-support/load"
    load "${REPO_ROOT}/tests/libs/bats-assert/load"

    JOB="${REPO_ROOT}/services/trek-airport-buffers/config/trek_airport_buffers.py"
    HELPERS="${REPO_ROOT}/tests/trek-airport-buffers/helpers"
    WORK="$(mktemp -d "${BATS_TMPDIR}/trek-airport-buffers-test.XXXXXX")"
    export PYTHONDONTWRITEBYTECODE=1
    export FAKE_STATE="${WORK}/fake.json"
    python3 "${HELPERS}/fixtures.py" "${FAKE_STATE}"
    python3 "${HELPERS}/fake_trek_mcp.py" "${FAKE_STATE}" "${WORK}/port" &
    FAKE_PID=$!
    for _ in $(seq 1 50); do
        [ -s "${WORK}/port" ] && break
        sleep 0.1
    done

    export TREK_URL="http://127.0.0.1:$(cat "${WORK}/port")"
    export TREK_MCP_CLIENT_ID="synthetic-client"
    export TREK_MCP_CLIENT_SECRET="trekcs_synthetic_secret_value"
    export RUN_ONCE=true
    export NOW="2026-12-23T19:00:00+01:00"
    export HEARTBEAT_FILE="${WORK}/heartbeat"
    export REQUEST_INTERVAL_SECONDS=0
    export MAX_RETRIES=1
    unset DRY_RUN MAX_WRITES MAX_DELETES HTTP_PROXY http_proxy HTTPS_PROXY https_proxy NO_PROXY no_proxy
}

teardown() {
    [ -z "${FAKE_PID:-}" ] || kill "${FAKE_PID}" 2>/dev/null || true
    [ -z "${WORK:-}" ] || rm -rf "${WORK}"
}

# Applies Python statements to the fake state `s`; fixtures helpers are in scope.
mutate() {
    python3 - "${FAKE_STATE}" "${HELPERS}" "$1" <<'PY'
import json, sys
sys.path.insert(0, sys.argv[2])
from fixtures import *
s = json.load(open(sys.argv[1], encoding="utf-8"))
exec(sys.argv[3])
json.dump(s, open(sys.argv[1], "w", encoding="utf-8"))
PY
}

# Evaluates Python statements (usually asserts) against the fake state `s`.
check() {
    python3 - "${FAKE_STATE}" "${HELPERS}" "$1" <<'PY'
import json, sys
sys.path.insert(0, sys.argv[2])
from fixtures import *
s = json.load(open(sys.argv[1], encoding="utf-8"))
exec(sys.argv[3])
PY
}

run_job() {
    mutate 's["log"] = []'
    run python3 "${JOB}"
}

live_run() {
    DRY_RUN=false run_job
}

@test "trek_airport_buffers: the six hand-made buffers need no write" {
    live_run
    assert_success
    assert_line 'cycle=ok dry_run=false trips=2 writes=0 deletes=0'
    refute_output --partial 'action='
    run check '
assert writes(s) == [], writes(s)
assert s["log"][0] == {"method": "POST", "path": "/oauth/token", "host": s["log"][0]["host"], "grant_type": "client_credentials"}
assert s["log"][-1]["method"] == "DELETE"
'
    assert_success
    [ -s "${HEARTBEAT_FILE}" ]
}

@test "trek_airport_buffers: a fresh run recreates exactly the hand-made buffers and a rerun writes nothing" {
    mutate 'strip_buffers(s)'
    live_run
    assert_success
    assert_line 'cycle=ok dry_run=false trips=2 writes=6 deletes=0'
    run check '
want = base_state()
for trip_id in ("53", "54"):
    made = {r["notes"]: r for r in s["trips"][trip_id]["reservations"] if r["type"] == "transport_other"}
    for w in want["trips"][trip_id]["reservations"]:
        if w["type"] != "transport_other":
            continue
        got = made[w["notes"]]
        for key in ("title", "status", "day_id", "end_day_id", "reservation_time", "reservation_end_time"):
            assert got[key] == w[key], (key, got[key], w[key])
'
    assert_success
    live_run
    assert_success
    assert_line 'cycle=ok dry_run=false trips=2 writes=0 deletes=0'
}

@test "trek_airport_buffers: dry run is the default and writes nothing" {
    mutate 'strip_buffers(s)'
    run_job
    assert_success
    assert_line 'action=would-create dry_run=true trip=54 flight=207 kind=airport'
    assert_line 'action=would-create dry_run=true trip=54 flight=207 kind=travel-ams'
    assert_line 'cycle=ok dry_run=true trips=2 writes=6 deletes=0'
    run check 'assert writes(s) == []'
    assert_success
}

@test "trek_airport_buffers: an inbound ATL to AMS flight gets 3 h and no Schiphol block" {
    mutate 's["trips"]["53"]["reservations"].append(flight(300, 305, [("ATL", "2027-01-29", "18:00"), ("AMS", "2027-01-30", "08:00")]))'
    live_run
    assert_success
    assert_line 'action=create dry_run=false trip=53 flight=300 kind=airport buffer=1001'
    refute_output --partial 'flight=300 kind=travel-ams'
    run check '
b = res(s, 53, 1001)
assert (b["reservation_time"], b["reservation_end_time"]) == ("2027-01-29T15:00", "2027-01-29T18:00"), b
assert b["title"] == "At the airport (Atlanta)"
assert b["notes"].startswith("Airport buffer: 3 h before a non-Schengen flight (TEST300, departs 18:00).")
assert b["day_id"] == b["end_day_id"] == 305
'
    assert_success
}

@test "trek_airport_buffers: a stopover is non-Schengen if any airport is, with one buffer before the first departure" {
    mutate 's["trips"]["53"]["reservations"].append(flight(301, 302, [("AMS", "2027-01-26", "10:00"), ("CDG", "2027-01-26", "12:30"), ("JFK", "2027-01-26", "16:00")]))'
    live_run
    assert_success
    run check '
mine = [r for r in s["trips"]["53"]["reservations"] if "res-301]" in (r["notes"] or "")]
assert sorted((r["reservation_time"], r["reservation_end_time"]) for r in mine) == [
    ("2027-01-26T06:30", "2027-01-26T07:00"), ("2027-01-26T07:00", "2027-01-26T10:00")], mine
'
    assert_success
}

@test "trek_airport_buffers: a buffer that crosses midnight starts on the previous trip day, or the departure day" {
    mutate '
s["trips"]["53"]["reservations"].append(flight(302, 301, [("AMS", "2027-01-25", "01:30"), ("CPH", "2027-01-25", "03:00")]))
s["trips"]["54"]["reservations"].append(flight(303, 326, [("CPH", "2026-12-24", "00:30"), ("FRA", "2026-12-24", "02:00")]))
'
    live_run
    assert_success
    run check '
air = next(r for r in s["trips"]["53"]["reservations"] if "[auto-buffer:airport:res-302]" in (r["notes"] or ""))
travel = next(r for r in s["trips"]["53"]["reservations"] if "[auto-buffer:travel-ams:res-302]" in (r["notes"] or ""))
assert (air["reservation_time"], air["reservation_end_time"], air["day_id"], air["end_day_id"]) == ("2027-01-24T23:30", "2027-01-25T01:30", 300, 301), air
assert (travel["reservation_time"], travel["day_id"], travel["end_day_id"]) == ("2027-01-24T23:00", 300, 300), travel
first = next(r for r in s["trips"]["54"]["reservations"] if "[auto-buffer:airport:res-303]" in (r["notes"] or ""))
assert (first["reservation_time"], first["day_id"], first["end_day_id"]) == ("2026-12-23T22:30", 326, 326), first
'
    assert_success
}

@test "trek_airport_buffers: durations are real time across a DST change" {
    mutate '
t = trip(60, ["2027-03-27", "2027-03-28"], 500, [flight(310, 501, [("AMS", "2027-03-28", "03:30"), ("CPH", "2027-03-28", "05:00")])])
s["trips"]["60"] = t
'
    live_run
    assert_success
    # 03:30 CEST is 01:30 UTC; 2 h earlier is 00:30 CET, and 30 min before that 00:00 CET.
    run check '
mine = {r["title"]: r for r in s["trips"]["60"]["reservations"] if r["type"] == "transport_other"}
assert mine["At the airport (Schiphol)"]["reservation_time"] == "2027-03-28T00:30", mine
assert mine["Travel to Schiphol"]["reservation_time"] == "2027-03-28T00:00", mine
'
    assert_success
}

@test "trek_airport_buffers: a separate booking within 6 h of landing at its airport is a connection" {
    for case in "15:59 none" "16:00 none" "16:01 buffer"; do
        set -- ${case}
        python3 "${HELPERS}/fixtures.py" "${FAKE_STATE}"
        mutate "
s['trips']['53']['reservations'] += [
    flight(320, 302, [('AMS', '2027-01-26', '08:00'), ('FRA', '2027-01-26', '10:00')]),
    flight(321, 302, [('FRA', '2027-01-26', '$1'), ('HAN', '2027-01-27', '06:00')]),
]"
        live_run
        assert_success
        if [ "$2" = none ]; then
            refute_output --partial 'flight=321'
        else
            assert_line 'action=create dry_run=false trip=53 flight=321 kind=airport buffer=1003'
        fi
        assert_line --partial 'flight=320 kind=airport'
    done
}

@test "trek_airport_buffers: a changed departure time updates both blocks and nothing else" {
    mutate '
f = res(s, 54, 207)
f["endpoints"][0]["local_time"] = "08:40"
f["reservation_time"] = "2026-12-24T08:40"
'
    live_run
    assert_success
    assert_line 'action=update dry_run=false trip=54 flight=207 kind=airport buffer=218 changed=notes,reservation_end_time,reservation_time'
    assert_line 'action=update dry_run=false trip=54 flight=207 kind=travel-ams buffer=222 changed=notes,reservation_end_time,reservation_time'
    assert_line 'cycle=ok dry_run=false trips=2 writes=2 deletes=0'
    run check '
assert (res(s, 54, 218)["reservation_time"], res(s, 54, 218)["reservation_end_time"]) == ("2026-12-24T06:40", "2026-12-24T08:40")
assert (res(s, 54, 222)["reservation_time"], res(s, 54, 222)["reservation_end_time"]) == ("2026-12-24T06:10", "2026-12-24T06:40")
assert res(s, 54, 218)["title"] == "At the airport (Schiphol)"
'
    assert_success
}

@test "trek_airport_buffers: a cancelled or removed flight deletes only bookings with its marker" {
    mutate '
res(s, 54, 207)["status"] = "cancelled"
s["trips"]["53"]["reservations"] = [r for r in s["trips"]["53"]["reservations"] if r["id"] != 206]
s["trips"]["54"]["reservations"] += [
    buffer(400, 326, "2026-12-24T04:00", "2026-12-24T05:00", "my own taxi", "Taxi"),
    buffer(401, 326, "2026-12-24T04:00", "2026-12-24T05:00", "[auto-buffer:airport:res-207]", "Restaurant", btype="restaurant"),
]'
    live_run
    assert_success
    assert_line 'action=delete dry_run=false trip=54 flight=207 kind=airport buffer=218 reason=flight_cancelled'
    assert_line 'action=delete dry_run=false trip=54 flight=207 kind=travel-ams buffer=222 reason=flight_cancelled'
    assert_line 'action=delete dry_run=false trip=53 flight=206 kind=airport buffer=223 reason=flight_gone'
    assert_line 'cycle=ok dry_run=false trips=2 writes=3 deletes=3'
    run check '
ids = {r["id"] for t in s["trips"].values() for r in t["reservations"]}
assert {400, 401, 219, 220, 221} <= ids and not ({218, 222, 223} & ids), ids
'
    assert_success
}

@test "trek_airport_buffers: past flights, started buffers, archived trips and owner-cancelled buffers are left alone" {
    mutate '
s["trips"]["54"]["reservations"].append(flight(330, 326, [("CPH", "2026-12-23", "20:00"), ("AMS", "2026-12-23", "21:30")]))
s["trips"]["54"]["reservations"].append(flight(331, 326, [("CPH", "2026-12-22", "20:00"), ("AMS", "2026-12-22", "21:30")]))
s["trips"]["54"]["reservations"].append(buffer(402, 326, "2026-12-23T18:00", "2026-12-23T20:00", "[auto-buffer:airport:res-330]", "At the airport (Copenhagen)"))
s["trips"]["54"]["reservations"].append(flight(332, 326, [("CPH", "2026-12-23", "19:30"), ("AMS", "2026-12-23", "21:00")], status="cancelled"))
s["trips"]["54"]["reservations"].append(buffer(403, 326, "2026-12-23T17:30", "2026-12-23T19:30", "[auto-buffer:airport:res-332]", "At the airport (Copenhagen)"))
res(s, 53, 220)["status"] = "cancelled"
res(s, 53, 220)["reservation_time"] = "2027-01-23T11:00"
s["trips"]["70"] = trip(70, ["2027-05-01"], 700, [flight(340, 700, [("AMS", "2027-05-01", "09:00"), ("CPH", "2027-05-01", "10:30")])], archived=1)
'
    live_run
    assert_success
    assert_line 'cycle=ok dry_run=false trips=2 writes=0 deletes=0'
}

@test "trek_airport_buffers: duplicate markers keep the lowest id and never touch cancelled or unreadable ones" {
    mutate '
s["trips"]["54"]["reservations"] += [
    buffer(450, 326, "2026-12-24T05:40", "2026-12-24T07:40", "[auto-buffer:airport:res-207]", "At the airport (Schiphol)"),
    buffer(451, 326, "2026-12-24T05:40", "2026-12-24T07:40", "[auto-buffer:airport:res-207]", "At the airport (Schiphol)", status="cancelled"),
]
del s["airports"]["HAN"]
s["trips"]["53"]["reservations"].append(buffer(452, 325, "2027-02-18T03:30", "2027-02-18T06:30", "[auto-buffer:airport:res-206]", "At the airport (Hanoi)"))
'
    live_run
    assert_success
    assert_line 'action=delete dry_run=false trip=54 flight=207 kind=airport buffer=450 reason=duplicate'
    refute_output --partial 'buffer=451'
    refute_output --partial 'buffer=452'
    assert_line 'cycle=ok dry_run=false trips=2 writes=1 deletes=1'
}

@test "trek_airport_buffers: the circuit breaker stops a cycle before its first write" {
    mutate 'strip_buffers(s)'
    MAX_WRITES=5 DRY_RUN=false run_job
    assert_failure
    assert_line --partial 'cycle=failed reason="circuit breaker: 6 writes (0 deletes) exceed 5 (5); nothing written"'
    run check 'assert writes(s) == []'
    assert_success
    [ ! -e "${HEARTBEAT_FILE}" ]

    python3 "${HELPERS}/fixtures.py" "${FAKE_STATE}"
    mutate 'res(s, 54, 207)["status"] = "cancelled"'
    MAX_DELETES=1 DRY_RUN=false run_job
    assert_failure
    assert_line --partial 'circuit breaker: 2 writes (2 deletes)'
}

@test "trek_airport_buffers: an unknown airport skips the flight and keeps its buffers" {
    mutate '
del s["airports"]["HAN"]
res(s, 53, 206)["endpoints"][0]["local_time"] = "07:30"
'
    live_run
    assert_success
    assert_line 'action=skip trip=53 flight=205 reason=unknown_airport'
    assert_line 'action=skip trip=53 flight=206 reason=unknown_airport'
    assert_line 'cycle=ok dry_run=false trips=2 writes=0 deletes=0'
}

@test "trek_airport_buffers: a machine client without the required scopes fails before any tool call" {
    mutate 's["scope"] = "trips:read reservations:read geo:read"'
    live_run
    assert_failure
    assert_line 'cycle=failed reason="machine client lacks scopes: reservations:write"'
    run check 'assert [e["path"] for e in s["log"]] == ["/oauth/token"], s["log"]'
    assert_success
}

@test "trek_airport_buffers: a rejected client secret fails without retrying" {
    TREK_MCP_CLIENT_SECRET=trekcs_wrong live_run
    assert_failure
    assert_line --partial 'cycle=failed reason="POST /oauth/token: HTTP 401'
    run check 'assert len(s["log"]) == 1, s["log"]'
    assert_success
}

@test "trek_airport_buffers: missing, placeholder or foreign credentials are refused without a request" {
    for secret in "" GENERATE CHANGE_ME trek_not_a_client_secret; do
        TREK_MCP_CLIENT_SECRET="${secret}" run_job
        assert_failure
        assert_output --partial "ERROR:"
    done
    TREK_MCP_CLIENT_ID=CHANGE_ME run_job
    assert_failure
    run check 'assert s["log"] == []'
    assert_success
}

@test "trek_airport_buffers: logs carry ids only, never titles, secrets or tokens" {
    mutate '
strip_buffers(s)
res(s, 54, 207)["status"] = "cancelled"
'
    live_run
    assert_success
    for secret in trekcs_synthetic_secret_value trekoa_synthetic_token_value synthetic-client KL1267 VN82 Schiphol Copenhagen Hanoi; do
        refute_output --partial "${secret}"
    done
}

@test "trek_airport_buffers: every write must survive a fresh plan made right before it" {
    # Planning reads trips 53 and 54 (summary calls 1 and 2); each write re-reads first.
    mutate '
f = res(s, 54, 207)
f["endpoints"][0]["local_time"] = "08:40"
f["reservation_time"] = "2026-12-24T08:40"
s["hook"] = {"at": 3, "code": "res(54, 218)[\"status\"] = \"cancelled\""}
'
    live_run
    assert_success
    assert_line 'action=drop trip=54 flight=207 kind=airport reason=changed_since_plan'
    assert_line 'action=update dry_run=false trip=54 flight=207 kind=travel-ams buffer=222 changed=notes,reservation_end_time,reservation_time'
    assert_line 'cycle=ok dry_run=false trips=2 writes=1 deletes=0'
    run check 'assert res(s, 54, 218)["reservation_time"] == "2026-12-24T05:40"'
    assert_success

    python3 "${HELPERS}/fixtures.py" "${FAKE_STATE}"
    mutate '
res(s, 54, 207)["status"] = "cancelled"
s["hook"] = {"at": 3, "code": "res(54, 218)[\"status\"] = \"cancelled\""}
'
    live_run
    assert_success
    assert_line 'action=drop trip=54 flight=207 kind=airport reason=changed_since_plan'
    assert_line 'cycle=ok dry_run=false trips=2 writes=1 deletes=1'

    python3 "${HELPERS}/fixtures.py" "${FAKE_STATE}"
    mutate '
s["trips"]["54"]["reservations"] = [r for r in s["trips"]["54"]["reservations"] if r["type"] == "flight"]
s["hook"] = {"at": 3, "code": "res(54, 207)[\"status\"] = \"cancelled\""}
'
    live_run
    assert_success
    assert_line 'action=drop trip=54 flight=207 kind=airport reason=changed_since_plan'
    assert_line 'action=drop trip=54 flight=207 kind=travel-ams reason=changed_since_plan'
    assert_line --regexp '^action=create dry_run=false trip=54 flight=208 kind=airport buffer=[0-9]+$'
    run check 'assert [e["tool"] for e in writes(s)] == ["create_transport"], writes(s)'
    assert_success
}

@test "trek_airport_buffers: an ambiguous write failure is not retried and the next cycle reconciles" {
    mutate '
strip_buffers(s)
s["write_failure"] = {"tool": "create_transport", "status": 504}
'
    live_run
    assert_failure
    assert_line --partial 'cycle=failed reason="POST /mcp: http_504 on a write; not retried'
    run check 'assert len(writes(s)) == 1, writes(s)'
    assert_success
    [ ! -e "${HEARTBEAT_FILE}" ]

    live_run
    assert_success
    assert_line 'cycle=ok dry_run=false trips=2 writes=5 deletes=0'
    run check '
mine = [r for t in s["trips"].values() for r in t["reservations"] if r["type"] == "transport_other"]
assert len(mine) == 6 == len({r["notes"] for r in mine}), mine
'
    assert_success
}

@test "trek_airport_buffers: a route with an airport missing its code is skipped, not guessed" {
    mutate '
f = flight(360, 302, [("AMS", "2027-01-26", "10:00"), ("FRA", "2027-01-26", "11:30"), ("CPH", "2027-01-26", "14:00")])
f["endpoints"][1]["code"] = None
s["trips"]["53"]["reservations"].append(f)
'
    live_run
    assert_success
    assert_line 'action=skip trip=53 flight=360 reason=incomplete_route'
    refute_output --partial 'flight=360 kind='
}

@test "trek_airport_buffers: the connection window is elapsed time across the end of DST" {
    # 00:30 CEST to 06:30 CET on 2027-10-31 is 7 h, not the 6 h on the clock.
    mutate '
s["trips"]["61"] = trip(61, ["2027-10-30", "2027-10-31"], 600, [
    flight(370, 600, [("CPH", "2027-10-30", "23:00"), ("AMS", "2027-10-31", "00:30")]),
    flight(371, 601, [("AMS", "2027-10-31", "06:30"), ("HAN", "2027-11-01", "00:30")]),
])'
    live_run
    assert_success
    assert_line --regexp '^action=create dry_run=false trip=61 flight=371 kind=airport buffer=[0-9]+$'
}

@test "trek_airport_buffers: an outage during airport lookups fails the cycle instead of skipping flights" {
    mutate '
s["airports"] = {}
s["airport_http_status"] = 503
'
    live_run
    assert_failure
    assert_line --partial 'cycle=failed reason="POST /mcp: http_503 after'
    refute_output --partial 'cycle=ok'
    [ ! -e "${HEARTBEAT_FILE}" ]
}

@test "trek_airport_buffers: date-only times are not read as midnight" {
    mutate '
f = flight(380, 302, [("AMS", "2027-01-26", "10:00"), ("CPH", "2027-01-26", "11:30")])
for e in f["endpoints"]:
    e["local_time"] = None
f["reservation_time"], f["reservation_end_time"] = "2027-01-26", "2027-01-26"
s["trips"]["53"]["reservations"].append(f)
# A date-only arrival at FRA must not make the next flight a connection.
g = flight(381, 302, [("CPH", "2027-01-26", "10:00"), ("FRA", "2027-01-26", "11:30")])
g["endpoints"][1]["local_time"] = None
g["reservation_end_time"] = "2027-01-26"
s["trips"]["53"]["reservations"] += [g, flight(382, 302, [("FRA", "2027-01-26", "02:00"), ("HAN", "2027-01-26", "20:00")])]
'
    live_run
    assert_success
    assert_line 'action=skip trip=53 flight=380 reason=no_departure_time'
    refute_output --partial 'flight=380 kind='
    assert_line --regexp '^action=create dry_run=false trip=53 flight=382 kind=airport buffer=[0-9]+$'
}

@test "trek_airport_buffers: a time-only booking time takes the date of its trip day" {
    mutate '
f = flight(383, 302, [("AMS", "2027-01-26", "07:40"), ("CPH", "2027-01-26", "09:00")])
for e in f["endpoints"]:
    e["local_time"] = e["local_date"] = None
f["reservation_time"], f["reservation_end_time"] = "07:40", "09:00"
s["trips"]["53"]["reservations"].append(f)
'
    live_run
    assert_success
    run check '
mine = {r["title"]: r for r in s["trips"]["53"]["reservations"] if "res-383]" in (r["notes"] or "")}
air = mine["At the airport (Schiphol)"]
assert (air["reservation_time"], air["reservation_end_time"], air["day_id"]) == ("2027-01-26T05:40", "2027-01-26T07:40", 302), air
assert mine["Travel to Schiphol"]["reservation_time"] == "2027-01-26T05:10"
'
    assert_success
}

@test "trek_airport_buffers: a create without a matching trip day omits the day ids" {
    mutate '
f = flight(384, None, [("AMS", "2027-03-10", "10:00"), ("CPH", "2027-03-10", "11:30")])
f["end_day_id"] = None
s["trips"]["53"]["reservations"].append(f)
'
    live_run
    assert_success
    assert_line --regexp '^action=create dry_run=false trip=53 flight=384 kind=airport buffer=[0-9]+$'
    run check '
args = [e["arguments"] for e in writes(s)]
assert args and all("start_day_id" not in a and "end_day_id" not in a for a in args), args
'
    assert_success
}

@test "trek_airport_buffers: the pre-write re-plan samples the clock after its read" {
    run python3 - "${JOB}" "${HELPERS}" <<'PY'
import datetime, importlib.util, sys
sys.path.insert(0, sys.argv[2])
import fixtures
spec = importlib.util.spec_from_file_location("job", sys.argv[1])
job = importlib.util.module_from_spec(spec)
spec.loader.exec_module(job)
state = fixtures.base_state()
airports = state["airports"]
trip = state["trips"]["54"]
f = fixtures.res(state, 54, 207)
f["endpoints"][0]["local_time"], f["reservation_time"] = "08:40", "2026-12-24T08:40"
before = datetime.datetime(2026, 12, 24, 4, 0, tzinfo=job.UTC)
actions, _ = job.plan_trip(trip, airports, before)
update = next(a for a in actions if a["op"] == "update" and a["kind"] == "airport")
clock = {"now": before}
class SlowClient:
    def call(self, tool, args):
        clock["now"] = datetime.datetime(2026, 12, 24, 4, 45, tzinfo=job.UTC)  # 05:45 CET, buffer 218 started
        return trip
assert job.still_planned(SlowClient(), 54, update, airports, lambda: clock["now"]) is False
clock["now"] = before
class FastClient:
    def call(self, tool, args):
        return trip
assert job.still_planned(FastClient(), 54, update, airports, lambda: clock["now"]) is True
PY
    assert_success
}

@test "trek_airport_buffers: a write is never retried; the next cycle re-plans and makes it" {
    mutate '
strip_buffers(s)
s["write_429_once"] = True
'
    live_run
    assert_failure
    assert_line --partial 'cycle=failed reason="POST /mcp: http_429 on a write; not retried'
    refute_output --partial 'event=retry'
    run check 'assert len(writes(s)) == 1 and sum(r["type"] == "transport_other" for t in s["trips"].values() for r in t["reservations"]) == 0'
    assert_success
    live_run
    assert_success
    assert_line 'cycle=ok dry_run=false trips=2 writes=6 deletes=0'
}

@test "trek_airport_buffers: a reply that trickles bytes cannot outlast the cycle deadline" {
    mutate 's["trickle_tool"] = "list_trips"'
    SECONDS=0
    CYCLE_DEADLINE_SECONDS=1 HTTP_TIMEOUT_SECONDS=0.5 live_run
    assert_failure
    assert_line --regexp '^cycle=failed reason="POST /mcp: (cycle deadline exceeded|TimeoutError after 1 attempt\(s\))"$'
    [ "${SECONDS}" -le 3 ]
}

@test "trek_airport_buffers: a booking without a departure time still marks a connection with its arrival" {
    mutate '
f = flight(390, 302, [("AMS", "2027-01-26", "08:00"), ("FRA", "2027-01-26", "10:00")])
f["endpoints"][0]["local_time"] = None
f["reservation_time"] = "2027-01-26"
s["trips"]["53"]["reservations"] += [f, flight(391, 302, [("FRA", "2027-01-26", "12:00"), ("HAN", "2027-01-27", "06:00")])]
'
    live_run
    assert_success
    assert_line 'action=skip trip=53 flight=390 reason=no_departure_time'
    refute_output --partial 'flight=391'
}

@test "trek_airport_buffers: an unset day id is not planned as a change" {
    mutate '
for r in s["trips"]["54"]["reservations"]:
    if r["id"] == 207:
        r["day_id"] = r["end_day_id"] = None
s["trips"]["54"]["days"] = [d for d in s["trips"]["54"]["days"] if d["date"] != "2026-12-24"]
'
    live_run
    assert_success
    refute_output --partial 'flight=207'
    assert_line 'cycle=ok dry_run=false trips=2 writes=0 deletes=0'
}

@test "trek_airport_buffers: only exactly DRY_RUN=false enables writes" {
    mutate 'strip_buffers(s)'
    for value in FALSE False " false" "false " no 0; do
        DRY_RUN="${value}" run_job
        assert_success
        assert_line 'cycle=ok dry_run=true trips=2 writes=6 deletes=0'
    done
    run check 'assert writes(s) == []'
    assert_success
}

@test "trek_airport_buffers: an overnight arrival without its own date lands the next day" {
    # HAN 23:30 to FRA 07:00, both time-only on the departure day: the
    # arrival is the next morning, so a FRA departure at 10:00 that day is a
    # connection and gets no buffer.
    mutate '
f = flight(392, 302, [("HAN", "2027-01-26", "23:30"), ("FRA", "2027-01-27", "07:00")])
for e in f["endpoints"]:
    e["local_date"] = None
f["reservation_time"], f["reservation_end_time"] = "23:30", "07:00"
f["end_day_id"] = 302
s["trips"]["53"]["reservations"] += [f, flight(393, 303, [("FRA", "2027-01-27", "10:00"), ("AMS", "2027-01-27", "11:30")])]
'
    live_run
    assert_success
    refute_output --partial 'flight=393'
}

@test "trek_airport_buffers: an arrival across the date line is compared as a real instant" {
    # AKL 23:00 (UTC+13) to HNL 09:00 the same calendar day (UTC-10): it lands
    # after it departs. A HNL departure at 12:00 that day is a connection.
    mutate '
s["trips"]["62"] = trip(62, ["2027-01-10", "2027-01-11"], 620, [
    flight(394, 620, [("AKL", "2027-01-10", "23:00"), ("HNL", "2027-01-10", "09:00")]),
    flight(395, 620, [("HNL", "2027-01-10", "12:00"), ("ATL", "2027-01-11", "06:00")]),
])'
    live_run
    assert_success
    assert_line --regexp '^action=create dry_run=false trip=62 flight=394 kind=airport buffer=[0-9]+$'
    refute_output --partial 'flight=395'
}

@test "trek_airport_buffers: an explicit arrival before its departure never marks a connection" {
    mutate '
s["trips"]["53"]["reservations"] += [
    flight(396, 302, [("AMS", "2027-01-26", "12:00"), ("FRA", "2027-01-26", "11:00")]),
    flight(397, 302, [("FRA", "2027-01-26", "13:00"), ("HAN", "2027-01-27", "06:00")]),
]'
    live_run
    assert_success
    assert_line --regexp '^action=create dry_run=false trip=53 flight=397 kind=airport buffer=[0-9]+$'
}

@test "trek_airport_buffers: an airport without a two-letter country is skipped, a lowercase one is used" {
    mutate '
s["airports"]["CPH"] = dict(s["airports"]["CPH"], country="")
s["airports"]["FRA"] = dict(s["airports"]["FRA"], country="de")
s["trips"]["53"]["reservations"].append(flight(398, 302, [("AMS", "2027-01-26", "10:00"), ("FRA", "2027-01-26", "11:30")]))
'
    live_run
    assert_success
    assert_line 'action=skip trip=54 flight=207 reason=unknown_airport'
    assert_line 'action=skip trip=54 flight=208 reason=unknown_airport'
    run check '
air = next(r for r in s["trips"]["53"]["reservations"] if "[auto-buffer:airport:res-398]" in (r["notes"] or ""))
assert air["reservation_time"] == "2027-01-26T08:00" and "2 h before a Schengen flight" in air["notes"], air
'
    assert_success
}

@test "trek_airport_buffers: airport data is fetched again in every cycle" {
    run python3 - "${JOB}" "${FAKE_STATE}" <<'PY'
import importlib.util, json, sys
spec = importlib.util.spec_from_file_location("job", sys.argv[1])
job = importlib.util.module_from_spec(spec)
spec.loader.exec_module(job)
settings = job.load_settings()
settings["dry_run"] = False
job.run_cycle(settings)
state = json.load(open(sys.argv[2]))
state["airports"]["HAN"] = dict(state["airports"]["HAN"], country="NL")  # Data changed after a TREK upgrade.
json.dump(state, open(sys.argv[2], "w"))
job.run_cycle(settings)
state = json.load(open(sys.argv[2]))
air = next(r for r in state["trips"]["53"]["reservations"] if r["id"] == 220)
assert air["reservation_time"] == "2027-01-23T14:00", air
calls = [e for e in state["log"] if e.get("tool") == "get_airport" and e["arguments"]["iata"] == "HAN"]
assert len(calls) == 2, calls
PY
    assert_success
}

@test "trek_airport_buffers: only the owner's non-archived trips are read, whatever their dates" {
    mutate '
s["list_archived"] = True
s["trips"]["70"] = trip(70, ["2027-05-01"], 700, [flight(340, 700, [("AMS", "2027-05-01", "09:00"), ("CPH", "2027-05-01", "10:30")])], archived=1)
s["trips"]["71"] = trip(71, ["2027-05-02"], 710, [flight(341, 710, [("AMS", "2027-05-02", "09:00"), ("CPH", "2027-05-02", "10:30")]),
    buffer(470, 710, "2027-05-02T06:30", "2027-05-02T07:00", "x\n[auto-buffer:travel-ams:res-999]", "Travel to Schiphol")], owner=0)
# A trip whose dates ended last year still holds an upcoming flight.
s["trips"]["72"] = trip(72, ["2025-06-01"], 720, [flight(342, 720, [("AMS", "2027-06-01", "09:00"), ("CPH", "2027-06-01", "10:30")])])
'
    live_run
    assert_success
    refute_output --partial 'trip=70'
    refute_output --partial 'trip=71'
    assert_line --regexp '^action=create dry_run=false trip=72 flight=342 kind=airport buffer=[0-9]+$'
    run check '
summaries = {e["arguments"]["tripId"] for e in s["log"] if e.get("tool") == "get_trip_summary"}
assert summaries == {53, 54, 72}, summaries
'
    assert_success
}

@test "trek_airport_buffers: JSON and SSE replies are both parsed" {
    run python3 - "${JOB}" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("job", sys.argv[1])
job = importlib.util.module_from_spec(spec)
spec.loader.exec_module(job)
reply = job.parse_rpc_reply(b'{"jsonrpc":"2.0","id":3,"result":{"ok":1}}', "application/json", 3)
assert reply["result"] == {"ok": 1}
sse = b': ping\n\nevent: message\ndata: {"jsonrpc":"2.0","method":"x"}\n\ndata: {"jsonrpc":"2.0","id":4,"result":{}}\n\n'
assert job.parse_rpc_reply(sse, "text/event-stream", 4)["result"] == {}
PY
    assert_success
}
