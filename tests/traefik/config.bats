#!/usr/bin/env bats
# Offline invariants for the Traefik static and file-provider configuration:
# no daemon, pulls or secrets.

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
    TRAEFIK_YML="${REPO_ROOT}/services/traefik/config/traefik.yml"
    RULES="${REPO_ROOT}/services/traefik/config/rules"
}

@test "the metrics router comes from the file provider, not the internal provider" {
    # A generated prometheus@internal router can be built before the file
    # provider loads metrics-ipallowlist and is then disabled at startup.
    run yq -r '.metrics.prometheus.manualRouting' "${TRAEFIK_YML}"
    assert_output "true"
    run yq -r '.metrics.prometheus.entryPoint' "${TRAEFIK_YML}"
    assert_output "metrics"
    run yq -r '.http.routers.metrics | [(.entryPoints | join(",")), .rule, .service] | join(" ")' "${RULES}/routers-internal.yml"
    assert_output 'metrics PathPrefix(`/metrics`) prometheus@internal'
}

@test "the metrics entrypoint keeps the Alloy-only ipAllowList" {
    run yq -r '.entryPoints.metrics.http.middlewares | join(",")' "${TRAEFIK_YML}"
    assert_output "metrics-ipallowlist@file"
    run yq -r '.http.middlewares["metrics-ipallowlist"].ipAllowList.sourceRange | join(",")' "${RULES}/middlewares.yml"
    assert_output "172.30.100.8/29"
    run yq -r '.services.traefik.ports | join(",")' "${REPO_ROOT}/services/traefik/compose.yaml"
    refute_output --partial "8082"
}

@test "the https entrypoint allows slow uploads but keeps bounded idle connections" {
    # The 60s default readTimeout covers the request body and cut off Immich
    # mobile uploads with a 502. writeTimeout also spans the body read, so a
    # non-zero value would reintroduce the cut-off.
    run yq -r '.entryPoints.https.transport.respondingTimeouts | [.readTimeout, .writeTimeout, .idleTimeout] | join(",")' "${TRAEFIK_YML}"
    assert_output "600s,0s,180s"
}

@test "https and http reject encoded NUL and backslash for every router" {
    local ep
    for ep in https http; do
        run yq -r ".entryPoints.${ep}.http.encodedCharacters | [.allowEncodedNullCharacter, .allowEncodedBackSlash] | join(\",\")" "${TRAEFIK_YML}"
        assert_output "false,false"
    done
}

@test "monitoring, metrics and internal-api entrypoints reject every encoded character" {
    local ep
    for ep in monitoring metrics internal-api; do
        # Omitted keys default to allowed, so all seven must be present.
        run yq -r ".entryPoints.\"${ep}\".http.encodedCharacters | to_entries | map(select(.value == false)) | length" "${TRAEFIK_YML}"
        assert_output "7"
    done
}

@test "every shared chain starts with an encoded-characters middleware" {
    run yq -r '.http.middlewares | to_entries[] | select(.value.chain) | .key + " " + .value.chain.middlewares[0]' "${RULES}/middlewares-chains.yml"
    assert_success
    refute_output ""
    local line
    while IFS= read -r line; do
        assert_regex "${line}" ' middlewares-encoded-characters(-[a-z-]+)?$'
    done <<<"${output}"
}

@test "the strict encoded-characters middleware rejects all seven encodings" {
    run yq -r '.http.middlewares["middlewares-encoded-characters"].encodedCharacters | to_entries | map(select(.value == false)) | length' "${RULES}/middlewares.yml"
    assert_output "7"
}

@test "encoded-characters exemptions stay scoped to their documented services" {
    # Allowed keys per middleware; any new exemption must be added here on purpose.
    local expected=(
        "middlewares-encoded-characters-home-assistant:allowEncodedHash,allowEncodedPercent,allowEncodedQuestionMark,allowEncodedSemicolon,allowEncodedSlash"
        "middlewares-encoded-characters-metube:allowEncodedHash,allowEncodedPercent,allowEncodedSemicolon,allowEncodedSlash"
        "middlewares-encoded-characters-openclaw:allowEncodedSlash"
        "middlewares-encoded-characters-trek:allowEncodedHash,allowEncodedQuestionMark,allowEncodedSemicolon,allowEncodedSlash"
        "middlewares-encoded-characters:"
    )
    run yq -r '.http.middlewares | to_entries | map(select(.value.encodedCharacters) | .key + ":" + ([.value.encodedCharacters | to_entries[] | select(.value == true) | .key] | sort | join(","))) | sort | .[]' "${RULES}/middlewares.yml"
    assert_success
    assert_output "$(printf '%s\n' "${expected[@]}")"
    # None of them may re-allow what the https entrypoint rejects.
    refute_output --partial "allowEncodedNullCharacter"
    refute_output --partial "allowEncodedBackSlash"
}

