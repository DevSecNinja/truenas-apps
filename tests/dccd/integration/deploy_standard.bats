#!/usr/bin/env bats
# Integration tests: deploy standard (non-TrueNAS) mode

load '../helpers/diagnostics'

setup_file() {
    diagnostics_require_helpers
}

setup() {
    diagnostics_setup
}

teardown() {
    common_teardown
}

@test "deploy standard: redeploy_compose_file calls docker compose" {
    mkdir -p "${BASE_DIR}/services/testapp"
    cat >"${BASE_DIR}/services/testapp/compose.yaml" <<'YAML'
services:
  web:
    image: nginx
YAML

    # docker compose config --quiet succeeds, config --services returns services, pull succeeds, up succeeds
    create_sequential_mock "docker" "0:" "0:web" "0:" "0:"
    TMPRESTART="$(mktemp)"

    run redeploy_compose_file "${BASE_DIR}/services/testapp/compose.yaml"
    assert_success
    assert_mock_called "docker"
    rm -f "${TMPRESTART}"
}

@test "deploy standard: skips invalid compose file" {
    mkdir -p "${BASE_DIR}/services/badapp"
    touch "${BASE_DIR}/services/badapp/compose.yaml"

    # config --quiet fails
    create_mock "docker" 1 ""
    run redeploy_compose_file "${BASE_DIR}/services/badapp/compose.yaml"
    assert_success
    assert_output --partial "compose config validation failed"
}

@test "deploy standard: graceful mode skips unchanged" {
    mkdir -p "${BASE_DIR}/services/testapp"
    touch "${BASE_DIR}/services/testapp/compose.yaml"
    GRACEFUL=1
    TMPRESTART="$(mktemp)"
    echo "No changes" >"${TMPRESTART}"

    # config --quiet ok, config --services returns service, dry-run returns no Recreate
    create_sequential_mock "docker" "0:" "0:web" "0:No changes"
    run redeploy_compose_file "${BASE_DIR}/services/testapp/compose.yaml"
    assert_success
    assert_output --partial "no change"
    rm -f "${TMPRESTART}"
}

@test "deploy standard: graceful mode redeploys changed" {
    mkdir -p "${BASE_DIR}/services/testapp"
    touch "${BASE_DIR}/services/testapp/compose.yaml"
    GRACEFUL=1
    TMPRESTART="$(mktemp)"

    # config ok, services return, dry-run has "Recreate", up succeeds
    create_sequential_mock "docker" "0:" "0:web" "0:Container testapp-web-1 Recreate" "0:"
    run redeploy_compose_file "${BASE_DIR}/services/testapp/compose.yaml"
    assert_success
    assert_output --partial "Redeploying"
    rm -f "${TMPRESTART}"
}

@test "deploy standard: logs containers recreated by compose up" {
    mkdir -p "${BASE_DIR}/services/testapp"
    touch "${BASE_DIR}/services/testapp/compose.yaml"

    # config ok, services return, pull succeeds, up reports a recreated container
    create_sequential_mock "docker" "0:" "0:web" "0:" "0:Container testapp-web-1 Recreated"
    run redeploy_compose_file "${BASE_DIR}/services/testapp/compose.yaml"
    assert_success
    assert_output --partial "1 container(s) restarted:"
    assert_output --partial "testapp-web-1"
}

@test "deploy standard: no-pull mode skips image pull" {
    mkdir -p "${BASE_DIR}/services/testapp"
    touch "${BASE_DIR}/services/testapp/compose.yaml"
    NO_PULL=1

    # config ok, services return, up succeeds (no pull call)
    create_sequential_mock "docker" "0:" "0:web" "0:"
    TMPRESTART="$(mktemp)"
    run redeploy_compose_file "${BASE_DIR}/services/testapp/compose.yaml"
    assert_success
    assert_output --partial "Skipping image pull"
    rm -f "${TMPRESTART}"
}

@test "deploy standard: continues to up when image pull fails" {
    mkdir -p "${BASE_DIR}/services/testapp"
    touch "${BASE_DIR}/services/testapp/compose.yaml"

    # config ok, services return, pull fails, up succeeds using local images
    create_sequential_mock "docker" \
        "0:" \
        "0:web" \
        "1:pull access denied for ghcr.io/example/private:latest" \
        "0:Container testapp-web-1 Running"
    TMPRESTART="$(mktemp)"

    run redeploy_compose_file "${BASE_DIR}/services/testapp/compose.yaml"
    assert_success
    assert_output --partial "testapp: Image pull failed; continuing deployment with locally available images"
    assert_output --partial "Redeploying compose file"

    run get_mock_call_count "docker"
    assert_success
    assert_output "4"
    assert_mock_called_with "docker" "pull"
    assert_mock_called_with "docker" "up -d --build --quiet-pull --wait --wait-timeout"
    rm -f "${TMPRESTART}"
}

