#!/bin/sh
# Warehouse loader: a one-shot job that runs with the DCCD backups. It applies
# the schema migrations, rebuilds the source and mart views, re-creates the
# roles and grants, loads every new export file from the read-only inbox, and
# checks the result. It logs counts and file hashes only, never values.
#
# Runs in the PostgreSQL image (busybox sh, psql). DCCD confirms the run
# through the dccd.backup=oneshot label: exactly one "dccd.backup: complete"
# line and no "dccd.backup: failed" line.
set -eu

LOADER_VERSION=1
LOADER_DIR=${LOADER_DIR:-/loader}
INBOX_DIR=${INBOX_DIR:-/inbox}
MIN_RUNTIME_SECONDS=${MIN_RUNTIME_SECONDS:-4}
WORK_DIR=${TMPDIR:-/tmp}

export PGHOST="${PGHOST:-warehouse-db}"
export PGPORT="${PGPORT:-5432}"
export PGDATABASE="${PGDATABASE:-warehouse}"
export PGSSLMODE="${PGSSLMODE:-disable}"
export PGAPPNAME=warehouse-load
export PGCONNECT_TIMEOUT=10
export PGOPTIONS='-c client_min_messages=warning'

started=$(date +%s)
completed=0

log() {
    printf 'warehouse-load: %s\n' "$*"
}

on_exit() {
    status=$?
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
        printf '%s\n' "SELECT :'records_path'::jsonpath;" "
INSERT INTO meta.sources (source, snapshot, records_path, key_expr, config_sha256)
VALUES (:'source', :'snapshot', :'records_path', :'key_expr', :'config_sha256')
ON CONFLICT (source) DO UPDATE SET
    snapshot = excluded.snapshot,
    records_path = excluded.records_path,
    key_expr = excluded.key_expr,
    config_sha256 = excluded.config_sha256,
    updated_at = now()
WHERE meta.sources.config_sha256 <> excluded.config_sha256;" |
            psql_owner -o /dev/null -v source="${source}" -v snapshot="${snapshot}" \
                -v records_path="$(conf_get "${conf}" RECORDS_PATH)" \
                -v key_expr="$(conf_get "${conf}" KEY_EXPR)" \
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
        printf 'BEGIN;\nDROP SCHEMA IF EXISTS mart CASCADE;\n'
        for source in ${sources}; do
            printf 'DROP SCHEMA IF EXISTS %s CASCADE;\n' "${source}"
        done
        printf 'DROP VIEW IF EXISTS meta.raw_current CASCADE;\n\\i %s\n' "${LOADER_DIR}/sql/meta.sql"
        for source in ${sources}; do
            printf 'CREATE SCHEMA %s;\n' "${source}"
            for file in "${LOADER_DIR}/sources/${source}/views"/*.sql; do
                [ -f "${file}" ] && printf '\\i %s\n' "${file}"
            done
        done
        printf 'CREATE SCHEMA mart;\n'
        for file in "${LOADER_DIR}"/mart/*.sql; do
            [ -f "${file}" ] && printf '\\i %s\n' "${file}"
        done
        printf 'COMMIT;\n'
    } >"${defs}"
    psql_owner -f "${defs}"
    rm -f "${defs}"
}

load_file() {
    source=$1
    file=$2
    sha=$(sha256sum "${file}" | cut -d ' ' -f 1)
    short=$(printf '%.12s' "${sha}")
    errors="${WORK_DIR}/load-errors.txt"
    # load.sql streams this file through \copy ... FROM PROGRAM.
    export LOAD_FILE="${file}"
    if result=$(psql_loader -tA -f "${LOADER_DIR}/sql/load.sql" \
        -v source="${source}" -v file_sha256="${sha}" -v file_name="$(basename "${file}")" \
        -v file_mtime="$(stat -c %Y "${file}")" -v loader_version="${LOADER_VERSION}" 2>"${errors}"); then
        rm -f "${errors}"
        log "${source}: file ${short} ${result}"
        return 0
    fi
    # Keep only the final error line: the messages from meta.load_file never
    # quote file content.
    message=$(grep -E 'ERROR|FATAL|error' "${errors}" | tail -n 1 | sed 's/^.*ERROR: *//' | cut -c 1-300)
    rm -f "${errors}"
    printf '%s\n' "SELECT meta.record_failure(:'source', :'file_sha256', :'loader_version', :'error');" |
        psql_loader -o /dev/null -v source="${source}" -v file_sha256="${sha}" \
            -v loader_version="${LOADER_VERSION}" -v error="${message}" || true
    log "${source}: file ${short} failed: ${message}" >&2
    return 1
}

load_inbox() {
    failures=0
    for source in ${sources}; do
        conf="${LOADER_DIR}/sources/${source}/source.conf"
        glob=$(conf_get "${conf}" FILE_GLOB)
        dir="${INBOX_DIR}/${source}"
        if [ ! -d "${dir}" ]; then
            log "${source}: no inbox folder ${source}/; nothing to load"
            continue
        fi
        loaded=0
        # The glob comes from the tracked source.conf and must expand here.
        # shellcheck disable=SC2086
        for file in "${dir}"/${glob}; do
            [ -f "${file}" ] || continue
            loaded=$((loaded + 1))
            load_file "${source}" "${file}" || failures=$((failures + 1))
        done
        log "${source}: ${loaded} inbox files checked"
    done
}

check_and_summarise() {
    psql_owner -f "${LOADER_DIR}/sql/assert.sql"
    for source in ${sources}; do
        assertions="${LOADER_DIR}/sources/${source}/assert.sql"
        [ ! -f "${assertions}" ] || psql_owner -f "${assertions}"
        summary="${LOADER_DIR}/sources/${source}/summary.sql"
        if [ -f "${summary}" ]; then
            log "${source}: $(psql_owner -tA -f "${summary}")"
        fi
    done
}

main() {
    require_secret WAREHOUSE_DB_PASSWORD
    require_secret DW_LOADER_PASSWORD
    [ -d "${INBOX_DIR}" ] || fail "inbox ${INBOX_DIR} is not mounted"

    apply_migrations
    register_sources
    rebuild_views
    psql_owner -o /dev/null -v source_schemas="${sources}" -f "${LOADER_DIR}/sql/roles.sql"
    load_inbox
    check_and_summarise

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
