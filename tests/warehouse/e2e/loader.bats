#!/usr/bin/env bats
# End-to-end test of the warehouse loader against a disposable copy of the
# stack: real PostgreSQL, the real warehouse-load service and the synthetic
# TripIt fixture (ported, unchanged, from the owner's earlier TripIt-to-TREK
# importer, which this loader replaces). The Untappd tests use three
# synthetic fixtures of the same five check-ins: the legacy Insiders export,
# a newer ISO-8601 Insiders export, and the fallback exporter's shape. The
# certifications tests use a synthetic data.json in the certification-records
# shape, with marked evidence paths that must never land. Needs a
# Compose provider with a Docker-compatible engine. Tests run in order and
# share one database.
#
# Optional: WAREHOUSE_TRIPIT_EXPORT=<path to a real TripIt export.json> with
# WAREHOUSE_TRIPIT_TRIPS and WAREHOUSE_TRIPIT_ITEMS (the expected counts) runs
# the acceptance check locally. WAREHOUSE_UNTAPPD_EXPORT with
# WAREHOUSE_UNTAPPD_CHECKINS does the same for Untappd, and
# WAREHOUSE_CERTIFICATIONS_DATA with WAREHOUSE_CERTIFICATIONS_COUNT for a
# certification-records data.json. All print counts only; never commit or copy
# an export into the repository.

setup_file() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../../.." && pwd)"
    if command -v docker-cli-plugin-docker-compose >/dev/null 2>&1 &&
        docker-cli-plugin-docker-compose version >/dev/null 2>&1; then
        COMPOSE_CLI=(docker-cli-plugin-docker-compose)
    elif command -v docker-compose >/dev/null 2>&1; then
        COMPOSE_CLI=(docker-compose)
    elif command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
        COMPOSE_CLI=(docker compose)
    else
        printf 'Required Compose provider missing\n' >&2
        return 1
    fi
    command -v jq >/dev/null

    LOADER_PASSWORD="e2e-loader-$$"
    STACK="${BATS_FILE_TMPDIR}/stack"
    APP="${STACK}/services/warehouse"
    INBOX="${STACK}/inbox"
    FIXTURE="${REPO_ROOT}/tests/warehouse/fixtures/tripit-synthetic-export.json"
    mkdir -p "${APP}" "${STACK}/services/shared/env" "${INBOX}/tripit"
    cp -R "${REPO_ROOT}/services/warehouse/compose.yaml" "${REPO_ROOT}/services/warehouse/config" "${APP}/"
    cp "${REPO_ROOT}/services/shared/env/tz.env" "${STACK}/services/shared/env/"
    chmod -R a+rX "${APP}/config" "${INBOX}"

    {
        printf 'POSTGRES_ADMIN_PASSWORD=%s\n' "e2e-admin-$$"
        printf 'WAREHOUSE_DB_PASSWORD=%s\n' "e2e-owner-$$"
        printf 'DW_EXPORTER_PASSWORD=%s\n' "e2e-exporter-$$"
        printf 'DW_LOADER_PASSWORD=%s\n' "${LOADER_PASSWORD}"
        printf 'DB_ENC_PASSPHRASE=%s\n' "e2e-backup-$$"
    } >"${APP}/.env"

    cat >"${APP}/compose.e2e.yaml" <<EOF
---
services:
  warehouse-load:
    volumes: !override
      - ./config/loader:/loader:ro
      - type: bind
        source: ${INBOX}
        target: /inbox
        read_only: true
networks:
  warehouse-backend: !override
    name: warehouse-e2e-$$
    internal: true
EOF

    PROJECT="warehouse-e2e-$$"
    export REPO_ROOT STACK APP INBOX FIXTURE PROJECT LOADER_PASSWORD
    export COMPOSE_CLI_STR="${COMPOSE_CLI[*]}"

    compose up -d --wait warehouse-db
}

teardown_file() {
    # ./data/postgres belongs to the image's postgres identity; remove it
    # from a container so the test directory can be cleaned up.
    compose run --rm --no-deps warehouse-init sh -c 'rm -rf /data/postgres' >/dev/null 2>&1 || true
    compose run --rm --no-deps -v "${APP}/backups:/backups" warehouse-init \
        sh -c 'rm -rf /backups/db-backup' >/dev/null 2>&1 || true
    compose down --volumes --remove-orphans >/dev/null 2>&1 || true
}

compose() {
    # shellcheck disable=SC2086 # COMPOSE_CLI_STR is one or two words.
    ${COMPOSE_CLI_STR} --project-name "${PROJECT}" --project-directory "${APP}" \
        -f "${APP}/compose.yaml" -f "${APP}/compose.e2e.yaml" "$@"
}

# Query as the local superuser inside the database container.
sql() {
    compose exec -T warehouse-db psql -X -U postgres -d warehouse -v ON_ERROR_STOP=1 -tA -c "$1"
}

# Query as a role without a login, through the local superuser.
sql_role() {
    compose exec -T warehouse-db psql -X -q -U postgres -d warehouse -v ON_ERROR_STOP=1 -tA \
        -c "SET ROLE $1" -c "$2"
}

# Query over TCP as another role.
sql_as() {
    compose exec -T -e PGPASSWORD="$2" warehouse-db \
        psql -X -h 127.0.0.1 -U "$1" -d warehouse -v ON_ERROR_STOP=1 -tA -c "$3"
}

run_loader() {
    run compose run --rm "$@" warehouse-load
}

# Container engine CLI for inspect (Docker in CI, Podman locally).
engine() {
    if command -v docker >/dev/null 2>&1; then docker "$@"; else podman "$@"; fi
}

# Counts the landing state that readers and the import log see.
landing_state() {
    sql "SELECT (SELECT count(*) FROM meta.raw_file) || '/' || (SELECT count(*) FROM meta.raw_record)
        || '/' || (SELECT count(*) FROM meta.import_runs WHERE status = 'loaded')
        || '/' || (SELECT count(*) FROM tripit.item) || '/' || (SELECT string_agg(name, ',' ORDER BY trip_uuid) FROM tripit.trip)"
}

# Writes an export into the inbox with a fixed modification time.
put_export() {
    local name=$1 mtime=$2
    cat >"${INBOX}/tripit/${name}"
    chmod 0644 "${INBOX}/tripit/${name}"
    touch -d "${mtime}" "${INBOX}/tripit/${name}"
}

# Fails when the pattern appears; a bare `! grep` would not fail a test.
absent() {
    if grep -q -- "$1" <<<"$2"; then
        printf 'unexpected match: %s\n' "$1"
        return 1
    fi
}

completions() {
    grep -c '^dccd\.backup: complete$' <<<"${output}" || true
}

UNTAPPD_FIXTURES="${BATS_TEST_DIRNAME}/../fixtures"
# Fingerprint of the typed check-in columns, without the version timestamps.
UNTAPPD_TYPED="SELECT md5(string_agg(row(c.checkin_id, c.checked_in_at, c.checkin_date, c.beer_key,
    c.beer_name, c.beer_style, c.beer_abv, c.beer_ibu, c.brewery_key, c.brewery_country, c.venue_key,
    c.venue_lat, c.venue_lng, c.rating_score, c.serving_type, c.flavor_profiles, c.tagged_friend_count,
    c.total_toasts, c.total_comments, c.global_weighted_rating_score, c.has_comment, c.has_photo,
    c.is_deleted)::text, '|' ORDER BY c.checkin_id)) FROM untappd.checkin AS c"

