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
    REGISTRY_HEAD=$'---\nsingle_consumer_entrypoints:\n  - {entrypoint: internal, consumer: c, reason: r}\n'
    write_exceptions ' []'
    write_traefik_static ':8444'
    write_traefik_ports '${HOST_HTTP_PORT:-80}:80' '${HOST_HTTPS_PORT:-443}:443'
}

# write_traefik_static INTERNAL_ADDRESS [ALLOWLIST_MIDDLEWARE]: http/https, a
# single-consumer "internal" entrypoint (allowlisted unless the middleware is
# "none") and a shared, allowlisted "shared" entrypoint on :8446.
write_traefik_static() {
    local middleware="${2:-monitoring-ipallowlist@file}" middlewares="      {}"
    [ "${middleware}" = none ] || middlewares="      middlewares:"$'\n'"        - ${middleware}"
    printf -- '---\nentryPoints:\n  http:\n    address: ":80"\n    asDefault: true\n  https:\n    address: ":443"\n    asDefault: true\n    http:\n      tls: {}\n  shared:\n    address: ":8446"\n    http:\n      middlewares:\n        - monitoring-ipallowlist@file\n  internal:\n    address: "%s"\n    http:\n%s\nproviders:\n  docker:\n    exposedByDefault: %s\n' \
        "$1" "${middlewares}" "${EXPOSED_BY_DEFAULT:-false}" >"${FIXTURE}/services/traefik/config/traefik.yml"
}

write_traefik_ports() {
    local port
    {
        printf -- '---\nservices:\n  traefik:\n    image: example.invalid/traefik\n    ports:\n'
        for port in "$@"; do
            printf "      - '%s'\n" "${port}"
        done
    } >"${FIXTURE}/services/traefik/compose.yaml"
}

# write_app NAME LABEL... writes a one-service compose file with these labels.
write_app() {
    local app="$1" label
    shift
    mkdir -p "${FIXTURE}/services/${app}"
    {
        printf -- "---\nservices:\n  %s:\n    image: example.invalid/app\n    labels:\n      - 'traefik.enable=true'\n" "${app}"
        for label in "$@"; do
            printf "      - '%s'\n" "${label}"
        done
    } >"${FIXTURE}/services/${app}/compose.yaml"
}

write_exceptions() {
    printf -- '%sexceptions:%s\n' "${REGISTRY_HEAD}" "$1" >"${FIXTURE}/services/traefik/outer-gate-exceptions.yaml"
}

# write_secrets APP LINE...: a SOPS-style dotenv file (metadata plus lines).
write_secrets() {
    local app="$1"
    shift
    mkdir -p "${FIXTURE}/services/${app}"
    printf '%s\n' "$@" 'sops_version=3.13.3' >"${FIXTURE}/services/${app}/secret.sops.env"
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
        'traefik.http.routers.monitor-rtr.entrypoints=internal' \
        'traefik.http.routers.monitor-rtr.middlewares=chain-no-auth@file' \
        'traefik.http.routers.quoted-rtr.rule=Host("gated.example") && Header("X-Proxy-Token", "${GATED_TOKEN}")' \
        'traefik.http.routers.quoted-rtr.middlewares=chain-no-auth@file'
    write_secrets gated 'GATED_TOKEN=ENC[AES256_GCM,data:c2VjcmV0,iv:aXY=,tag:dGFn,type:str]'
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
        'traefik.http.routers.wide-rtr.middlewares=chain-no-auth@file' \
        'traefik.http.routers.dquote-rtr.rule=Host(`leaky.example`) && Header(`X-Proxy-Token`, `${LEAKY_TOKEN}`) && (Path("/a(")) || Path("/b)")' \
        'traefik.http.routers.dquote-rtr.middlewares=chain-no-auth@file' \
        'traefik.http.routers.plain-rtr.rule=Host(`leaky.example`) && Header(`X-Proxy-Token`, `${PLAIN_TOKEN}`)' \
        'traefik.http.routers.plain-rtr.middlewares=chain-no-auth@file' \
        'traefik.http.routers.unset-rtr.rule=Host(`leaky.example`) && Header(`X-Proxy-Token`, `${UNSET_TOKEN}`)' \
        'traefik.http.routers.unset-rtr.middlewares=chain-no-auth@file'
    write_secrets leaky 'LEAKY_TOKEN=ENC[AES256_GCM,data:c2VjcmV0,iv:aXY=,tag:dGFn,type:str]' 'PLAIN_TOKEN=plaintext'
    check_fixture
    [ "${status}" -eq 1 ]
    local router
    for router in leaky-rtr literal-rtr wide-rtr dquote-rtr plain-rtr unset-rtr; do
        [[ "${output}" == *"#${router}: no outer gate"* ]]
    done
}

