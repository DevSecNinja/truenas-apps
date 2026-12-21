#!/usr/bin/env bats
# Offline checks of the Hermes state.db backup: the wrapper stays TREK's
# verified wrapper, hermes-init refuses a missing passphrase, and the sidecar
# keeps its isolation and output invariants. Reads tracked files only.

setup_file() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    COMPOSE="${REPO_ROOT}/services/hermes/compose.yaml"
    export REPO_ROOT COMPOSE
    command -v yq >/dev/null
}

q() {
    yq -r "$1" "${COMPOSE}"
}

# Runs hermes-init's command against a scratch ./data that already holds
# config.yaml, so only the secret gate executes.
run_init() {
    local data="${BATS_TEST_TMPDIR}/data" script
    mkdir -p "${data}"
    : >"${data}/config.yaml"
    script="$(q '.services."hermes-init".command[2]')"
    script="${script//\$\$/\$}"
    script="${script//\/data\//${data}/}"
    run env -i PATH="${PATH}" "$@" sh -ec "${script}"
}

valid_secrets=(
    DOMAINNAME=example.invalid
    HERMES_OIDC_CLIENT_ID=hermes-test-client
    HERMES_OIDC_CLIENT_SECRET=hermes-test-only-secret
    DB_ENC_PASSPHRASE=hermes-test-only-passphrase
)

@test "backup.sh is TREK's verified wrapper with only the Hermes names changed" {
    # tests/trek/integration/backup.bats covers the wrapper's behaviour; this
    # keeps that coverage valid for Hermes.
    run diff -u \
        <(sed -e 's/TREK/Hermes/g' \
            -e 's/trek-backup\./hermes-backup./' \
            -e 's/sqlite3_travel_/sqlite3_state_/g' \
            -e "s/'users','trips'/'sessions','messages'/" \
            "${REPO_ROOT}/services/trek/config/backup.sh") \
        "${REPO_ROOT}/services/hermes/config/backup/backup.sh"
    [ "${status}" -eq 0 ] || {
        echo "${output}"
        return 1
    }
}

@test "hermes-init accepts a complete secret set" {
    run_init "${valid_secrets[@]}"
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
}

@test "hermes-init refuses a missing or placeholder backup passphrase" {
    local value
    run_init "${valid_secrets[@]:0:3}"
    [ "${status}" -eq 1 ]
    [ "${output}" = "ERROR: Hermes requires a populated DB_ENC_PASSPHRASE" ]
    for value in "" GENERATE CHANGE_ME; do
        run_init "${valid_secrets[@]:0:3}" "DB_ENC_PASSPHRASE=${value}"
        [ "${status}" -eq 1 ]
        [ "${output}" = "ERROR: Hermes requires a populated DB_ENC_PASSPHRASE" ]
    done
}

@test "the backup sidecar is offline and reads state.db without write access" {
    local svc='.services."hermes-db-backup"'
    [ "$(q "${svc}.network_mode")" = "none" ]
    [ "$(q "${svc}.depends_on.hermes.condition")" = "service_healthy" ]
    [ "$(q "${svc}.volumes | join(\",\")")" = "./data:/hermes-data:ro,./backups/db-backup:/backup,./config/backup:/hermes-backup:ro" ]
    [ "$(q "${svc}.environment.DB01_TYPE")" = "sqlite3" ]
    [ "$(q "${svc}.environment.DB01_HOST")" = "/hermes-data/state.db" ]
}

@test "the backup sidecar encrypts and leaves retention to the verifying wrapper" {
    local svc='.services."hermes-db-backup"'
    [ "$(q "${svc}.container_name")" = "hermes-db-backup" ]
    [ "$(q "${svc}.command | join(\" \")")" = "bash /hermes-backup/backup.sh" ]
    [ "$(q "${svc}.environment.DEFAULT_ENCRYPT")" = "TRUE" ]
    # shellcheck disable=SC2016 # Literal Compose interpolation.
    [ "$(q "${svc}.environment.DEFAULT_ENCRYPT_PASSPHRASE")" = '${DB_ENC_PASSPHRASE:-}' ]
    [ "$(q "${svc}.environment.DEFAULT_COMPRESSION")" = "ZSTD" ]
    [ "$(q "${svc}.environment.DEFAULT_CHECKSUM")" = "SHA1" ]
    # v4 prunes before the wrapper verifies the new pair.
    [ "$(q "${svc}.environment | has(\"DEFAULT_CLEANUP_TIME\")")" = "false" ]
    q "${svc}.labels[]" | grep -Fxq 'dccd.backup-jobs=01'
}

@test "the backup runs as the svc-app-hermes identity from the app registry" {
    local id
    id="$(jq -r '.apps.hermes.account_id' "${REPO_ROOT}/truenas-apps.json")"
    [ "${id}" = "3143" ]
    q '.services."hermes-db-backup".environment.CONTAINER_INIT_PRE_COMMAND' |
        grep -Fq "adduser -D -H -u ${id} -G hermesbackup hermesbackup"
}
