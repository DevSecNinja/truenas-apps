#!/usr/bin/env bats
# Unit tests for the DCCD run record: one `dccd_run` line per run in the
# journal and in <BASE_DIR>/.dccd/runs.log, which dozzle-dccd-runs prints.

OLD_SHA="aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1"
NEW_SHA="bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2"

setup() {
    load '../helpers/common'
    common_setup

    # Report NEW_SHA for HEAD unless a test sets MOCK_GIT_STATUS.
    cat >"${MOCK_BIN}/git" <<MOCK
#!/bin/bash
echo "\$@" >>"${MOCK_LOG}/git.calls"
[ "\${MOCK_GIT_STATUS:-0}" -eq 0 ] || exit "\${MOCK_GIT_STATUS}"
echo "${NEW_SHA}"
MOCK
    chmod +x "${MOCK_BIN}/git"

    # Record journal writes: log.sh calls logger -t dccd -p <pri> -- <message>.
    cat >"${MOCK_BIN}/logger-rec" <<MOCK
#!/bin/bash
printf '%s\n' "\$*" >>"${MOCK_LOG}/logger.calls"
MOCK
    chmod +x "${MOCK_BIN}/logger-rec"
    export LOG_JOURNAL=always
    export LOG_LOGGER_COMMAND="${MOCK_BIN}/logger-rec"

    HOSTNAME="svlnas"
    REMOVE_APP=""
    RUN_LOG="${BASE_DIR}/.dccd/runs.log"
}

teardown() {
    unset LOG_JOURNAL LOG_LOGGER_COMMAND MOCK_GIT_STATUS GATUS_CD_TOKEN
    common_teardown
}

@test "run record: proves the applied commit and lists recreated containers" {
    _RUN_OLD_SHA="${OLD_SHA}"
    _DEPLOY_ATTEMPTED=2
    _DEPLOY_RECREATED=(adguard traefik adguard)
    _CD_START_TIME=$((EPOCHSECONDS - 42))
    TRUENAS=1
    prepare_run_log

    run write_run_record 0

    assert_success
    assert_output --regexp "dccd_run result=ok ts=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z host=svlnas action=deploy scope=truenas old_sha=${OLD_SHA} new_sha=${NEW_SHA} recreated=adguard,traefik failed=none exit=0 duration=4[23]s"
    run cat "${RUN_LOG}"
    assert_equal "${#lines[@]}" 1
    assert_output --regexp "^dccd_run result=ok .* old_sha=${OLD_SHA} new_sha=${NEW_SHA} "
    run cat "${MOCK_LOG}/logger.calls"
    assert_output --regexp "^-t dccd -p user\.info -- INFO RESULT dccd_run result=ok .* new_sha=${NEW_SHA} "
}

@test "run record: a run that attempted no app is skipped at the current commit" {
    _DEPLOY_ATTEMPTED=0
    prepare_run_log

    run write_run_record 0

    assert_success
    assert_output --partial "dccd_run result=skipped "
    assert_output --partial "old_sha=${NEW_SHA} new_sha=${NEW_SHA} recreated=none failed=none exit=0"
}

@test "run record: deploy errors and non-zero exits are failed with the failed apps" {
    _DEPLOY_ATTEMPTED=2
    _DEPLOY_ERRORS=1
    _DEPLOY_FAILED_APPS=(immich)

    run format_run_record 0
    assert_output --partial "result=failed "
    assert_output --partial " failed=immich exit=0 "

    _DEPLOY_ERRORS=0
    _DEPLOY_FAILED_APPS=()
    run format_run_record 75
    assert_output --partial "result=failed "
    assert_output --partial " failed=none exit=75 "
}

@test "run record: action and scope follow the run mode" {
    APP_FILTER="dozzle"
    run format_run_record 0
    assert_output --partial " action=deploy scope=app:dozzle "

    APP_FILTER=""
    SERVER_NAME="svlazext"
    run format_run_record 0
    assert_output --partial " action=deploy scope=server:svlazext "

    SERVER_NAME=""
    DECRYPT_ONLY=1
    run format_run_record 0
    assert_output --partial "dccd_run result=ok "
    assert_output --partial " action=decrypt scope=all "

    DECRYPT_ONLY=0
    REMOVE_APP="memos"
    run format_run_record 0
    assert_output --partial "dccd_run result=ok "
    assert_output --partial " action=remove scope=app:memos "
}

@test "run record: carries no domain, environment value, secret or control character" {
    HOSTNAME="svlnas.example.test"
    DOMAINNAME="example.test"
    export GATUS_CD_TOKEN="token-value-1234"
    _DEPLOY_RECREATED=($'evil\nname' 'a b=c$(id)' 'ok-1')
    _RUN_OLD_SHA="not-a-sha; rm -rf /"

    run format_run_record 0

    assert_success
    assert_equal "${#lines[@]}" 1
    assert_output --partial " host=svlnas action="
    assert_output --partial " old_sha=${NEW_SHA} "
    assert_output --partial " recreated=evilname,abcid,ok-1 "
    refute_output --partial "example"
    refute_output --partial "token-value"
    refute_output --partial "rm -rf"
}

