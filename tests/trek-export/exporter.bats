#!/usr/bin/env bats
# Exercises services/trek-export/config/trek_export.py against an in-memory
# fake of the TREK Public API v1 (tests/trek-export/helpers). No network,
# containers or real credentials are used; all trip data is synthetic.

setup() {
    command -v python3 >/dev/null || skip "python3 is not installed"
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
        bash "${REPO_ROOT}/tests/setup_libs.sh"
    fi
    load "${REPO_ROOT}/tests/libs/bats-support/load"
    load "${REPO_ROOT}/tests/libs/bats-assert/load"
    load "${REPO_ROOT}/tests/libs/bats-file/load"

    JOB="${REPO_ROOT}/services/trek-export/config/trek_export.py"
    WORK="$(mktemp -d "${BATS_TMPDIR}/trek-export-test.XXXXXX")"
    export PYTHONDONTWRITEBYTECODE=1
    export FAKE_STATE="${WORK}/fake.json"
    seed_state
    python3 "${REPO_ROOT}/tests/trek-export/helpers/fake_trek_api.py" "${FAKE_STATE}" "${WORK}/port" &
    FAKE_PID=$!
    for _ in $(seq 1 50); do
        [ -s "${WORK}/port" ] && break
        sleep 0.1
    done

    export TREK_URL="http://127.0.0.1:$(cat "${WORK}/port")"
    export TREK_API_KEY="trek_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"
    export EXPORT_DIR="${WORK}/export"
    export STATE_DIR="${WORK}/state"
    export REQUEST_INTERVAL_SECONDS=0
    export MAX_RETRIES=2
    mkdir -p "${EXPORT_DIR}" "${STATE_DIR}"
    unset EXPORT_ALLOW_EMPTY MIN_RUNTIME_SECONDS DEADLINE_SECONDS HTTP_TIMEOUT_SECONDS \
        HTTP_PROXY http_proxy HTTPS_PROXY https_proxy NO_PROXY no_proxy
}

teardown() {
    [ -z "${FAKE_PID:-}" ] || kill "${FAKE_PID}" 2>/dev/null || true
    [ -z "${WORK:-}" ] || rm -rf "${WORK}"
}

# Synthetic trips: a full dated trip, a same-name same-day trip (slug
# collision), an undated idea and an archived trip with a non-ASCII title.
seed_state() {
    python3 - "${FAKE_STATE}" <<'PY'
import json, sys
def trip(i, title, start=None, end=None, **extra):
    base = {"id": i, "title": title, "description": None, "start_date": start, "end_date": end,
            "currency": "EUR", "archived": False, "updated_at": "2026-06-01 10:00:00",
            "days": [], "accommodations": [], "travellers": [{"name": "owner", "owner": True}],
            "unplanned_places": [], "unscheduled_reservations": []}
    base.update(extra)
    return base
place = {"name": "Example Museum", "address": "1 Test Street", "lat": 46.5, "lng": 8.1, "time": "14:00",
         "end_time": None, "duration_minutes": 90, "category": "Museum", "notes": "Bring *tickets*",
         "transport_mode": "walking"}
full = trip(12, "Alps | Loop", "2026-06-14", "2026-06-15", description="Synthetic, test; trip",
            days=[{"date": "2026-06-14", "day_number": 1, "title": "Arrival", "notes": None, "places": [place],
                   "day_notes": [{"text": "Pick up passes", "time": "09:00"}],
                   "reservations": [{"type": "flight", "title": "TEST 123", "location": "AAA",
                                     "time": "2026-06-14T08:00", "end_time": None, "status": "confirmed",
                                     "notes": None}]},
                  {"date": "2026-06-15", "day_number": 2, "title": None, "notes": None, "places": [],
                   "day_notes": [], "reservations": []}],
            accommodations=[{"name": "Hotel Synthetic", "address": None, "lat": 46.55, "lng": 8.15,
                             "start_date": "2026-06-14", "end_date": "2026-06-15", "check_in": "15:00",
                             "check_out": "11:00", "notes": None}],
            unplanned_places=[dict(place, name="Unplanned Cafe", lat=0.00001, lng=-0.00002, time=None,
                                    duration_minutes=None)],
            unscheduled_reservations=[{"type": "restaurant", "title": "Loose booking", "location": None,
                                       "time": None, "end_time": None, "status": "pending", "notes": None},
                                      {"type": "hotel", "title": "Dated stay", "location": None,
                                       "time": "2026-06-20", "end_time": "2026-06-22", "status": "pending", "notes": None}])
state = {
    "key": "trek_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
    "trips": {"12": full, "15": trip(15, "Alps Loop", "2026-06-14", "2026-06-14"),
              "20": trip(20, "Undated idea"),
              "21": trip(21, "Zürich Weekend", "2025-03-01", "2025-03-02", archived=True)},
    "bucket": {"items": [{"name": "Example Island", "lat": 10.0, "lng": 20.0, "country_code": "JP",
                          "notes": "someday", "target_date": "2027-02-01"}]},
    "stats": {"total_trips": 4, "total_countries": 2, "total_cities": 3, "total_places": 2, "total_days": 5,
              "total_distance_km": 120, "last_trip": None, "next_trip": None},
}
json.dump(state, open(sys.argv[1], "w"))
PY
}

