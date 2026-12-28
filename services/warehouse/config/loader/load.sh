#!/bin/sh
# Warehouse loader: a one-shot job that runs with the DCCD backups. It applies
# the schema migrations, re-creates the roles, rebuilds the source and mart
# views together with their grants, loads every new export file from the
# read-only inbox, and
# checks the result. It logs counts and file hashes only, never values or
# file names.
#
# Runs in the PostgreSQL image (busybox sh, psql). DCCD confirms the run
# through the dccd.backup=oneshot label: exactly one "dccd.backup: complete"
# line and no "dccd.backup: failed" line. warehouse-db-backup starts only
# after this job succeeds, and waits for LOCK_KEY when started on its own.
set -eu

LOADER_VERSION=1
LOADER_DIR=${LOADER_DIR:-/loader}
INBOX_DIR=${INBOX_DIR:-/inbox}
MIN_RUNTIME_SECONDS=${MIN_RUNTIME_SECONDS:-4}
WORK_DIR=${TMPDIR:-/tmp}
# Session advisory lock held for the whole run; compose.yaml's backup gate
# uses the same key.
LOCK_KEY=727500101
LOCK_TIMEOUT_SECONDS=${LOCK_TIMEOUT_SECONDS:-900}
# meta.load_file enforces the same 32 MiB ceiling server-side.
MAX_FILE_BYTES=${MAX_FILE_BYTES:-33554432}
# Files modified more recently than this are still being copied; the next
# deployment loads them. Windows copies keep the source's modification time
# once the copy completes.
SETTLE_SECONDS=${SETTLE_SECONDS:-30}
# The view rebuild runs as the owner, which has no role timeouts. A reader
# transaction left open would otherwise block its DROP statements, and with
# them the deployment and backup, indefinitely.
REBUILD_LOCK_TIMEOUT_SECONDS=${REBUILD_LOCK_TIMEOUT_SECONDS:-60}

export PGHOST="${PGHOST:-warehouse-db}"
export PGPORT="${PGPORT:-5432}"
export PGDATABASE="${PGDATABASE:-warehouse}"
export PGSSLMODE="${PGSSLMODE:-disable}"
export PGAPPNAME=warehouse-load
export PGCONNECT_TIMEOUT=10
export PGOPTIONS='-c client_min_messages=warning'

started=$(date +%s)
completed=0
lock_pid=""

log() {
    printf 'warehouse-load: %s\n' "$*"
}

release_lock() {
    if [ -n "${lock_pid}" ]; then
        exec 3>&-
        # Ending the session releases the lock, or abandons a pending wait.
        kill "${lock_pid}" 2>/dev/null || true
        wait "${lock_pid}" 2>/dev/null || true
        lock_pid=""
    fi
}

on_exit() {
    status=$?
    release_lock
    if [ "${completed}" -ne 1 ]; then
        printf 'dccd.backup: failed\n'
        [ "${status}" -ne 0 ] || status=1
    fi
    exit "${status}"
}
trap on_exit EXIT

fail() {
    log "ERROR: $*" >&2
    exit 1
}

require_secret() {
    value=$(printenv "$1" || true)
    case "${value}" in
    "" | GENERATE | CHANGE_ME) fail "$1 is not set" ;;
    *) ;;
    esac
}

# -X ignores any psqlrc; terse errors without context keep values out of logs.
psql_as() {
    role=$1
    password=$2
    shift 2
    PGUSER="${role}" PGPASSWORD="${password}" psql -X -q -v ON_ERROR_STOP=1 \
        -v VERBOSITY=terse -v SHOW_CONTEXT=never "$@"
}

psql_owner() {
    psql_as warehouse "${WAREHOUSE_DB_PASSWORD}" "$@"
}

psql_loader() {
    psql_as dw_loader "${DW_LOADER_PASSWORD}" "$@"
}

# Read KEY=VALUE from a source.conf without executing it.
conf_get() {
    sed -n "s/^$2=//p" "$1" | tail -n 1
}