# Writes an Untappd export into the inbox with a fixed modification time.
put_untappd() {
    local name=$1 mtime=$2
    cat >"${INBOX}/untappd/${name}"
    chmod 0644 "${INBOX}/untappd/${name}"
    touch -d "${mtime}" "${INBOX}/untappd/${name}"
}

@test "the first run lands the synthetic export and plans it like the earlier importer" {
    # Newer TripIt exports add the account profile to every trip; it must never land.
    jq '.trips |= map(. + {additionalData: {icalUrl: "https://example.invalid/ical/PROFILE-MARKER",
        birthDate: "1900-01-01", emails: ["profile-marker@example.invalid"]}})' "${FIXTURE}" |
        put_export export-1.json '2026-01-01 12:00:00'
    run_loader
    echo "${output}"
    [ "${status}" -eq 0 ]
    [ "$(completions)" -eq 1 ]
    absent '^dccd\.backup: failed' "${output}"
    grep -q 'applied migration 0001_meta' <<<"${output}"
    grep -q 'tripit: file [0-9a-f]\{12\} loaded run=1 records=3 new=3 changed=0 unchanged=0 deleted=0' <<<"${output}"
    grep -q 'tripit: trips=2 skipped=1 deleted=0 items=15' <<<"${output}"

    [ "$(sql "SELECT string_agg(category || '=' || n, ' ' ORDER BY category)
        FROM (SELECT category, count(*) AS n FROM tripit.item GROUP BY 1) AS c")" = \
        "bookings=2 flights=6 notes=1 stays=4 trains=1 transport=1" ]
    # Connecting flights become one journey; the return is separate.
    [ "$(sql "SELECT title || '|' || leg_count FROM tripit.item
        WHERE item_key = 'f1000000-0000-4000-8000-000000000001'")" = "XA100, XA200 AMS → FRA → SIN|2" ]
    [ "$(sql "SELECT count(*) FROM tripit.item WHERE item_key LIKE 'f2%'")" = "0" ]
    [ "$(sql "SELECT planned_start_date || ' ' || planned_end_date || ' ' || purpose FROM tripit.trip
        WHERE trip_uuid LIKE 'aaaaaaaa%'")" = "2025-03-01 2025-03-10 leisure" ]
    [ "$(sql "SELECT skip_reason FROM tripit.trip WHERE trip_uuid LIKE 'cccccccc%'")" = \
        "all reservations belong to other travellers" ]
    [ "$(sql "SELECT count(*) FROM mart.trip_days")" = "13" ]
    [ "$(sql "SELECT count(*) FROM tripit.flight_segment")" = "7" ]
    [ "$(sql "SELECT count(*) FROM tripit.traveler_private")" = "2" ]
    [ "$(sql "SELECT count(*) FROM meta.raw_record
        WHERE record ? 'additionalData' OR record::text ILIKE '%profile-marker%'")" = "0" ]
    absent 'PROFILE-MARKER' "${output}"
}

@test "rerunning the same file changes nothing" {
    run_loader
    [ "${status}" -eq 0 ]
    [ "$(completions)" -eq 1 ]
    grep -q 'tripit: file [0-9a-f]\{12\} skipped' <<<"${output}"
    [ "$(sql "SELECT count(*) FROM meta.raw_record")" = "3" ]
    [ "$(sql "SELECT count(*) FROM meta.import_runs WHERE status = 'loaded'")" = "1" ]
}

@test "a newer export adds versions, keeps history and flags removed trips" {
    jq '.trips |= map(select(.uuid | startswith("cccccccc") | not)
        | if (.uuid | startswith("bbbbbbbb")) then .name = "Renamed Business Trip" else . end)' \
        "${FIXTURE}" | put_export export-2.json '2026-02-01 12:00:00'
    run_loader
    echo "${output}"
    [ "${status}" -eq 0 ]
    grep -q 'records=2 new=0 changed=1 unchanged=1 deleted=1' <<<"${output}"
    grep -q 'tripit: trips=2 skipped=1 deleted=1 items=15' <<<"${output}"
    [ "$(sql "SELECT count(*) FROM meta.raw_record")" = "4" ]
    [ "$(sql "SELECT count(*) FROM meta.raw_record WHERE source_key LIKE 'bbbbbbbb%'")" = "2" ]
    [ "$(sql "SELECT name FROM tripit.trip WHERE trip_uuid LIKE 'bbbbbbbb%'")" = "Renamed Business Trip" ]
    [ "$(sql "SELECT is_deleted FROM tripit.trip WHERE trip_uuid LIKE 'cccccccc%'")" = "t" ]
}

@test "an older export copied in later does not override the newest snapshot" {
    jq '.trips |= map(if (.uuid | startswith("aaaaaaaa")) then .name = "Stale Name" else . end)' \
        "${FIXTURE}" | put_export export-0.json '2025-06-01 12:00:00'
    run_loader
    [ "${status}" -eq 0 ]
    [ "$(sql "SELECT name FROM tripit.trip WHERE trip_uuid LIKE 'aaaaaaaa%'")" = "Synthetic Leisure Trip" ]
    [ "$(sql "SELECT is_deleted FROM tripit.trip WHERE trip_uuid LIKE 'cccccccc%'")" = "t" ]
    [ "$(sql "SELECT count(*) FROM meta.raw_record")" = "5" ]
}

@test "an older full snapshot never flags a key from a newer incremental file deleted" {
    conf="${APP}/config/loader/sources/tripit/source.conf"
    cp "${conf}" "${BATS_TEST_TMPDIR}/source.conf"
    sed -i 's/^SNAPSHOT=.*/SNAPSHOT=incremental/' "${conf}"
    printf '{"trips": [{"uuid": "dddddddd-0000-4000-8000-000000000004", "name": "Incremental Trip",
        "startDate": "2025-09-01", "endDate": "2025-09-02"}]}' | put_export incremental.json '2026-10-01 12:00:00'
    run_loader
    cp "${BATS_TEST_TMPDIR}/source.conf" "${conf}"
    echo "${output}"
    [ "${status}" -eq 0 ]
    [ "$(sql "SELECT is_deleted FROM tripit.trip WHERE trip_uuid LIKE 'dddddddd%'")" = "f" ]
    # A key the newest full snapshot omits stays flagged.
    [ "$(sql "SELECT is_deleted FROM tripit.trip WHERE trip_uuid LIKE 'cccccccc%'")" = "t" ]
}
@test "a bad file fails the run without writes and without logging its content" {
    printf '{"trips": [{"uuid": "LEAK-MARKER-0001", "name": "LEAK-MARKER-0002"' |
        put_export broken.json '2026-03-01 12:00:00'
    before="$(sql "SELECT count(*) FROM meta.raw_record")"
    run_loader
    echo "${output}"
    [ "${status}" -ne 0 ]
    [ "$(completions)" -eq 0 ]
    grep -q '^dccd\.backup: failed$' <<<"${output}"
    grep -q 'failed while parsing the file as UTF-8 JSON' <<<"${output}"
    absent 'LEAK-MARKER' "${output}"
    absent 'LEAK-MARKER' "$(compose logs warehouse-db 2>&1)"
    [ "$(sql "SELECT count(*) FROM meta.raw_record")" = "${before}" ]
    [ "$(sql "SELECT count(*) FROM meta.import_runs WHERE status = 'failed'")" = "1" ]

    printf '{"trips": []}' | put_export broken.json '2026-03-01 12:00:00'
    run_loader
    [ "${status}" -ne 0 ]
    grep -q 'no records at' <<<"${output}"
    rm -f "${INBOX}/tripit/broken.json"
}