@test "deploy standard: handles compose override files" {
    mkdir -p "${BASE_DIR}/services/testapp"
    touch "${BASE_DIR}/services/testapp/compose.yaml"
    touch "${BASE_DIR}/services/testapp/compose.svlazext.yaml"

    create_sequential_mock "docker" "0:" "0:web" "0:" "0:"
    TMPRESTART="$(mktemp)"
    run redeploy_compose_file "${BASE_DIR}/services/testapp/compose.yaml" "${BASE_DIR}/services/testapp/compose.svlazext.yaml"
    assert_success
    assert_mock_called_with "docker" "compose.svlazext.yaml"
    rm -f "${TMPRESTART}"
}

@test "deploy standard: increments error counter on failure" {
    mkdir -p "${BASE_DIR}/services/testapp"
    touch "${BASE_DIR}/services/testapp/compose.yaml"
    _DEPLOY_ERRORS=0

    # config ok, services ok, pull ok, up -d fails
    create_sequential_mock "docker" "0:" "0:web" "0:" "1:deploy failed"
    TMPRESTART="$(mktemp)"
    redeploy_compose_file "${BASE_DIR}/services/testapp/compose.yaml"
    [[ "${_DEPLOY_ERRORS}" -eq 1 ]]
    rm -f "${TMPRESTART}"
}

@test "redeploy_compose_file: real error is on stderr only and external-network hint survives the retry" {
    local message='network browser declared as external, but could not be found'
    mkdir -p "${BASE_DIR}/services/testapp"
    touch "${BASE_DIR}/services/testapp/compose.yaml"
    NO_PULL=1
    _DEPLOY_RETRY_PASS=1
    create_sequential_mock docker '0:' '0:web' "17:${message}"

    run --separate-stderr redeploy_compose_file "${BASE_DIR}/services/testapp/compose.yaml"
    assert_success
    assert_output --partial 'An external network still did not exist'
    refute_output --partial "${message}"
    assert_stderr --partial 'Docker Compose failed (exit 17)'
    assert_stderr --partial "${message}"
}

@test "redeploy_compose_file: graceful deployment also keeps actual failure off stdout" {
    local message='dependency failed to start: container chrome is unhealthy'
    mkdir -p "${BASE_DIR}/services/testapp"
    touch "${BASE_DIR}/services/testapp/compose.yaml"
    GRACEFUL=1
    NO_PULL=1
    TMPRESTART="${BASE_DIR}/dry-run"
    create_sequential_mock docker '0:' '0:web' '0:Container chrome Recreate' "17:${message}"

    run --separate-stderr redeploy_compose_file "${BASE_DIR}/services/testapp/compose.yaml"
    assert_success
    refute_output --partial "${message}"
    assert_stderr --partial 'Docker Compose failed (exit 17)'
    assert_stderr --partial "${message}"
    assert_stderr --partial 'Failed to deploy'
}

_prepare_standard_cli() {
    mkdir -p "${BASE_DIR}/.git" "${BASE_DIR}/services/testapp"
    printf 'services:\n  web:\n    image: synthetic.invalid/web:test\n' >"${BASE_DIR}/services/testapp/compose.yaml"
    create_mock id 0 1000
    create_mock date 0 1000
    create_mock yq 0 ""
    create_mock sops 99 ""
    create_mock op 99 ""
    # shellcheck disable=SC2016 # Expansion occurs inside the generated PATH stub.
    printf '%s\n' '#!/bin/bash' 'printf "%s\n" "$*" >> "${MOCK_LOG}/sudo.calls"' \
        '[[ "$1" == docker ]] || exit 99' 'exec "$@"' >"${MOCK_BIN}/sudo"
    chmod +x "${MOCK_BIN}/sudo"
}

_run_standard_cli() {
    run env -u DCCD_TESTING -u BASH_ENV -u ENV -u COMPOSE_PROFILES -u GATUS_CD_TOKEN \
        HOME="${BASE_DIR}" TMPDIR="${BASE_DIR}" \
        bash "${REPO_ROOT}/scripts/dccd.sh" -d "${BASE_DIR}" -n -f -a "${1:-testapp}"
}

@test "dccd_main: targeted Compose up failure exits one rather than reporting Done" {
    _prepare_standard_cli
    create_sequential_mock docker "0:" "0:web" "17:synthetic deployment failure"
    _run_standard_cli
    assert_failure 1
    assert_output --partial "synthetic deployment failure"
    assert_output --partial "0/1 app(s) deployed successfully, 1 failed"
    assert_output --partial "App 'testapp' deployment failed"
    refute_output --partial "Done!"
    assert_mock_called_with docker "up -d --build --quiet-pull --wait --wait-timeout"
    assert_mock_not_called sops
    assert_mock_not_called op
}

@test "dccd_main: targeted Compose up success exits zero and reports Done" {
    _prepare_standard_cli
    create_sequential_mock docker "0:" "0:web" "0:Container testapp-web-1 Running"
    _run_standard_cli
    assert_success
    assert_output --partial "All 1 app(s) deployed successfully"
    assert_output --partial "Done!"
    refute_output --partial "App 'testapp' deployment failed"
    assert_mock_called_with docker "up -d --build --quiet-pull --wait --wait-timeout"
    assert_mock_not_called sops
    assert_mock_not_called op
}