# One loader at a time: a separate session takes a session-level advisory
# lock and keeps it until this script closes fd 3, including on failure. The
# application name lets this script confirm the lock is granted.
acquire_lock() {
    fifo="${WORK_DIR}/lock.fifo"
    lock_app="warehouse-load-lock-$$-$(hostname)"
    rm -f "${fifo}"
    mkfifo "${fifo}"
    # exec makes lock_pid the psql process itself, so release_lock can end it.
    (
        export PGAPPNAME="${lock_app}" PGUSER=warehouse PGPASSWORD="${WAREHOUSE_DB_PASSWORD}"
        exec psql -X -q -v ON_ERROR_STOP=1 -o /dev/null -f "${fifo}" >/dev/null 2>&1
    ) &
    lock_pid=$!
    # Read-write so the open never blocks: if psql exits before opening the
    # FIFO (for example, it cannot connect), the loop below still notices.
    exec 3<>"${fifo}"
    # The server-side timeout bounds the wait even if this script cannot
    # interrupt it; psql then exits and the loop below fails the run.
    printf 'SET lock_timeout = %s;\nSELECT pg_advisory_lock(%s);\n' "'${LOCK_TIMEOUT_SECONDS}s'" "${LOCK_KEY}" >&3
    waited=0
    while :; do
        granted=$(printf '%s\n' "SELECT count(*) FROM pg_locks AS l
            JOIN pg_stat_activity AS a USING (pid)
            WHERE l.locktype = 'advisory' AND l.granted AND l.objid = ${LOCK_KEY}
                AND a.application_name = :'app';" | psql_owner -tA -v app="${lock_app}")
        [ "${granted}" = 1 ] && break
        kill -0 "${lock_pid}" 2>/dev/null || fail "another warehouse-load run still holds the lock"
        [ "${waited}" -lt "$((LOCK_TIMEOUT_SECONDS + 30))" ] || fail "another warehouse-load run still holds the lock"
        [ "${waited}" -ne 0 ] || log "waiting for another warehouse-load run to finish"
        sleep 1
        waited=$((waited + 1))
    done
}

# The lock session must still hold the lock before each step that changes the
# database; otherwise another loader may already have it. psql would not see a
# server-side disconnect while it waits on the FIFO, so ask the server.
require_lock() {
    held=$(printf '%s\n' "SELECT count(*) FROM pg_locks AS l
        JOIN pg_stat_activity AS a USING (pid)
        WHERE l.locktype = 'advisory' AND l.granted AND l.objid = ${LOCK_KEY}
            AND a.application_name = :'app';" | psql_owner -tA -v app="${lock_app}") || held=""
    [ "${held}" = 1 ] || fail "lost the loader lock session; stopping before further changes"
}

# DDL on views would break a pg_dump that is already running.
wait_for_dumps() {
    waited=0
    while :; do
        dumps=$(psql_owner -tA -c "SELECT count(*) FROM pg_stat_activity
            WHERE datname = current_database() AND application_name = 'pg_dump'")
        [ "${dumps}" = 0 ] && return 0
        [ "${waited}" -lt "${LOCK_TIMEOUT_SECONDS}" ] || fail "a database dump is still running"
        [ "${waited}" -ne 0 ] || log "waiting for a running database dump to finish"
        sleep 1
        waited=$((waited + 1))
    done
}

apply_migrations() {
    psql_owner <<'SQL'
CREATE SCHEMA IF NOT EXISTS meta;
CREATE TABLE IF NOT EXISTS meta.schema_migrations (
    version text PRIMARY KEY,
    sha256 text NOT NULL,
    applied_at timestamptz NOT NULL DEFAULT now()
);
SQL
    for file in "${LOADER_DIR}"/sql/migrations/*.sql; do
        [ -f "${file}" ] || continue
        version=$(basename "${file}" .sql)
        case "${version}" in
        [0-9][0-9][0-9][0-9]_*) ;;
        *) fail "migration ${version} must be named NNNN_<name>.sql" ;;
        esac
        sha=$(sha256sum "${file}" | cut -d ' ' -f 1)
        applied=$(printf '%s\n' "SELECT sha256 FROM meta.schema_migrations WHERE version = :'version';" |
            psql_owner -tA -v version="${version}")
        if [ -z "${applied}" ]; then
            psql_owner -v version="${version}" -v sha="${sha}" -v file="${file}" <<'SQL'
BEGIN;
\i :file
INSERT INTO meta.schema_migrations (version, sha256) VALUES (:'version', :'sha');
COMMIT;
SQL
            log "applied migration ${version}"
        elif [ "${applied}" != "${sha}" ]; then
            fail "migration ${version} changed after it was applied; add a new migration instead"
        fi
    done
}

register_sources() {
    sources=""
    for conf in "${LOADER_DIR}"/sources/*/source.conf; do
        [ -f "${conf}" ] || continue
        source=$(basename "$(dirname "${conf}")")
        case "${source}" in
        meta | mart | public | pg_* | *[!a-z0-9_]* | [!a-z]*) fail "invalid source name ${source}" ;;
        *) ;;
        esac
        [ "$(conf_get "${conf}" FORMAT)" = json ] || fail "${source}: only FORMAT=json is supported"
        snapshot=$(conf_get "${conf}" SNAPSHOT)
        case "${snapshot}" in
        full | incremental) ;;
        *) fail "${source}: SNAPSHOT must be full or incremental" ;;
        esac
        [ -n "$(conf_get "${conf}" FILE_GLOB)" ] || fail "${source}: FILE_GLOB is empty"
        drop_keys=$(conf_get "${conf}" DROP_KEYS)
        case "${drop_keys}" in
        *[!A-Za-z0-9_,]* | ,* | *, | *,,*) fail "${source}: DROP_KEYS must be comma-separated key names" ;;
        *) ;;
        esac
        # A new dropped key must not already be in stored history: the loader
        # cannot rewrite landed records, so that change needs a migration.
        conflict=$(printf '%s\n' "SELECT count(*) FROM meta.raw_record AS r
            WHERE r.source = :'source'
                AND r.record ?| coalesce(string_to_array(nullif(:'drop_keys', ''), ','), '{}');" |
            psql_owner -tA -v source="${source}" -v drop_keys="${drop_keys}")
        [ "${conflict}" = 0 ] ||
            fail "${source}: DROP_KEYS lists keys stored in ${conflict} landed records; add a migration that redacts them first"
        deep_keys=$(conf_get "${conf}" DROP_KEYS_ANY_DEPTH)
        case "${deep_keys}" in
        *[!A-Za-z0-9_,]* | ,* | *, | *,,*) fail "${source}: DROP_KEYS_ANY_DEPTH must be comma-separated key names" ;;
        *) ;;
        esac
        if [ -n "${deep_keys}" ]; then
            # The same rule at any depth. Key names are plain identifiers, so
            # each one fits safely into a JSON path.
            conflict=$(printf '%s\n' "SELECT count(*) FROM meta.raw_record AS r
                WHERE r.source = :'source' AND EXISTS (
                    SELECT 1 FROM unnest(string_to_array(:'deep_keys', ',')) AS k (key)
                    WHERE jsonb_path_exists(r.record, format('lax \$.**.%s', to_jsonb(k.key))::jsonpath)
                );" | psql_owner -tA -v source="${source}" -v deep_keys="${deep_keys}")
            [ "${conflict}" = 0 ] ||
                fail "${source}: DROP_KEYS_ANY_DEPTH lists keys stored in ${conflict} landed records; add a migration that redacts them first"
        fi
        printf '%s\n' "SELECT :'records_path'::jsonpath;" "
INSERT INTO meta.sources (source, snapshot, records_path, key_expr, drop_keys, drop_keys_any_depth, config_sha256)
VALUES (:'source', :'snapshot', :'records_path', :'key_expr',
    coalesce(string_to_array(nullif(:'drop_keys', ''), ','), '{}'),
    coalesce(string_to_array(nullif(:'deep_keys', ''), ','), '{}'), :'config_sha256')
ON CONFLICT (source) DO UPDATE SET
    snapshot = excluded.snapshot,
    records_path = excluded.records_path,
    key_expr = excluded.key_expr,
    drop_keys = excluded.drop_keys,
    drop_keys_any_depth = excluded.drop_keys_any_depth,
    config_sha256 = excluded.config_sha256,
    updated_at = now()
WHERE meta.sources.config_sha256 <> excluded.config_sha256;" |
            psql_owner -o /dev/null -v source="${source}" -v snapshot="${snapshot}" \
                -v records_path="$(conf_get "${conf}" RECORDS_PATH)" \
                -v key_expr="$(conf_get "${conf}" KEY_EXPR)" -v drop_keys="${drop_keys}" \
                -v deep_keys="${deep_keys}" \
                -v config_sha256="$(sha256sum "${conf}" | cut -d ' ' -f 1)"
        sources="${sources}${sources:+ }${source}"
    done
    [ -n "${sources}" ] || fail "no sources configured under ${LOADER_DIR}/sources"
}

