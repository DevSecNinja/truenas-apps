#!/usr/bin/env bats
# Gatus checks that query VictoriaMetrics through the metrics-only
# victoria-metrics-query-monitor router: the URL-encoded query must decode to
# the intended PromQL, and the conditions and thresholds must match it.

setup_file() {
    command -v yq >/dev/null
    command -v python3 >/dev/null
}

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'
    GATUS_CONFIG="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)/services/gatus/config/config.yaml"
}

# Prints the decoded PromQL of a Gatus endpoint's instant query.
_query_of() {
    local url
    url="$(yq -r --yaml-fix-merge-anchor-to-spec ".endpoints[] | select(.name == \"$1\") | .url" "${GATUS_CONFIG}")"
    python3 -c 'import sys, urllib.parse; print(urllib.parse.parse_qs(urllib.parse.urlsplit(sys.argv[1]).query)["query"][0])' "${url}"
}

@test "the ECC check alerts on an increase of uncorrectable errors through the query router" {
    local name="svlnas ECC - uncorrectable errors"
    run _query_of "${name}"
    assert_success
    assert_output 'sum(increase(node_edac_uncorrectable_errors_total[15m]))'
    run yq -r --yaml-fix-merge-anchor-to-spec \
        ".endpoints[] | select(.name == \"${name}\") | [.url | sub(\"[?].*\"; \"\"), .headers.Host, .interval, (.conditions | join(\";\"))] | join(\"|\")" \
        "${GATUS_CONFIG}"
    assert_output 'http://172.30.100.6:8444/api/v1/query|victoria-metrics.${DOMAINNAME}|5m|[STATUS] == 200;[BODY].data.result[0].value[1] == 0'
}

@test "the ECC check alerts by email, custom and the Apprise relay at the first failed check" {
    run yq -r --yaml-fix-merge-anchor-to-spec \
        '.endpoints[] | select(.name == "svlnas ECC - uncorrectable errors") | .alerts[] | .type + " " + (.["failure-threshold"] | tostring)' \
        "${GATUS_CONFIG}"
    assert_success
    assert_output "$(printf '%s\n' 'email 1' 'custom 1' 'n8n 1')"
}