@test "a file that fails validation never becomes current" {
    # A lodging without a uuid yields an item without a key.
    jq '.trips |= map(if (.uuid | startswith("aaaaaaaa")) then .lodging |= del(.uuid) else . end)' \
        "${FIXTURE}" | put_export invalid.json '2026-03-01 12:00:00'
    before="$(landing_state)"
    run_loader
    echo "${output}"
    [ "${status}" -ne 0 ]
    grep -q 'assertion failed: tripit.item has items without a key or title' <<<"${output}"
    [ "$(landing_state)" = "${before}" ]
    [ "$(sql "SELECT count(*) FROM meta.raw_file WHERE file_name = 'invalid.json'")" = "0" ]
    rm -f "${INBOX}/tripit/invalid.json"
}

@test "oversized files are refused by the loader and by the database" {
    jq '.trips[0].name = "Oversized"' "${FIXTURE}" | put_export big.json '2026-03-01 12:00:00'
    before="$(landing_state)"
    run_loader -e MAX_FILE_BYTES=1000
    [ "${status}" -ne 0 ]
    grep -q 'inbox file [0-9]* is larger than 1000 bytes' <<<"${output}"
    [ "$(landing_state)" = "${before}" ]
    rm -f "${INBOX}/tripit/big.json"
    # The server-side ceiling holds even if the loader's check is bypassed.
    run sql "SET ROLE dw_loader; SELECT * FROM meta.load_file('tripit', repeat('0', 64), 'x',
        now(), '1', repeat('A', 44739300))"
    [ "${status}" -ne 0 ]
    grep -q 'file is larger than 33554432 bytes' <<<"${output}"
    # The decoded size is checked too: base64 of one byte over the limit
    # passes the encoded-length guard.
    run sql "SET ROLE dw_loader; SELECT * FROM meta.load_file('tripit', repeat('0', 64), 'x', now(), '1',
        translate(encode(convert_to(repeat('a', 33554433), 'UTF8'), 'base64'), E'\n', ''))"
    [ "${status}" -ne 0 ]
    grep -q 'file is larger than 33554432 bytes' <<<"${output}"
}

@test "symlinks, temporary names and files still being copied are not loaded" {
    printf '{}' >"${STACK}/outside.json"
    ln -s ../../outside.json "${INBOX}/tripit/link.json"
    before="$(landing_state)"
    run_loader
    [ "${status}" -ne 0 ]
    grep -q 'is a symbolic link or not a regular file' <<<"${output}"
    rm -f "${INBOX}/tripit/link.json"

    jq '.trips[0].name = "Partial"' "${FIXTURE}" | put_export export.json.partial '2026-03-01 12:00:00'
    jq '.trips[0].name = "Fresh"' "${FIXTURE}" >"${INBOX}/tripit/fresh.json"
    chmod 0644 "${INBOX}/tripit/fresh.json"
    run_loader
    echo "${output}"
    [ "${status}" -eq 0 ]
    grep -q 'deferred to the next run' <<<"${output}"
    [ "$(landing_state)" = "${before}" ]
    rm -f "${INBOX}/tripit/export.json.partial" "${INBOX}/tripit/fresh.json"
}

@test "an unreadable file fails without its name reaching any log" {
    jq '.trips[0].name = "Unreadable"' "${FIXTURE}" | put_export SENSITIVE-NAME-MARKER.json '2026-03-01 12:00:00'
    chmod 0000 "${INBOX}/tripit/SENSITIVE-NAME-MARKER.json"
    run_loader
    echo "${output}"
    [ "${status}" -ne 0 ]
    grep -q 'inbox file [0-9]* is unreadable' <<<"${output}"
    absent 'SENSITIVE-NAME-MARKER' "${output}"
    absent 'SENSITIVE-NAME-MARKER' "$(compose logs warehouse-db 2>&1)"
    rm -f "${INBOX}/tripit/SENSITIVE-NAME-MARKER.json"
}

@test "two loaders started together run one after the other" {
    # An old modification time keeps this file from changing the current snapshot.
    jq '.trips[0].name = "Concurrent"' "${FIXTURE}" | put_export concurrent.json '2025-01-01 12:00:00'
    compose run --rm warehouse-load >"${BATS_TEST_TMPDIR}/a.log" 2>&1 &
    first=$!
    compose run --rm warehouse-load >"${BATS_TEST_TMPDIR}/b.log" 2>&1 &
    second=$!
    wait "${first}"
    wait "${second}"
    cat "${BATS_TEST_TMPDIR}/a.log" "${BATS_TEST_TMPDIR}/b.log"
    [ "$(cat "${BATS_TEST_TMPDIR}/a.log" "${BATS_TEST_TMPDIR}/b.log" | grep -c '^dccd\.backup: complete$')" -eq 2 ]
    [ "$(cat "${BATS_TEST_TMPDIR}/a.log" "${BATS_TEST_TMPDIR}/b.log" | grep -c 'loaded run=')" -eq 1 ]
    [ "$(sql "SELECT count(*) FROM meta.raw_file WHERE file_name = 'concurrent.json'")" = "1" ]
}
@test "a loader that cannot get the lock fails within its timeout" {
    compose exec -T warehouse-db psql -X -U postgres -d warehouse -tAc \
        "SELECT pg_advisory_lock(727500101), pg_sleep(25)" >/dev/null &
    holder=$!
    sleep 3
    started=$(date +%s)
    run_loader -e LOCK_TIMEOUT_SECONDS=5
    elapsed=$(($(date +%s) - started))
    echo "${output}"
    [ "${status}" -ne 0 ]
    grep -q '^dccd\.backup: failed$' <<<"${output}"
    grep -q 'another warehouse-load run still holds the lock' <<<"${output}"
    [ "${elapsed}" -lt 20 ]
    wait "${holder}"
}
@test "a loader that cannot reach the database fails instead of hanging" {
    started=$(date +%s)
    # shellcheck disable=SC2086 # COMPOSE_CLI_STR is one or two words.
    run timeout 120 ${COMPOSE_CLI_STR} --project-name "${PROJECT}" --project-directory "${APP}" \
        -f "${APP}/compose.yaml" -f "${APP}/compose.e2e.yaml" run --rm -e PGHOST=warehouse-db-missing warehouse-load
    elapsed=$(($(date +%s) - started))
    echo "${output}"
    [ "${status}" -ne 0 ]
    [ "${status}" -ne 124 ]
    grep -q '^dccd\.backup: failed$' <<<"${output}"
    [ "${elapsed}" -lt 90 ]
}
@test "a DROP_KEYS change that conflicts with stored history fails before it takes effect" {
    conf="${APP}/config/loader/sources/tripit/source.conf"
    cp "${conf}" "${BATS_TEST_TMPDIR}/source.conf"
    jq '.trips[0] += {extraKey: "x"}' "${FIXTURE}" | put_export extra.json '2026-04-01 12:00:00'
    run_loader
    [ "${status}" -eq 0 ]
    before="$(sql "SELECT drop_keys::text || config_sha256 FROM meta.sources WHERE source = 'tripit'")"
    sed -i 's/^DROP_KEYS=.*/DROP_KEYS=additionalData,extraKey/' "${conf}"
    run_loader
    cp "${BATS_TEST_TMPDIR}/source.conf" "${conf}"
    echo "${output}"
    [ "${status}" -ne 0 ]
    grep -q 'tripit: DROP_KEYS lists keys stored in 1 landed records' <<<"${output}"
    [ "$(sql "SELECT drop_keys::text || config_sha256 FROM meta.sources WHERE source = 'tripit'")" = "${before}" ]
}

