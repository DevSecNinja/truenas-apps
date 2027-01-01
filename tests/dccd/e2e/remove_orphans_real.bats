#!/usr/bin/env bats
# E2E tests: `up --remove-orphans` removes a service deleted from an app's
# Compose file, but keeps profile-disabled services and exited one-shots.
#
# Skip locally unless DCCD_E2E=1 is set.

PROJECT=e2e-orphans

setup() {
    load '../helpers/common'
    common_setup

    if [ "${GITHUB_ACTIONS:-}" != "true" ] && [ "${DCCD_E2E:-}" != "1" ]; then
        return 0
    fi

    rm -rf "${MOCK_BIN}"
    export PATH="${ORIGINAL_PATH:-${PATH}}"

    mkdir -p "${BASE_DIR}/services/${PROJECT}"
    write_compose with-extra

    cd "${BASE_DIR}"
    git init --quiet
    git config user.email "test@test.local"
    git config user.name "Test"
    git add -A
    git commit --quiet -m "init"

    DCCD="${REPO_ROOT}/scripts/dccd.sh"
}

teardown() {
    # Setup created nothing when the test is skipped; never touch Docker then.
    if [ "${GITHUB_ACTIONS:-}" = "true" ] || [ "${DCCD_E2E:-}" = "1" ]; then
        docker compose -f "${BASE_DIR}/services/${PROJECT}/compose.yaml" \
            --project-name "${PROJECT}" --profile optional down 2>/dev/null || true
        docker ps -aq --filter "label=com.docker.compose.project=${PROJECT}" 2>/dev/null |
            xargs -r docker rm -f 2>/dev/null || true
    fi
    common_teardown
}

# Write the app's Compose file: a web service that waits for a one-shot init
# service, a profile-gated optional service and, with "with-extra", an extra
# service that the second deployment removes from the file.
write_compose() {
    local service
    {
        printf '%s\n' '---' 'services:'
        printf '%s\n' '  init:' \
            '    image: docker.io/library/busybox:stable' \
            '    command: ["true"]' \
            '    restart: "no"'
        for service in web optional extra; do
            if [ "${service}" = extra ] && [ "$1" != with-extra ]; then
                continue
            fi
            printf '%s\n' "  ${service}:" \
                '    image: docker.io/library/busybox:stable' \
                '    command: ["sh", "-c", "touch /tmp/healthy && sleep 300"]' \
                '    healthcheck:' \
                '      test: ["CMD", "test", "-f", "/tmp/healthy"]' \
                '      interval: 2s' \
                '      timeout: 3s' \
                '      retries: 5'
            case "${service}" in
            web)
                printf '%s\n' '    depends_on:' \
                    '      init:' \
                    '        condition: service_completed_successfully'
                ;;
            optional)
                printf '%s\n' '    profiles: ["optional"]'
                ;;
            esac
        done
    } >"${BASE_DIR}/services/${PROJECT}/compose.yaml"
}

service_containers() {
    docker ps -aq --filter "label=com.docker.compose.project=${PROJECT}" \
        --filter "label=com.docker.compose.service=$1"
}

@test "e2e_remove_orphans: a deleted service is removed; profile-disabled and exited one-shot services are kept" {
    if [ "${GITHUB_ACTIONS:-}" != "true" ] && [ "${DCCD_E2E:-}" != "1" ]; then
        skip "E2E tests are skipped locally — set DCCD_E2E=1 to run"
    fi
    # common_setup disables errexit; every assertion below must count.
    set -e

    docker pull docker.io/library/busybox:stable

    # First run enables the optional profile so every service has a container.
    run env COMPOSE_PROFILES=optional bash "${DCCD}" -d "${BASE_DIR}" -f -n
    assert_success
    local service
    for service in init web optional extra; do
        run service_containers "${service}"
        assert_success
        assert_output
    done

    # Drop the extra service, then deploy without the optional profile.
    write_compose without-extra
    run env -u COMPOSE_PROFILES bash "${DCCD}" -d "${BASE_DIR}" -f -n
    assert_success
    assert_output --partial "removed container ${PROJECT}-extra-1"
    refute_output --partial "removed container ${PROJECT}-optional-1"
    refute_output --partial "removed container ${PROJECT}-init-1"

    run service_containers extra
    assert_output ""
    for service in init web optional; do
        run service_containers "${service}"
        assert_success
        assert_output
    done
    run docker inspect --format '{{.State.Status}}' "${PROJECT}-init-1"
    assert_output exited
}
