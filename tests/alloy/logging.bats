#!/usr/bin/env bats
# Offline invariants for Alloy's Docker log collection: no daemon, pulls or
# secrets.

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
}

@test "every logging-disabled service opts out of Alloy's Docker log tail" {
    # Docker's none driver has no log reader, so a tail fails with HTTP 501
    # and Alloy retries it every few seconds. Discovery cannot see the driver;
    # the alloy.logs=false label is what config.alloy drops on.
    local file service count found=0 missing=()
    local query='.services // {} | to_entries[] | select(.value.logging.driver == "none") | .key + " " + (((.value.labels // []) | map(select(. == "alloy.logs=false")) | length) | tostring)'
    for file in "${REPO_ROOT}"/services/*/compose*.yaml; do
        while read -r service count; do
            [[ -n "${service}" ]] || continue
            found=$((found + 1))
            [[ "${count}" -gt 0 ]] || missing+=("${file#"${REPO_ROOT}"/}:${service}")
        done < <(yq -r "${query}" "${file}")
    done
    [[ "${found}" -gt 0 ]] || fail "no logging.driver: none service found; the guard would be vacuous"
    [[ ${#missing[@]} -eq 0 ]] || fail "missing alloy.logs=false: ${missing[*]}"
}

@test "Alloy drops containers labelled alloy.logs=false before tailing" {
    local config="${REPO_ROOT}/services/alloy/config/config.alloy"
    run grep -A3 'source_labels = \["__meta_docker_container_label_alloy_logs"\]' "${config}"
    assert_success
    assert_line --partial 'regex         = "false"'
    assert_line --partial 'action        = "drop"'
}

@test "Alloy drops every svlnas Docker target after setting the host label" {
    local config="${REPO_ROOT}/services/alloy/config/config.alloy" block host_line drop_line
    block="$(awk '/^discovery\.relabel "containers" \{/,/^\}/' "${config}")"
    host_line="$(grep -n 'replacement  = sys.env("HOSTNAME_OVERRIDE")' <<<"${block}" | cut -d: -f1)"
    drop_line="$(grep -n -A2 'source_labels = \["host"\]' <<<"${block}" | grep -E 'regex +=' | cut -d- -f1)"
    [[ -n "${host_line}" && -n "${drop_line}" ]] || fail "host label or svlnas drop missing: ${block}"
    ((drop_line > host_line)) || fail "the svlnas drop must follow the host label rule"
    grep -A3 'source_labels = \["host"\]' <<<"${block}" | grep -q 'regex         = "svlnas"'
    grep -A3 'source_labels = \["host"\]' <<<"${block}" | grep -q 'action        = "drop"'
}

@test "only svlazext loads journal.alloy and mounts the journal" {
    local base="${REPO_ROOT}/services/alloy/compose.yaml" ext="${REPO_ROOT}/services/alloy/compose.svlazext.yaml"
    # svlnas ships its journal through vector-journal (services/vector).
    [ "$(yq -r '.services.alloy.command[-1]' "${base}")" = "/etc/alloy/config.alloy" ]
    [ "$(yq -r '.services.alloy.group_add' "${base}")" = "null" ]
    run yq -r '.services.alloy.volumes[]' "${base}"
    refute_output --partial 'journal'
    # svlazext runs the directory, so journal.alloy joins config.alloy.
    [ "$(yq -r '.services.alloy.command[-1]' "${ext}")" = "/etc/alloy" ]
    [ "$(yq -r '.services.alloy.group_add | join(",")' "${ext}")" = "999" ]
    run yq -r '.services.alloy.volumes[]' "${ext}"
    assert_line '/var/log/journal:/var/log/journal:ro'
    assert_line '/run/log/journal:/run/log/journal:ro'
    assert_line '/etc/machine-id:/etc/machine-id:ro'
    run grep -c '^loki\.source\.journal ' "${REPO_ROOT}/services/alloy/config/config.alloy"
    assert_output '0'
    run grep -c '^loki\.source\.journal "host"' "${REPO_ROOT}/services/alloy/config/journal.alloy"
    assert_output '1'
}
