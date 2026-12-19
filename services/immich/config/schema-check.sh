#!/bin/sh
# Post-rollout database schema check for Immich.
#
# Runs `immich-admin schema-check` once after immich-server is healthy (so its
# startup migrations have run). The command always exits 0 and only prints a
# report, so this wrapper requires both success lines verbatim and fails closed
# on anything else: pending or deleted migrations, schema drift, or an error
# such as a database connection failure.
#
# On success it creates a marker for the container healthcheck and stays up as
# a status holder, so `docker compose up --wait` (and dccd.sh) see a healthy
# container. On failure it exits non-zero, which fails the Immich deploy.
set -eu

marker="${SCHEMA_CHECK_MARKER:-/tmp/immich-schema-check.ok}"
rm -f "${marker}"

status=0
report=$(immich-admin schema-check 2>&1) || status=$?
printf '%s\n' "${report}"

if [ "${status}" -ne 0 ]; then
    echo "ERROR: immich-admin schema-check exited with status ${status}" >&2
    exit 1
fi

missing=""
for expected in "Migrations are up to date" "No schema drift detected"; do
    if ! printf '%s\n' "${report}" | grep -Fqx -- "${expected}"; then
        missing="${missing}${missing:+, }${expected}"
    fi
done

if [ -n "${missing}" ]; then
    echo "ERROR: Immich database schema check failed (missing: ${missing}); see the report above" >&2
    exit 1
fi

: >"${marker}"
echo "Immich database schema check passed"

if [ "${SCHEMA_CHECK_HOLD:-1}" = "1" ]; then
    exec sleep infinity
fi
