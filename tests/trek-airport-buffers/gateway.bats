#!/usr/bin/env bats
# Offline tracked-configuration checks for the Internal API gateway pair of
# the TREK airport buffers job (consumer network api-trek-airport-buffers and
# TREK router trek-api-trek-airport-buffers); no daemon, network or secrets.
# shellcheck disable=SC2016

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
        bash "${REPO_ROOT}/tests/setup_libs.sh"
    fi
    load "${REPO_ROOT}/tests/libs/bats-support/load"
    load "${REPO_ROOT}/tests/libs/bats-assert/load"
    command -v yq >/dev/null || skip "yq is not installed"
    BOOTSTRAP="${REPO_ROOT}/services/_bootstrap/compose.yaml"
    TRAEFIK="${REPO_ROOT}/services/traefik/compose.yaml"
    TREK="${REPO_ROOT}/services/trek/compose.yaml"
}

@test "trek_airport_buffers_gateway: the consumer network is internal, IPv4-only and pinned to 172.30.100.160/29" {
    run yq -o=json -I=0 '.networks."api-trek-airport-buffers"' "${BOOTSTRAP}"
    assert_success
    assert_output '{"name":"api-trek-airport-buffers","driver":"bridge","internal":true,"enable_ipv6":false,"ipam":{"config":[{"subnet":"172.30.100.160/29","ip_range":"172.30.100.160/30"}]}}'
    # _bootstrap creates a network only when a container joins it.
    run yq -r '.services."arr-egress-init".networks | has("api-trek-airport-buffers")' "${BOOTSTRAP}"
    assert_output true
}

@test "trek_airport_buffers_gateway: Traefik joins outside the dynamic range with only the TREK alias" {
    run yq -o=json -I=0 '.services.traefik.networks."api-trek-airport-buffers"' "${TRAEFIK}"
    assert_success
    assert_output '{"ipv4_address":"172.30.100.166","aliases":["trek.internal-api"]}'
    run yq -o=json -I=0 '.networks."api-trek-airport-buffers"' "${TRAEFIK}"
    assert_output '{"name":"api-trek-airport-buffers","external":true}'
    run yq -r '.http.middlewares."internal-api-ipallowlist".ipAllowList.sourceRange[]' \
        "${REPO_ROOT}/services/traefik/config/rules/middlewares.yml"
    assert_line '172.30.100.160/29'
}

@test "trek_airport_buffers_gateway: the TREK router allows only the token endpoint and the MCP endpoint" {
    local prefix='traefik.http.routers.trek-api-trek-airport-buffers.'
    run yq -r ".services.trek.labels[] | select(test(\"^${prefix}rule=\"))" "${TREK}"
    assert_success
    assert_output "${prefix}rule=Host(\`trek.internal-api\`) && ClientIP(\`172.30.100.160/29\`) && ((Method(\`POST\`) && Path(\`/oauth/token\`)) || ((Method(\`POST\`) || Method(\`DELETE\`)) && Path(\`/mcp\`)))"
    run yq -r ".services.trek.labels[] | select(test(\"^${prefix}(entrypoints|middlewares|service|observability)\"))" "${TREK}"
    assert_output "${prefix}entrypoints=internal-api
${prefix}middlewares=chain-internal-api-trek@file
${prefix}service=trek
${prefix}observability.accesslogs=true
${prefix}observability.metrics=true"
}

@test "trek_airport_buffers_gateway: only this router admits the job's subnet" {
    run yq -r '.services.trek.labels[] | select(test("ClientIP")) | capture("ClientIP\\(`(?<s>[^`]+)`\\)").s' "${TREK}"
    assert_success
    assert_output '172.30.100.48/29
172.30.100.56/29
172.30.100.160/29'
    run grep -rlF '172.30.100.160/29' --include='compose*.yaml' "${REPO_ROOT}/services"
    run sort <<<"${output}"
    assert_output "${BOOTSTRAP}
${TREK}"
}