@test "a loader that loses its lock session stops before changing the database" {
    # A session named pg_dump makes the loader wait after it takes its lock.
    compose exec -T -e PGAPPNAME=pg_dump warehouse-db \
        psql -X -U postgres -d warehouse -tAc "SELECT pg_sleep(20)" >/dev/null &
    dump=$!
    sleep 2
    compose run --rm warehouse-load >"${BATS_TEST_TMPDIR}/load.log" 2>&1 &
    loader=$!
    for _ in $(seq 1 60); do
        grep -q 'waiting for a running database dump' "${BATS_TEST_TMPDIR}/load.log" && break
        sleep 1
    done
    sql "SELECT count(pg_terminate_backend(pid)) FROM pg_stat_activity
        WHERE application_name LIKE 'warehouse-load-lock-%'"
    rc=0
    wait "${loader}" || rc=$?
    wait "${dump}" || true
    cat "${BATS_TEST_TMPDIR}/load.log"
    [ "${rc}" -ne 0 ]
    grep -q 'lost the loader lock session' "${BATS_TEST_TMPDIR}/load.log"
    grep -q '^dccd\.backup: failed$' "${BATS_TEST_TMPDIR}/load.log"
}

@test "a backup started on its own reports a failed lock probe as such" {
    run compose run --rm --no-deps -e DB01_PASS=wrong -e LOADER_LOCK_WAIT_SECONDS=3 warehouse-db-backup
    echo "${output}"
    [ "${status}" -ne 0 ]
    grep -q 'could not query warehouse-db for the loader lock' <<<"${output}"
    absent 'still holds its lock' "${output}"
}
@test "readers see typed views only and cannot write" {
    # The route layer, not the loader, owns these logins and their limits.
    sql "ALTER ROLE dw_mcp LOGIN CONNECTION LIMIT 5 PASSWORD 'e2e-mcp';
        ALTER ROLE dw_mcp SET default_transaction_read_only = on;
        ALTER ROLE dw_mcp SET statement_timeout = '30s';
        ALTER ROLE dw_bi LOGIN PASSWORD 'e2e-bi';
        ALTER ROLE dw_bi SET default_transaction_read_only = on"
    [ "$(sql_as dw_mcp e2e-mcp "SELECT count(*) FROM tripit.item")" = "15" ]
    [ "$(sql_as dw_mcp e2e-mcp "SELECT count(*) > 0 FROM mart.trip_days")" = "t" ]
    [ "$(sql_as dw_mcp e2e-mcp "SHOW statement_timeout")" = "30s" ]
    run sql_as dw_mcp e2e-mcp "SELECT count(*) FROM tripit.traveler_private"
    [ "${status}" -ne 0 ]
    grep -q 'permission denied' <<<"${output}"
    run sql_as dw_mcp e2e-mcp "SELECT count(*) FROM meta.raw_record"
    [ "${status}" -ne 0 ]
    run sql_as dw_mcp e2e-mcp "CREATE TABLE tripit.x (id int)"
    [ "${status}" -ne 0 ]
    grep -q 'read-only transaction' <<<"${output}"
    [ "$(sql_as dw_bi e2e-bi "SELECT count(*) > 0 FROM mart.trip_days")" = "t" ]
    run sql_as dw_bi e2e-bi "SELECT count(*) FROM tripit.trip"
    [ "${status}" -ne 0 ]
    run sql_as dw_loader "${LOADER_PASSWORD}" "DELETE FROM meta.raw_record"
    [ "${status}" -ne 0 ]
    grep -q 'permission denied' <<<"${output}"
}

@test "a loader run leaves another layer's dw_mcp login, password and limits alone" {
    state="SELECT a.rolcanlogin || '|' || md5(a.rolpassword) || '|' || a.rolconnlimit || '|'
        || array_to_string(s.setconfig, ',')
        FROM pg_authid AS a
        LEFT JOIN pg_db_role_setting AS s ON s.setrole = a.oid AND s.setdatabase = 0
        WHERE a.rolname = 'dw_mcp'"
    before="$(sql "${state}")"
    [[ "${before}" == true\|* ]]
    run_loader
    [ "${status}" -eq 0 ]
    [ "$(sql "${state}")" = "${before}" ]
    [ "$(sql_as dw_mcp e2e-mcp "SELECT count(*) FROM tripit.item")" = "15" ]
}
@test "readers keep access to the typed views while a loader run rebuilds them" {
    printf 'SELECT count(*) FROM tripit.item \\watch i=0.02 c=400\n' |
        compose exec -T -e PGPASSWORD=e2e-mcp warehouse-db \
            psql -X -h 127.0.0.1 -U dw_mcp -d warehouse -v ON_ERROR_STOP=1 -tA \
            >"${BATS_TEST_TMPDIR}/reader.log" 2>&1 &
    reader=$!
    sleep 1
    run_loader
    rc=0
    wait "${reader}" || rc=$?
    echo "${output}"
    tail -5 "${BATS_TEST_TMPDIR}/reader.log"
    [ "${status}" -eq 0 ]
    [ "${rc}" -eq 0 ]
    absent 'ERROR' "$(cat "${BATS_TEST_TMPDIR}/reader.log")"
    [ "$(grep -cx '15' "${BATS_TEST_TMPDIR}/reader.log")" -ge 100 ]
}
@test "a reader transaction left open makes the rebuild fail instead of hanging" {
    compose exec -T warehouse-db psql -X -U postgres -d warehouse -tA \
        -c "BEGIN" -c "SELECT count(*) FROM tripit.item" -c "SELECT pg_sleep(15)" -c "COMMIT" >/dev/null &
    holder=$!
    sleep 2
    started=$(date +%s)
    run_loader -e REBUILD_LOCK_TIMEOUT_SECONDS=2
    elapsed=$(($(date +%s) - started))
    wait "${holder}"
    echo "${output}"
    [ "${status}" -ne 0 ]
    grep -q 'the view rebuild failed' <<<"${output}"
    grep -q '^dccd\.backup: failed$' <<<"${output}"
    [ "${elapsed}" -lt 12 ]
    [ "$(sql "SELECT count(*) FROM tripit.item")" = "15" ]
}
@test "the next run restores roles and CONNECT lost in a single-database restore" {
    sql "REVOKE CONNECT, TEMPORARY ON DATABASE warehouse FROM dw_loader, dw_mcp, dw_bi"
    sql "DROP OWNED BY dw_loader, dw_mcp, dw_bi, dw_read_typed, dw_read_mart, dw_read_private"
    sql "DROP ROLE dw_loader, dw_mcp, dw_bi, dw_read_typed, dw_read_mart, dw_read_private"
    run_loader
    echo "${output}"
    [ "${status}" -eq 0 ]
    [ "$(completions)" -eq 1 ]
    [ "$(sql "SELECT has_database_privilege('dw_mcp', 'warehouse', 'CONNECT')
        AND has_database_privilege('dw_bi', 'warehouse', 'CONNECT')
        AND has_table_privilege('dw_mcp', 'tripit.trip', 'SELECT')
        AND NOT has_table_privilege('dw_mcp', 'tripit.trip_private', 'SELECT')")" = "t" ]
    [ "$(sql "SELECT rolcanlogin FROM pg_roles WHERE rolname = 'dw_mcp'")" = "f" ]
}

