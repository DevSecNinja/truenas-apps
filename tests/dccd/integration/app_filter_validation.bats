#!/usr/bin/env bats
# Integration tests: -a app selection runs once and rejects unknown apps
# before any secret is decrypted, registry login or deployment happens.

load '../helpers/diagnostics'

setup_file() {
    diagnostics_require_helpers
}

setup() {
    diagnostics_setup
    mkdir -p "${BASE_DIR}/.git" "${BASE_DIR}/services/shared/env"
    local app
    for app in alpha beta _bootstrap; do
        mkdir -p "${BASE_DIR}/services/${app}"
        printf 'services:\n  web:\n    image: synthetic.invalid/web:test\n' >"${BASE_DIR}/services/${app}/compose.yaml"
    done
    create_mock id 0 1000
    create_mock date 0 1000
    create_mock sops 99 ""
    create_mock op 99 ""
    # shellcheck disable=SC2016 # Expansion occurs inside the generated PATH stubs.
    printf '%s\n' '#!/bin/bash' 'printf "%s\n" "$*" >> "${MOCK_LOG}/sudo.calls"' \
        '[[ "$1" == docker ]] || exit 99' 'exec "$@"' >"${MOCK_BIN}/sudo"
    # shellcheck disable=SC2016
    printf '%s\n' '#!/bin/bash' 'printf "%s\n" "$*" >> "${MOCK_LOG}/docker.calls"' \
        'case " $* " in *" config --services "*) printf "web\n" ;; esac' 'exit 0' >"${MOCK_BIN}/docker"
    chmod +x "${MOCK_BIN}/sudo" "${MOCK_BIN}/docker"
    # common_setup disables errexit; every assertion below must count.
    set -e
}

teardown() {
    common_teardown
}

_run_dccd() {
    run env -u DCCD_TESTING -u BASH_ENV -u ENV -u COMPOSE_PROFILES -u GATUS_CD_TOKEN \
        HOME="${BASE_DIR}" TMPDIR="${BASE_DIR}" LC_ALL=C \
        bash "${REPO_ROOT}/scripts/dccd.sh" -d "${BASE_DIR}" -x shared -n -f "$@"
}

# Git stub for a run that pulls one incoming commit; the pull runs the
# executable ${MOCK_LOG}/on-pull to apply that commit's file changes.
_stub_incoming_commit() {
    # The pull pre-flight compares file owners with `id -u`, so report the
    # real (non-root, for the root guard) user rather than the fixed 1000.
    [ "${UID}" -ne 0 ] || skip "the pull pre-flight needs a non-root user"
    create_mock id 0 "${UID}"
    # shellcheck disable=SC2016 # Expansion occurs inside the generated PATH stub.
    printf '%s\n' '#!/bin/bash' 'printf "%s\n" "$*" >> "${MOCK_LOG}/git.calls"' \
        'case " $* " in' \
        '*" rev-parse HEAD "*) echo 1111111111111111111111111111111111111111 ;;' \
        '*" rev-parse origin/main "*) echo 2222222222222222222222222222222222222222 ;;' \
        '*" log "*) echo "2222222 feat: incoming" ;;' \
        '*" pull "*) "${MOCK_LOG}/on-pull" ;;' \
        'esac' 'exit 0' >"${MOCK_BIN}/git"
    chmod +x "${MOCK_BIN}/git"
}

_run_dccd_with_pull() {
    run env -u DCCD_TESTING -u BASH_ENV -u ENV -u COMPOSE_PROFILES -u GATUS_CD_TOKEN \
        HOME="${BASE_DIR}" TMPDIR="${BASE_DIR}" LC_ALL=C \
        bash "${REPO_ROOT}/scripts/dccd.sh" -d "${BASE_DIR}" -x shared -f "$@"
}

_assert_nothing_decrypted_or_deployed() {
    assert_failure 1
    assert_output --partial "Nothing was decrypted or deployed"
    assert_output --partial "Valid apps: _bootstrap, alpha, beta"
    refute_output --partial "skipping decryption"
    refute_output --partial "Deployment Summary"
    refute_output --partial "Done!"
    assert_mock_not_called docker
    assert_mock_not_called sudo
    assert_mock_not_called sops
}

@test "dccd_main: one unknown app fails before decrypting or deploying" {
    _run_dccd -a doesnotexist
    _assert_nothing_decrypted_or_deployed
    assert_output --partial "Unknown app 'doesnotexist': services/doesnotexist/ does not exist"
}

@test "dccd_main: two unknown apps are both reported" {
    _run_dccd -a doesnotexist -a doesnotexist2
    _assert_nothing_decrypted_or_deployed
    assert_output --partial "Unknown app 'doesnotexist': services/doesnotexist/ does not exist"
    assert_output --partial "Unknown app 'doesnotexist2': services/doesnotexist2/ does not exist"
}

@test "dccd_main: a valid app alongside an unknown app deploys nothing and suggests a close match" {
    _run_dccd -a alpha,betta
    _assert_nothing_decrypted_or_deployed
    assert_output --partial "Unknown app 'betta': services/betta/ does not exist"
    assert_output --partial "Did you mean: beta?"
    refute_output --partial "Unknown app 'alpha'"
}