@test "outer gate: an override that replaces labels and drops Forward Auth is ungated" {
    write_app svc \
        'traefik.http.routers.svc-rtr.rule=Host(`svc.example`)' \
        'traefik.http.routers.svc-rtr.middlewares=chain-auth@file'
    cat >"${FIXTURE}/services/svc/compose.srv.yaml" <<'EOF'
---
services:
  svc:
    labels: !override
      - 'traefik.enable=true'
      - 'traefik.http.routers.svc-rtr.rule=Host(`svc-srv.example`)'
EOF
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"services/svc/compose.srv.yaml#svc-rtr: no outer gate"* ]]
    [[ "${output}" != *"services/svc/compose.yaml#svc-rtr"* ]]

    printf -- '---\nservices:\n  svc:\n    labels:\n      - "traefik.http.routers.svc-rtr.rule=Host(`svc-srv.example`)"\n' \
        >"${FIXTURE}/services/svc/compose.srv.yaml"
    check_fixture
    echo "${output}"
    [ "${status}" -eq 0 ]
}

@test "outer gate: an approval needs the owner, dates, and an unexpired review" {
    write_app open \
        'traefik.http.routers.a-rtr.rule=Host(`a.example`)' \
        'traefik.http.routers.b-rtr.rule=Host(`b.example`)' \
        'traefik.http.routers.c-rtr.rule=Host(`c.example`)'
    write_exceptions '
  - {file: services/open/compose.yaml, router: a-rtr, status: approved, reason: r, compensating_controls: [c], recorded: 2027-01-01, approved_by: DevSecNinja, approved_on: 2027-01-01, review_by: 2027-06-30}
  - {file: services/open/compose.yaml, router: b-rtr, status: approved, reason: r, compensating_controls: [c], recorded: 2027-01-01, approved_by: someone-else, approved_on: 2027-01-01, review_by: 2027-06-30}
  - {file: services/open/compose.yaml, router: c-rtr, status: approved, reason: r, compensating_controls: [c], recorded: 2026-06-01, approved_by: DevSecNinja, approved_on: 2026-06-01, review_by: 2027-01-14}'
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" != *"#a-rtr"* ]]
    [[ "${output}" == *"#b-rtr: only DevSecNinja can approve an exception"* ]]
    [[ "${output}" == *"#c-rtr: approval expired on 2027-01-14"* ]]
}

@test "outer gate: only baseline routes can be pending, and stale exceptions fail" {
    write_app gatus 'traefik.http.routers.gatus-rtr.rule=Host(`status.example`)'
    write_app open 'traefik.http.routers.new-rtr.rule=Host(`new.example`)'
    write_exceptions '
  - {file: services/gatus/compose.yaml, router: gatus-rtr, status: pending-owner-review, reason: r, compensating_controls: [c], recorded: 2026-12-13}
  - {file: services/open/compose.yaml, router: new-rtr, status: pending-owner-review, reason: r, compensating_controls: [c], recorded: 2026-12-13}
  - {file: services/open/compose.yaml, router: gone-rtr, status: pending-owner-review, reason: r, compensating_controls: [c], recorded: 2026-12-13}'
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" != *"#gatus-rtr"* ]]
    [[ "${output}" == *"#new-rtr: new routes without an outer gate need owner approval"* ]]
    [[ "${output}" == *"#gone-rtr: stale exception"* ]]
}

@test "outer gate: an entrypoint is internal only with a file IP allowlist and an unpublished port" {
    write_app svc \
        'traefik.http.routers.svc-rtr.rule=Host(`svc.example`)' \
        'traefik.http.routers.svc-rtr.entrypoints=internal' \
        'traefik.http.routers.svc-rtr.middlewares=chain-no-auth@file'
    check_fixture
    echo "${output}"
    [ "${status}" -eq 0 ]

    write_traefik_ports '${HOST_HTTPS_PORT:-443}:443' '8444:8444/tcp'
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"#svc-rtr: no outer gate"* ]]

    write_traefik_ports '443:443' '8440-8450:8440-8450/tcp'
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"#svc-rtr: no outer gate"* ]]

    write_traefik_ports '443:443' '8444:${MONITOR_PORT:-8444}'
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"a published port target is not a literal port"* ]]
    [[ "${output}" == *"#svc-rtr: no outer gate"* ]]

    write_traefik_ports '443:443'
    write_traefik_static ':8444' none
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"#svc-rtr: no outer gate"* ]]

    write_traefik_static ':8444' middlewares-rate-limit@file
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"#svc-rtr: no outer gate"* ]]
}