@test "an unlistable inbox folder fails instead of looking empty" {
    chmod 0311 "${INBOX}/tripit"
    run_loader
    chmod 0755 "${INBOX}/tripit"
    echo "${output}"
    [ "${status}" -ne 0 ]
    grep -q 'tripit: the inbox folder is not readable' <<<"${output}"
}

@test "a reservation moved from a deleted trip to another trip stays valid" {
    # Trip A disappears and its hotel now belongs to trip B, with the same uuid.
    jq '(.trips[0].lodging) as $stay | .trips = [.trips[1] | .lodging += [$stay]]' \
        "${FIXTURE}" | put_export moved.json '2026-11-01 12:00:00'
    run_loader
    echo "${output}"
    [ "${status}" -eq 0 ]
    [ "$(sql "SELECT string_agg(left(trip_uuid, 8) || ':' || is_deleted, ' ' ORDER BY is_deleted)
        FROM tripit.item WHERE item_key = '10000000-0000-4000-8000-000000000001'")" = "bbbbbbbb:false aaaaaaaa:true" ]
}
@test "an Untappd export lands check-ins, beers, breweries, venues and marts" {
    mkdir -p "${INBOX}/untappd"
    chmod 0755 "${INBOX}/untappd"
    put_untappd legacy.json '2026-01-01 12:00:00' <"${UNTAPPD_FIXTURES}/untappd-legacy-export.json"
    run_loader
    echo "${output}"
    [ "${status}" -eq 0 ]
    [ "$(completions)" -eq 1 ]
    grep -q 'untappd: file [0-9a-f]\{12\} loaded run=[0-9]* records=5 new=5 changed=0 unchanged=0 deleted=0' <<<"${output}"
    grep -q 'untappd: checkins=5 deleted=0 beers=4 breweries=2 venues=2' <<<"${output}"

    [ "$(sql "SELECT (checked_in_at AT TIME ZONE 'UTC') || '|' || checkin_date || '|' || beer_abv || '|'
        || rating_score || '|' || array_to_string(flavor_profiles, ',') || '|' || tagged_friend_count
        || '|' || has_comment || '|' || has_photo FROM untappd.checkin WHERE checkin_id = 1000001")" = \
        "2025-01-15 19:30:00|2025-01-15|6.5|4.25|hoppy,citrus|2|true|true" ]
    # An empty rating and Untappd's 0 both mean not rated.
    [ "$(sql "SELECT string_agg(checkin_id::text, ',' ORDER BY checkin_id) FROM untappd.checkin
        WHERE rating_score IS NULL")" = "1000004,1000005" ]
    [ "$(sql "SELECT checkin_count || '|' || avg_rating || '|' || global_weighted_rating_score
        FROM untappd.beer WHERE beer_id = 2001")" = "2|4.00|3.8" ]
    [ "$(sql "SELECT brewery_name || '|' || checkin_count || '|' || beer_count
        FROM untappd.brewery WHERE brewery_id = 3001")" = "Example Brewing Co.|3|2" ]
    [ "$(sql "SELECT venue_name || '|' || checkin_count || '|' || venue_lat || '|' || venue_lng
        FROM untappd.venue WHERE venue_city = 'Amsterdam'")" = "Test Taproom|2|52.37|4.89" ]

    [ "$(sql "SELECT string_agg(to_char(month, 'YYYY-MM') || '=' || checkins || '/' || new_beers, ' ' ORDER BY month)
        FROM mart.untappd_checkins_per_month")" = "2025-01=1/1 2025-02=1/0 2025-05=2/2 2025-06=1/1" ]
    [ "$(sql "SELECT beer_style || '|' || checkins FROM mart.untappd_top_styles WHERE checkin_rank = 1")" = \
        "IPA - American|2" ]
    [ "$(sql "SELECT brewery_name || '|' || checkins FROM mart.untappd_top_breweries WHERE checkin_rank = 1")" = \
        "Example Brewing Co.|3" ]
    [ "$(sql "SELECT string_agg(beer_name || '=' || rating_delta, ',' ORDER BY beer_name)
        FROM mart.untappd_ratings_vs_global")" = "Synthetic Pale Ale=0.20,Synthetic Quad=0.45" ]
    [ "$(sql "SELECT left(trip_uuid, 8) || '|' || checkins FROM mart.trip_checkins")" = "bbbbbbbb|1" ]
}

@test "Untappd comments, photos and tagged friends stay out of typed views, marts and logs" {
    local view
    for view in untappd.checkin untappd.beer untappd.brewery untappd.venue \
        mart.untappd_checkins_per_month mart.untappd_top_styles mart.untappd_top_breweries \
        mart.untappd_ratings_vs_global mart.trip_checkins; do
        [ "$(sql "SELECT count(*) FROM ${view} AS v WHERE row_to_json(v)::text ~* 'marker'")" = "0" ] || {
            echo "personal field exposed by ${view}"
            return 1
        }
    done
    # Kept unchanged in meta; comment and photo only in the private view.
    [ "$(sql "SELECT count(*) FROM meta.raw_record WHERE source = 'untappd'
        AND record ->> 'tagged_friends' LIKE '%friend-marker-alpha%'")" = "1" ]
    [ "$(sql "SELECT comment || '|' || (photo_url IS NOT NULL) FROM untappd.checkin_private
        WHERE checkin_id = 1000001")" = "SYNTHETIC-COMMENT-MARKER first pour|true" ]
    if sql "SELECT pg_get_viewdef('untappd.checkin_private')" | grep -q tagged_friends; then
        echo "tagged friends exposed by untappd.checkin_private"
        return 1
    fi

    [ "$(sql_role dw_mcp "SELECT count(*) FROM untappd.checkin")" = "5" ]
    run sql_role dw_mcp "SELECT count(*) FROM untappd.checkin_private"
    [ "${status}" -ne 0 ]
    grep -q 'permission denied' <<<"${output}"
    [ "$(sql_role dw_bi "SELECT count(*) FROM mart.untappd_top_styles")" = "4" ]
    run sql_role dw_bi "SELECT count(*) FROM untappd.checkin"
    [ "${status}" -ne 0 ]

    run_loader
    [ "${status}" -eq 0 ]
    absent 'MARKER' "${output}"
    absent 'friend-marker' "${output}"
    absent 'MARKER' "$(compose logs warehouse-db 2>&1)"
}

