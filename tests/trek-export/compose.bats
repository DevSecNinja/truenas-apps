#!/usr/bin/env bats
# Offline tracked-configuration checks for the TREK exporter stack and its
# Internal API gateway pair; no daemon, network or secrets are used.
# shellcheck disable=SC2016

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
        bash "${REPO_ROOT}/tests/setup_libs.sh"
    fi
    load "${REPO_ROOT}/tests/libs/bats-support/load"
    load "${REPO_ROOT}/tests/libs/bats-assert/load"
    command -v yq >/dev/null || skip "yq is not installed"
    COMPOSE="${REPO_ROOT}/services/trek-export/compose.yaml"
}

@test "trek_export_compose: the exporter is a hardened non-root one-shot backup job" {
    # Renovate owns the Python minor version and the digest.
    run yq -r '.services."trek-export".image' "${COMPOSE}"
    assert_success
    assert_regex "${output}" '^dhi\.io/python:3\.[0-9]+-debian13(@sha256:[0-9a-f]{64})?$'
    run yq -o=json -I=0 '.services."trek-export" | {"user": .user, "read_only": .read_only, "cap_drop": .cap_drop, "cap_add": .cap_add, "security_opt": .security_opt, "mem_limit": .mem_limit, "pids_limit": .pids_limit, "restart": .restart, "ports": .ports, "networks": .networks}' "${COMPOSE}"
    assert_success
    assert_output '{"user":"3137:3137","read_only":true,"cap_drop":["ALL"],"cap_add":null,"security_opt":["no-new-privileges=true"],"mem_limit":"128m","pids_limit":100,"restart":"no","ports":null,"networks":["api-trek-export"]}'
    run yq -r '.services."trek-export".labels[] | select(test("^dccd\\.backup"))' "${COMPOSE}"
    assert_output 'dccd.backup=oneshot'
    run yq -r '.services."trek-export".volumes | join(",")' "${COMPOSE}"
    assert_output './config:/app:ro,./data/export:/export,./data/state:/state'
    run yq -r '.services."trek-export".environment.TREK_URL' "${COMPOSE}"
    assert_output 'http://trek.internal-api:8446'
    run yq -r '.services."trek-export".depends_on."trek-export-init".condition' "${COMPOSE}"
    assert_output service_completed_successfully
}

@test "trek_export_compose: init rejects a missing, placeholder or foreign key before touching data" {
    local init
    init="$(yq -r '.services."trek-export-init".command[2]' "${COMPOSE}")"
    local stub="${BATS_TEST_TMPDIR}/bin"
    mkdir -p "${stub}"
    for cmd in mkdir chown chmod; do
        printf '#!/bin/sh\necho "%s $*" >>"%s/calls"\n' "${cmd}" "${BATS_TEST_TMPDIR}" >"${stub}/${cmd}"
        chmod +x "${stub}/${cmd}"
    done
    # Compose unescapes $$ to $ before the shell sees the command.
    init="${init//\$\$/\$}"
    for key in "" GENERATE CHANGE_ME ghp_notatrekkey; do
        TREK_API_KEY="${key}" PATH="${stub}:${PATH}" run sh -ec "${init}"
        assert_failure
        assert_output --partial "ERROR:"
    done
    assert [ ! -e "${BATS_TEST_TMPDIR}/calls" ]

    TREK_API_KEY=trek_synthetic PATH="${stub}:${PATH}" run sh -ec "${init}"
    assert_success
    run cat "${BATS_TEST_TMPDIR}/calls"
    assert_line 'chown 3137:3137 /data/export'
    assert_line 'chmod 700 /data/state'
}

