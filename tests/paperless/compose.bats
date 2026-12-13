#!/usr/bin/env bats
# Offline checks of services/paperless/compose.yaml: hardening, auth, network
# isolation and backup invariants. Reads tracked YAML only; no daemon.

setup_file() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    COMPOSE="${REPO_ROOT}/services/paperless/compose.yaml"
    export REPO_ROOT COMPOSE
    command -v yq >/dev/null
}

q() {
    yq -r "$1" "${COMPOSE}"
}

@test "every container is hardened and health-checked" {
    local service
    for service in $(q '.services | keys | .[]'); do
        [ "$(q ".services.\"${service}\".security_opt[0]")" = "no-new-privileges=true" ]
        [ "$(q ".services.\"${service}\".cap_drop | join(\",\")")" = "ALL" ]
        [ "$(q ".services.\"${service}\".mem_limit")" != "null" ]
        [ "$(q ".services.\"${service}\".pids_limit")" != "null" ]
        [ "$(q ".services.\"${service}\".healthcheck.test | length")" -gt 0 ]
        if [ "${service}" != "paperless-db-backup" ]; then
            [ "$(q ".services.\"${service}\".read_only")" = "true" ]
        fi
    done
}

@test "only the s6 backup sidecar has a writable root filesystem" {
    [ "$(q '[.services[] | select(.read_only != true)] | length')" = "1" ]
    [ "$(q '.services."paperless-db-backup".read_only')" = "false" ]
}

@test "every image has a registry prefix and a digest" {
    local image
    while IFS= read -r image; do
        [[ "${image}" =~ ^[a-z0-9.-]+\.[a-z]+/[^@]+:[^@]+@sha256:[0-9a-f]{64}$ ]] || {
            echo "unpinned image: ${image}"
            return 1
        }
    done < <(q '[.services[].image, ."x-paperless".image] | .[] | select(. != null)')
}

@test "Paperless runs rootless as the reserved identity without runtime OCR installs" {
    [ "$(q '.services.paperless.user')" = "3138:3203" ]
    [ "$(q '.services.paperless.environment | keys | map(select(test("^USERMAP_"))) | length')" = "0" ]
    [ "$(q '.services.paperless.environment.PAPERLESS_OCR_LANGUAGES')" = "null" ]
    [ "$(q '.services.paperless.environment.PAPERLESS_OCR_LANGUAGE')" = "nld+eng" ]
    [ "$(q '.services.paperless.environment.S6_READ_ONLY_ROOT')" = "1" ]
}

@test "Pocket ID is the only interactive login and nobody can sign up" {
    local env='.services.paperless.environment'
    [ "$(q "${env}.PAPERLESS_DISABLE_REGULAR_LOGIN")" = "true" ]
    [ "$(q "${env}.PAPERLESS_ACCOUNT_ALLOW_SIGNUPS")" = "false" ]
    [ "$(q "${env}.PAPERLESS_SOCIALACCOUNT_ALLOW_SIGNUPS")" = "false" ]
    [ "$(q "${env}.PAPERLESS_SOCIAL_AUTO_SIGNUP")" = "false" ]
    [ "$(q "${env}.PAPERLESS_COOKIE_SECURE")" = "true" ]
    local providers
    providers="$(q "${env}.PAPERLESS_SOCIALACCOUNT_PROVIDERS")"
    [ "$(yq -p=json -r '.openid_connect.OAUTH_PKCE_ENABLED' <<<"${providers}")" = "true" ]
    [ "$(yq -p=json -r '.openid_connect.APPS | length' <<<"${providers}")" = "1" ]
    [ "$(yq -p=json -r '.openid_connect.APPS[0].provider_id' <<<"${providers}")" = "pocket-id" ]
    [ "$(yq -p=json -r '.openid_connect.APPS[0].settings.server_url' <<<"${providers}")" = 'https://id.${DOMAINNAME}' ]
}

@test "the browser router sits behind Forward Auth with access logs off" {
    local labels
    labels="$(q '.services.paperless.labels[]')"
    grep -qx 'traefik.http.routers.paperless-rtr.middlewares=chain-auth@file' <<<"${labels}"
    grep -qx 'traefik.http.routers.paperless-rtr.entrypoints=https' <<<"${labels}"
    grep -qx 'traefik.http.routers.paperless-rtr.observability.accesslogs=false' <<<"${labels}"
    if grep -E '^traefik\.http\.routers\.[^.]+\.middlewares=.*chain-no-auth' <<<"${labels}" |
        grep -v '^traefik.http.routers.paperless-monitor.'; then
        echo "a client-entrypoint router skips Forward Auth"
        return 1
    fi
    grep -qx 'traefik.http.routers.paperless-monitor.entrypoints=monitoring' <<<"${labels}"
}