# Applies a Python statement to the fake state; `s` is the parsed state.
mutate() {
    python3 - "${FAKE_STATE}" "$1" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
exec(sys.argv[2])
json.dump(s, open(sys.argv[1], "w"))
PY
}

snapshot() {
    (cd "${EXPORT_DIR}" && find . -type f -print0 | sort -z | xargs -0 stat -c '%n %Y %s' && find . -type f -print0 | sort -z | xargs -0 sha256sum)
}

@test "trek_export: writes the organized layout and the completion marker" {
    run python3 "${JOB}"

    assert_success
    assert_line --index 0 "dccd.backup: complete trips=4 changed=17 moved=0 deleted=0"
    for file in index.json index.md bucket-list.json stats.json trips.ics; do
        assert_file_exists "${EXPORT_DIR}/${file}"
    done
    for dir in 2026/2026-06-14_alps-loop 2026/2026-06-14_alps-loop-15 undated/undated-idea 2025/2025-03-01_zurich-weekend; do
        for file in trip.json trip.md trip.gpx; do
            assert_file_exists "${EXPORT_DIR}/trips/${dir}/${file}"
        done
    done
    run jq -r '.trips | map(.path) | join(",")' "${EXPORT_DIR}/index.json"
    assert_output "trips/2025/2025-03-01_zurich-weekend,trips/2026/2026-06-14_alps-loop,trips/2026/2026-06-14_alps-loop-15,trips/undated/undated-idea"
    run jq -r '.trips | keys | join(",")' "${STATE_DIR}/manifest.json"
    assert_output "12,15,20,21"
}

@test "trek_export: trip.json is the full sorted v1 payload and trip.md escapes user text" {
    run python3 "${JOB}"
    assert_success

    dir="${EXPORT_DIR}/trips/2026/2026-06-14_alps-loop"
    run jq -c '[.days[0].places[0].name, .accommodations[0].name, .unscheduled_reservations[0].title]' "${dir}/trip.json"
    assert_output '["Example Museum","Hotel Synthetic","Loose booking"]'
    run head -n 2 "${dir}/trip.json"
    assert_line --index 1 '  "accommodations": ['
    run cat "${dir}/trip.md"
    assert_line --index 0 '# Alps \| Loop'
    assert_output --partial '### Day 1 — 2026-06-14 — Arrival'
    assert_output --partial '1. 14:00 **Example Museum** — Museum · 90 min · walking · 1 Test Street'
    assert_output --partial '    Bring \*tickets\*'
    assert_output --partial '> 09:00 Pick up passes'
    assert_output --partial '- flight **TEST 123** — 2026-06-14T08:00 · AAA · confirmed'
    assert_output --partial '## Unplanned places'
    assert_output --partial '## Unscheduled bookings'
    run grep -c '<wpt ' "${dir}/trip.gpx"
    assert_output "3"
    run grep -F '<wpt lat="0.00001" lon="-0.00002">' "${dir}/trip.gpx"
    assert_success
    run grep -c 'e-0' "${dir}/trip.gpx"
    assert_output "0"
}

