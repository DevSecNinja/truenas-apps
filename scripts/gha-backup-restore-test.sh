#!/bin/bash
# Called by .github/workflows/backup-restore-test.yml (backup-restore-test job).
# Spins up ephemeral Docker containers to perform end-to-end backup/restore
# cycles for every database type used in this repository:
#
#   * PostgreSQL (pgsql)  — used by gatus, immich, outline
#   * MongoDB    (mongo)  — used by unifi
#   * SQLite     (sqlite3) — used by home-assistant, memos
#
# Each scenario validates that:
#
#   1. tiredofit/db-backup can produce an encrypted, ZSTD-compressed dump
#      using the same settings as production services.
#   2. The dump can be decrypted with gpg and decompressed with zstd.
#   3. The dump structure is valid (DB-specific header / format check).
#   4. The dump restores cleanly into a fresh database instance.
#   5. The restored data matches the original (sentinel row verification).
#
# The sqlite3 scenario additionally mirrors the production
# home-assistant-db-backup / memos-db-backup sidecars more closely because
# both real services run with USER_DBBACKUP=0 / GROUP_DBBACKUP=0 (not the
# invoking user's own UID/GID) and Memos keeps its source database in WAL
# mode with a live, un-checkpointed -wal sidecar file at backup time. That
# scenario additionally verifies:
#
#   6. Exactly one encrypted artifact is produced (no duplicate/looped run).
#   7. The SHA1 checksum sidecar file matches the artifact's actual digest.
#   8. The "latest-" convenience symlink resolves to the produced artifact.
#   9. Output ownership is 0:0, matching USER_DBBACKUP=0/GROUP_DBBACKUP=0.
#  10. The container's own completion-marker log line and exit code are both
#      inspected directly, independent of `set -e` propagation.
#  11. A binary attachment-style BLOB column survives the backup/restore
#      cycle byte-for-byte (Memos 0.30 stores attachments as SQLite blobs).
#
# Images are intentionally kept in sync with services/*/compose.yaml so that
# the test exercises the exact same backup toolchain used in production.
#
# Required host tools: docker, gpg, zstd, sqlite3, openssl, sha1sum, stat
# (openssl, sha1sum, and stat/coreutils ship by default on the ubuntu-24.04
# GitHub Actions runner used by .github/workflows/backup-restore-test.yml)
#
# Exit codes:
#   0 — all checks passed
#   1 — one or more checks failed

set -euo pipefail

# --- Image references (kept in sync with services/*/compose.yaml) ----------------
# renovate: datasource=docker depName=docker.io/library/postgres
POSTGRES_IMAGE="docker.io/library/postgres:18.6-alpine@sha256:9ba53c7d41ea093baf5c1ba635ba5434c4f979880527d49bb7d9237d3193085b"
# UniFi Network supports MongoDB from 3.6 up to, but not including, 8.1 (see
# services/unifi/README.md), and renovate.json5 caps this image below 8.1.
# Deliberately not in sync with services/unifi/compose.yaml: production stays
# on 8.3 patch releases unless the optional move to 8.0 in #1248 is done.
# renovate: datasource=docker depName=docker.io/library/mongo
MONGO_IMAGE="docker.io/library/mongo:8.0.40@sha256:a41c17abd625b1417858c7c316906cf295f219a8d2fa19340b96be04b3233908"
# renovate: datasource=docker depName=docker.io/tiredofit/db-backup
DB_BACKUP_IMAGE="docker.io/tiredofit/db-backup:4.1.100@sha256:78e3cb669ee9648c1a4ab7e8421c6e89d01b659bfa5963f7611a2347b2009eab"

# --- Test parameters ---------------------------------------------------------

NETWORK="backup-test-net"
DB_NAME="restore_test"
DB_USER="testuser"
DB_PASS="testpassrestore" # gitleaks:allow — CI-only test credential, not a real secret

# Per-scenario container names. Tracked here so the cleanup trap can remove
# them all even if a scenario aborts halfway through.
PG_SOURCE="backup-test-pg-source"
PG_RESTORE="backup-test-pg-restore"
MONGO_SOURCE="backup-test-mongo-source"
MONGO_RESTORE="backup-test-mongo-restore"
SQLITE_BACKUP="backup-test-sqlite-backup"