@test "trek_export_compose: the api-trek-export network is internal, pinned and shared only with Traefik" {
    local bootstrap="${REPO_ROOT}/services/_bootstrap/compose.yaml"
    local traefik="${REPO_ROOT}/services/traefik/compose.yaml"
    run yq -o=json -I=0 '.networks."api-trek-export"' "${bootstrap}"
    assert_output '{"name":"api-trek-export","driver":"bridge","internal":true,"enable_ipv6":false,"ipam":{"config":[{"subnet":"172.30.100.48/29","ip_range":"172.30.100.48/30"}]}}'
    run yq -r '.services."arr-egress-init".networks | has("api-trek-export")' "${bootstrap}"
    assert_output true
    run yq -o=json -I=0 '.services.traefik.networks."api-trek-export"' "${traefik}"
    assert_output '{"ipv4_address":"172.30.100.54","aliases":["trek.internal-api"]}'
    run yq -o=json -I=0 '.networks."api-trek-export"' "${COMPOSE}"
    assert_output '{"name":"api-trek-export","external":true}'
    run grep -rlE '^[[:space:]]+- api-trek-export([[:space:]]|$)|^[[:space:]]+api-trek-export:[[:space:]]*$' \
        --include='compose*.yaml' "${REPO_ROOT}/services"
    run sort <<<"${output}"
    assert_output "${REPO_ROOT}/services/_bootstrap/compose.yaml
${REPO_ROOT}/services/traefik/compose.yaml
${REPO_ROOT}/services/trek-export/compose.yaml"
    run yq -r '.http.middlewares."internal-api-ipallowlist".ipAllowList.sourceRange[]' \
        "${REPO_ROOT}/services/traefik/config/rules/middlewares.yml"
    assert_line '172.30.100.48/29'
}

@test "trek_export_compose: the TREK router for the exporter is GET-only on four read paths from api-trek-export" {
    local trek="${REPO_ROOT}/services/trek/compose.yaml"
    local prefix='traefik.http.routers.trek-api-trek-export.'
    run yq -r ".services.trek.labels[] | select(test(\"^${prefix}rule=\"))" "${trek}"
    assert_output "${prefix}rule=Host(\`trek.internal-api\`) && ClientIP(\`172.30.100.48/29\`) && Method(\`GET\`) && (Path(\`/api/v1/trips\`) || PathRegexp(\`^/api/v1/trips/[0-9]+\$\`) || Path(\`/api/v1/bucket-list\`) || Path(\`/api/v1/stats\`))"
    run yq -r ".services.trek.labels[] | select(test(\"^${prefix}(entrypoints|middlewares|service|observability)\"))" "${trek}"
    assert_output "${prefix}entrypoints=internal-api
${prefix}middlewares=chain-internal-api-trek@file
${prefix}service=trek
${prefix}observability.accesslogs=true
${prefix}observability.metrics=true"
    run yq -r '.http.middlewares."chain-internal-api-trek".chain.middlewares | join(",")' \
        "${REPO_ROOT}/services/traefik/config/rules/middlewares-chains.yml"
    assert_output 'middlewares-encoded-characters,middlewares-strip-identity-headers,middlewares-rate-limit,middlewares-trek-secure-headers'
    # TREK's FORCE_HTTPS redirects plain HTTP unless the gateway says https.
    run yq -r '.http.middlewares."middlewares-trek-secure-headers".headers.customRequestHeaders."X-Forwarded-Proto"' \
        "${REPO_ROOT}/services/traefik/config/rules/middlewares.yml"
    assert_output https
}

@test "trek_export_compose: TrueNAS registry reserves 3137 for the exporter only" {
    run yq -o=json -I=0 '.apps."trek-export"' "${REPO_ROOT}/truenas-apps.json"
    assert_output '{"account_name":"svc-app-trek-export","account_id":3137,"admin_group_member":false}'
    run yq -r '[.apps[] | select(.account_id == 3137)] | length' "${REPO_ROOT}/truenas-apps.json"
    assert_output 1
    run grep -rhoE '\b3137:3137\b' "${REPO_ROOT}/services" --include='compose*.yaml'
    assert_output '3137:3137
3137:3137'
}