@test "outer gate: routers on a shared internal entrypoint scope consumer, method and path in every alternative" {
    write_app api \
        'traefik.http.routers.ok-rtr.rule=Host(`a.example`) && ClientIP(`10.0.0.2/32`) && Method(`GET`) && Path(`/api/x`)' \
        'traefik.http.routers.ok-rtr.entrypoints=shared' \
        'traefik.http.routers.alt-rtr.rule=Host(`a.example`) && ClientIP(`10.0.0.2/32`) && ((Method(`GET`) && PathPrefix(`/a/`)) || (Method(`POST`) && Path(`/b`)))' \
        'traefik.http.routers.alt-rtr.entrypoints=shared' \
        'traefik.http.routers.single-rtr.rule=Host(`a.example`)' \
        'traefik.http.routers.single-rtr.entrypoints=internal'
    check_fixture
    echo "${output}"
    [ "${status}" -eq 0 ]

    write_app api \
        'traefik.http.routers.noip-rtr.rule=Host(`a.example`) && Method(`GET`) && Path(`/api/x`)' \
        'traefik.http.routers.noip-rtr.entrypoints=shared' \
        'traefik.http.routers.halfip-rtr.rule=Host(`a.example`) && (ClientIP(`10.0.0.2/32`) && Method(`GET`) && Path(`/a`) || Method(`GET`) && Path(`/b`))' \
        'traefik.http.routers.halfip-rtr.entrypoints=shared' \
        'traefik.http.routers.anymethod-rtr.rule=Host(`a.example`) && ClientIP(`10.0.0.2/32`) && (Method(`GET`) && Path(`/a`) || PathPrefix(`/b`))' \
        'traefik.http.routers.anymethod-rtr.entrypoints=shared' \
        'traefik.http.routers.notpath-rtr.rule=Host(`a.example`) && ClientIP(`10.0.0.2/32`) && Method(`GET`) && !Path(`/a`)' \
        'traefik.http.routers.notpath-rtr.entrypoints=shared'
    check_fixture
    [ "${status}" -eq 1 ]
    local router
    for router in noip-rtr halfip-rtr anymethod-rtr notpath-rtr; do
        [[ "${output}" == *"#${router}: routers on internal entrypoint shared must match ClientIP, Method and Path"* ]]
    done
}

@test "outer gate: requests stay requested and single-consumer entrypoints must be internal" {
    REGISTRY_HEAD=$'---\nsingle_consumer_entrypoints:\n  - {entrypoint: https, consumer: c, reason: r}\nrequests:\n  - {id: r1, service: s, status: approved, summary: s, options: [o], recorded: 2026-12-13}\n'
    write_exceptions ' []'
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"entrypoint https: not an internal entrypoint"* ]]
    [[ "${output}" == *"request r1: status must be requested"* ]]
}

@test "outer gate: mixed-case labels, default routers and file-provider routers are inspected" {
    write_app mixed 'Traefik.HTTP.Routers.Open-rtr.Rule=Host(`mixed.example`)'
    write_app plain 'traefik.enable=true' 'traefik.http.services.plain.loadbalancer.server.port=80'
    write_app tcponly 'traefik.enable=true' 'traefik.tcp.routers.tcponly.rule=HostSNI(`*`)'
    write_app tcpmw 'traefik.tcp.middlewares.allow.ipallowlist.sourcerange=10.0.0.0/8'
    write_app numeric 'traefik.enable=1' 'traefik.http.services.numeric.loadbalancer.server.port=80'
    write_app short 'traefik.enable=T' 'traefik.http.services.short.loadbalancer.server.port=80'
    write_app interpolated 'traefik.enable=${TRAEFIK_ENABLED:-true}' 'traefik.http.routers.interpolated-rtr.rule=Host(`i.example`)' \
        'traefik.http.routers.interpolated-rtr.middlewares=chain-auth@file'
    write_app mixedproto 'traefik.enable=true' 'traefik.tcp.routers.mixedproto.rule=HostSNI(`*`)' \
        'traefik.http.services.mixedproto.loadbalancer.server.port=80'
    printf -- '[http.routers.toml-rtr]\n  rule = "Host(`toml.example`)"\n' >"${FIXTURE}/services/traefik/config/rules/open.TOML"
    printf -- '---\nhttp:\n  middlewares:\n    middlewares-rate-limit:\n      forwardAuth:\n        address: http://auth.invalid\n' \
        >"${FIXTURE}/services/traefik/config/rules/zz-dup.YAML"
    cat >"${FIXTURE}/services/traefik/config/rules/extra.yml" <<'EOF'
---
http:
  routers:
    file-rtr:
      rule: Host(`file.example`)
      entryPoints: [https]
      service: backend
    file-gated-rtr:
      rule: Host(`gated.example`)
      entryPoints: [https]
      middlewares: [chain-auth]
      service: backend
EOF
    mkdir -p "${FIXTURE}/services/traefik/config/rules/apps"
    printf -- '---\nhttp:\n  routers:\n    nested-rtr:\n      rule: Host(`nested.example`)\n      service: backend\n' \
        >"${FIXTURE}/services/traefik/config/rules/apps/open.yml"
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"services/mixed/compose.yaml#Open-rtr: no outer gate"* ]]
    [[ "${output}" == *"services/plain/compose.yaml: service plain enables Traefik without an HTTP router"* ]]
    [[ "${output}" == *"services/traefik/config/rules/extra.yml#file-rtr: no outer gate"* ]]
    [[ "${output}" == *"services/traefik/config/rules/apps/open.yml#nested-rtr: no outer gate"* ]]
    [[ "${output}" == *"services/tcponly/compose.yaml#tcp:tcponly: no outer gate"* ]]
    [[ "${output}" != *"service tcponly enables Traefik"* ]]
    [[ "${output}" == *"services/mixedproto/compose.yaml: service mixedproto enables Traefik without an HTTP router"* ]]
    [[ "${output}" == *"services/tcpmw/compose.yaml: service tcpmw enables Traefik without an HTTP router"* ]]
    [[ "${output}" == *"services/numeric/compose.yaml: service numeric enables Traefik without an HTTP router"* ]]
    [[ "${output}" == *"services/short/compose.yaml: service short enables Traefik without an HTTP router"* ]]
    [[ "${output}" == *"services/interpolated/compose.yaml: service interpolated sets traefik.enable to a value that is not a literal boolean"* ]]
    [[ "${output}" == *"rules/open.TOML: TOML rules are not inspected"* ]]
    [[ "${output}" == *"rules/zz-dup.YAML: duplicate middleware middlewares-rate-limit"* ]]
    [[ "${output}" != *"file-gated-rtr"* ]]
}