# PID of the backgrounded sqlite3 process that holds a live connection open
# during the SQLite scenario (see run_sqlite_scenario), so a live -wal file
# exists at backup time. Tracked globally so cleanup() can also terminate it
# if the script exits abnormally mid-scenario. Empty when no such process is
# currently held open.
SQLITE_HOLDER_PID=""

# Unique sentinel value written before backup and verified after restore.
# If it survives the full cycle the pipeline is working correctly.
SENTINEL="sentinel_$(date +%s)_$$"

# Temporary directory for backup files; removed by the cleanup trap.
WORK_DIR="$(mktemp -d /tmp/backup-restore-test.XXXXXX)"

# Passphrase for the test backup (strength does not matter here).
ENC_PASSPHRASE="ci_test_enc_key" # gitleaks:allow — CI-only test credential, not a real secret

# UID/GID for the backup container so it writes files as the current user.
HOST_UID="$(id -u)"
HOST_GID="$(id -g)"

# --- Helpers -----------------------------------------------------------------

_BACKUP_TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/log.sh disable=SC1091
. "${_BACKUP_TEST_DIR}/lib/log.sh"
# shellcheck disable=SC2034
LOG_TAG="backup-restore-test"

die() {
    log_error "$*"
    exit 1
}

cleanup() {
    log_state "Cleaning up containers, network, and temp files..."
    if [ -n "${SQLITE_HOLDER_PID}" ] && kill -0 "${SQLITE_HOLDER_PID}" 2>/dev/null; then
        kill "${SQLITE_HOLDER_PID}" 2>/dev/null || true
        wait "${SQLITE_HOLDER_PID}" 2>/dev/null || true
    fi
    docker rm -f \
        "${PG_SOURCE}" "${PG_RESTORE}" \
        "${MONGO_SOURCE}" "${MONGO_RESTORE}" \
        "${SQLITE_BACKUP}" \
        2>/dev/null || true
    docker network rm "${NETWORK}" 2>/dev/null || true
    rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

# Replace the test credentials with a placeholder in text read from stdin.
# Bash pattern substitution with a quoted pattern matches literally, so no
# character in the credentials needs escaping.
redact_test_secrets() {
    local line
    while IFS= read -r line || [ -n "${line}" ]; do
        line="${line//"${DB_PASS}"/[REDACTED]}"
        line="${line//"${ENC_PASSPHRASE}"/[REDACTED]}"
        printf '%s\n' "${line}"
    done
}

# Print why a database container never passed its readiness check: the last
# client output, the container state, and its most recent log lines.
report_readiness_failure() {
    local container="$1"
    local last_output="$2"
    log_error "Last readiness check output from ${container}:"
    printf '%s\n' "${last_output:-<no output>}" | redact_test_secrets >&2
    log_error "Container state of ${container}:"
    docker inspect \
        --format 'status={{.State.Status}} exit_code={{.State.ExitCode}} oom_killed={{.State.OOMKilled}} restarting={{.State.Restarting}} started_at={{.State.StartedAt}} finished_at={{.State.FinishedAt}} error={{.State.Error}}' \
        "${container}" 2>&1 | redact_test_secrets >&2 || true
    log_error "Last 50 log lines of ${container}:"
    docker logs --tail 50 "${container}" 2>&1 | redact_test_secrets >&2 || true
}

wait_for_postgres() {
    local container="$1"
    local attempts=0
    local max=30
    local last_output=""
    log_info "Waiting for PostgreSQL in ${container} to become ready..."
    until last_output="$(docker exec "${container}" pg_isready -U "${DB_USER}" -d "${DB_NAME}" 2>&1)"; do
        attempts=$((attempts + 1))
        if [ "${attempts}" -ge "${max}" ]; then
            report_readiness_failure "${container}" "${last_output}"
            die "${container} did not become ready after ${max} attempts"
        fi
        sleep 2
    done
    log_info "${container} is ready"
}

wait_for_mongo() {
    local container="$1"
    local attempts=0
    local max=30
    local last_output=""
    log_info "Waiting for MongoDB in ${container} to become ready..."
    # mongosh is shipped in the official mongo image. Authenticate against the
    # admin DB to be sure user provisioning has finished, not just the daemon.
    until last_output="$(docker exec "${container}" mongosh \
        --quiet \
        --username "${DB_USER}" \
        --password "${DB_PASS}" \
        --authenticationDatabase admin \
        --eval "db.adminCommand('ping')" 2>&1)"; do
        attempts=$((attempts + 1))
        if [ "${attempts}" -ge "${max}" ]; then
            report_readiness_failure "${container}" "${last_output}"
            die "${container} did not become ready after ${max} attempts"
        fi
        sleep 2
    done
    log_info "${container} is ready"
}

# Decrypt a tiredofit/db-backup output file and decompress the resulting
# zstd payload. Echoes the absolute path of the final plain dump file.
# Decrypt a tiredofit/db-backup output file and decompress the resulting
# payload. The compressor depends on the database engine: pgsql/sqlite3 use
# zstd (`DEFAULT_COMPRESSION=ZSTD`), but mongo always uses gzip because the
# sidecar invokes `mongodump --gzip` regardless of the compression default.
# Echoes the absolute path of the final plain dump file.
decrypt_and_decompress() {
    local enc_file="$1"
    local compressed="${enc_file%.gpg}"
    local dump_file

    # NOTE: this function returns the dump path on stdout, so all log output
    # must go to stderr to avoid polluting the captured value.
    log_info "Decrypting ${enc_file} with gpg..." >&2
    gpg --batch --passphrase "${ENC_PASSPHRASE}" \
        --output "${compressed}" --decrypt "${enc_file}" >/dev/null 2>&1

    case "${compressed}" in
    *.zst)
        dump_file="${compressed%.zst}"
        log_info "Decompressing ${compressed} with zstd..." >&2
        zstd -df "${compressed}" -o "${dump_file}" >/dev/null
        ;;
    *.gz)
        dump_file="${compressed%.gz}"
        log_info "Decompressing ${compressed} with gzip..." >&2
        gunzip -c "${compressed}" >"${dump_file}"
        ;;
    *)
        die "Unrecognised compression suffix on '${compressed}' (expected .zst or .gz)"
        ;;
    esac

    printf '%s' "${dump_file}"
}