@test "trek_export: trips.ics is CRLF iCalendar with floating times and deterministic stamps" {
    run python3 "${JOB}"
    assert_success

    ics="${EXPORT_DIR}/trips.ics"
    run wc -l <"${ics}"
    local lines="${output}"
    run grep -c $'\r$' "${ics}"
    assert_output "${lines}"
    run tr -d '\r' <"${ics}"
    assert_output --partial 'DTSTART;VALUE=DATE:20260614'
    assert_output --partial 'DTEND;VALUE=DATE:20260616'
    assert_output --partial 'DTSTART:20260614T140000'
    assert_output --partial 'DTEND:20260614T153000'
    assert_output --partial 'SUMMARY:flight: TEST 123'
    assert_output --partial 'DESCRIPTION:Synthetic\, test\; trip'
    assert_output --partial 'DTSTAMP:20260601T100000Z'
    # Date-only bookings and stays include their end date; DTEND is exclusive.
    assert_output --partial $'DTSTART;VALUE=DATE:20260620\nDTEND;VALUE=DATE:20260623\nSUMMARY:hotel: Dated stay'
    assert_output --partial $'DTSTART;VALUE=DATE:20260614\nDTEND;VALUE=DATE:20260616\nSUMMARY:Alps | Loop: Hotel Synthetic'
    refute_output --partial 'Loose booking'
    refute_output --partial 'Undated idea'
}

@test "trek_export: an unchanged rerun rewrites nothing and keeps modification times" {
    run python3 "${JOB}"
    assert_success
    before="$(snapshot)"
    sleep 1.1

    run python3 "${JOB}"

    assert_success
    assert_line --index 0 "dccd.backup: complete trips=4 changed=0 moved=0 deleted=0"
    assert_equal "$(snapshot)" "${before}"
}

@test "trek_export: a re-dated trip moves and a deleted trip goes to _deleted" {
    run python3 "${JOB}"
    assert_success
    mutate 's["trips"]["20"]["start_date"] = "2027-01-05"; s["trips"]["20"]["end_date"] = "2027-01-06"; del s["trips"]["21"]'

    run python3 "${JOB}"

    assert_success
    assert_line --index 0 --partial "moved=1 deleted=1"
    assert_dir_exists "${EXPORT_DIR}/trips/2027/2027-01-05_undated-idea"
    assert_dir_not_exists "${EXPORT_DIR}/trips/undated"
    assert_file_exists "${EXPORT_DIR}/_deleted/trips/2025/2025-03-01_zurich-weekend/trip.md"
    assert_dir_not_exists "${EXPORT_DIR}/trips/2025"
}

@test "trek_export: an authentication failure aborts before any write" {
    run python3 "${JOB}"
    assert_success
    before="$(snapshot)"
    mutate 'del s["trips"]["12"]; s["key"] = "trek_rotated"'

    run python3 "${JOB}"

    assert_failure
    assert_output "dccd.backup: failed GET /api/v1/trips: HTTP 401"
    refute_output --partial "${TREK_API_KEY}"
    assert_equal "$(snapshot)" "${before}"
}

@test "trek_export: an empty trip list after a populated export is refused unless allowed" {
    run python3 "${JOB}"
    assert_success
    mutate 's["trips"] = {}'

    run python3 "${JOB}"
    assert_failure
    assert_output --partial "TREK returned no trips but 4 were exported before"
    assert_dir_exists "${EXPORT_DIR}/trips/2026/2026-06-14_alps-loop"

    EXPORT_ALLOW_EMPTY=true run python3 "${JOB}"
    assert_success
    assert_line --index 0 --partial "deleted=4"
}