# Source schemas and mart hold only views, so they are dropped and rebuilt in
# one transaction; all data lives in meta.
rebuild_views() {
    defs="${WORK_DIR}/definitions.sql"
    {
        printf "BEGIN;\nSET LOCAL lock_timeout = '%ss';\n" "${REBUILD_LOCK_TIMEOUT_SECONDS}"
        printf 'DROP SCHEMA IF EXISTS mart CASCADE;\n'
        for source in ${sources}; do
            printf 'DROP SCHEMA IF EXISTS "%s" CASCADE;\n' "${source}"
        done
        printf 'DROP VIEW IF EXISTS meta.raw_current CASCADE;\n\\i %s\n' "${LOADER_DIR}/sql/meta.sql"
        for source in ${sources}; do
            printf 'CREATE SCHEMA "%s";\n' "${source}"
            for file in "${LOADER_DIR}/sources/${source}/views"/*.sql; do
                [ -f "${file}" ] && printf '\\i %s\n' "${file}"
            done
        done
        printf 'CREATE SCHEMA mart;\n'
        for file in "${LOADER_DIR}"/mart/*.sql; do
            [ -f "${file}" ] && printf '\\i %s\n' "${file}"
        done
        # Grants go in the same transaction, so readers never see the new
        # views without them.
        printf '\\i %s\nCOMMIT;\n' "${LOADER_DIR}/sql/grants.sql"
    } >"${defs}"
    psql_owner -v source_schemas="${sources}" -f "${defs}" ||
        fail "the view rebuild failed, for example because a reader held a lock past ${REBUILD_LOCK_TIMEOUT_SECONDS}s; the previous views are unchanged"
    rm -f "${defs}"
}

load_file() {
    source=$1
    file=$2
    label=$3
    size=$4
    mtime=$5
    # Read through stdin with stderr discarded: no tool here may print the
    # file name, which can itself be personal.
    # Never read past the limit, even if the file grows after its size check.
    # The redirect covers the group, so an unreadable file yields no hash, and
    # stderr is redirected first so the shell's open error cannot name it.
    sha=$({ head -c "$((MAX_FILE_BYTES + 1))" | sha256sum; } 2>/dev/null <"${file}" | cut -d ' ' -f 1)
    case "${sha}" in
    [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*) ;;
    *)
        log "${source}: ${label} is unreadable" >&2
        return 1
        ;;
    esac
    if [ "$(stat -c '%s %Y' -- "${file}" 2>/dev/null)" != "${size} ${mtime}" ]; then
        log "${source}: ${label} changed while reading; deferred to the next run"
        return 0
    fi
    short=$(printf '%.12s' "${sha}")
    source_assertions="${LOADER_DIR}/sources/${source}/assert.sql"
    [ -f "${source_assertions}" ] || source_assertions=/dev/null
    errors="${WORK_DIR}/load-errors.txt"
    # load.sql streams this file through \copy ... FROM PROGRAM, then checks
    # the result before it commits.
    export LOAD_FILE="${file}" LOAD_FILE_NAME="${file##*/}" LOAD_READ_BYTES="$((MAX_FILE_BYTES + 1))"
    if result=$(psql_loader -tA -f "${LOADER_DIR}/sql/load.sql" \
        -v source="${source}" -v file_sha256="${sha}" \
        -v file_mtime="${mtime}" -v loader_version="${LOADER_VERSION}" \
        -v generic_assertions="${LOADER_DIR}/sql/assert.sql" \
        -v source_assertions="${source_assertions}" 2>"${errors}"); then
        rm -f "${errors}"
        log "${source}: file ${short} ${result}"
        return 0
    fi
    # Keep only the final error line: meta.load_file and the assertions never
    # quote file content or names.
    message=$(grep -E 'ERROR|FATAL' "${errors}" | tail -n 1 | sed -E 's/^.*(ERROR|FATAL): *//' | cut -c 1-300)
    rm -f "${errors}"
    if [ "${message}" = "file changed while loading" ]; then
        # The transaction rolled back; an upload still in progress is retried.
        log "${source}: ${label} changed while reading; deferred to the next run"
        return 0
    fi
    printf '%s\n' "SELECT meta.record_failure(:'source', :'file_sha256', :'loader_version', :'error');" |
        psql_loader -o /dev/null -v source="${source}" -v file_sha256="${sha}" \
            -v loader_version="${LOADER_VERSION}" -v error="${message:-unknown error}" || true
    log "${source}: file ${short} failed: ${message:-unknown error}" >&2
    return 1
}

