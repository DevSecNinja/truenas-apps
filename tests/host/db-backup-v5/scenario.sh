#!/bin/bash
# Host test: nfrastack/db-backup v5 backup, AGE decrypt and restore on the real
# server. Runs the CI test, scripts/gha-backup-restore-test-v5.sh, once per
# step with the host test name prefix, label and scratch directory. Start it
# with tests/host/run.sh, never directly.
# requires: curl sha256sum tar zstd sqlite3 openssl jq sha1sum
set -euo pipefail

: "${HOSTTEST_REPO_ROOT:?start this scenario with tests/host/run.sh}"
script="${HOSTTEST_REPO_ROOT}/scripts/gha-backup-restore-test-v5.sh"

export V5_PREFIX="${HOSTTEST_PREFIX}"
export V5_LABEL="${HOSTTEST_LABEL}"
export V5_WORK_BASE="${HOSTTEST_SCRATCH}"
export V5_LOG_DIR="${HOSTTEST_SCRATCH}/logs"
# run.sh runs as root; a fixed non-root UID that no service uses keeps the
# non-root PostgreSQL path under test.
export V5_BACKUP_UID="3999:3999"

sed -nE 's/^[A-Z0-9_]+_IMAGE="([^"]+)"$/hosttest-image \1/p' "${script}"

rc=0
# timeout signals this shell and the running step together. With a trap set,
# bash waits for the step to finish its own Docker cleanup before exiting.
trap 'echo "hosttest-step interrupted FAIL"; exit 143' TERM INT
for step in postgres sqlite consistency; do
    if bash "${script}" "${step}"; then
        echo "hosttest-step ${step} PASS"
    else
        echo "hosttest-step ${step} FAIL"
        rc=1
    fi
done
exit "${rc}"