# Locate the encrypted backup file under a directory. tiredofit/db-backup
# always names dumps `<type>_<container>_<db>_<date>.<fmt>.zst.gpg`, plus a
# `latest-…` symlink (which `-type f` skips). Echoes the absolute path of the
# real backup file, or exits non-zero if none is found.
find_backup_file() {
    local dir="$1"
    local files=()
    # SC2312: pipefail is active; find returns 0 even with no results.
    # shellcheck disable=SC2312
    mapfile -t files < <(find "${dir}" -name "*.gpg" -type f | sort)
    [ "${#files[@]}" -gt 0 ] || die "No *.gpg backup file found under ${dir}"
    printf '%s' "${files[0]}"
}

# --- Scenario 1: PostgreSQL --------------------------------------------------

run_postgres_scenario() {
    log_info "=== PostgreSQL backup/restore cycle ==="

    local backup_dir="${WORK_DIR}/pgsql"
    mkdir -p "${backup_dir}"

    log_info "Starting source PostgreSQL (${PG_SOURCE})..."
    docker run -d \
        --name "${PG_SOURCE}" \
        --network "${NETWORK}" \
        -e POSTGRES_DB="${DB_NAME}" \
        -e POSTGRES_USER="${DB_USER}" \
        -e POSTGRES_PASSWORD="${DB_PASS}" \
        "${POSTGRES_IMAGE}" >/dev/null

    wait_for_postgres "${PG_SOURCE}"

    log_info "Inserting sentinel row..."
    docker exec -i -e PGPASSWORD="${DB_PASS}" "${PG_SOURCE}" psql \
        -U "${DB_USER}" -d "${DB_NAME}" >/dev/null <<SQL
CREATE TABLE restore_sentinel (id SERIAL PRIMARY KEY, value TEXT NOT NULL);
INSERT INTO restore_sentinel (value) VALUES ('${SENTINEL}');
SQL

    log_info "Running tiredofit/db-backup (pgsql)..."
    docker run --rm \
        --network "${NETWORK}" \
        -e USER_DBBACKUP="${HOST_UID}" \
        -e GROUP_DBBACKUP="${HOST_GID}" \
        -e CONTAINER_NAME="backup-test-pg-backup" \
        -e CONTAINER_ENABLE_MONITORING=FALSE \
        -e CONTAINER_ENABLE_SCHEDULING=FALSE \
        -e MODE=MANUAL \
        -e MANUAL_RUN_FOREVER=FALSE \
        -e ENABLE_NOTIFICATIONS=FALSE \
        -e DEFAULT_CHECKSUM=SHA1 \
        -e DEFAULT_COMPRESSION=ZSTD \
        -e DEFAULT_ENCRYPT=TRUE \
        -e DEFAULT_ENCRYPT_PASSPHRASE="${ENC_PASSPHRASE}" \
        -e DB01_TYPE=pgsql \
        -e DB01_HOST="${PG_SOURCE}" \
        -e DB01_NAME="${DB_NAME}" \
        -e DB01_USER="${DB_USER}" \
        -e DB01_PORT=5432 \
        -e DB01_PASS="${DB_PASS}" \
        -v "${backup_dir}:/backup" \
        "${DB_BACKUP_IMAGE}" \
        backup-now >/dev/null

    local enc_file dump_file
    enc_file="$(find_backup_file "${backup_dir}")"
    log_info "Backup file: ${enc_file}"
    dump_file="$(decrypt_and_decompress "${enc_file}")"
    log_info "Dump ready: ${dump_file}"

    log_info "Verifying plain-text pg_dump structure..."
    grep -q '^-- PostgreSQL database dump' "${dump_file}" ||
        die "dump file does not contain the expected PostgreSQL dump header"
    grep -q 'restore_sentinel' "${dump_file}" ||
        die "dump file does not reference the expected sentinel table"

    log_info "Starting restore-target PostgreSQL (${PG_RESTORE})..."
    docker run -d \
        --name "${PG_RESTORE}" \
        --network "${NETWORK}" \
        -e POSTGRES_DB="${DB_NAME}" \
        -e POSTGRES_USER="${DB_USER}" \
        -e POSTGRES_PASSWORD="${DB_PASS}" \
        "${POSTGRES_IMAGE}" >/dev/null

    wait_for_postgres "${PG_RESTORE}"

    log_info "Restoring dump with psql..."
    docker cp "${dump_file}" "${PG_RESTORE}:/tmp/restore.sql"
    docker exec -e PGPASSWORD="${DB_PASS}" "${PG_RESTORE}" psql \
        -U "${DB_USER}" -d "${DB_NAME}" \
        --set ON_ERROR_STOP=on \
        -f /tmp/restore.sql >/dev/null

    log_info "Verifying sentinel row in restored database..."
    local restored
    restored=$(docker exec -e PGPASSWORD="${DB_PASS}" "${PG_RESTORE}" psql \
        -U "${DB_USER}" -d "${DB_NAME}" -t -A -c \
        "SELECT COUNT(*) FROM restore_sentinel WHERE value = '${SENTINEL}';")
    [ "${restored}" = "1" ] ||
        die "PostgreSQL sentinel mismatch after restore (expected 1, got '${restored}')"

    docker rm -f "${PG_SOURCE}" "${PG_RESTORE}" >/dev/null 2>&1 || true

    log_info "PostgreSQL scenario PASSED"
}

