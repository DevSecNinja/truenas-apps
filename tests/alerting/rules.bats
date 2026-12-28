#!/usr/bin/env bats
# Offline checks of the vmalert rules in services/alerting/config/rules
# (issue #1654). Behaviour is covered by the vmalert-tool unit tests in
# rules/tests; these checks guard the conventions Alertmanager relies on.

setup_file() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    RULES="${REPO_ROOT}/services/alerting/config/rules"
    export REPO_ROOT RULES
    command -v yq >/dev/null
}

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'
}

@test "rules: every alert has a routable severity and a summary" {
    local file name severity summary count=0
    for file in "${RULES}"/metrics/*.yml "${RULES}"/logs/*.yml; do
        while IFS=$'\t' read -r name severity summary; do
            count=$((count + 1))
            if [ "${name}" = "Watchdog" ]; then
                [ "${severity}" = "none" ] || fail "Watchdog must not page (severity ${severity})"
                continue
            fi
            [[ "${severity}" =~ ^(warning|critical)$ ]] || fail "${file##*/}: ${name} has severity '${severity}'"
            [ -n "${summary}" ] && [ "${summary}" != "null" ] || fail "${file##*/}: ${name} has no summary"
        done < <(yq -r '.groups[].rules[] | select(has("alert")) | [.alert, .labels.severity, .annotations.summary] | @tsv' "${file}")
    done
    [ "${count}" -ge 10 ] || fail "only ${count} alerts found"
}

@test "rules: no rule sets the host label itself; vmalert adds host=svlnas" {
    local file
    for file in "${RULES}"/metrics/*.yml "${RULES}"/logs/*.yml; do
        [ "$(yq -r '[.groups[].rules[] | select(.labels.host != null)] | length' "${file}")" = "0" ] || fail "${file##*/} sets host"
    done
}

@test "rules: LogsQL groups declare type vlogs and live under rules/logs only" {
    local file
    for file in "${RULES}"/logs/*.yml; do
        [ "$(yq -r '[.groups[] | select(.type != "vlogs")] | length' "${file}")" = "0" ] || fail "${file##*/}: group without type vlogs"
    done
    for file in "${RULES}"/metrics/*.yml; do
        [ "$(yq -r '[.groups[] | select(.type == "vlogs")] | length' "${file}")" = "0" ] || fail "${file##*/}: vlogs group under metrics"
    done
}

@test "rules: every metrics rule group has a vmalert-tool unit test" {
    local group
    for group in $(for file in "${RULES}"/metrics/*.yml; do yq -r '.groups[].name' "${file}"; done | sort -u); do
        [ "${group}" = "meta" ] && continue
        grep -qx "        groupname: ${group}" "${RULES}/tests/rules_test.yml" || fail "no unit test for group ${group}"
    done
}

@test "rules: DbBackupErrors runs every minute over an explicit 5-minute window" {
    local file="${RULES}/logs/backups.yml"
    assert_equal "$(yq -r '.groups[] | select(.name == "backups") | .interval' "${file}")" "1m"
    run yq -r '.groups[].rules[] | select(.alert == "DbBackupErrors") | .expr' "${file}"
    assert_success
    [[ "${output}" == "_time:5m "* ]] || fail "DbBackupErrors has no leading _time:5m filter: ${output}"
}

@test "rules: every LogsQL rule starts with an explicit _time filter" {
    local file
    for file in "${RULES}"/logs/*.yml; do
        run yq -r '.groups[].rules[] | select(.expr | test("^_time:") | not) | .alert' "${file}"
        assert_success
        [ -z "${output}" ] || fail "${file##*/}: no leading _time filter, so late lines can miss every window: ${output}"
    done
}

@test "rules: the VictoriaMetrics read-only threshold matches the compose default" {
    run yq -r '.services."victoria-metrics".command[]' "${REPO_ROOT}/services/victoria/compose.yaml"
    assert_line -- '-storage.minFreeDiskSpaceBytes=${VM_MIN_FREE_DISK:-50GiB}'
    run yq -r '.groups[].rules[] | select(.alert == "VictoriaMetricsReadOnlyIn7d") | .expr' "${RULES}/metrics/storage.yml"
    assert_output 'predict_linear(vm_free_disk_space_bytes[1d], 7 * 86400) < 50 * 1024 * 1024 * 1024'
}

@test "rules: the VictoriaLogs cap matches the compose default" {
    run yq -r '.services."victoria-logs".command[]' "${REPO_ROOT}/services/victoria/compose.yaml"
    assert_line -- '-retention.maxDiskSpaceUsageBytes=${VL_MAX_DISK:-20GiB}'
    run yq -r '.groups[].rules[] | select(.alert == "VictoriaLogsNearDiskCap") | .expr' "${RULES}/metrics/storage.yml"
    assert_output 'sum(vl_data_size_bytes) > 0.9 * 20 * 1024 * 1024 * 1024'
}