@test "run record: an unreadable checkout reports unknown commits" {
    export MOCK_GIT_STATUS=128

    run format_run_record 1

    assert_output --partial " old_sha=unknown new_sha=unknown "
}

@test "format_run_names: deduplicates and caps the list at 20 names" {
    local -a names=()
    local i
    for i in $(seq 1 25); do
        names+=("app${i}" "app${i}")
    done

    run format_run_names "${names[@]}"

    assert_output "app1,app2,app3,app4,app5,app6,app7,app8,app9,app10,app11,app12,app13,app14,app15,app16,app17,app18,app19,app20,+5"
    run format_run_names
    assert_output "none"
}

@test "append_run_record: rotates runs.log by rename at the line limit" {
    _RUN_LOG_MAX_LINES=3
    prepare_run_log
    printf 'old1\nold2\nold3\n' >"${RUN_LOG}"

    run append_run_record "new1"

    assert_success
    run cat "${RUN_LOG}.1"
    assert_output $'old1\nold2\nold3'
    run cat "${RUN_LOG}"
    assert_output "new1"
}

@test "append_run_record: refuses a symlinked or directory rotation target" {
    _RUN_LOG_MAX_LINES=1
    prepare_run_log
    printf 'old1\n' >"${RUN_LOG}"
    mkdir -p "${BASE_DIR}/elsewhere"
    ln -s "${BASE_DIR}/elsewhere" "${RUN_LOG}.1"

    run append_run_record "new1"

    assert_failure
    assert_file_not_exists "${BASE_DIR}/elsewhere/runs.log"
    run cat "${RUN_LOG}"
    assert_output "old1"

    rm "${RUN_LOG}.1"
    mkdir "${RUN_LOG}.1"
    run append_run_record "new1"
    assert_failure
    assert_file_not_exists "${RUN_LOG}.1/runs.log"
}
@test "prepare_run_log: creates a world-readable log the container can read" {
    run prepare_run_log

    assert_success
    assert_equal "$(stat -c '%a' "${BASE_DIR}/.dccd")" "755"
    assert_equal "$(stat -c '%a' "${RUN_LOG}")" "644"
}

@test "run log: a symlinked directory is refused and never written through" {
    mkdir -p "${BASE_DIR}/elsewhere"
    ln -s "${BASE_DIR}/elsewhere" "${BASE_DIR}/.dccd"

    run prepare_run_log
    assert_failure
    assert_output --partial "Refusing a symlink"

    run write_run_record 0
    assert_success
    assert_output --partial "Unable to append the run record"
    assert_file_not_exists "${BASE_DIR}/elsewhere/runs.log"
}

@test "record_container_restarts: adds recreated containers to the run record" {
    record_container_restarts "testapp" $'Container testapp-web-1 Recreated\nContainer testapp-db-1 Started' >/dev/null

    assert_equal "${_DEPLOY_RECREATED[*]}" "testapp-web-1"
}

@test "re-exec handoff: the pre-pull SHA is kept but never exported" {
    run env DCCD_REEXEC_OLD_SHA="${OLD_SHA}" bash -c '
        DCCD_TESTING=1 source "$1"
        printf "old=%s\n" "${_RUN_OLD_SHA}"
        env | grep -c "^DCCD_REEXEC_OLD_SHA=" || true
    ' _ "${REPO_ROOT}/scripts/dccd.sh"

    assert_line "old=${OLD_SHA}"
    assert_line "0"
}

@test "dozzle-dccd-runs: prints runs.log from a read-only mount with no network" {
    local compose="${REPO_ROOT}/services/dozzle/compose.yaml"
    local svc='.services."dozzle-dccd-runs"'

    assert_equal "$(yq -r "${svc}.command | join(\" \")" "${compose}")" "tail -n 20 -F /dccd/runs.log"
    assert_equal "$(yq -r "${svc}.network_mode" "${compose}")" "none"
    assert_equal "$(yq -r "${svc}.volumes | length" "${compose}")" "1"
    assert_equal "$(yq -r "${svc}.volumes[0].source" "${compose}")" "../../.dccd"
    assert_equal "$(yq -r "${svc}.volumes[0].target" "${compose}")" "/dccd"
    assert_equal "$(yq -r "${svc}.volumes[0].read_only" "${compose}")" "true"
    assert_equal "$(yq -r "${svc}.read_only" "${compose}")" "true"
    run grep -qx '\.dccd/' "${REPO_ROOT}/.gitignore"
    assert_success
}

@test "EXIT handlers write the record and keep the script's exit status under set -e" {
    local handler code
    for handler in _handle_app_exit _handle_gatus_exit; do
        for code in 0 3; do
            run bash -c '
                set -euo pipefail
                DCCD_TESTING=1 source "$1"
                set -euo pipefail
                BASE_DIR="$2"
                LOG_JOURNAL=never
                trap "$3 \$?" EXIT
                exit "$4"
            ' _ "${REPO_ROOT}/scripts/dccd.sh" "${BASE_DIR}" "${handler}" "${code}"

            assert_equal "${status}" "${code}"
            assert_output --partial "dccd_run result="
            assert_output --partial " exit=${code} "
        done
    done
}
