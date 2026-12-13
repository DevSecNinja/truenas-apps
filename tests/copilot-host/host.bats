#!/usr/bin/env bats
# Tests for services/copilot-host/config/host.sh. The copilot CLI is mocked;
# no login, network or registration happens.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    [ -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ] || bash "${REPO_ROOT}/tests/setup_libs.sh"
    load "${REPO_ROOT}/tests/libs/bats-support/load"
    load "${REPO_ROOT}/tests/libs/bats-assert/load"

    HOST_SH="${REPO_ROOT}/services/copilot-host/config/host.sh"
    export HOME="${BATS_TEST_TMPDIR}/home" TMPDIR="${BATS_TEST_TMPDIR}/tmp"
    mkdir -p "${HOME}" "${TMPDIR}" "${BATS_TEST_TMPDIR}/bin"
    export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
    export CALLS="${BATS_TEST_TMPDIR}/calls"
    STARTUP="${TMPDIR}/copilot-host.startup"
    MARKER="${HOME}/.copilot-host-bootstrapped"

    cat >"${BATS_TEST_TMPDIR}/bin/copilot" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >>"${CALLS}"
case "$*" in
"login --device-code") exit "${LOGIN_RC:-0}" ;;
"") exit "${WARMUP_RC:-0}" ;;
"--host-environment truenas-copilot --host-directory /workspace --host-allow-session-creation")
    if [ -t 0 ] || IFS= read -r _; then
        echo "stdin was not /dev/null" >&2
        exit 98
    fi
    if [ "${REGISTER_RC:-0}" != 0 ]; then
        echo "Not authenticated. Please authenticate before accessing GitHub environments." >&2
        exit "${REGISTER_RC}"
    fi
    echo "Environment host started: truenas-copilot"
    echo "Environment ID: mocked-id"
    ;;
*) exit 99 ;;
esac
SH
    chmod 0700 "${BATS_TEST_TMPDIR}/bin/copilot"
}

run_bootstrap_in_tty() {
    run script -qec "sh '${HOST_SH}' bootstrap" /dev/null
}

@test "serve without bootstrap fails fast, clears stale readiness and never logs in" {
    echo "Environment ID: stale" >"${STARTUP}"

    run sh "${HOST_SH}" serve

    assert_failure 78
    assert_output --partial "Not bootstrapped"
    [ ! -s "${STARTUP}" ]
    [ ! -e "${CALLS}" ]
}

@test "serve registers with the verified host flags and records the environment ID" {
    echo "done" >"${MARKER}"

    run sh "${HOST_SH}" serve

    assert_success
    assert_equal "$(cat "${CALLS}")" \
        "--host-environment truenas-copilot --host-directory /workspace --host-allow-session-creation"
    grep -Eq '^Environment ID: [^[:space:]]' "${STARTUP}"
}

@test "a failed registration never produces a readiness line" {
    echo "done" >"${MARKER}"
    echo "Environment ID: stale" >"${STARTUP}"
    export REGISTER_RC=1

    run sh "${HOST_SH}" serve

    assert_failure 1
    assert_output --partial "Not authenticated"
    run grep -Eq '^Environment ID:' "${STARTUP}"
    assert_failure
}

@test "bootstrap refuses to run without a terminal" {
    run sh "${HOST_SH}" bootstrap </dev/null

    assert_failure 1
    assert_output --partial "interactive terminal"
    [ ! -e "${CALLS}" ]
    [ ! -e "${MARKER}" ]
}

@test "bootstrap writes the marker only after login and warm-up both succeed" {
    command -v script >/dev/null || skip "script (util-linux) is not installed"

    echo "old" >"${MARKER}"
    export LOGIN_RC=5
    run_bootstrap_in_tty
    assert_failure 5
    [ ! -e "${MARKER}" ]
    unset LOGIN_RC

    export WARMUP_RC=7
    run_bootstrap_in_tty
    assert_failure 7
    [ ! -e "${MARKER}" ]
    unset WARMUP_RC

    : >"${CALLS}"
    run_bootstrap_in_tty
    assert_success
    [ -s "${MARKER}" ]
    assert_equal "$(head -n1 "${CALLS}")" "login --device-code"
    assert_equal "$(sed -n 2p "${CALLS}")" ""
    [ "$(stat -c %a "${MARKER}")" = "600" ]
}

@test "an unknown mode is rejected" {
    run sh "${HOST_SH}" shell

    assert_failure 64
    [ ! -e "${CALLS}" ]
}
