#!/usr/bin/env bats
# Alloy's metrics pipeline (metrics.alloy) runs on svlazext only and writes to
# Grafana Cloud until svlazext has its own store (issue #1523). svlnas metrics
# come from vmagent (tests/vmagent). Offline: reads tracked files only.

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
    CONFIG="${REPO_ROOT}/services/alloy/config/metrics.alloy"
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

@test "svlnas Alloy has no metrics pipeline, host access or scrape networks" {
    local base="${REPO_ROOT}/services/alloy/config/config.alloy"
    [ "$(yq -r '.services.alloy.command[-1]' "${COMPOSE}")" = "/etc/alloy/config.alloy" ]
    run grep -cE '^prometheus\.' "${base}"
    assert_output "0"
    run yq -r '.services.alloy.environment[]' "${COMPOSE}"
    refute_line --regexp '^METRICS_WRITE_'
    run yq -r '.services.alloy.volumes[]' "${COMPOSE}"
    refute_line --regexp '^/(proc|sys)?:'
    run yq -r '.services.alloy.networks | join(",")' "${COMPOSE}"
    assert_output 'alloy-frontend,alloy-backend'
    run yq -r '.networks | keys | join(",")' "${COMPOSE}"
    assert_output 'alloy-frontend,alloy-backend'
}

@test "svlazext runs metrics.alloy to Grafana Cloud with the host mounts" {
    [ "$(yq -r '.services.alloy.command[-1]' "${OVERRIDE}")" = "/etc/alloy" ]
    run yq -r '.services.alloy.environment[]' "${OVERRIDE}"
    assert_line 'METRICS_WRITE_URL=${GRAFANA_PROM_URL:-}'
    assert_line 'METRICS_WRITE_USERNAME=${GRAFANA_PROM_USERNAME:-}'
    assert_line 'METRICS_WRITE_PASSWORD=${GRAFANA_PROM_PASSWORD:-}'
    run yq -r '.services.alloy.volumes[]' "${OVERRIDE}"
    assert_line '/:/host/rootfs:ro,rslave'
    assert_line '/proc:/host/proc:ro'
    assert_line '/sys:/host/sys:ro'
    run yq -r '.services.alloy.networks // [] | .[]' "${OVERRIDE}"
    refute_output --partial 'victoria-backend'
}

@test "Postgres and GitHub scrapes are gone from Alloy" {
    run grep -lE 'postgres_|prometheus\.exporter\.github|GITHUB_API_TOKEN' "${REPO_ROOT}"/services/alloy/config/*.alloy
    assert_output ""
}