# --- Scenario 2: MongoDB -----------------------------------------------------

run_mongo_scenario() {
    log_info "=== MongoDB backup/restore cycle ==="

    local backup_dir="${WORK_DIR}/mongo"
    mkdir -p "${backup_dir}"

    log_info "Starting source MongoDB (${MONGO_SOURCE})..."
    docker run -d \
        --name "${MONGO_SOURCE}" \
        --network "${NETWORK}" \
        -e MONGO_INITDB_ROOT_USERNAME="${DB_USER}" \
        -e MONGO_INITDB_ROOT_PASSWORD="${DB_PASS}" \
        "${MONGO_IMAGE}" >/dev/null

    wait_for_mongo "${MONGO_SOURCE}"

    log_info "Inserting sentinel document..."
    docker exec -i "${MONGO_SOURCE}" mongosh \
        --quiet \
        --username "${DB_USER}" \
        --password "${DB_PASS}" \
        --authenticationDatabase admin \
        "${DB_NAME}" >/dev/null <<JS
db.restore_sentinel.insertOne({ value: "${SENTINEL}" });
JS

    log_info "Running tiredofit/db-backup (mongo)..."
    docker run --rm \
        --network "${NETWORK}" \
        -e USER_DBBACKUP="${HOST_UID}" \
        -e GROUP_DBBACKUP="${HOST_GID}" \
        -e CONTAINER_NAME="backup-test-mongo-backup" \
        -e CONTAINER_ENABLE_MONITORING=FALSE \
        -e CONTAINER_ENABLE_SCHEDULING=FALSE \
        -e MODE=MANUAL \
        -e MANUAL_RUN_FOREVER=FALSE \
        -e ENABLE_NOTIFICATIONS=FALSE \
        -e DEFAULT_CHECKSUM=SHA1 \
        -e DEFAULT_COMPRESSION=ZSTD \
        -e DEFAULT_ENCRYPT=TRUE \
        -e DEFAULT_ENCRYPT_PASSPHRASE="${ENC_PASSPHRASE}" \
        -e DB01_TYPE=mongo \
        -e DB01_HOST="${MONGO_SOURCE}" \
        -e DB01_NAME="${DB_NAME}" \
        -e DB01_USER="${DB_USER}" \
        -e DB01_PORT=27017 \
        -e DB01_PASS="${DB_PASS}" \
        -e DB01_AUTH=admin \
        -v "${backup_dir}:/backup" \
        "${DB_BACKUP_IMAGE}" \
        backup-now >/dev/null

    local enc_file dump_file
    enc_file="$(find_backup_file "${backup_dir}")"
    log_info "Backup file: ${enc_file}"
    dump_file="$(decrypt_and_decompress "${enc_file}")"
    log_info "Dump ready: ${dump_file}"

    log_info "Verifying mongodump archive header..."
    # mongodump --archive files start with the magic bytes "8199e26d" (LE) per
    # the BSON archive format spec. Check the magic to ensure the file is a
    # well-formed mongodump archive and not a partial / corrupt download.
    local magic
    magic=$(head -c 4 "${dump_file}" | od -An -tx1 | tr -d ' \n')
    [ "${magic}" = "6de29981" ] ||
        die "dump file does not have a valid mongodump archive header (got '${magic}')"

    log_info "Starting restore-target MongoDB (${MONGO_RESTORE})..."
    docker run -d \
        --name "${MONGO_RESTORE}" \
        --network "${NETWORK}" \
        -e MONGO_INITDB_ROOT_USERNAME="${DB_USER}" \
        -e MONGO_INITDB_ROOT_PASSWORD="${DB_PASS}" \
        "${MONGO_IMAGE}" >/dev/null

    wait_for_mongo "${MONGO_RESTORE}"

    log_info "Restoring dump with mongorestore..."
    docker cp "${dump_file}" "${MONGO_RESTORE}:/tmp/restore.archive"
    docker exec "${MONGO_RESTORE}" mongorestore \
        --username "${DB_USER}" \
        --password "${DB_PASS}" \
        --authenticationDatabase admin \
        --drop \
        --archive=/tmp/restore.archive >/dev/null 2>&1

    log_info "Verifying sentinel document in restored database..."
    local restored
    restored=$(docker exec "${MONGO_RESTORE}" mongosh \
        --quiet \
        --username "${DB_USER}" \
        --password "${DB_PASS}" \
        --authenticationDatabase admin \
        "${DB_NAME}" \
        --eval "db.restore_sentinel.countDocuments({ value: '${SENTINEL}' })" |
        tr -d '[:space:]')
    [ "${restored}" = "1" ] ||
        die "MongoDB sentinel mismatch after restore (expected 1, got '${restored}')"

    docker rm -f "${MONGO_SOURCE}" "${MONGO_RESTORE}" >/dev/null 2>&1 || true

    log_info "MongoDB scenario PASSED"
}

