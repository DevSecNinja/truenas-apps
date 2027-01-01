#!/usr/bin/env bats
# Static checks for TubeSync's Pocket ID sign-in in
# services/tubesync/compose.yaml. Offline: no daemon, pulls or secrets.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    COMPOSE="${REPO_ROOT}/services/tubesync/compose.yaml"
    SECRETS="${REPO_ROOT}/services/tubesync/secret.sops.env"
}

@test "TubeSync signs in with Pocket ID at its public URL" {
    run yq -r '.services.tubesync.environment[]' "${COMPOSE}"
    [[ "${output}" == *'TUBESYNC_OIDC_ISSUER=https://id.${DOMAINNAME}'* ]]
    [[ "${output}" == *'TUBESYNC_OIDC_PUBLIC_URL=https://tubesync.${DOMAINNAME}'* ]]
    run yq -r '.services.tubesync.labels[] | select(test("^traefik.http.routers.tubesync-rtr.middlewares="))' "${COMPOSE}"
    [ "${output}" = "traefik.http.routers.tubesync-rtr.middlewares=chain-auth@file" ]
}

@test "no HTTP basic password can bypass the OIDC sign-in" {
    run yq -r '.services.tubesync.environment[]' "${COMPOSE}"
    [[ "${output}" != *HTTP_USER* && "${output}" != *HTTP_PASS* ]]
    run grep -cE '^HTTP_(USER|PASS)=' "${SECRETS}"
    [ "${output}" = "0" ]
}

@test "the OIDC client credentials and allowed subjects are SOPS-encrypted" {
    local name
    for name in TUBESYNC_OIDC_CLIENT_ID TUBESYNC_OIDC_CLIENT_SECRET TUBESYNC_OIDC_ALLOWED_SUBJECTS; do
        grep -Eq "^${name}=ENC\[AES256_GCM,data:[^]]+\]$" "${SECRETS}"
    done
}
