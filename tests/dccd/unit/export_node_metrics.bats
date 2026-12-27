#!/usr/bin/env bats
# Unit tests for export_node_metrics() (issue #1656)

setup() {
    load '../helpers/common'
    load '../helpers/mocks'
    common_setup
    create_default_mocks
    TRUENAS=1
    PROM="${BASE_DIR}/services/vmagent/data/textfile/dccd.prom"
    : >"${MOCK_LOG}/inspect"

    # Docker mock: `ps` lists one ID per inspect line; `inspect` prints the
    # "<name> <restart count>" lines from ${MOCK_LOG}/inspect, or the
    # vmagent-init image; `run` runs the container's sh -c script on the
    # host, with /out replaced by the bind-mounted directory.
    cat >"${MOCK_BIN}/docker" <<'MOCK'
#!/bin/bash
echo "$@" >>"${MOCK_LOG}/docker.calls"
case "$1" in
    ps)
        [ -f "${MOCK_LOG}/ps_fails" ] && exit 1
        awk '{ print "id" NR }' "${MOCK_LOG}/inspect"
        ;;
    inspect)
        if [ "${*: -1}" = "vmagent-init" ]; then
            [ -f "${MOCK_LOG}/no_init" ] && exit 1
            echo "docker.io/library/busybox:1.38.0@sha256:test"
        else
            cat "${MOCK_LOG}/inspect"
        fi
        ;;
    run)
        [ -f "${MOCK_LOG}/run_fails" ] && exit 1
        host=""
        while [ "$#" -gt 0 ]; do
            [ "$1" = "--volume" ] && host="${2%:/out}"
            shift
            [ "${1:-}" = "-c" ] && { script="$2"; break; }
        done
        mkdir -p "${host}"
        sh -c "${script//\/out/${host}}"
        ;;
    *) ;;
esac
exit 0
MOCK
    chmod +x "${MOCK_BIN}/docker"
}

teardown() {
    common_teardown
}

@test "node_backup_result: only a full -B run without a skipped hook reports a pass" {
    assert_equal "$(node_backup_result 1 "" 0 0)" "0"
    assert_equal "$(node_backup_result 1 "" 1 0)" "1"
    # -x skipped an app backup hook: a pass keeps the previous result, a failure still counts.
    assert_equal "$(node_backup_result 1 "" 0 1)" ""
    assert_equal "$(node_backup_result 1 "" 1 1)" "1"
    # -a or no -B: keep the previous result.
    assert_equal "$(node_backup_result 1 "gatus" 1 0)" ""
    assert_equal "$(node_backup_result 0 "" 0 0)" ""
}

@test "export_node_metrics: writes restart counts and a passed backup check" {
    printf '/gatus 0\n/traefik 3\n' >"${MOCK_LOG}/inspect"
    run export_node_metrics 0
    assert_success
    run cat "${PROM}"
    assert_line 'dccd_container_restarts_total{container="gatus"} 0'
    assert_line 'dccd_container_restarts_total{container="traefik"} 3'
    assert_line '# TYPE dccd_container_restarts_total counter'
    assert_line 'dccd_backup_check_success 1'
    [ "$(stat -c %a "${PROM}")" = "644" ]
    [ ! -e "${BASE_DIR}/services/vmagent/data/textfile/.dccd.prom.tmp" ]
}

@test "export_node_metrics: a failed backup check exports 0" {
    printf '/gatus 0\n' >"${MOCK_LOG}/inspect"
    run export_node_metrics 1
    assert_success
    run cat "${PROM}"
    assert_line 'dccd_backup_check_success 0'
}

@test "export_node_metrics: a run without a full backup check keeps the last result" {
    printf '/gatus 0\n' >"${MOCK_LOG}/inspect"
    export_node_metrics 1
    printf '/gatus 1\n' >"${MOCK_LOG}/inspect"
    run export_node_metrics ""
    assert_success
    run cat "${PROM}"
    assert_line 'dccd_container_restarts_total{container="gatus"} 1'
    assert_line 'dccd_backup_check_success 0'
}

@test "export_node_metrics: skips unsafe names and counts" {
    printf '/ok 2\n/bad"name 1\n/neg -1\n' >"${MOCK_LOG}/inspect"
    run export_node_metrics ""
    assert_success
    run cat "${PROM}"
    assert_line 'dccd_container_restarts_total{container="ok"} 2'
    refute_output --partial 'bad'
    refute_output --partial 'neg'
    refute_output --partial 'dccd_backup_check_success'
}

@test "export_node_metrics: does nothing outside TrueNAS mode" {
    TRUENAS=0
    printf '/gatus 0\n' >"${MOCK_LOG}/inspect"
    run export_node_metrics 0
    assert_success
    [ ! -e "${PROM}" ]
}

@test "export_node_metrics: writes through a locked-down container from the vmagent-init image" {
    printf '/gatus 0\n' >"${MOCK_LOG}/inspect"
    run export_node_metrics 0
    assert_success
    run grep '^run ' "${MOCK_LOG}/docker.calls"
    assert_success
    assert_output --partial "--rm -i --pull never --network none --read-only --cap-drop ALL --security-opt no-new-privileges --user 0:0"
    assert_output --partial "--volume ${BASE_DIR}/services/vmagent/data/textfile:/out docker.io/library/busybox:1.38.0@sha256:test"
    [ ! -e "${MOCK_LOG}/sudo.calls" ] || refute grep -qE 'mkdir|tee|chmod|mv' "${MOCK_LOG}/sudo.calls"
}

@test "export_node_metrics: without vmagent-init it warns and writes nothing" {
    printf '/gatus 0\n' >"${MOCK_LOG}/inspect"
    touch "${MOCK_LOG}/no_init"
    run export_node_metrics 0
    assert_success
    assert_output --partial "Node metrics skipped: no vmagent-init container"
    [ ! -e "${PROM}" ]
}

@test "export_node_metrics: a failed write warns and keeps the previous file" {
    printf '/gatus 0\n' >"${MOCK_LOG}/inspect"
    export_node_metrics 0
    touch "${MOCK_LOG}/run_fails"
    run export_node_metrics 1
    assert_success
    assert_output --partial "Node metrics skipped: unable to write"
    run cat "${PROM}"
    assert_line 'dccd_backup_check_success 1'
}

@test "export_node_metrics: a Docker failure warns and keeps the run going" {
    touch "${MOCK_LOG}/ps_fails"
    run export_node_metrics 0
    assert_success
    assert_output --partial "Node metrics skipped: unable to list containers"
    [ ! -e "${PROM}" ]
}