@test "an ISO-era Untappd export of the same history gives the same typed rows" {
    before="$(sql "${UNTAPPD_TYPED}")"
    put_untappd iso.json '2026-02-01 12:00:00' <"${UNTAPPD_FIXTURES}/untappd-iso-export.json"
    run_loader
    echo "${output}"
    [ "${status}" -eq 0 ]
    # Numbers instead of strings, arrays instead of lists, local offsets and
    # extra keys are new versions with the same meaning.
    grep -q 'untappd: file [0-9a-f]\{12\} loaded run=[0-9]* records=5 new=0 changed=5 unchanged=0 deleted=0' <<<"${output}"
    [ "$(sql "${UNTAPPD_TYPED}")" = "${before}" ]
    [ "$(sql "SELECT count(*) FROM meta.raw_record WHERE source = 'untappd' AND record ? 'venue_id'")" = "5" ]
}

@test "the fallback exporter shape loads with its missing fields as nulls" {
    times="SELECT string_agg(checkin_id || '@' || (checked_in_at AT TIME ZONE 'UTC'), ',' ORDER BY checkin_id)
        FROM untappd.checkin"
    before="$(sql "${times}")"
    put_untappd fallback.json '2026-03-01 12:00:00' <"${UNTAPPD_FIXTURES}/untappd-fallback-export.json"
    run_loader
    echo "${output}"
    [ "${status}" -eq 0 ]
    grep -q 'untappd: file [0-9a-f]\{12\} loaded run=[0-9]* records=5 new=0 changed=5 unchanged=0 deleted=0' <<<"${output}"
    grep -q 'untappd: checkins=5 deleted=0 beers=4 breweries=2 venues=0' <<<"${output}"
    [ "$(sql "${times}")" = "${before}" ]
    [ "$(sql "SELECT count(*) FROM untappd.checkin WHERE beer_style IS NULL AND beer_abv IS NULL
        AND venue_key IS NULL AND brewery_country IS NULL AND global_weighted_rating_score IS NULL
        AND flavor_profiles = '{}'")" = "5" ]
    [ "$(sql "SELECT sum(tagged_friend_count) FROM untappd.checkin")" = "3" ]
    [ "$(sql "SELECT count(*) FROM mart.untappd_ratings_vs_global")" = "0" ]
}

@test "a newer Untappd export flags a removed check-in as deleted" {
    jq 'map(select(.checkin_id != "1000005"))' "${UNTAPPD_FIXTURES}/untappd-legacy-export.json" |
        put_untappd removed.json '2026-04-01 12:00:00'
    run_loader
    echo "${output}"
    [ "${status}" -eq 0 ]
    grep -q 'untappd: file [0-9a-f]\{12\} loaded run=[0-9]* records=4 new=0 changed=0 unchanged=4 deleted=1' <<<"${output}"
    grep -q 'untappd: checkins=4 deleted=1 beers=3 breweries=2 venues=2' <<<"${output}"
    [ "$(sql "SELECT is_deleted FROM untappd.checkin WHERE checkin_id = 1000005")" = "t" ]
}

@test "Untappd files that break the contract never become current" {
    local state filter expected
    state="SELECT (SELECT count(*) FROM meta.raw_file WHERE source = 'untappd') || '/'
        || (SELECT count(*) FROM meta.raw_record WHERE source = 'untappd') || '/' || (${UNTAPPD_TYPED})"
    before="$(sql "${state}")"
    while IFS='|' read -r filter expected; do
        jq "${filter}" "${UNTAPPD_FIXTURES}/untappd-legacy-export.json" |
            put_untappd invalid.json '2026-05-01 12:00:00'
        run_loader
        rm -f "${INBOX}/untappd/invalid.json"
        [ "${status}" -ne 0 ] || {
            echo "loaded: ${filter}"
            return 1
        }
        grep -q -- "${expected}" <<<"${output}" || {
            echo "${output}"
            echo "expected '${expected}' for ${filter}"
            return 1
        }
        [ "$(sql "${state}")" = "${before}" ]
    done <<'EOF'
.[0].rating_score = "7"|untappd rating_score outside 0 to 5
.[0].rating_score = "great"|untappd rating_score outside 0 to 5
.[0].rating_score = {}|untappd rating_score outside 0 to 5
.[0].venue_lat = "95"|untappd venue_lat or venue_lng out of range
.[2].venue_lng = -181|untappd venue_lat or venue_lng out of range
.[0].venue_lat = []|untappd venue_lat or venue_lng out of range
.[2].venue_lng = true|untappd venue_lat or venue_lng out of range
.[1].beer_name = ""|without beer_name, brewery_name or a valid created_at
.[1].brewery_name = null|without beer_name, brewery_name or a valid created_at
.[1].created_at = "yesterday"|without beer_name, brewery_name or a valid created_at
.[0].checkin_id = "abc"|without a positive integer checkin_id
.[0].checkin_id = .[1].checkin_id|records repeat a key
{checkins: .}|failed while extracting records
.[0]|failed while extracting records
EOF
}

@test "venues that differ only in which location field is missing stay separate" {
    jq '.[0] += {venue_city: "Victoria", venue_state: null, venue_country: "Australia"}
        | .[3] += {venue_city: null, venue_state: "Victoria", venue_country: "Australia"}' \
        "${UNTAPPD_FIXTURES}/untappd-legacy-export.json" | put_untappd venues.json '2026-06-01 12:00:00'
    run_loader
    echo "${output}"
    [ "${status}" -eq 0 ]
    grep -q 'untappd: checkins=5 deleted=0 beers=4 breweries=2 venues=3' <<<"${output}"
    [ "$(sql "SELECT count(DISTINCT venue_key) FROM untappd.checkin WHERE venue_name = 'Test Taproom'")" = "2" ]
}

CERT_FIXTURE="${BATS_TEST_DIRNAME}/../fixtures/certifications-synthetic-data.json"
# Fingerprint of the stored credential fields; status and days_until_expiry
# follow the clock, so a run across midnight must not change it.
CERT_TYPED="SELECT md5(string_agg(row(c.kind, c.credential_key, c.name, c.organization, c.achieved_on,
    c.expires, c.expires_on, c.description, c.badge_url)::text, '|' ORDER BY c.credential_key))
    FROM certifications.credential AS c"

# The synthetic data.json with its two near-expiry dates moved relative to today.
cert_fixture() {
    jq --arg soon "$(date -d '+60 days' +%F)" --arg later "$(date -d '+150 days' +%F)" \
        '.certifications[0].expirationDate = $soon | .trainings[1].expirationDate = $later' "${CERT_FIXTURE}"
}

# Writes a data.json into the inbox with a fixed modification time.
put_cert() {
    local name=$1 mtime=$2
    cat >"${INBOX}/certifications/${name}"
    chmod 0644 "${INBOX}/certifications/${name}"
    touch -d "${mtime}" "${INBOX}/certifications/${name}"
}