@test "trek_export: retries 429 and 503 responses and fails after the retry budget" {
    mutate 's["fail"] = {"/api/v1/trips": [429, 503]}'

    run python3 "${JOB}"

    assert_success
    assert_output --partial "retrying GET /api/v1/trips in 0s (HTTP 429)"
    assert_line --partial "dccd.backup: complete trips=4"

    mutate 's["fail"] = {"/api/v1/stats": [503, 503, 503]}'
    run python3 "${JOB}"
    assert_failure
    assert_line "dccd.backup: failed GET /api/v1/stats: HTTP 503 after 3 attempt(s)"
}

@test "trek_export: sends only GET requests with the key in the Authorization header" {
    run python3 "${JOB}"
    assert_success

    run jq -r '.calls[]' "${FAKE_STATE}"
    assert_output "GET /api/v1/trips
GET /api/v1/trips/12?include=days,places,notes,reservations,accommodations,travellers
GET /api/v1/trips/15?include=days,places,notes,reservations,accommodations,travellers
GET /api/v1/trips/20?include=days,places,notes,reservations,accommodations,travellers
GET /api/v1/trips/21?include=days,places,notes,reservations,accommodations,travellers
GET /api/v1/bucket-list
GET /api/v1/stats"
    run grep -rF "${TREK_API_KEY}" "${EXPORT_DIR}" "${STATE_DIR}"
    assert_failure
}

@test "trek_export: rejects a missing or placeholder key without calling the API" {
    TREK_API_KEY=CHANGE_ME run python3 "${JOB}"

    assert_failure
    assert_output "dccd.backup: failed TREK_API_KEY is missing or is not a trek_ API key"
    run jq -r '.calls | length' "${FAKE_STATE}"
    assert_output "0"
}

@test "trek_export: a title ending in -<id> cannot collide with a collision suffix" {
    mutate 's["trips"] = {k: v for k, v in s["trips"].items() if k == "20"}; s["trips"]["30"] = dict(s["trips"]["20"], id=30, title="Undated idea 31"); s["trips"]["31"] = dict(s["trips"]["20"], id=31)'

    run python3 "${JOB}"

    assert_success
    run jq -r '.trips | to_entries | map("\(.key)=\(.value)") | join(",")' "${STATE_DIR}/manifest.json"
    assert_output "20=trips/undated/undated-idea,30=trips/undated/undated-idea-31,31=trips/undated/undated-idea-31-2"
}

@test "trek_export: a null or unrenderable trip payload fails without touching the export" {
    run python3 "${JOB}"
    assert_success
    before="$(snapshot)"
    mutate 'del s["trips"]["21"]; s["detail_override"] = {"15": None}'

    run python3 "${JOB}"
    assert_failure
    assert_output "dccd.backup: failed GET /api/v1/trips/15: unexpected payload shape"
    assert_equal "$(snapshot)" "${before}"

    # Missing or malformed sections are rejected before anything moves.
    for bad in 'bad["days"] = None' 'del bad["travellers"]' 'bad["days"] = [None]' 'bad["days"] = [dict(bad["days"][0] if bad["days"] else {}, places=None)]'; do
        mutate "bad = dict(s['trips']['12']); ${bad}; s['detail_override'] = {'12': bad}"
        run python3 "${JOB}"
        assert_failure
        assert_output "dccd.backup: failed GET /api/v1/trips/12: unexpected payload shape"
        assert_equal "$(snapshot)" "${before}"
    done
    assert_dir_exists "${EXPORT_DIR}/trips/2025/2025-03-01_zurich-weekend"
}

@test "trek_export: the run deadline also stops a run whose requests keep succeeding" {
    REQUEST_INTERVAL_SECONDS=0.4 DEADLINE_SECONDS=1 run python3 "${JOB}"

    assert_failure
    assert_output --regexp '^dccd\.backup: failed GET /api/v1/[a-z0-9/?=,-]+: run deadline exceeded$'
    assert_dir_not_exists "${EXPORT_DIR}/trips"
}

