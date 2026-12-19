#!/usr/bin/env bats
# Integration tests: an app whose external network is created by an app that
# deploys later in the same run is retried once after the remaining apps.

load '../helpers/diagnostics'

setup_file() {
    diagnostics_require_helpers
}

setup() {
    diagnostics_setup
    NO_PULL=1
    NETWORK_MARKER="${BASE_DIR}/immich-backend.created"
    export NETWORK_MARKER
    # `up` of the consumer (alloy) fails until the owner (immich) has created
    # the network. Every other Compose call succeeds; `config --services`
    # returns a service so the app is not skipped as profile-only.
    cat >"${MOCK_BIN}/docker" <<'MOCK'
#!/bin/bash
echo "$@" >>"${MOCK_LOG}/docker.calls"
case " $* " in
*" config --services "*) echo web ;;
*alloy*" up -d "*)
    if [ ! -f "${NETWORK_MARKER}" ]; then
        echo 'network immich-backend declared as external, but could not be found'
        exit 1
    fi
    echo 'Container alloy-1 Recreated'
    ;;
*immich*" up -d "*) touch "${NETWORK_MARKER}" ;;
esac
exit 0
MOCK
    chmod +x "${MOCK_BIN}/docker"
    # common_setup disables errexit; restore it so every assertion counts.
    set -e
}

teardown() {
    common_teardown
}

add_truenas_app() {
    local app=$1
    local rendered="${TRUENAS_APPS_BASE}/${app}/versions/1.0/templates/rendered"
    mkdir -p "${BASE_DIR}/services/${app}" "${rendered}"
    touch "${BASE_DIR}/services/${app}/compose.yaml" "${rendered}/docker-compose.yaml"
}

add_compose_app() {
    mkdir -p "${BASE_DIR}/services/$1"
    touch "${BASE_DIR}/services/$1/compose.yaml"
}

up_count() {
    grep -c -- "$1.* up -d " "${MOCK_LOG}/docker.calls"
}

@test "truenas mode: consumer deployed before its network owner is retried and succeeds" {
    TRUENAS=1
    TRUENAS_APPS_BASE="${BASE_DIR}/truenas-config"
    add_truenas_app alloy
    add_truenas_app immich

    redeploy_truenas_apps >"${BASE_DIR}/log" 2>&1 || return

    assert_equal "${_DEPLOY_ERRORS}" 0
    assert_equal "${_DEPLOY_ATTEMPTED}" 2
    assert_equal "${#_DEPLOY_FAILED_APPS[@]}" 0
    assert_equal "${#_DEPLOY_DEFERRED[@]}" 0
    assert_equal "${_DEPLOY_RETRY_PASS}" 0
    # The retry runs in the current shell, so its restart count is kept.
    assert_equal "${_DEPLOY_RESTARTED}" 1
    assert_equal "$(up_count ix-alloy)" 2
    assert_equal "$(up_count ix-immich)" 1
    # The retry runs after immich, not immediately.
    run grep -n -- ' up -d ' "${MOCK_LOG}/docker.calls"
    assert_line --index 2 --partial ix-alloy
    run cat "${BASE_DIR}/log"
    assert_output --partial 'alloy: an external network does not exist yet'
    assert_output --partial 'Retrying 1 app(s)'
    refute_output --partial 'alloy deployment failed'
}

@test "truenas mode: a network nobody creates fails once after a single retry" {
    TRUENAS=1
    TRUENAS_APPS_BASE="${BASE_DIR}/truenas-config"
    add_truenas_app alloy

    redeploy_truenas_apps >"${BASE_DIR}/log" 2>&1 || return

    assert_equal "${_DEPLOY_ERRORS}" 1
    assert_equal "${_DEPLOY_ATTEMPTED}" 1
    assert_equal "${_DEPLOY_FAILED_APPS[*]}" alloy
    assert_equal "$(up_count ix-alloy)" 2
    run cat "${BASE_DIR}/log"
    assert_output --partial 'alloy deployment failed'
    assert_output --partial 'still did not exist after every other app deployed'
}

@test "truenas mode: other deployment failures are not retried" {
    TRUENAS=1
    TRUENAS_APPS_BASE="${BASE_DIR}/truenas-config"
    add_truenas_app karakeep
    create_sequential_mock docker '0:' '0:web' '0:' '17:invalid mount config' '0:' '0:' '0:' '0:'

    redeploy_truenas_apps >/dev/null 2>&1 || return

    assert_equal "${_DEPLOY_ERRORS}" 1
    assert_equal "${_DEPLOY_FAILED_APPS[*]}" karakeep
    assert_equal "$(up_count ix-karakeep)" 1
}

@test "server mode: consumer listed before its network owner is retried and succeeds" {
    add_compose_app alloy
    add_compose_app immich

    redeploy_compose_files "${BASE_DIR}/services/alloy/compose.yaml" \
        "${BASE_DIR}/services/immich/compose.yaml" >"${BASE_DIR}/log" 2>&1 || return

    assert_equal "${_DEPLOY_ERRORS}" 0
    assert_equal "${_DEPLOY_ATTEMPTED}" 2
    assert_equal "${_DEPLOY_CHANGED}" 2
    assert_equal "${_DEPLOY_RESTARTED}" 1
    assert_equal "${#_DEPLOY_FAILED_APPS[@]}" 0
    assert_equal "$(up_count alloy)" 2
    run cat "${BASE_DIR}/log"
    assert_output --partial 'Retrying 1 app(s)'
}