@test "outer gate: header secrets follow dccd's secret file selection" {
    local encrypted='ENC[AES256_GCM,data:c2VjcmV0,iv:aXY=,tag:dGFn,type:str]'
    local header='Host(`hdr.example`) && Header(`X-Proxy-Token`, `${HDR_TOKEN}`)'
    # The server file replaces the base file, so an override cannot borrow the base secret.
    mkdir -p "${FIXTURE}/services/shadow"
    printf -- '---\nservices:\n  shadow:\n    image: example.invalid/app\n' >"${FIXTURE}/services/shadow/compose.yaml"
    printf -- "---\nservices:\n  shadow:\n    labels:\n      - 'traefik.enable=true'\n      - 'traefik.http.routers.shadow-rtr.rule=%s'\n" "${header}" \
        >"${FIXTURE}/services/shadow/compose.srv.yaml"
    write_secrets shadow "HDR_TOKEN=${encrypted}"
    printf '%s\n' "OTHER=${encrypted}" 'sops_version=3.13.3' >"${FIXTURE}/services/shadow/secret.srv.sops.env"
    # The base Compose file deploys with either file, so both must encrypt it.
    write_app both "traefik.http.routers.both-rtr.rule=${header}"
    write_secrets both "HDR_TOKEN=${encrypted}"
    printf '%s\n' 'HDR_TOKEN=plaintext' 'sops_version=3.13.3' >"${FIXTURE}/services/both/secret.srv.sops.env"
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"services/shadow/compose.srv.yaml#shadow-rtr: no outer gate"* ]]
    [[ "${output}" == *"services/both/compose.yaml#both-rtr: no outer gate"* ]]

    printf '%s\n' "HDR_TOKEN=${encrypted}" 'sops_version=3.13.3' >"${FIXTURE}/services/shadow/secret.srv.sops.env"
    printf '%s\n' "HDR_TOKEN=${encrypted}" 'sops_version=3.13.3' >"${FIXTURE}/services/both/secret.srv.sops.env"
    check_fixture
    echo "${output}"
    [ "${status}" -eq 0 ]
}

@test "outer gate: a middleware-only override that removes Forward Auth is caught" {
    write_app mw \
        'traefik.http.routers.mw-rtr.rule=Host(`mw.example`)' \
        'traefik.http.routers.mw-rtr.middlewares=mw-chain' \
        'traefik.http.middlewares.mw-chain.chain.middlewares=chain-auth@file'
    printf -- "---\nservices:\n  mw:\n    labels:\n      - 'traefik.http.middlewares.mw-chain.chain.middlewares=chain-no-auth@file'\n" \
        >"${FIXTURE}/services/mw/compose.srv.yaml"
    # The same override on top of a compose.yml base.
    mkdir -p "${FIXTURE}/services/mwyml"
    sed 's/  mw:/  mwyml:/; s/mw-/mwyml-/g' "${FIXTURE}/services/mw/compose.yaml" >"${FIXTURE}/services/mwyml/compose.yml"
    sed 's/  mw:/  mwyml:/; s/mw-/mwyml-/g' "${FIXTURE}/services/mw/compose.srv.yaml" >"${FIXTURE}/services/mwyml/compose.srv.yaml"
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"services/mw/compose.srv.yaml#mw-rtr: no outer gate"* ]]
    [[ "${output}" != *"services/mw/compose.yaml#mw-rtr"* ]]
    [[ "${output}" == *"services/mwyml/compose.srv.yaml#mwyml-rtr: no outer gate"* ]]
    [[ "${output}" != *"services/mwyml/compose.yml#mwyml-rtr"* ]]
}

