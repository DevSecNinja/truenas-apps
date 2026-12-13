#!/usr/bin/env bats
# Outer-gate policy (docs/ARCHITECTURE.md#outer-gate-policy): every Traefik
# router on a client entrypoint needs Forward Auth, a header secret or a client
# certificate, unless services/traefik/outer-gate-exceptions.yaml records an
# exception. Offline; reads tracked YAML only.
# shellcheck disable=SC2016

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    CHECKER="${REPO_ROOT}/scripts/check-outer-gates.mjs"
    FIXTURE="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "${FIXTURE}/services/traefik/config"
    cp -R "${REPO_ROOT}/services/traefik/config/rules" "${FIXTURE}/services/traefik/config/rules"
    printf -- '---\nexceptions: []\n' >"${FIXTURE}/services/traefik/outer-gate-exceptions.yaml"
}

# write_app NAME LABEL... writes a one-service compose file with these labels.
write_app() {
    local app="$1" label
    shift
    mkdir -p "${FIXTURE}/services/${app}"
    {
        printf -- '---\nservices:\n  %s:\n    image: example.invalid/app\n    labels:\n' "${app}"
        for label in "$@"; do
            printf "      - '%s'\n" "${label}"
        done
    } >"${FIXTURE}/services/${app}/compose.yaml"
}

write_exceptions() {
    printf -- '---\nexceptions:\n%s\n' "$1" >"${FIXTURE}/services/traefik/outer-gate-exceptions.yaml"
}

check_fixture() {
    run node "${CHECKER}" --root "${FIXTURE}" --today 2027-01-15
}

@test "outer gate: every ungated router in the repository has a recorded exception" {
    run node "${CHECKER}" --root "${REPO_ROOT}"
    echo "${output}"
    [ "${status}" -eq 0 ]
}

@test "outer gate: a no-auth router without an exception fails" {
    write_app open \
        'traefik.http.routers.open-rtr.rule=Host(`open.example`)' \
        'traefik.http.routers.open-rtr.entrypoints=https' \
        'traefik.http.routers.open-rtr.middlewares=chain-no-auth@file'
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"services/open/compose.yaml#open-rtr: no outer gate"* ]]
}

@test "outer gate: Forward Auth, header secrets, deny-all, no-op and internal routers need no exception" {
    write_app gated \
        'traefik.http.routers.web-rtr.rule=Host(`gated.example`)' \
        'traefik.http.routers.web-rtr.middlewares=chain-auth@file' \
        'traefik.http.routers.chain-rtr.rule=Host(`gated.example`) && PathPrefix(`/x`)' \
        'traefik.http.routers.chain-rtr.middlewares=gated-chain' \
        'traefik.http.middlewares.gated-chain.chain.middlewares=chain-auth-dawarich@file' \
        'traefik.http.routers.mobile-rtr.rule=Host(`gated.example`) && Header(`X-Proxy-Token`, `${GATED_TOKEN}`) && (Path(`/a`) || Path(`/b`))' \
        'traefik.http.routers.mobile-rtr.middlewares=chain-no-auth@file' \
        'traefik.http.routers.deny-rtr.rule=Host(`gated.example`) && Path(`/register`)' \
        'traefik.http.routers.deny-rtr.middlewares=gated-deny' \
        'traefik.http.middlewares.gated-deny.ipallowlist.sourcerange=192.0.2.1/32' \
        'traefik.http.routers.redirect-rtr.rule=Host(`redirect.example`)' \
        'traefik.http.routers.redirect-rtr.service=noop@internal' \
        'traefik.http.routers.monitor-rtr.rule=Host(`gated.example`)' \
        'traefik.http.routers.monitor-rtr.entrypoints=monitoring' \
        'traefik.http.routers.monitor-rtr.middlewares=chain-no-auth@file'
    check_fixture
    echo "${output}"
    [ "${status}" -eq 0 ]
}

@test "outer gate: a header secret that a top-level alternative can bypass is not a gate" {
    write_app leaky \
        'traefik.http.routers.leaky-rtr.rule=Host(`leaky.example`) && Header(`X-Proxy-Token`, `${LEAKY_TOKEN}`) && Path(`/a`) || Path(`/b`)' \
        'traefik.http.routers.leaky-rtr.middlewares=chain-no-auth@file' \
        'traefik.http.routers.literal-rtr.rule=Host(`leaky.example`) && Header(`X-Proxy-Token`, `hardcoded`)' \
        'traefik.http.routers.literal-rtr.middlewares=chain-no-auth@file' \
        'traefik.http.routers.wide-rtr.rule=Host(`leaky.example`) && Header(`X-Proxy-Token`, `${LEAKY_TOKEN}`) && (Path(`/a`)) || (Path(`/b`))' \
        'traefik.http.routers.wide-rtr.middlewares=chain-no-auth@file'
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"#leaky-rtr: no outer gate"* ]]
    [[ "${output}" == *"#literal-rtr: no outer gate"* ]]
    [[ "${output}" == *"#wide-rtr: no outer gate"* ]]
}

@test "outer gate: an approval needs the owner, dates, and an unexpired review" {
    write_app open \
        'traefik.http.routers.a-rtr.rule=Host(`a.example`)' \
        'traefik.http.routers.b-rtr.rule=Host(`b.example`)' \
        'traefik.http.routers.c-rtr.rule=Host(`c.example`)'
    write_exceptions '  - {file: services/open/compose.yaml, router: a-rtr, status: approved, reason: r, compensating_controls: [c], recorded: 2027-01-01, approved_by: DevSecNinja, approved_on: 2027-01-01, review_by: 2027-06-30}
  - {file: services/open/compose.yaml, router: b-rtr, status: approved, reason: r, compensating_controls: [c], recorded: 2027-01-01, approved_by: someone-else, approved_on: 2027-01-01, review_by: 2027-06-30}
  - {file: services/open/compose.yaml, router: c-rtr, status: approved, reason: r, compensating_controls: [c], recorded: 2026-06-01, approved_by: DevSecNinja, approved_on: 2026-06-01, review_by: 2027-01-14}'
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" != *"#a-rtr"* ]]
    [[ "${output}" == *"#b-rtr: only DevSecNinja can approve an exception"* ]]
    [[ "${output}" == *"#c-rtr: approval expired on 2027-01-14"* ]]
}

@test "outer gate: new routes cannot be pending, and stale exceptions fail" {
    write_app open \
        'traefik.http.routers.old-rtr.rule=Host(`old.example`)' \
        'traefik.http.routers.new-rtr.rule=Host(`new.example`)'
    write_exceptions '  - {file: services/open/compose.yaml, router: old-rtr, status: pending-owner-review, reason: r, compensating_controls: [c], recorded: 2026-12-13}
  - {file: services/open/compose.yaml, router: new-rtr, status: pending-owner-review, reason: r, compensating_controls: [c], recorded: 2026-12-14}
  - {file: services/open/compose.yaml, router: gone-rtr, status: pending-owner-review, reason: r, compensating_controls: [c], recorded: 2026-12-13}'
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" != *"#old-rtr"* ]]
    [[ "${output}" == *"#new-rtr: new routes without an outer gate need owner approval"* ]]
    [[ "${output}" == *"#gone-rtr: stale exception"* ]]
}