@test "local-credential and signup paths are denied ahead of the browser router" {
    local labels rule
    labels="$(q '.services.paperless.labels[]')"
    rule="$(grep '^traefik.http.routers.paperless-local-login-deny.rule=' <<<"${labels}")"
    grep -qx 'traefik.http.routers.paperless-local-login-deny.entrypoints=https' <<<"${labels}"
    grep -qx 'traefik.http.routers.paperless-local-login-deny.priority=200' <<<"${labels}"
    grep -qx 'traefik.http.routers.paperless-local-login-deny.middlewares=paperless-deny-all' <<<"${labels}"
    grep -qx 'traefik.http.middlewares.paperless-deny-all.ipallowlist.sourcerange=192.0.2.1/32' <<<"${labels}"
    # Evaluate the PathRegexp alternatives (RE2-compatible subset) against
    # paths that must be denied and paths the app and OIDC flow still need.
    run node -e '
        const rule = process.argv[1];
        const res = [...rule.matchAll(/PathRegexp\(`([^`]+)`\)/g)].map(([, p]) =>
            new RegExp(p.replace(/^\(\?i\)/, ""), "i"));
        const denied = (path) => res.some((re) => re.test(path));
        const mustDeny = ["/admin/login/", "/ADMIN/LOGIN", "/api/token/", "/accounts/signup/",
            "/accounts/social/signup/", "/accounts/password/reset/",
            "/api/auth/headless/browser/v1/auth/signup", "/api/auth/headless/app/v1/auth/password/request"];
        const mustAllow = ["/", "/accounts/login/", "/accounts/oidc/pocket-id/login/",
            "/accounts/oidc/pocket-id/login/callback/", "/admin/", "/api/documents/", "/api/tokens/"];
        const bad = [...mustDeny.filter((p) => !denied(p)).map((p) => "not denied: " + p),
            ...mustAllow.filter(denied).map((p) => "wrongly denied: " + p)];
        if (bad.length) { console.log(bad.join("\n")); process.exit(1); }
    ' "${rule}"
    [ "${status}" -eq 0 ] || {
        echo "${output}"
        return 1
    }
}

@test "data services and parsers never join the routable frontend network" {
    [ "$(q '.networks."paperless-backend".internal')" = "true" ]
    [ "$(q '.networks."paperless-parser".internal')" = "true" ]
    local service
    for service in paperless-db paperless-redis paperless-tika paperless-gotenberg paperless-db-backup; do
        [ "$(q ".services.\"${service}\".networks | map(select(. == \"paperless-frontend\")) | length")" = "0" ]
    done
    [ "$(q '.services."paperless-tika".networks | join(",")')" = "paperless-parser" ]
    [ "$(q '.services."paperless-gotenberg".networks | join(",")')" = "paperless-parser" ]
}

@test "Gotenberg disables JavaScript and only loads local files" {
    local command
    command="$(q '.services."paperless-gotenberg".command | join(" ")')"
    grep -qF -- '--chromium-disable-javascript=true' <<<"${command}"
    grep -qF -- '--chromium-allow-list=^file:///tmp/.*' <<<"${command}"
}

@test "the database backup sidecar matches the DCCD freshness contract" {
    local env='.services."paperless-db-backup".environment'
    [ "$(q '.services."paperless-db-backup".container_name')" = "paperless-db-backup" ]
    [ "$(q '.services."paperless-db-backup".labels[]')" = "dccd.backup-jobs=01" ]
    [ "$(q "${env}.DEFAULT_ENCRYPT")" = "TRUE" ]
    [ "$(q "${env}.DEFAULT_COMPRESSION")" = "ZSTD" ]
    [ "$(q "${env}.DEFAULT_CHECKSUM")" = "SHA1" ]
    [ "$(q "${env}.DEFAULT_CLEANUP_TIME")" = "2880" ]
    [ "$(q "${env}.DB01_TYPE")" = "pgsql" ]
    [ "$(q '.services."paperless-db-backup".volumes | join(",")')" = "./backups/db-backup:/backup" ]
}

@test "the init container validates every interpolated secret" {
    local init variable
    init="$(q '.services."paperless-init".command[2]')"
    while IFS= read -r variable; do
        case "${variable}" in
            *_MEM_LIMIT | MEM_LIMIT) continue ;;
        esac
        grep -qw -- "${variable}" <<<"${init}" || {
            echo "not validated by paperless-init: ${variable}"
            return 1
        }
    done < <(grep -oE '\$\{[A-Z_]+' "${COMPOSE}" | cut -c3- | sort -u)
}

@test "init only takes ownership of runtime and document paths" {
    local init
    init="$(q '.services."paperless-init".command[2]')"
    if grep -q 'config' <<<"${init}"; then
        echo "paperless-init must not touch git-tracked config"
        return 1
    fi
    [ "$(q '.services."paperless-init".volumes | map(select(test(":/config"))) | length')" = "0" ]
}