# Rejected files fail the run and stay in the inbox; they are identified by
# position, never by name.
reject() {
    log "$1: $2 $3; fix or remove it and redeploy" >&2
    failures=$((failures + 1))
}

load_inbox() {
    failures=0
    for source in ${sources}; do
        conf="${LOADER_DIR}/sources/${source}/source.conf"
        glob=$(conf_get "${conf}" FILE_GLOB)
        dir="${INBOX_DIR}/${source}"
        if [ -L "${dir}" ]; then
            reject "${source}" "the inbox folder" "is a symbolic link"
            continue
        fi
        if [ ! -d "${dir}" ]; then
            log "${source}: no inbox folder ${source}/; nothing to load"
            continue
        fi
        # An unlistable folder would otherwise look empty and pass silently.
        if [ ! -r "${dir}" ] || [ ! -x "${dir}" ]; then
            reject "${source}" "the inbox folder" "is not readable"
            continue
        fi
        index=0
        # The glob comes from the tracked source.conf and must expand here.
        # shellcheck disable=SC2086
        for file in "${dir}"/${glob}; do
            [ -e "${file}" ] || [ -L "${file}" ] || continue
            index=$((index + 1))
            label="inbox file ${index}"
            case "${file##*/}" in
            .* | '~$'* | *.tmp | *.partial)
                log "${source}: ${label} skipped (temporary or hidden name)"
                continue
                ;;
            *) ;;
            esac
            if [ -L "${file}" ] || [ ! -f "${file}" ]; then
                reject "${source}" "${label}" "is a symbolic link or not a regular file"
                continue
            fi
            stats=$(stat -c '%s %Y' -- "${file}" 2>/dev/null) || stats=""
            size=${stats% *}
            mtime=${stats#* }
            case "${size}${mtime}" in
            "" | *[!0-9]*)
                reject "${source}" "${label}" "is unreadable"
                continue
                ;;
            *) ;;
            esac
            if [ "${size}" -gt "${MAX_FILE_BYTES}" ]; then
                reject "${source}" "${label}" "is larger than ${MAX_FILE_BYTES} bytes"
                continue
            fi
            age=$(($(date +%s) - mtime))
            if [ "${age}" -ge 0 ] && [ "${age}" -lt "${SETTLE_SECONDS}" ]; then
                log "${source}: ${label} was modified ${age}s ago; deferred to the next run"
                continue
            fi
            require_lock
            load_file "${source}" "${file}" "${label}" "${size}" "${mtime}" || failures=$((failures + 1))
        done
        log "${source}: ${index} inbox files checked"
    done
}
check_and_summarise() {
    psql_owner -f "${LOADER_DIR}/sql/assert.sql"
    for source in ${sources}; do
        assertions="${LOADER_DIR}/sources/${source}/assert.sql"
        [ ! -f "${assertions}" ] || psql_owner -f "${assertions}"
        summary="${LOADER_DIR}/sources/${source}/summary.sql"
        if [ -f "${summary}" ]; then
            # Assigned first so a failed query stops the run under set -e.
            counts=$(psql_owner -tA -f "${summary}")
            log "${source}: ${counts}"
        fi
    done
}