@test "a certification data.json lands typed credentials and the expiring_soon view" {
    mkdir -p "${INBOX}/certifications"
    chmod 0755 "${INBOX}/certifications"
    cert_fixture | put_cert data.json '2026-01-01 12:00:00'
    run_loader
    echo "${output}"
    [ "${status}" -eq 0 ]
    [ "$(completions)" -eq 1 ]
    grep -q 'certifications: file [0-9a-f]\{12\} loaded run=[0-9]* records=1 new=1 changed=0 unchanged=0 deleted=0' <<<"${output}"
    grep -q 'certifications: certifications=5 exams=3 trainings=2 courses=1 expiring_soon=2 expired=1' <<<"${output}"

    [ "$(sql "SELECT string_agg(kind || ':' || name, ',' ORDER BY days_until_expiry)
        FROM certifications.expiring_soon")" = \
        "certification:Example Cloud Architect Expert,training:Example First Aid Refresher" ]
    [ "$(sql "SELECT days_until_expiry BETWEEN 59 AND 61 FROM certifications.expiring_soon
        WHERE kind = 'certification'")" = "t" ]
    [ "$(sql "SELECT string_agg(status, ',' ORDER BY issued_on) FROM certifications.certification")" = \
        "no_expiry,expired,no_expiry,active,expiring_soon" ]
    [ "$(sql "SELECT expires_on || '|' || days_until_expiry FROM certifications.certification
        WHERE name = 'Example Network Associate'")" = "2019-05-20|$(sql "SELECT DATE '2019-05-20' - current_date")" ]
    [ "$(sql "SELECT exam_code || '|' || taken_on || '|' || certification_name FROM certifications.exam
        WHERE exam_code = 'EX-101'")" = "EX-101|2021-03-10|Example Cloud Architect Expert" ]
    [ "$(sql "SELECT start_date || '|' || end_date || '|' || city || '|' || country || '|' || status
        FROM certifications.training WHERE name = 'Example Security Bootcamp'")" = \
        "2019-04-01|2019-04-05|Exampletown|Exampleland|no_expiry" ]
    [ "$(sql "SELECT completed_on || '|' || badge_url FROM certifications.course")" = \
        "2022-08-08|https://learn.example.com/certificates/example-infrastructure-as-code" ]
    [ "$(sql "SELECT kind || ':' || achieved_on || ':' || expires FROM certifications.credential
        WHERE name = 'Example First Aid Refresher'")" = "training:2024-01-15:true" ]
}

@test "certification evidence paths never land and the MCP reads typed views only" {
    [ "$(sql "SELECT count(*) FROM meta.raw_record WHERE source = 'certifications'
        AND (record::text LIKE '%evidenceFilePath%' OR record::text LIKE '%EVIDENCE-MARKER%')")" = "0" ]
    [ "$(sql "SELECT count(*) FROM meta.raw_record WHERE source = 'certifications'
        AND record ? 'certifications' AND record ? '\$schema'")" = "1" ]
    local view
    for view in credential certification exam training course expiring_soon; do
        [ "$(sql "SELECT count(*) FROM certifications.${view} AS v WHERE row_to_json(v)::text ~* 'evidence'")" = "0" ]
        [ "$(sql_role dw_mcp "SELECT count(*) >= 0 FROM certifications.${view}")" = "t" ]
    done
    [ "$(sql_role dw_mcp "SELECT count(*) FROM certifications.expiring_soon")" = "2" ]
    run sql_role dw_mcp "SELECT count(*) FROM certifications.raw_entry"
    [ "${status}" -ne 0 ]
    grep -q 'permission denied' <<<"${output}"
    run sql_role dw_bi "SELECT count(*) FROM certifications.credential"
    [ "${status}" -ne 0 ]

    run_loader
    [ "${status}" -eq 0 ]
    grep -q 'certifications: file [0-9a-f]\{12\} skipped (already loaded)' <<<"${output}"
    absent 'EVIDENCE-MARKER' "${output}"
    absent 'EVIDENCE-MARKER' "$(compose logs warehouse-db 2>&1)"
}

@test "a newer data.json keeps the old version and strips nested evidence paths" {
    before="$(sql "SELECT count(*) FROM meta.raw_record WHERE source = 'certifications'")"
    cert_fixture | jq 'del(.certifications[4])
        | .courses += [{name: "Example Observability Basics", description: "Synthetic.", organization: "Example Learning Platform",
            date: "2025-02-02", expires: false,
            extra: {note: "kept", evidenceFilePath: "deep/EVIDENCE-MARKER-deep.pdf", parts: [{evidenceFilePath: "x"}]}}]' |
        put_cert data-v2.json '2026-02-01 12:00:00'
    run_loader
    echo "${output}"
    [ "${status}" -eq 0 ]
    grep -q 'certifications: file [0-9a-f]\{12\} loaded run=[0-9]* records=1 new=0 changed=1 unchanged=0 deleted=0' <<<"${output}"
    grep -q 'certifications: certifications=4 exams=3 trainings=2 courses=2 expiring_soon=2 expired=1' <<<"${output}"
    [ "$(sql "SELECT count(*) FROM meta.raw_record WHERE source = 'certifications'")" = "$((before + 1))" ]
    [ "$(sql "SELECT record #>> '{courses,1,extra,note}' || '|' || jsonb_array_length(record #> '{courses,1,extra,parts}')
        FROM meta.raw_current WHERE source = 'certifications'")" = "kept|1" ]
    [ "$(sql "SELECT count(*) FROM meta.raw_record WHERE source = 'certifications'
        AND record::text LIKE '%evidenceFilePath%'")" = "0" ]
}

@test "files that are not a valid data.json never become current" {
    local state filter expected
    state="SELECT (SELECT count(*) FROM meta.raw_file WHERE source = 'certifications') || '/'
        || (SELECT count(*) FROM meta.raw_record WHERE source = 'certifications') || '/' || (${CERT_TYPED})"
    before="$(sql "${state}")"
    while IFS='|' read -r filter expected; do
        cert_fixture | jq "${filter}" | put_cert invalid.json '2026-03-01 12:00:00'
        run_loader
        rm -f "${INBOX}/certifications/invalid.json"
        [ "${status}" -ne 0 ] || {
            echo "loaded: ${filter}"
            return 1
        }
        grep -q -- "${expected}" <<<"${output}" || {
            echo "${output}"
            echo "expected '${expected}' for ${filter}"
            return 1
        }
        [ "$(sql "${state}")" = "${before}" ]
    done <<'EOF'
{type: "object", properties: {certifications: {type: "array"}}}|no records at
del(.courses)|no records at
.exams = {}|no records at
.certifications[0].name = ""|without a name or organization
.exams[2].organization = null|without a name or organization
.certifications[1].date = "01-06-2019"|without a valid YYYY-MM-DD date
.trainings[0].startDate = null|without a valid YYYY-MM-DD date
.courses[0].expires = "no"|without a boolean expires
.certifications[1].expirationDate = ""|without a valid expirationDate
.exams += [.exams[0]]|duplicate certification entries
EOF
}