@test "dccd_main: excluded, Compose-less and path-like names are not deployable apps" {
    _run_dccd -a shared -a env -a ../alpha
    _assert_nothing_decrypted_or_deployed
    assert_output --partial "Unknown app 'shared': it matches the -x exclude pattern 'shared' and is not a deployable app"
    assert_output --partial "Unknown app 'env': services/env/ does not exist"
    assert_output --partial "Unknown app '../alpha': an app name cannot contain '/' or start with '.'"
}

@test "dccd_main: -a without an app name fails instead of selecting every app" {
    _run_dccd -a ","
    assert_failure 1
    assert_output --partial "Option -a requires at least one app name"
    assert_mock_not_called docker
}

@test "dccd_main: a valid single app deploys as before" {
    _run_dccd -a alpha
    assert_success
    assert_output --partial "Will only deploy app 'alpha'"
    assert_output --partial "All 1 app(s) deployed successfully"
    assert_output --partial "Done!"
    assert_mock_called_with docker "-f ./services/alpha/compose.yaml up -d"
    run grep -F -- "services/beta/" "${MOCK_LOG}/docker.calls"
    assert_failure
}

@test "dccd_main: two valid apps deploy in a single pass with one summary" {
    _run_dccd -a beta -a alpha
    assert_success
    assert_output --partial "Will only deploy apps 'beta', 'alpha'"
    assert_output --partial "All 2 app(s) deployed successfully"
    local summaries decrypts
    summaries=$(grep -c "Deployment Summary" <<<"${output}")
    decrypts=$(grep -c "skipping decryption" <<<"${output}")
    assert_equal "${summaries}" 1
    assert_equal "${decrypts}" 1
    assert_mock_called_with docker "-f ./services/alpha/compose.yaml up -d"
    assert_mock_called_with docker "-f ./services/beta/compose.yaml up -d"
    run grep -F -- "services/_bootstrap/" "${MOCK_LOG}/docker.calls"
    assert_failure
}


@test "dccd_main: an unknown app still applies the pull's service retirement, then deploys nothing" {
    mkdir -p "${BASE_DIR}/services/retired"
    printf 'services: {}\n' >"${BASE_DIR}/services/retired/compose.yaml"
    printf '%s\n' '#!/bin/bash' "rm -rf '${BASE_DIR}/services/retired'" >"${MOCK_LOG}/on-pull"
    chmod +x "${MOCK_LOG}/on-pull"
    _stub_incoming_commit
    _run_dccd_with_pull -a doesnotexist
    assert_failure 1
    assert_output --partial "Detected removed service 'retired'"
    assert_output --partial "Unknown app 'doesnotexist'"
    refute_output --partial "skipping decryption"
    refute_output --partial "Deployment Summary"
    assert_mock_called_with git "pull --quiet origin main"
    run grep -F -- " up " "${MOCK_LOG}/docker.calls"
    assert_failure
}

@test "dccd_main: -x is matched against the directory path a Compose-mode deploy skips" {
    _run_dccd -a alpha -x services/alpha
    assert_failure 1
    assert_output --partial "Unknown app 'alpha': it matches the -x exclude pattern 'services/alpha'"
    assert_mock_not_called docker
}

# yq stub serving the server's apps list from ${MOCK_LOG}/server-apps.
_stub_server_apps() {
    touch "${BASE_DIR}/servers.yaml"
    printf '%s\n' "$@" >"${MOCK_LOG}/server-apps"
    # shellcheck disable=SC2016 # Expansion occurs inside the generated PATH stub.
    printf '%s\n' '#!/bin/bash' 'case "$*" in' \
        '*"has(\"apps\")"*) echo true ;;' \
        '*".apps[]"*) cat "${MOCK_LOG}/server-apps" ;;' \
        '*) echo present ;;' 'esac' >"${MOCK_BIN}/yq"
    chmod +x "${MOCK_BIN}/yq"
}

@test "dccd_main: server mode accepts an app assigned by the incoming commit" {
    mkdir -p "${BASE_DIR}/services/gamma"
    printf 'services:\n  web:\n    image: synthetic.invalid/web:test\n' >"${BASE_DIR}/services/gamma/compose.yaml"
    _stub_server_apps alpha
    printf '%s\n' '#!/bin/bash' "printf 'alpha\ngamma\n' >'${MOCK_LOG}/server-apps'" >"${MOCK_LOG}/on-pull"
    chmod +x "${MOCK_LOG}/on-pull"
    _stub_incoming_commit
    _run_dccd_with_pull -S unit -a gamma
    assert_success
    assert_output --partial "All 1 app(s) deployed successfully"
    assert_mock_called_with docker "-f ./services/gamma/compose.yaml up -d"
    run grep -F -- "services/alpha/" "${MOCK_LOG}/docker.calls"
    assert_failure
}

@test "dccd_main: server mode rejects unassigned apps and apps without compose.yaml" {
    mkdir -p "${BASE_DIR}/services/delta"
    printf 'services: {}\n' >"${BASE_DIR}/services/delta/compose.yml"
    _stub_server_apps alpha delta
    _run_dccd -S unit -a beta -a delta
    assert_failure 1
    assert_output --partial "Unknown app 'beta': it is not assigned to server 'unit' in servers.yaml"
    assert_output --partial "Unknown app 'delta': services/delta/ has no compose.yaml, the only Compose file a server apps list deploys"
    assert_output --partial "Valid apps: alpha"
    refute_output --partial "skipping decryption"
    assert_mock_not_called docker
}