@test "outer gate: a client certificate gates a router only when every router for its host shares the options" {
    cat >"${FIXTURE}/services/traefik/config/rules/mtls.yml" <<'EOF'
---
tls:
  options:
    mtls:
      clientAuth:
        clientAuthType: RequireAndVerifyClientCert
        caFiles: [/certs/ca.pem]
EOF
    # A plaintext monitoring router for the same host does not conflict.
    write_app cert \
        'traefik.http.routers.cert-rtr.rule=Host(`cert.example`)' \
        'traefik.http.routers.cert-rtr.entrypoints=https' \
        'traefik.http.routers.cert-rtr.tls.options=mtls@file' \
        'traefik.http.routers.cert-rtr.middlewares=chain-no-auth@file' \
        'traefik.http.routers.cert-monitor.rule=Host(`cert.example`)' \
        'traefik.http.routers.cert-monitor.entrypoints=internal'
    check_fixture
    echo "${output}"
    [ "${status}" -eq 0 ]

    # A rule the checker cannot decode (a Go escape) may name the same host.
    write_app escaped \
        'traefik.http.routers.escaped-rtr.rule=Host("cert\u002eexample")' \
        'traefik.http.routers.escaped-rtr.entrypoints=https' \
        'traefik.http.routers.escaped-rtr.middlewares=chain-auth@file'
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"services/cert/compose.yaml#cert-rtr: no outer gate"* ]]
    rm -r "${FIXTURE}/services/escaped"

    # Double negation still matches the host, and Compose renders
    # `${DOMAIN}` and `$DOMAIN` the same, so both conflict as well.
    write_app negated \
        'traefik.http.routers.negated-rtr.rule=!!Host(`cert.example`) && PathPrefix(`/x`)' \
        'traefik.http.routers.negated-rtr.entrypoints=https' \
        'traefik.http.routers.negated-rtr.middlewares=chain-auth@file'
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"services/cert/compose.yaml#cert-rtr: no outer gate"* ]]
    rm -r "${FIXTURE}/services/negated"
    write_app spelled \
        'traefik.http.routers.spelled-a.rule=Host(`vars.${DOMAIN}`)' \
        'traefik.http.routers.spelled-a.entrypoints=https' \
        'traefik.http.routers.spelled-a.tls.options=mtls@file' \
        'traefik.http.routers.spelled-a.middlewares=chain-no-auth@file' \
        'traefik.http.routers.spelled-b.rule=Host(`vars.$DOMAIN`) && PathPrefix(`/x`)' \
        'traefik.http.routers.spelled-b.entrypoints=https' \
        'traefik.http.routers.spelled-b.middlewares=chain-auth@file'
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"services/spelled/compose.yaml#spelled-a: no outer gate"* ]]
    rm -r "${FIXTURE}/services/spelled"
    write_app crossing \
        'traefik.http.routers.crossing-a.rule=Host(`cross.${DOMAIN}`)' \
        'traefik.http.routers.crossing-a.entrypoints=https' \
        'traefik.http.routers.crossing-a.tls.options=mtls@file' \
        'traefik.http.routers.crossing-a.middlewares=chain-no-auth@file' \
        'traefik.http.routers.crossing-b.rule=Host(`${PREFIX}.example`) && PathPrefix(`/x`)' \
        'traefik.http.routers.crossing-b.entrypoints=https' \
        'traefik.http.routers.crossing-b.middlewares=chain-auth@file'
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"services/crossing/compose.yaml#crossing-a: no outer gate"* ]]
    rm -r "${FIXTURE}/services/crossing"

    # A second TLS router for the same host (matcher alias and case included)
    # with the default options makes Traefik fall back to them.
    write_app other \
        'traefik.http.routers.other-rtr.rule=host("CERT.example") && PathPrefix(`/x`)' \
        'traefik.http.routers.other-rtr.entrypoints=https' \
        'traefik.http.routers.other-rtr.middlewares=chain-auth@file'
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"services/cert/compose.yaml#cert-rtr: no outer gate"* ]]

    # An override that only changes another router's TLS options also conflicts.
    rm -r "${FIXTURE}/services/other"
    write_app other \
        'traefik.http.routers.other-rtr.rule=Host(`cert.example`) && PathPrefix(`/x`)' \
        'traefik.http.routers.other-rtr.entrypoints=https' \
        'traefik.http.routers.other-rtr.tls.options=mtls@file' \
        'traefik.http.routers.other-rtr.middlewares=chain-auth@file'
    check_fixture
    [ "${status}" -eq 0 ]
    printf -- "---\nservices:\n  other:\n    labels:\n      - 'traefik.http.routers.other-rtr.tls.options=default'\n" \
        >"${FIXTURE}/services/other/compose.srv.yaml"
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"services/cert/compose.yaml#cert-rtr: no outer gate"* ]]
}

