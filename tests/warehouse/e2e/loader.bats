#!/usr/bin/env bats
# End-to-end test of the warehouse loader against a disposable copy of the
# stack: real PostgreSQL, the real warehouse-load service and the synthetic
# TripIt fixture (ported, unchanged, from the owner's earlier TripIt-to-TREK
# importer, which this loader replaces). Needs a Compose provider with a
# Docker-compatible engine. Tests run in order and share one database.
#
# Optional: WAREHOUSE_TRIPIT_EXPORT=<path to a real TripIt export.json> runs
# the acceptance count (51 trips, 212 items) locally. It prints counts only;
# never commit or copy the export into the repository.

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

# Query over TCP as another role.
sql_as() {
    compose exec -T -e PGPASSWORD="$2" warehouse-db \
        psql -X -h 127.0.0.1 -U "$1" -d warehouse -v ON_ERROR_STOP=1 -tA -c "$3"
}

run_loader() {
    run compose run --rm warehouse-load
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

@test "the first run lands the synthetic export and plans it like the earlier importer" {
    put_export export-1.json '2026-01-01 12:00:00' <"${FIXTURE}"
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

@test "the real TripIt export plans 51 trips and 212 items (local only)" {
    [ -n "${WAREHOUSE_TRIPIT_EXPORT:-}" ] || skip "set WAREHOUSE_TRIPIT_EXPORT to run the acceptance count"
    put_export real-export.json '2030-01-01 12:00:00' <"${WAREHOUSE_TRIPIT_EXPORT}"
    run_loader
    rm -f "${INBOX}/tripit/real-export.json"
    grep -E '^warehouse-load: tripit: (trips|file)' <<<"${output}" | sed 's/run=[0-9]*//'
    [ "${status}" -eq 0 ]
    grep -q 'tripit: trips=51 skipped=[0-9]* deleted=[0-9]* items=212' <<<"${output}"
}
