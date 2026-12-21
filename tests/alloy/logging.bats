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

@test "svlnas Alloy tails no container; Vector ships svlnas Docker logs" {
    local config="${REPO_ROOT}/services/alloy/config/config.alloy"
    run python3 -c '
import re, sys
config = open(sys.argv[1], encoding="utf-8").read()
block = re.search(r"(?ms)^discovery\.relabel \"containers\" \{.*?^\}", config).group(0)
rules = re.findall(r"(?ms)rule \{(.*?)\n\t\}", block)
host_rule = [i for i, r in enumerate(rules) if "target_label = \"host\"" in r]
drop_rule = [i for i, r in enumerate(rules) if "source_labels = [\"host\"]" in r and "regex         = \"svlnas\"" in r and "action        = \"drop\"" in r]
print("ok" if host_rule and drop_rule and drop_rule[0] > host_rule[0] else "missing")
' "${config}"
    assert_output "ok"
    run yq -r '.services.vector.environment[]' "${REPO_ROOT}/services/vector/compose.yaml"
    assert_line 'HOSTNAME_OVERRIDE=svlnas'
}