# --- Scenario 3: SQLite (home-assistant-db-backup / memos-db-backup) --------
#
# This scenario intentionally mirrors production settings for BOTH sqlite3
# consumers rather than a generic "any UID will do" smoke test:
#
#   * USER_DBBACKUP=0 / GROUP_DBBACKUP=0 (root) — the actual value both
#     home-assistant-db-backup and memos-db-backup use in
#     services/*/compose.yaml, not the invoking user's own UID/GID.
#   * A live, un-checkpointed WAL sidecar file at backup time (Memos runs
#     SQLite in WAL mode continuously). SQLite checkpoints (merges) the -wal
#     file back into the main database when the *last* connection closes,
#     regardless of wal_autocheckpoint — that pragma only disables the
#     separate size-triggered automatic checkpoint. So the setup session's
#     sqlite3 connection is kept open in the background (via `.shell sleep`)
#     for the duration of the backup, exactly matching the file layout
#     db-backup sees against a running Memos instance.
#   * A BLOB attachment column (Memos 0.30 stores uploaded attachments as
#     SQLite blobs in the same database file), verified byte-for-byte.
#   * The exact resource-limit / hardening flags used by the compose sidecar
#     (network none, no-new-privileges, memory limit, PID limit).
#   * Single-artifact, checksum, symlink, ownership, and log-marker
#     evidence — see the module header for the full list.
run_sqlite_scenario() {
    log_info "=== SQLite backup/restore cycle (home-assistant / memos pattern) ==="

    local src_dir="${WORK_DIR}/sqlite_src"
    local backup_dir="${WORK_DIR}/sqlite_backup"
    local restore_dir="${WORK_DIR}/sqlite_restore"
    mkdir -p "${src_dir}" "${backup_dir}" "${restore_dir}"

    local src_db="${src_dir}/${DB_NAME}.db"

    # Synthetic binary "attachment" — arbitrary random bytes, not real data.
    # Captured up-front so the restored copy can be compared byte-for-byte.
    local blob_hex
    blob_hex=$(openssl rand -hex 128 | tr '[:lower:]' '[:upper:]')

    log_info "Creating source SQLite database in WAL mode with representative memo/attachment rows..."
    # SQLite performs a full checkpoint (merging the -wal file back into the
    # main database) when the LAST connection to a database file closes,
    # regardless of wal_autocheckpoint — that pragma only disables the
    # separate size-triggered automatic checkpoint during active use. A
    # short-lived `sqlite3 db <<SQL ... SQL` session that closes its
    # connection as soon as the heredoc ends would therefore checkpoint the
    # -wal file away before the backup ever runs, silently testing an idle,
    # already-checkpointed database instead of the live-WAL state a running
    # Memos process actually presents to db-backup.
    #
    # To keep the connection genuinely open (simulating a live Memos
    # process), the setup statements are followed by `.shell sleep`, and the
    # whole sqlite3 session is backgrounded. Its PID is tracked in the
    # global SQLITE_HOLDER_PID so it can be terminated as soon as the backup
    # and its restore/verification no longer need the live WAL, and so
    # cleanup() can still terminate it if the script exits abnormally before
    # that point.
    sqlite3 "${src_db}" <<SQL &
.bail on
PRAGMA journal_mode=WAL;
PRAGMA wal_autocheckpoint=0;
CREATE TABLE restore_sentinel (id INTEGER PRIMARY KEY AUTOINCREMENT, value TEXT NOT NULL);
INSERT INTO restore_sentinel (value) VALUES ('${SENTINEL}');
CREATE TABLE memo (id INTEGER PRIMARY KEY AUTOINCREMENT, content TEXT NOT NULL, created_ts INTEGER NOT NULL);
INSERT INTO memo (content, created_ts) VALUES ('Synthetic test memo body ${SENTINEL}', strftime('%s', 'now'));
CREATE TABLE resource (id INTEGER PRIMARY KEY AUTOINCREMENT, memo_id INTEGER NOT NULL, filename TEXT NOT NULL, blob BLOB NOT NULL);
INSERT INTO resource (memo_id, filename, blob) VALUES (1, 'synthetic-attachment.bin', X'${blob_hex}');
.shell sleep 60
SQL
    SQLITE_HOLDER_PID=$!

    log_info "Waiting for a live, non-empty -wal file (holder PID ${SQLITE_HOLDER_PID})..."
    local wal_wait_attempts=0
    local wal_wait_max=50
    while [ ! -s "${src_db}-wal" ]; do
        wal_wait_attempts=$((wal_wait_attempts + 1))
        if ! kill -0 "${SQLITE_HOLDER_PID}" 2>/dev/null; then
            die "sqlite3 holder process (PID ${SQLITE_HOLDER_PID}) exited before a -wal file appeared"
        fi
        if [ "${wal_wait_attempts}" -ge "${wal_wait_max}" ]; then
            die "timed out waiting for a live -wal file at ${src_db}-wal"
        fi
        sleep 0.2
    done
    log_info "Confirmed live -wal sidecar file is present at backup time: ${src_db}-wal"

    log_info "Running tiredofit/db-backup (sqlite3, root-owned output, hardened flags)..."
    # SQLite doesn't need a server; mount the whole source directory
    # read-only (main db file + -wal/-shm sidecars) into the backup
    # container, mirroring the home-assistant / memos compose setup exactly,
    # including the exact hardening flags applied to memos-db-backup:
    # network none, no-new-privileges, a memory limit, and a PID limit.
    # USER_DBBACKUP=0 / GROUP_DBBACKUP=0 matches both production sidecars —
    # not the invoking user's own UID/GID — because the ./backups/db-backup
    # output directory is freshly created by Docker/Podman on first run and
    # is never chowned away from root by any init container, so root:root
    # is both the actual and the intended owner for this dataset.
    local run_exit
    set +e
    docker run \
        --name "${SQLITE_BACKUP}" \
        --network none \
        --memory 1024m \
        --pids-limit 100 \
        --security-opt no-new-privileges:true \
        -e USER_DBBACKUP=0 \
        -e GROUP_DBBACKUP=0 \
        -e CONTAINER_NAME="${SQLITE_BACKUP}" \
        -e CONTAINER_ENABLE_MONITORING=FALSE \
        -e CONTAINER_ENABLE_SCHEDULING=FALSE \
        -e MODE=MANUAL \
        -e MANUAL_RUN_FOREVER=FALSE \
        -e ENABLE_NOTIFICATIONS=FALSE \
        -e DEFAULT_CHECKSUM=SHA1 \
        -e DEFAULT_COMPRESSION=ZSTD \
        -e DEFAULT_CLEANUP_TIME=2880 \
        -e DEFAULT_ENCRYPT=TRUE \
        -e DEFAULT_ENCRYPT_PASSPHRASE="${ENC_PASSPHRASE}" \
        -e DB01_TYPE=sqlite3 \
        -e DB01_HOST="/db/${DB_NAME}.db" \
        -v "${src_dir}:/db:ro" \
        -v "${backup_dir}:/backup" \
        "${DB_BACKUP_IMAGE}" \
        backup-now >"${WORK_DIR}/sqlite_backup_run.log" 2>&1
    run_exit=$?
    set -e
    if [ "${run_exit}" -ne 0 ]; then
        local run_log
        run_log="$(<"${WORK_DIR}/sqlite_backup_run.log")"
        die "sqlite backup container exited ${run_exit} (expected 0); log follows:${run_log}"
    fi

    log_info "Inspecting container logs for the completion marker..."
    grep -qE 'Backup [0-9]+ routines finish time.*exit code 0' < <(docker logs "${SQLITE_BACKUP}" 2>&1) ||
        die "db-backup completion marker not found in container logs"

    docker rm "${SQLITE_BACKUP}" >/dev/null 2>&1 || true

    log_info "Verifying artifact count, checksum, symlink, and root ownership..."
    docker run --rm \
        --network none \
        -e HOST_UID="${HOST_UID}" \
        -e HOST_GID="${HOST_GID}" \
        -v "${backup_dir}:/backup" \
        --entrypoint /bin/sh \
        "${DB_BACKUP_IMAGE}" \
        -c '
            set -eu
            count=$(find /backup -name "*.gpg" -type f | wc -l | tr -d " ")
            [ "${count}" = "1" ] || {
                printf "expected exactly one *.gpg backup artifact, found %s\n" "${count}" >&2
                exit 1
            }
            artifact=$(find /backup -name "*.gpg" -type f | head -n1)
            checksum=$(find /backup -name "*.sha1" -type f | head -n1)
            latest=$(find /backup -name "latest-*" -type l | head -n1)
            [ -n "${checksum}" ] || {
                printf "%s\n" "no *.sha1 checksum sidecar file found" >&2
                exit 1
            }
            [ -n "${latest}" ] || {
                printf "%s\n" "no latest-* symlink found alongside the backup artifact" >&2
                exit 1
            }
            expected=$(awk "{print \$1}" "${checksum}")
            actual=$(sha1sum "${artifact}" | awk "{print \$1}")
            [ "${expected}" = "${actual}" ] || {
                printf "%s\n" "SHA1 checksum mismatch" >&2
                exit 1
            }
            [ "$(readlink -f "${latest}")" = "$(readlink -f "${artifact}")" ] || {
                printf "%s\n" "latest-* symlink does not resolve to the backup artifact" >&2
                exit 1
            }
            owner=$(stat -c "%u:%g" "${artifact}")
            [ "${owner}" = "0:0" ] || {
                printf "expected backup artifact owned 0:0, got %s\n" "${owner}" >&2
                exit 1
            }
            chown -R "${HOST_UID}:${HOST_GID}" /backup
        '

    local enc_file dump_file
    enc_file="$(find_backup_file "${backup_dir}")"
    log_info "Backup file: ${enc_file}"

    dump_file="$(decrypt_and_decompress "${enc_file}")"
    log_info "Dump ready: ${dump_file}"

    log_info "Verifying SQLite backup magic bytes..."
    # tiredofit/db-backup for sqlite3 uses the SQLite Online Backup API
    # (sqlite3 .backup), producing a *binary* SQLite database file — not a
    # plain-text .dump. Validate by checking the SQLite file magic header
    # ("SQLite format 3\0", per https://www.sqlite.org/fileformat.html).
    local magic
    magic=$(head -c 15 "${dump_file}")
    [ "${magic}" = "SQLite format 3" ] ||
        die "dump file does not have a valid SQLite database header"

    log_info "Restoring dump into a fresh SQLite database..."
    local restore_db="${restore_dir}/${DB_NAME}.db"
    cp "${dump_file}" "${restore_db}"

    log_info "Running PRAGMA integrity_check on the restored database..."
    local integrity
    integrity=$(sqlite3 "${restore_db}" "PRAGMA integrity_check;")
    [ "${integrity}" = "ok" ] ||
        die "restored SQLite db failed integrity_check (got '${integrity}')"

    log_info "Verifying sentinel and representative memo row in restored database..."
    local restored restored_memo
    restored=$(sqlite3 "${restore_db}" \
        "SELECT COUNT(*) FROM restore_sentinel WHERE value = '${SENTINEL}';")
    [ "${restored}" = "1" ] ||
        die "SQLite sentinel mismatch after restore (expected 1, got '${restored}')"

    restored_memo=$(sqlite3 "${restore_db}" \
        "SELECT COUNT(*) FROM memo WHERE content = 'Synthetic test memo body ${SENTINEL}';")
    [ "${restored_memo}" = "1" ] ||
        die "restored memo row not found or content mismatch (expected 1, got '${restored_memo}')"

    log_info "Verifying restored attachment blob matches the original byte-for-byte..."
    local restored_blob_hex
    restored_blob_hex=$(sqlite3 "${restore_db}" "SELECT hex(blob) FROM resource WHERE id = 1;")
    [ "${restored_blob_hex}" = "${blob_hex}" ] ||
        die "restored attachment blob does not match the original (hex mismatch)"

    log_info "Releasing the held sqlite3 connection (PID ${SQLITE_HOLDER_PID})..."
    kill "${SQLITE_HOLDER_PID}" 2>/dev/null || true
    wait "${SQLITE_HOLDER_PID}" 2>/dev/null || true
    SQLITE_HOLDER_PID=""

    log_info "SQLite scenario (home-assistant / memos pattern) PASSED"
}

# --- Run all scenarios -------------------------------------------------------

log_state "Creating Docker test network..."
docker network create "${NETWORK}" >/dev/null

run_postgres_scenario
run_mongo_scenario
run_sqlite_scenario

log_result "full backup/restore cycle passed for pgsql, mongo, and sqlite3"