@test "outer gate: a TCP router is gated only by a client certificate Traefik terminates and requires" {
    cat >"${FIXTURE}/services/traefik/config/rules/mtls.yml" <<'EOF'
---
tls:
  options:
    mtls:
      clientAuth:
        clientAuthType: RequireAndVerifyClientCert
        caFiles: [/certs/ca.pem]
    optional:
      clientAuth:
        clientAuthType: VerifyClientCertIfGiven
        caFiles: [/certs/ca.pem]
tcp:
  routers:
    file-open:
      rule: HostSNI(`*`)
      entryPoints: [postgres]
      service: db
    file-gated:
      rule: HostSNI(`file.example`)
      entryPoints: [postgres]
      service: db
      tls:
        options: mtls
EOF
    # An HTTP router of the same name stays separate from the TCP router.
    write_app db \
        'traefik.tcp.routers.db-rtr.rule=HostSNI(`db.example`)' \
        'traefik.tcp.routers.db-rtr.entrypoints=postgres' \
        'traefik.tcp.routers.db-rtr.tls=true' \
        'traefik.tcp.routers.db-rtr.tls.options=mtls@file' \
        'traefik.tcp.routers.db-rtr.service=db' \
        'traefik.tcp.services.db.loadbalancer.server.port=5432' \
        'traefik.tcp.routers.short-rtr.rule=HostSNI(`short.example`)' \
        'traefik.tcp.routers.short-rtr.tls=TRUE' \
        'traefik.tcp.routers.short-rtr.tls.options=mtls@file' \
        'traefik.tcp.routers.short-rtr.tls.passthrough=F' \
        'traefik.tcp.routers.short-rtr.service=db' \
        'traefik.http.routers.db-rtr.rule=Host(`db.example`)' \
        'traefik.http.routers.db-rtr.middlewares=chain-auth@file'
    write_app weak \
        'traefik.tcp.routers.default-rtr.rule=HostSNI(`weak.example`)' \
        'traefik.tcp.routers.default-rtr.tls=true' \
        'traefik.tcp.routers.passthrough-rtr.rule=HostSNI(`weak.example`)' \
        'traefik.tcp.routers.passthrough-rtr.tls.passthrough=true' \
        'traefik.tcp.routers.passthrough-rtr.tls.options=mtls@file' \
        'traefik.tcp.routers.disabled-rtr.rule=HostSNI(`weak.example`)' \
        'traefik.tcp.routers.disabled-rtr.tls=false' \
        'traefik.tcp.routers.disabled-rtr.tls.options=mtls@file' \
        'traefik.tcp.routers.optional-rtr.rule=HostSNI(`weak.example`)' \
        'traefik.tcp.routers.optional-rtr.tls.options=optional@file' \
        'traefik.tcp.routers.docker-rtr.rule=HostSNI(`weak.example`)' \
        'traefik.tcp.routers.docker-rtr.tls.options=mtls' \
        'traefik.tcp.routers.internal-rtr.rule=HostSNI(`*`)' \
        'traefik.tcp.routers.internal-rtr.entrypoints=internal' \
        'traefik.tcp.routers.numeric-rtr.rule=HostSNI(`weak.example`)' \
        'traefik.tcp.routers.numeric-rtr.tls=true' \
        'traefik.tcp.routers.numeric-rtr.tls.options=mtls@file' \
        'traefik.tcp.routers.numeric-rtr.tls.passthrough=1' \
        'traefik.tcp.routers.interpolated-rtr.rule=HostSNI(`weak.example`)' \
        'traefik.tcp.routers.interpolated-rtr.tls.options=mtls@file' \
        'traefik.tcp.routers.interpolated-rtr.tls.passthrough=${PASSTHROUGH:-false}' \
        'traefik.tcp.routers.toggle-rtr.rule=HostSNI(`*`)' \
        'traefik.tcp.routers.toggle-rtr.tls=T' \
        'traefik.tcp.routers.toggle-rtr.tls.options=mtls@file' \
        'traefik.tcp.routers.spaced-rtr.rule=HostSNI(`*`)' \
        'traefik.tcp.routers.spaced-rtr.tls.options=mtls@file' \
        'traefik.tcp.routers.spaced-rtr.tls.passthrough= false'
    check_fixture
    echo "${output}"
    [ "${status}" -eq 1 ]
    [[ "${output}" != *"#tcp:db-rtr"* ]]
    [[ "${output}" != *"#db-rtr"* ]]
    [[ "${output}" != *"file-gated"* ]]
    [[ "${output}" == *"services/traefik/config/rules/mtls.yml#tcp:file-open: no outer gate"* ]]
    local router
    [[ "${output}" != *"#tcp:short-rtr"* ]]
    for router in default passthrough disabled optional docker internal numeric interpolated toggle spaced; do
        [[ "${output}" == *"services/weak/compose.yaml#tcp:${router}-rtr: no outer gate"* ]]
    done

    # A recorded exception names the TCP router with its prefix.
    rm -r "${FIXTURE}/services/weak"
    write_exceptions '
  - {file: services/traefik/config/rules/mtls.yml, router: "tcp:file-open", status: approved, reason: r, compensating_controls: [c], recorded: 2027-01-01, approved_by: DevSecNinja, approved_on: 2027-01-01, review_by: 2027-06-30}'
    check_fixture
    echo "${output}"
    [ "${status}" -eq 0 ]

    # An HTTP router may not take the TCP prefix, which could shadow a TCP
    # router's identity in either provider.
    write_app clash \
        'traefik.http.routers.tcp:db-rtr.rule=Host(`clash.example`)' \
        'traefik.http.routers.tcp:db-rtr.middlewares=chain-auth@file'
    printf -- '---\nhttp:\n  routers:\n    tcp:file-open:\n      rule: Host(`clash.example`)\n      middlewares: [chain-auth]\n      service: backend\n' \
        >"${FIXTURE}/services/traefik/config/rules/clash.yml"
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"services/clash/compose.yaml: service clash has HTTP router tcp:db-rtr, which uses the reserved prefix tcp:"* ]]
    [[ "${output}" == *"rules/clash.yml: HTTP router tcp:file-open uses the reserved prefix tcp:"* ]]

    # Traefik matches file-provider fields case-insensitively, so a
    # differently cased field could hide a router or a passthrough setting.
    printf -- '---\nTCP:\n  routers:\n    hidden:\n      rule: HostSNI(`*`)\n      service: db\n' \
        >"${FIXTURE}/services/traefik/config/rules/upper.yml"
    printf -- '---\ntcp:\n  routers:\n    cased:\n      rule: HostSNI(`*`)\n      service: db\n      tls:\n        options: mtls\n        Passthrough: true\n' \
        >"${FIXTURE}/services/traefik/config/rules/cased.yml"
    # A base service disabled there and enabled only by an override is the
    # override's responsibility.
    write_app dormant 'traefik.enable=false' \
        'traefik.tcp.routers.dormant-rtr.rule=HostSNI(`*`)' \
        'traefik.tcp.routers.dormant-rtr.service=dormant'
    printf -- "---\nservices:\n  dormant:\n    labels:\n      - 'traefik.enable=true'\n" \
        >"${FIXTURE}/services/dormant/compose.srv.yaml"
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"rules/upper.yml: field TCP must use Traefik's documented casing"* ]]
    [[ "${output}" == *"rules/cased.yml: field Passthrough must use Traefik's documented casing"* ]]
    [[ "${output}" == *"services/dormant/compose.srv.yaml#tcp:dormant-rtr: no outer gate"* ]]

    # Traefik sorts label keys and merges them case-insensitively, and reads
    # TLS option fields the same way, so case variants of one key fail.
    write_app dupcase \
        'traefik.tcp.routers.dup-rtr.rule=HostSNI(`*`)' \
        'traefik.tcp.routers.dup-rtr.tls=true' \
        'traefik.tcp.routers.dup-rtr.tls.options=mtls@file' \
        'traefik.tcp.routers.dup-rtr.tls.passthrough=true' \
        'traefik.tcp.routers.dup-rtr.TLS.Passthrough=false'
    write_app merged \
        'traefik.tcp.routers.merged-rtr.rule=HostSNI(`*`)' \
        'traefik.tcp.routers.merged-rtr.tls.options=mtls@file' \
        'traefik.tcp.routers.merged-rtr.tls.passthrough=false'
    printf -- "---\nservices:\n  merged:\n    labels:\n      - 'traefik.tcp.routers.merged-rtr.TLS.Passthrough=true'\n" \
        >"${FIXTURE}/services/merged/compose.srv.yaml"
    printf -- '---\ntls:\n  options:\n    alias:\n      clientAuth:\n        caFiles: [/certs/ca.pem]\n        clientAuthType: RequireAndVerifyClientCert\n        clientauthtype: NoClientCert\n' \
        >"${FIXTURE}/services/traefik/config/rules/alias.yml"
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"services/dupcase/compose.yaml: service dupcase sets traefik.tcp.routers.dup-rtr.tls.passthrough more than once with different casing"* ]]
    [[ "${output}" == *"services/merged/compose.srv.yaml: service merged sets traefik.tcp.routers.merged-rtr.tls.passthrough more than once with different casing"* ]]
    [[ "${output}" != *"services/merged/compose.yaml: service merged sets"* ]]
    [[ "${output}" == *"rules/alias.yml: field clientauthtype must use Traefik's documented casing"* ]]
}

