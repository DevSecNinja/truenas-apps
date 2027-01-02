#!/usr/bin/env bats
# Integration test: the hourly cron run reports success to Gatus even when
# main has no new commits, so the docker-compose-cd heartbeat can be short.

load '../helpers/diagnostics'

setup_file() {
    diagnostics_require_helpers
}

setup() {
    diagnostics_setup
    [ "${UID}" -ne 0 ] || skip "the pull pre-flight needs a non-root user"
    mkdir -p "${BASE_DIR}/.git" "${BASE_DIR}/services/alpha" "${BASE_DIR}/services/gatus" "${BASE_DIR}/services/shared/env"
    printf 'services:\n  web:\n    image: synthetic.invalid/web:test\n' >"${BASE_DIR}/services/alpha/compose.yaml"
    # No -G on the cron line: dccd.sh falls back to the decrypted gatus .env.
    printf '%s\n' 'GATUS_CD_TOKEN=synthetic-token' 'GATUS_URL=https://gatus.example.invalid' >"${BASE_DIR}/services/gatus/.env"
    create_mock id 0 "${UID}"
    create_mock date 0 1000
    # shellcheck disable=SC2016 # Expansion occurs inside the generated PATH stubs.
    printf '%s\n' '#!/bin/bash' 'printf "%s\n" "$*" >> "${MOCK_LOG}/git.calls"' \
        'case " $* " in *" rev-parse "*) echo 1111111111111111111111111111111111111111 ;; esac' \
        'exit 0' >"${MOCK_BIN}/git"
    # shellcheck disable=SC2016
    printf '%s\n' '#!/bin/bash' 'printf "%s\n" "$*" >> "${MOCK_LOG}/docker.calls"' \
        'case " $* " in *" ps "*) echo 0123456789ab ;; esac' 'exit 0' >"${MOCK_BIN}/docker"
    # shellcheck disable=SC2016
    printf '%s\n' '#!/bin/bash' '[[ "$1" == docker ]] || exit 99' 'exec "$@"' >"${MOCK_BIN}/sudo"
    chmod +x "${MOCK_BIN}/git" "${MOCK_BIN}/docker" "${MOCK_BIN}/sudo"
    # common_setup disables errexit; every assertion below must count.
    set -e
}

teardown() {
    common_teardown
}

@test "hourly cron run with nothing to deploy reports success to Gatus" {
    run env -u DCCD_TESTING -u BASH_ENV -u ENV -u COMPOSE_PROFILES -u GATUS_CD_TOKEN \
        HOME="${BASE_DIR}" TMPDIR="${BASE_DIR}" LC_ALL=C \
        bash "${REPO_ROOT}/scripts/dccd.sh" -d "${BASE_DIR}" -x shared -t -q
    assert_success
    assert_mock_not_called sops
    run grep -c "compose" "${MOCK_LOG}/docker.calls"
    assert_output 0
    assert_mock_called_with curl "https://gatus.example.invalid/api/v1/endpoints/Webhooks_docker-compose-cd/external?success=true&duration="
}
