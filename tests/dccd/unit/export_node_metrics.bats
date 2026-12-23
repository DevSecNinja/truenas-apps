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
    # "<name> <restart count>" lines from ${MOCK_LOG}/inspect.
    cat >"${MOCK_BIN}/docker" <<'MOCK'
#!/bin/bash
echo "$@" >>"${MOCK_LOG}/docker.calls"
case "$1" in
    ps)
        [ -f "${MOCK_LOG}/ps_fails" ] && exit 1
        awk '{ print "id" NR }' "${MOCK_LOG}/inspect"
        ;;
    inspect) cat "${MOCK_LOG}/inspect" ;;
    *) ;;
esac
exit 0
MOCK
    chmod +x "${MOCK_BIN}/docker"
}

teardown() {
    common_teardown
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

@test "export_node_metrics: a Docker failure warns and keeps the run going" {
    touch "${MOCK_LOG}/ps_fails"
    run export_node_metrics 0
    assert_success
    assert_output --partial "Node metrics skipped: unable to list containers"
    [ ! -e "${PROM}" ]
}