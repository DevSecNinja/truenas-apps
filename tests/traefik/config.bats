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

@test "the metrics entrypoint admits only the collectors' pinned subnets" {
    run yq -r '.entryPoints.metrics.http.middlewares | join(",")' "${TRAEFIK_YML}"
    assert_output "metrics-ipallowlist@file"
    local alloy vmagent
    alloy="$(yq -r '.networks."alloy-frontend".ipam.config[0].subnet' "${REPO_ROOT}/services/alloy/compose.yaml")"
    vmagent="$(yq -r '.networks."vmagent-frontend".ipam.config[0].subnet' "${REPO_ROOT}/services/vmagent/compose.yaml")"
    run yq -r '.http.middlewares["metrics-ipallowlist"].ipAllowList.sourceRange | join(",")' "${RULES}/middlewares.yml"
    assert_output "${alloy},${vmagent}"
    assert_output "172.30.100.8/29,172.30.100.144/29"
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

@test "every TLS option offers a post-quantum hybrid key exchange" {
    # An explicit curvePreferences replaces Go's default list, which includes
    # the ML-KEM hybrids. Traefik 3.7 warns about options without one. Pure
    # MLKEM1024 silences that warning but is not a hybrid, so it does not count.
    run yq -r '.tls.options | to_entries[] | select(.value.curvePreferences) | .key + " " + (.value.curvePreferences | join(","))' "${RULES}/tls-options.yml"
    assert_success
    assert_line "default X25519MLKEM768,SecP384r1MLKEM1024,CurveP521,CurveP384"
    local name curves
    while read -r name curves; do
        [[ ",${curves}," =~ ,(X25519MLKEM768|SecP256r1MLKEM768|SecP384r1MLKEM1024), ]] ||
            fail "TLS option ${name} has no post-quantum hybrid key exchange: ${curves}"
    done <<<"${output}"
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
    assert_line "traefik.http.routers.home-assistant-webhook-rtr.middlewares=chain-no-auth-home-assistant@file"
    assert_equal "$(grep -c 'middlewares=' <<<"${output}")" "5"
}

@test "access logs drop query strings and Home Assistant webhook IDs" {
    run yq -r '.accessLog.fields.queryParameters.defaultMode' "${TRAEFIK_YML}"
    assert_output "drop"
    local ha="${REPO_ROOT}/services/home-assistant/compose.yaml" label
    label() { yq -r ".services[\"home-assistant\"].labels[] | select(test(\"^traefik.http.routers.$1.$2=\")) | sub(\"^[^=]+=\"; \"\")" "${ha}"; }
    assert_equal "$(label home-assistant-webhook-rtr rule)" 'Host(`home-assistant.${DOMAINNAME}`) && PathPrefix(`/api/webhook/`)'
    assert_equal "$(label home-assistant-webhook-rtr observability.accesslogs)" "false"
    local key
    for key in entrypoints middlewares service; do
        assert_equal "$(label home-assistant-webhook-rtr "${key}")" "$(label home-assistant-rtr "${key}")"
    done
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
        # jwt-gate's ForwardAuth returns Authorization to swap the client's
        # bearer token for the service's own. It is not an identity header:
        # the strip runs before the gate and must leave the client's token for
        # it, and services with their own bearer auth need it too. Traefik
        # replaces a header listed in authResponseHeaders, so the client's
        # value never reaches a jwt-gate service.
        [[ "${header}" == "authorization" ]] && continue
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
@test "every permissionsPolicy is a valid structured-header dictionary" {
    # Browsers parse Permissions-Policy as a structured-field dictionary and
    # ignore the whole header on any error (the old Feature-Policy form
    # "camera 'none'; ..." was silently dropped, #1447). Each member is
    # feature=(allowlist) with self, a quoted origin or nothing, or feature=*.
    local item='(self|"https://[^" ]+")'
    local member="[a-z][a-z0-9-]*=(\\*|\\((${item}( ${item})*)?\\))"
    local re="^${member}(, ${member})*$"
    run yq -r '.http.middlewares | to_entries[] | select(.value.headers.permissionsPolicy) | .key + "|" + .value.headers.permissionsPolicy' "${RULES}/middlewares.yml"
    assert_success
    refute_output ""
    local name policy keys
    while IFS='|' read -r name policy; do
        [[ "${policy}" =~ ${re} ]] || fail "${name}: invalid Permissions-Policy '${policy}'"
        keys="$(grep -oE '(^|, )[a-z0-9-]+=' <<<"${policy}" | tr -d ', =' | sort)"
        [[ -z "$(uniq -d <<<"${keys}")" ]] || fail "${name}: duplicate feature in '${policy}'"
        if grep -qxF vr <<<"${keys}"; then
            fail "${name}: vr is not a policy-controlled feature"
        fi
    done <<<"${output}"
}

@test "permissionsPolicy grants (self) only to apps whose UI uses the feature" {
    # Every secure-headers middleware sets the five features; a grant needs upstream
    # evidence in middlewares.yml. AirTrail is pinned in tests/airtrail.
    local deny="camera=(), geolocation=(), microphone=(), payment=(), usb=()"
    local expected=(
        "middlewares-bitwarden-secure-headers|${deny}"
        "middlewares-dawarich-secure-headers|camera=(), geolocation=(self), microphone=(), payment=(), usb=()"
        "middlewares-esphome-secure-headers|camera=(), geolocation=(), microphone=(), payment=(), usb=(self)"
        "middlewares-frigate-secure-headers|camera=(), geolocation=(), microphone=(self), payment=(), usb=()"
        "middlewares-home-assistant-secure-headers|camera=(self), geolocation=(self), microphone=(self), payment=(), usb=()"
        "middlewares-immich-secure-headers|camera=(), geolocation=(self), microphone=(), payment=(), usb=()"
        "middlewares-memos-secure-headers|camera=(), geolocation=(self), microphone=(self), payment=(), usb=()"
        "middlewares-openclaw-secure-headers|camera=(self), geolocation=(), microphone=(self), payment=(), usb=()"
        "middlewares-plex-secure-headers|${deny}"
        "middlewares-secure-headers|${deny}"
        "middlewares-trek-secure-headers|camera=(), geolocation=(self), microphone=(), payment=(), usb=()"
    )
    run yq -r '.http.middlewares | to_entries | map(select(.value.headers.permissionsPolicy and .key != "middlewares-airtrail-secure-headers") | .key + "|" + .value.headers.permissionsPolicy) | sort | .[]' "${RULES}/middlewares.yml"
    assert_success
    assert_output "$(printf '%s\n' "${expected[@]}")"
}

@test "per-app Permissions-Policy copies match the shared headers otherwise" {
    local app
    for app in home-assistant openclaw frigate esphome memos; do
        run yq -o=json -I=0 ".http.middlewares[\"middlewares-${app}-secure-headers\"].headers | del(.permissionsPolicy) | del(.customResponseHeaders.\"Content-Security-Policy\")" "${RULES}/middlewares.yml"
        assert_success
        assert_output "$(yq -o=json -I=0 '.http.middlewares["middlewares-secure-headers"].headers | del(.permissionsPolicy) | del(.customResponseHeaders."Content-Security-Policy")' "${RULES}/middlewares.yml")"
    done
    for app in home-assistant frigate esphome memos; do
        run yq -r ".http.middlewares[\"middlewares-${app}-secure-headers\"].headers.customResponseHeaders.\"Content-Security-Policy\"" "${RULES}/middlewares.yml"
        assert_output "$(yq -r '.http.middlewares["middlewares-secure-headers"].headers.customResponseHeaders."Content-Security-Policy"' "${RULES}/middlewares.yml")"
    done
}

@test "the OpenClaw CSP differs from the shared one only by img-src blob: for the agent avatars" {
    local shared old="img-src 'self' data: https:;" new="img-src 'self' data: blob: https:;"
    shared="$(yq -r '.http.middlewares["middlewares-secure-headers"].headers.customResponseHeaders."Content-Security-Policy"' "${RULES}/middlewares.yml")"
    [[ "${shared}" == *"${old}"* ]] || fail "the shared CSP no longer has: ${old}"
    run yq -r '.http.middlewares["middlewares-openclaw-secure-headers"].headers.customResponseHeaders."Content-Security-Policy"' "${RULES}/middlewares.yml"
    assert_output "${shared/"${old}"/"${new}"}"
}

@test "only their own routers use the Permissions-Policy chains" {
    run yq -r '.services[] | (.labels // []) | .[] | select(test("middlewares=chain-(auth-(frigate|esphome|memos)|no-auth-home-assistant)@file"))' \
        "${REPO_ROOT}"/services/*/compose*.yaml
    assert_success
    assert_line "traefik.http.routers.frigate-rtr.middlewares=chain-auth-frigate@file"
    assert_line "traefik.http.routers.esphome-rtr.middlewares=chain-auth-esphome@file"
    assert_line "traefik.http.routers.memos-rtr.middlewares=chain-auth-memos@file"
    assert_line "traefik.http.routers.home-assistant-rtr.middlewares=chain-no-auth-home-assistant@file"
    assert_line "traefik.http.routers.home-assistant-webhook-rtr.middlewares=chain-no-auth-home-assistant@file"
    assert_equal "$(grep -c 'middlewares=' <<<"${output}")" "5"
    run yq -r '.http.middlewares | to_entries[] | select(.value.chain) | .key + " " + (.value.chain.middlewares | join(","))' "${RULES}/middlewares-chains.yml"
    assert_line --regexp '^chain-auth-frigate .*,middlewares-frigate-secure-headers,middlewares-forward-auth$'
    assert_line --regexp '^chain-auth-esphome .*,middlewares-esphome-secure-headers,middlewares-forward-auth$'
    assert_line --regexp '^chain-auth-memos .*,middlewares-memos-secure-headers,middlewares-forward-auth$'
    assert_line --regexp '^chain-auth-openclaw .*,middlewares-openclaw-secure-headers,middlewares-forward-auth$'
    assert_line --regexp '^chain-no-auth-home-assistant .*,middlewares-home-assistant-secure-headers$'
}