main() {
    require_secret WAREHOUSE_DB_PASSWORD
    require_secret DW_LOADER_PASSWORD
    [ -d "${INBOX_DIR}" ] || fail "inbox ${INBOX_DIR} is not mounted"
    if [ ! -r "${INBOX_DIR}" ] || [ ! -x "${INBOX_DIR}" ]; then
        fail "inbox ${INBOX_DIR} is not readable by this account"
    fi

    acquire_lock
    apply_migrations
    require_lock
    register_sources
    require_lock
    # Roles first: the rebuild grants its views to these roles in the same
    # transaction.
    psql_owner -o /dev/null -f "${LOADER_DIR}/sql/roles.sql"
    wait_for_dumps
    require_lock
    rebuild_views
    load_inbox
    require_lock
    check_and_summarise

    release_lock
    [ "${failures}" -eq 0 ] || fail "${failures} inbox files failed to load; fix or remove them and redeploy"

    # Stay up past the first health probe so `compose up --wait` accepts a
    # fast, successful run.
    elapsed=$(($(date +%s) - started))
    if [ "${elapsed}" -lt "${MIN_RUNTIME_SECONDS}" ]; then
        sleep $((MIN_RUNTIME_SECONDS - elapsed))
    fi
    completed=1
    printf 'dccd.backup: complete\n'
}

main "$@"