@test "outer gate: the Docker provider must not expose containers by default" {
    EXPOSED_BY_DEFAULT=true write_traefik_static ':8444'
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"providers.docker.exposedByDefault must be false"* ]]

    # Traefik's default is true, so a missing setting fails too.
    write_traefik_static ':8444'
    sed -i '/exposedByDefault/d' "${FIXTURE}/services/traefik/config/traefik.yml"
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"providers.docker.exposedByDefault must be false"* ]]
}

@test "outer gate: legacy Compose filenames and disabled services' middlewares are handled like dccd and Traefik" {
    mkdir -p "${FIXTURE}/services/legacy"
    printf -- "---\nservices:\n  legacy:\n    labels:\n      - 'traefik.enable=true'\n      - 'traefik.http.routers.legacy-rtr.rule=Host(\`legacy.example\`)'\n" \
        >"${FIXTURE}/services/legacy/docker-compose.yaml"
    mkdir -p "${FIXTURE}/services/pool"
    cat >"${FIXTURE}/services/pool/compose.yaml" <<'EOF'
---
services:
  web:
    labels:
      - 'traefik.enable=true'
      - 'traefik.http.routers.pool-rtr.rule=Host(`pool.example`)'
      - 'traefik.http.routers.pool-rtr.middlewares=gate'
      - 'traefik.http.middlewares.gate.headers.customrequestheaders.X-Test=1'
  sidecar:
    labels:
      - 'traefik.enable=false'
      - 'traefik.http.middlewares.gate.forwardauth.address=http://auth.invalid'
EOF
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"services/legacy/docker-compose.yaml#legacy-rtr: no outer gate"* ]]
    [[ "${output}" == *"services/pool/compose.yaml#pool-rtr: no outer gate"* ]]
}