@test "DROP_KEYS_ANY_DEPTH is validated and never hides keys that already landed" {
    conf="${APP}/config/loader/sources/tripit/source.conf"
    cp "${conf}" "${BATS_TEST_TMPDIR}/source.conf"
    before="$(sql "SELECT drop_keys_any_depth::text || config_sha256 FROM meta.sources WHERE source = 'tripit'")"
    # extraKey landed in a TripIt trip in the DROP_KEYS test above.
    printf 'DROP_KEYS_ANY_DEPTH=extraKey\n' >>"${conf}"
    run_loader
    cp "${BATS_TEST_TMPDIR}/source.conf" "${conf}"
    echo "${output}"
    [ "${status}" -ne 0 ]
    grep -q 'tripit: DROP_KEYS_ANY_DEPTH lists keys stored in 1 landed records' <<<"${output}"
    printf 'DROP_KEYS_ANY_DEPTH=a,,b\n' >>"${conf}"
    run_loader
    cp "${BATS_TEST_TMPDIR}/source.conf" "${conf}"
    [ "${status}" -ne 0 ]
    grep -q 'tripit: DROP_KEYS_ANY_DEPTH must be comma-separated key names' <<<"${output}"
    [ "$(sql "SELECT drop_keys_any_depth::text || config_sha256 FROM meta.sources WHERE source = 'tripit'")" = "${before}" ]

    # A dropped key that reaches meta some other way stops the next run before
    # it changes anything, and fails the generic check too.
    sql "UPDATE meta.raw_record SET record = jsonb_set(record, '{courses,0,evidenceFilePath}', '\"x\"')
        WHERE source = 'certifications'" >/dev/null
    run_loader
    echo "${output}"
    [ "${status}" -ne 0 ]
    grep -q 'certifications: DROP_KEYS_ANY_DEPTH lists keys stored in 2 landed records' <<<"${output}"
    run compose exec -T warehouse-db psql -X -q -U postgres -d warehouse -v ON_ERROR_STOP=1 \
        <"${APP}/config/loader/sql/assert.sql"
    sql "UPDATE meta.raw_record SET record = record #- '{courses,0,evidenceFilePath}'
        WHERE source = 'certifications'" >/dev/null
    echo "${output}"
    [ "${status}" -ne 0 ]
    grep -q 'keys dropped at any depth landed for certifications' <<<"${output}"
    run_loader
    [ "${status}" -eq 0 ]
}

@test "the backup runs only after a successful load and waits for a running loader" {
    run compose up -d --wait --wait-timeout 300
    echo "${output}"
    [ "${status}" -eq 0 ]
    load_done="$(engine inspect --format '{{.State.FinishedAt}}' warehouse-load)"
    backup_start="$(engine inspect --format '{{.State.StartedAt}}' warehouse-db-backup)"
    [ "$(engine inspect --format '{{.State.ExitCode}}' warehouse-load)" = "0" ]
    [[ "${backup_start:0:26}" > "${load_done:0:26}" ]]
    for _ in $(seq 1 120); do
        [ "$(engine inspect --format '{{.State.Status}}' warehouse-db-backup)" = "exited" ] && break
        sleep 1
    done
    [ "$(engine inspect --format '{{.State.ExitCode}}' warehouse-db-backup)" = "0" ]

    # A backup started on its own waits while a loader holds the lock.
    compose exec -T warehouse-db psql -X -U postgres -d warehouse -tAc \
        "SELECT pg_advisory_lock(727500101), pg_sleep(12)" >/dev/null &
    holder=$!
    sleep 3
    started=$(date +%s)
    run compose run --rm --no-deps warehouse-db-backup
    elapsed=$(($(date +%s) - started))
    wait "${holder}"
    echo "${output}"
    [ "${status}" -eq 0 ]
    grep -q 'waiting for warehouse-load to finish' <<<"${output}"
    [ "${elapsed}" -ge 7 ]
}
@test "a real TripIt export plans the expected trips and items (local only)" {
    [ -n "${WAREHOUSE_TRIPIT_EXPORT:-}" ] || skip "set WAREHOUSE_TRIPIT_EXPORT to run the acceptance count"
    # The counts follow the export, so the caller supplies them.
    if [ -z "${WAREHOUSE_TRIPIT_TRIPS:-}" ] || [ -z "${WAREHOUSE_TRIPIT_ITEMS:-}" ]; then
        echo "set WAREHOUSE_TRIPIT_TRIPS and WAREHOUSE_TRIPIT_ITEMS to the expected counts"
        return 1
    fi
    put_export real-export.json '2026-12-01 12:00:00' <"${WAREHOUSE_TRIPIT_EXPORT}"
    run_loader
    rm -f "${INBOX}/tripit/real-export.json"
    grep -E '^warehouse-load: tripit: (trips|file)' <<<"${output}" | sed 's/run=[0-9]*//'
    [ "${status}" -eq 0 ]
    grep -q "tripit: trips=${WAREHOUSE_TRIPIT_TRIPS} skipped=[0-9]* deleted=[0-9]* items=${WAREHOUSE_TRIPIT_ITEMS}$" <<<"${output}"
    [ "$(sql "SELECT count(*) FROM meta.raw_record WHERE record ? 'additionalData'")" = "0" ]
}

@test "a real Untappd export loads the expected check-ins (local only)" {
    [ -n "${WAREHOUSE_UNTAPPD_EXPORT:-}" ] || skip "set WAREHOUSE_UNTAPPD_EXPORT to run the acceptance count"
    if [ -z "${WAREHOUSE_UNTAPPD_CHECKINS:-}" ]; then
        echo "set WAREHOUSE_UNTAPPD_CHECKINS to the expected count"
        return 1
    fi
    mkdir -p "${INBOX}/untappd"
    chmod 0755 "${INBOX}/untappd"
    put_untappd real-export.json '2026-12-01 12:00:00' <"${WAREHOUSE_UNTAPPD_EXPORT}"
    run_loader
    rm -f "${INBOX}/untappd/real-export.json"
    grep -E '^warehouse-load: untappd: (checkins|file)' <<<"${output}" | sed 's/run=[0-9]*//'
    [ "${status}" -eq 0 ]
    grep -q "untappd: checkins=${WAREHOUSE_UNTAPPD_CHECKINS} deleted=" <<<"${output}"
}

@test "a real certification data.json loads the expected certifications (local only)" {
    [ -n "${WAREHOUSE_CERTIFICATIONS_DATA:-}" ] || skip "set WAREHOUSE_CERTIFICATIONS_DATA to run the acceptance count"
    if [ -z "${WAREHOUSE_CERTIFICATIONS_COUNT:-}" ]; then
        echo "set WAREHOUSE_CERTIFICATIONS_COUNT to the expected certification count"
        return 1
    fi
    mkdir -p "${INBOX}/certifications"
    chmod 0755 "${INBOX}/certifications"
    put_cert real-data.json '2026-12-01 12:00:00' <"${WAREHOUSE_CERTIFICATIONS_DATA}"
    run_loader
    rm -f "${INBOX}/certifications/real-data.json"
    grep -E '^warehouse-load: certifications: (certifications|file)' <<<"${output}" | sed 's/run=[0-9]*//'
    grep -E 'assertion failed|ERROR' <<<"${output}" || true
    [ "${status}" -eq 0 ]
    grep -q "certifications: certifications=${WAREHOUSE_CERTIFICATIONS_COUNT} exams=" <<<"${output}"
    [ "$(sql "SELECT count(*) FROM meta.raw_record WHERE source = 'certifications'
        AND record::text LIKE '%evidenceFilePath%'")" = "0" ]
}
