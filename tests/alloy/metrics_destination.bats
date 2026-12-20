#!/usr/bin/env bats
# Metrics destination per host: svlnas writes to the local VictoriaMetrics
# over the internal victoria-backend network, without credentials. svlazext
# keeps Grafana Cloud until it has its own store (issue #1523). Offline: reads
# tracked files only.

setup_file() {
    command -v yq >/dev/null || {
        printf 'Required tool missing: yq\n' >&2
        return 1
    }
}

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'

    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    CONFIG="${REPO_ROOT}/services/alloy/config/config.alloy"
    COMPOSE="${REPO_ROOT}/services/alloy/compose.yaml"
    OVERRIDE="${REPO_ROOT}/services/alloy/compose.svlazext.yaml"
}

@test "every metrics pipeline forwards to the single per-host metrics writer" {
    run grep -c '^prometheus\.remote_write "' "${CONFIG}"
    assert_output "1"
    run grep -c 'prometheus\.remote_write\.grafana_cloud' "${CONFIG}"
    assert_output "0"
    local relabels writers
    relabels="$(grep -c '^prometheus\.relabel "' "${CONFIG}")"
    writers="$(grep -c 'forward_to = \[prometheus\.remote_write\.metrics\.receiver\]' "${CONFIG}")"
    [ "${relabels}" -gt 0 ]
    [ "${relabels}" = "${writers}" ] || fail "${relabels} relabel components, ${writers} forward to the metrics writer"
    run grep -A3 '^prometheus\.remote_write "metrics" {' "${CONFIG}"
    assert_output --partial 'url = sys.env("METRICS_WRITE_URL")'
}

@test "svlnas writes to the local VictoriaMetrics without credentials" {
    run yq -r '.services.alloy.environment[]' "${COMPOSE}"
    assert_line 'METRICS_WRITE_URL=http://victoria-metrics:8428/api/v1/write'
    assert_line 'METRICS_WRITE_USERNAME='
    assert_line 'METRICS_WRITE_PASSWORD='
    run yq -r '.services.alloy.networks[]' "${COMPOSE}"
    assert_line 'victoria-backend'
    [ "$(yq -r '.networks."victoria-backend".external' "${COMPOSE}")" = "true" ]
    local victoria="${REPO_ROOT}/services/victoria/compose.yaml"
    [ "$(yq -r '.networks."victoria-backend".internal' "${victoria}")" = "true" ]
    [ "$(yq -r '.networks."victoria-backend".enable_ipv6' "${victoria}")" = "false" ]
    run yq -r '.services."victoria-metrics".networks[]' "${victoria}"
    assert_line 'victoria-backend'
}

@test "svlazext keeps Grafana Cloud and does not join victoria-backend" {
    run yq -r '.services.alloy.environment[]' "${OVERRIDE}"
    assert_line 'METRICS_WRITE_URL=${GRAFANA_PROM_URL:-}'
    assert_line 'METRICS_WRITE_USERNAME=${GRAFANA_PROM_USERNAME:-}'
    assert_line 'METRICS_WRITE_PASSWORD=${GRAFANA_PROM_PASSWORD:-}'
    run yq -r '.services.alloy.networks[]' "${OVERRIDE}"
    refute_line 'victoria-backend'
}