@test "outer gate: labels inherited through extends and whole-service overrides are inspected" {
    mkdir -p "${FIXTURE}/services/ext/config"
    cat >"${FIXTURE}/services/ext/config/base.yml" <<'EOF'
---
services:
  base:
    labels:
      - 'traefik.http.routers.ext-rtr.rule=Host(`ext.example`)'
EOF
    cat >"${FIXTURE}/services/ext/compose.yaml" <<'EOF'
---
services:
  web:
    extends:
      file: ./config/base.yml
      service: base
    labels:
      - 'traefik.enable=true'
EOF
    write_app svc \
        'traefik.http.routers.svc-rtr.rule=Host(`svc.example`)' \
        'traefik.http.routers.svc-rtr.middlewares=chain-auth@file'
    cat >"${FIXTURE}/services/svc/compose.srv.yaml" <<'EOF'
---
services:
  svc: !override
    image: example.invalid/app
    labels:
      - 'traefik.enable=true'
      - 'traefik.http.routers.svc-rtr.rule=Host(`svc.example`)'
EOF
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"services/ext/compose.yaml#ext-rtr: no outer gate"* ]]
    [[ "${output}" == *"services/svc/compose.srv.yaml#svc-rtr: no outer gate"* ]]
    [[ "${output}" != *"services/svc/compose.yaml#svc-rtr"* ]]

    rm "${FIXTURE}/services/ext/config/base.yml"
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"Outer-gate check failed:"*"cannot resolve extends"* ]]
}

@test "outer gate: implicit default entrypoints are scoped, and same-file extends resolves" {
    sed -i 's/^  shared:$/  shared:\n    asDefault: true/' \
        "${FIXTURE}/services/traefik/config/traefik.yml"
    write_app implicit \
        'traefik.http.routers.implicit-rtr.rule=Host(`implicit.example`)' \
        'traefik.http.routers.implicit-rtr.middlewares=chain-auth@file'
    mkdir -p "${FIXTURE}/services/samefile"
    cat >"${FIXTURE}/services/samefile/compose.yaml" <<'EOF'
---
services:
  base:
    image: example.invalid/app
    labels:
      - 'traefik.http.routers.same-rtr.rule=Host(`same.example`)'
      - 'traefik.http.routers.same-rtr.entrypoints=https'
      - 'traefik.http.routers.same-rtr.middlewares=chain-auth@file'
  web:
    extends:
      service: base
    labels:
      - 'traefik.enable=true'
EOF
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"#implicit-rtr: routers on internal entrypoint shared must match ClientIP, Method and Path"* ]]
    [[ "${output}" != *"cannot resolve extends"* ]]
    [[ "${output}" != *"same-rtr"* ]]
}

@test "outer gate: include is rejected, extends tags apply at each step, and disabled services are skipped" {
    mkdir -p "${FIXTURE}/services/tmpl/config"
    cat >"${FIXTURE}/services/tmpl/config/base.yml" <<'EOF'
---
services:
  gated:
    labels:
      - 'traefik.http.routers.tmpl-rtr.middlewares=chain-auth@file'
  blank:
    extends:
      service: gated
    labels: !reset []
EOF
    cat >"${FIXTURE}/services/tmpl/compose.yaml" <<'EOF'
---
services:
  web:
    extends:
      file: ./config/base.yml
      service: blank
    labels:
      - 'traefik.enable=true'
      - 'traefik.http.routers.tmpl-rtr.rule=Host(`tmpl.example`)'
EOF
    write_app off 'traefik.enable=false' 'traefik.http.routers.off-rtr.rule=Host(`off.example`)'
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"services/tmpl/compose.yaml#tmpl-rtr: no outer gate"* ]]
    [[ "${output}" != *"off-rtr"* ]]

    printf -- '---\ninclude:\n  - config/base.yml\nservices: {}\n' >"${FIXTURE}/services/tmpl/compose.yaml"
    check_fixture
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"top-level include is not supported"* ]]
}