@test "only the exempt routers use the exemption chains" {
    run yq -r '.services[] | (.labels // []) | .[] | select(test("middlewares=chain-(auth-metube|auth-openclaw|no-auth-trek|no-auth-home-assistant)@file"))' \
        "${REPO_ROOT}"/services/*/compose*.yaml
    assert_success
    assert_line "traefik.http.routers.metube-rtr.middlewares=chain-auth-metube@file"
    assert_line "traefik.http.routers.openclaw-rtr.middlewares=chain-auth-openclaw@file"
    assert_line "traefik.http.routers.trek-rtr.middlewares=chain-no-auth-trek@file"
    assert_line "traefik.http.routers.home-assistant-rtr.middlewares=chain-no-auth-home-assistant@file"
    assert_equal "$(grep -c 'middlewares=' <<<"${output}")" "4"
}

@test "the Gatus monitor router serves only GET /ping, never the Traefik API" {
    local compose="${REPO_ROOT}/services/traefik/compose.yaml"
    local labels='.services.traefik.labels[]'
    run yq -r "${labels} | select(test(\"^traefik.http.routers.traefik-monitor.(rule|service)=\"))" "${compose}"
    assert_line 'traefik.http.routers.traefik-monitor.rule=Host(`traefik.${DOMAINNAME}`) && Path(`/ping`) && Method(`GET`)'
    assert_line "traefik.http.routers.traefik-monitor.service=ping@internal"
    run yq -r "${labels} | select(test(\"^gatus.url=\"))" "${compose}"
    assert_output "gatus.url=http://172.30.100.6:8444/ping"
}

@test "api@internal is only routed on the https entrypoint" {
    # Routers without entrypoints attach to every entrypoint, including the
    # unauthenticated monitoring entrypoint.
    local file router
    for file in "${REPO_ROOT}"/services/*/compose*.yaml; do
        while IFS= read -r router; do
            [[ -n "${router}" ]] || continue
            run yq -r ".services[] | (.labels // []) | .[] | select(test(\"^traefik.http.routers.${router}.entrypoints=\"))" "${file}"
            assert_output "traefik.http.routers.${router}.entrypoints=https"
        done < <(yq -r '.services[] | (.labels // []) | .[] | select(test("^traefik.http.routers.[^.]+.service=api@internal$")) | capture("routers.(?P<r>[^.]+).service").r' "${file}")
    done
}

@test "every shared chain strips identity headers before forward-auth" {
    # Stripping after forward-auth would delete the X-Forwarded-User it set.
    run yq -r '.http.middlewares | to_entries[] | select(.value.chain) | .key + " " + ((.value.chain.middlewares | to_entries | map(select(.value == "middlewares-strip-identity-headers")) | .[0].key // -1) | tostring) + " " + ((.value.chain.middlewares | to_entries | map(select(.value == "middlewares-forward-auth")) | .[0].key // 99) | tostring)' "${RULES}/middlewares-chains.yml"
    assert_success
    refute_output ""
    local chain strip auth
    while read -r chain strip auth; do
        ((strip >= 0)) || fail "${chain} does not strip identity headers"
        ((strip < auth)) || fail "${chain} strips identity headers after forward-auth"
    done <<<"${output}"
}

@test "the strip middleware covers every forwarded and trusted identity header" {
    run yq -r '.http.middlewares["middlewares-strip-identity-headers"].headers.customRequestHeaders | to_entries[] | select(.value == "") | .key | downcase' "${RULES}/middlewares.yml"
    assert_success
    local stripped="${output}" header
    # Proxy-auth header names that backends commonly trust (Dozzle forward-proxy
    # reads the Remote-* set), plus every header forward-auth can emit or forward.
    local required=(
        x-forwarded-user x-forwarded-displayname x-authenticated-user x-forwarded-email
        x-forwarded-groups x-forwarded-preferred-username remote-user remote-email
        remote-name remote-groups remote-filter remote-roles x-remote-user x-webauth-user
    )
    # yq separates the results of several files with "---".
    mapfile -t -O "${#required[@]}" required < <({
        yq -r '.http.middlewares[] | select(.forwardAuth) | .forwardAuth.authResponseHeaders[] | downcase' "${RULES}/middlewares.yml"
        yq -r '(.portals // [])[] | (.headers // [])[] | .name | downcase' "${REPO_ROOT}"/services/traefik-forward-auth/config/config*.yaml
        yq -r '.services[] | (.labels // []) | .[] | select(test("forwardauth.authResponseHeaders=")) | sub("^[^=]+="; "") | split(",")[] | downcase' "${REPO_ROOT}"/services/*/compose*.yaml
    } | grep -vxF -- '---')
    for header in "${required[@]}"; do
        grep -qxF "${header}" <<<"${stripped}" || fail "middlewares-strip-identity-headers does not strip ${header}"
    done
}

@test "every router to a backend starts with a shared chain that strips identity headers" {
    # Routers that never reach a backend, with the only middleware they may use.
    local -A exempt=(
        [svlnas-rtr]="middlewares-redirect-to-nas-mgmt"
        [trek-register-deny]="trek-deny-all"
    )
    local chains file router mw first failures=()
    chains="$(yq -r '.http.middlewares | keys | .[]' "${RULES}/middlewares-chains.yml")"
    for file in "${REPO_ROOT}"/services/*/compose*.yaml; do
        while IFS= read -r router; do
            [[ -n "${router}" ]] || continue
            mw="$(yq -r ".services[] | (.labels // []) | .[] | select(test(\"^traefik.http.routers.${router}.middlewares=\")) | sub(\"^[^=]+=\"; \"\")" "${file}")"
            if [[ -v "exempt[${router}]" ]]; then
                [[ "${mw}" == "${exempt[${router}]}" ]] || failures+=("${file#"${REPO_ROOT}/"} ${router}: exempt router uses '${mw}'")
                continue
            fi
            first="${mw%%,*}"
            if [[ ! "${first}" =~ ^(chain-[a-z-]+)@file$ ]] || ! grep -qxF "${BASH_REMATCH[1]}" <<<"${chains}"; then
                failures+=("${file#"${REPO_ROOT}/"} ${router}: '${mw}'")
            fi
        done < <(yq -r '.services[] | (.labels // []) | .[] | select(test("^traefik.http.routers.[^.]+.rule=")) | capture("routers.(?P<r>[^.]+).rule").r' "${file}")
    done
    assert_equal "${failures[*]-}" ""
}