@test "trek_export: the export tree, not the manifest, decides what was exported" {
    run python3 "${JOB}"
    assert_success
    rm "${STATE_DIR}/manifest.json"
    mutate 's["trips"]["22"] = dict(s["trips"]["21"], id=22, description="A new trip"); del s["trips"]["21"]'

    run python3 "${JOB}"

    assert_success
    assert_line --index 0 --partial "deleted=1"
    run jq -r .id "${EXPORT_DIR}/_deleted/trips/2025/2025-03-01_zurich-weekend/trip.json"
    assert_output 21
    run jq -r .id "${EXPORT_DIR}/trips/2025/2025-03-01_zurich-weekend/trip.json"
    assert_output 22
}

@test "trek_export: a run interrupted mid-move is recovered from the staging area" {
    run python3 "${JOB}"
    assert_success
    mkdir -p "${EXPORT_DIR}/.moving"
    mv "${EXPORT_DIR}/trips/undated/undated-idea" "${EXPORT_DIR}/.moving/20"
    mv "${EXPORT_DIR}/trips/2026/2026-06-14_alps-loop" "${EXPORT_DIR}/.moving/12"
    mutate 'del s["trips"]["20"]'

    run python3 "${JOB}"

    assert_success
    assert_line --index 0 --partial "moved=1 deleted=1"
    assert_file_exists "${EXPORT_DIR}/trips/2026/2026-06-14_alps-loop/trip.md"
    assert_file_exists "${EXPORT_DIR}/_deleted/trips/interrupted/20/trip.md"
    assert_dir_not_exists "${EXPORT_DIR}/.moving"
}

@test "trek_export: a gateway 404 before the router is loaded is retried" {
    mutate 's["fail"] = {"/api/v1/trips": [404], "/api/v1/trips/12": [404]}'

    run python3 "${JOB}"

    assert_success
    assert_output --partial "retrying GET /api/v1/trips in 2s (HTTP 404 from the gateway (route not ready))"
    assert_output --partial "retrying GET /api/v1/trips/12?include=days,places,notes,reservations,accommodations,travellers in 2s"
    assert_line --partial "dccd.backup: complete trips=4"
}

@test "trek_export: a response that trickles bytes cannot outlast the deadline" {
    mutate 's["trickle"] = {"/api/v1/stats": 0.3}'

    SECONDS=0
    DEADLINE_SECONDS=2 run python3 "${JOB}"

    assert_failure
    assert_output --regexp '^dccd\.backup: failed GET /api/v1/stats: (run deadline exceeded|TimeoutError: .*)$'
    [ "${SECONDS}" -le 6 ]
    assert_dir_not_exists "${EXPORT_DIR}/trips"
}

@test "trek_export: a key missing an itinerary scope fails before any write" {
    run python3 "${JOB}"
    assert_success
    before="$(snapshot)"
    mutate 's["scopes"] = ["trips", "days", "places", "notes", "reservations", "accommodations", "bucket-list", "stats"]'

    run python3 "${JOB}"

    assert_failure
    assert_output --regexp '^dccd\.backup: failed GET /api/v1/trips/12\?include=[a-z,]+: HTTP 403$'
    assert_equal "$(snapshot)" "${before}"
}

@test "trek_export: a malformed bucket list or stats payload fails without touching the export" {
    run python3 "${JOB}"
    assert_success
    before="$(snapshot)"

    for bad in 's["bucket"] = {"items": None}' 's["bucket"] = {}' 's["stats"] = {}' 's["stats"]["total_trips"] = None' 'del s["stats"]["next_trip"]'; do
        seed_state
        mutate "${bad}"
        run python3 "${JOB}"
        assert_failure
        assert_output --regexp '^dccd\.backup: failed GET /api/v1/(bucket-list|stats): unexpected payload shape$'
        assert_equal "$(snapshot)" "${before}"
    done
}