@test "dccd_main: gatus .env and caller secrets never reach a child argv or environment" {
    set -e # common_setup disables errexit; fail on any assertion
    # TrueNAS cron runs dccd in a root-submitted sudo session whose
    # log_subcmds audit logs every child's argv and environment.
    _prepare_standard_cli
    mkdir -p "${BASE_DIR}/services/gatus"
    printf '%s\n' 'DOMAINNAME=example.invalid' 'GATUS_DB_PASSWORD=synthleak-db' \
        'HA_WEBHOOK_TOKEN=synthleak-ha' 'GATUS_CD_TOKEN=synthleak-cd' >"${BASE_DIR}/services/gatus/.env"
    # shellcheck disable=SC2016 # Expansion occurs inside the generated PATH stubs.
    local record='printf "%s\n" "$*" >> "${MOCK_LOG}/children.argv"; env >> "${MOCK_LOG}/children.env"'
    # shellcheck disable=SC2016
    printf '%s\n' '#!/bin/bash' "${record}" 'exec "$@"' >"${MOCK_BIN}/sudo"
    # shellcheck disable=SC2016
    printf '%s\n' '#!/bin/bash' "${record}" 'case " $* " in *" config --services "*) echo web ;; esac' >"${MOCK_BIN}/docker"
    # shellcheck disable=SC2016
    printf '%s\n' '#!/bin/bash' "${record}" 'cat > "${MOCK_LOG}/curl.stdin"' >"${MOCK_BIN}/curl"
    # shellcheck disable=SC2016
    printf '%s\n' '#!/bin/bash' "${record}" >"${MOCK_BIN}/logger"
    chmod +x "${MOCK_BIN}/sudo" "${MOCK_BIN}/docker" "${MOCK_BIN}/curl" "${MOCK_BIN}/logger"
    # Record-then-exec wrappers around real utilities dccd runs, including the
    # ones used before main (script-dir lookup, library sourcing). grep is left
    # out because the assertions below use it, and rm because teardown needs
    # it; all wrappers are removed again right after the run.
    local cmd real
    local -a wrapped=()
    for cmd in dirname basename readlink realpath find sed awk cut tr head tail sort uniq \
        xargs mktemp mkdir chmod cat stat whoami hostname sha256sum flock timeout touch; do
        [[ -e "${MOCK_BIN}/${cmd}" ]] && continue
        real="$(command -v "${cmd}")" || continue
        printf '%s\n' '#!/bin/bash' "${record}" "exec ${real@Q} \"\$@\"" >"${MOCK_BIN}/${cmd}"
        chmod +x "${MOCK_BIN}/${cmd}"
        wrapped+=("${MOCK_BIN}/${cmd}")
    done

    run env -u DCCD_TESTING -u BASH_ENV -u ENV -u COMPOSE_PROFILES -u GATUS_CD_TOKEN \
        HOME="${BASE_DIR}" TMPDIR="${BASE_DIR}" SYNTH_CALLER_TOKEN=synthleak-caller \
        bash "${REPO_ROOT}/scripts/dccd.sh" -d "${BASE_DIR}" -n -f
    rm -f "${wrapped[@]}"
    hash -r
    assert_output --partial "All 1 app(s) deployed successfully"
    assert_output --partial "reported to Gatus"
    run grep -F "status.example.invalid" "${MOCK_LOG}/children.argv"
    assert_success
    run grep -F "Bearer synthleak-cd" "${MOCK_LOG}/curl.stdin"
    assert_success
    run grep -rlF --exclude=curl.stdin "synthleak" "${MOCK_LOG}"
    assert_failure
    # The env scrub must not weaken the check: recorded environments exist.
    run grep -c "^PATH=" "${MOCK_LOG}/children.env"
    assert_success
}

@test "dccd_main: exact traefik selection excludes failing traefik-forward-auth" {
    _prepare_standard_cli
    local app
    for app in traefik traefik-forward-auth; do
        mkdir -p "${BASE_DIR}/services/${app}"
        cp "${BASE_DIR}/services/testapp/compose.yaml" "${BASE_DIR}/services/${app}/compose.yaml"
    done
    # shellcheck disable=SC2016 # Dispatch occurs inside the generated Docker stub.
    printf '%s\n' '#!/bin/bash' 'printf "%s\n" "$*" >> "${MOCK_LOG}/docker.calls"' \
        'case " $* " in' \
        '*" config --services "*) printf "web\n" ;;' \
        '*" up "*) case "$*" in *traefik-forward-auth*) echo "colliding app failed"; exit 17 ;; esac ;;' \
        'esac' 'exit 0' >"${MOCK_BIN}/docker"
    chmod +x "${MOCK_BIN}/docker"
    _run_standard_cli traefik
    assert_success
    assert_output --partial "All 1 app(s) deployed successfully"
    assert_output --partial "Done!"
    assert_mock_called_with docker "-f ./services/traefik/compose.yaml up -d"
    run grep -F -- "traefik-forward-auth" "${MOCK_LOG}/docker.calls"
    assert_failure
    assert_mock_not_called op
}
