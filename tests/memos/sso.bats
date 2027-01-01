#!/usr/bin/env bats
# Static checks for Memos' Pocket ID sign-in: the declarative identity
# provider in services/memos/config and its wiring in compose.yaml.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    COMPOSE="${REPO_ROOT}/services/memos/compose.yaml"
    CONFIG="${REPO_ROOT}/services/memos/config/pocket-id.json"
}

# Prints one field of the declared Pocket ID provider.
idp() {
    yq -p json -r ".identityProviders[0]$1" "${CONFIG}"
}

# Runs only the credential check of memos-init with the given env.
run_init_check() {
    local script
    script="$(yq -r '.services."memos-init".command[2]' "${COMPOSE}" |
        sed -e 's/\$\$/$/g' -e '/^chown /d')"
    run env -i "$@" sh -ec "${script}"
}

@test "the Pocket ID provider takes its endpoints and credentials from the environment" {
    [ "$(idp .name)" = "identity-providers/pocket-id" ]
    [ "$(idp .type)" = "OAUTH2" ]
    [ "$(idp .config.oauth2Config.clientId)" = '${env:MEMOS_OIDC_CLIENT_ID}' ]
    [ "$(idp .config.oauth2Config.clientSecret)" = '${env:MEMOS_OIDC_CLIENT_SECRET}' ]
    [ "$(idp .config.oauth2Config.authUrl)" = '${env:MEMOS_OIDC_AUTH_URL}' ]
    [ "$(idp .config.oauth2Config.tokenUrl)" = '${env:MEMOS_OIDC_TOKEN_URL}' ]
    [ "$(idp .config.oauth2Config.userInfoUrl)" = '${env:MEMOS_OIDC_USERINFO_URL}' ]
    run yq -r '.services.memos.environment[]' "${COMPOSE}"
    [[ "${output}" == *'MEMOS_OIDC_AUTH_URL=https://id.${DOMAINNAME}/authorize'* ]]
    [[ "${output}" == *'MEMOS_OIDC_TOKEN_URL=https://id.${DOMAINNAME}/api/oidc/token'* ]]
    [[ "${output}" == *'MEMOS_OIDC_USERINFO_URL=https://id.${DOMAINNAME}/api/oidc/userinfo'* ]]
}

@test "sign-in is keyed on the immutable sub claim" {
    [ "$(idp .config.oauth2Config.fieldMapping.identifier)" = "sub" ]
}

@test "Memos reads the provider from the read-only config mount" {
    run yq -r '.services.memos.environment[]' "${COMPOSE}"
    [[ "${output}" == *'MEMOS_CONFIG_DIR=/etc/memos/config'* ]]
    run yq -r '.services.memos.volumes[]' "${COMPOSE}"
    [[ "${output}" == *'./config:/etc/memos/config:ro'* ]]
}

@test "memos-init rejects an empty or CHANGE_ME client credential" {
    local name value other
    run_init_check MEMOS_OIDC_CLIENT_ID=set MEMOS_OIDC_CLIENT_SECRET=set
    [ "${status}" -eq 0 ]
    for name in MEMOS_OIDC_CLIENT_ID MEMOS_OIDC_CLIENT_SECRET; do
        other=MEMOS_OIDC_CLIENT_SECRET
        [ "${name}" = "${other}" ] && other=MEMOS_OIDC_CLIENT_ID
        for value in "" CHANGE_ME; do
            run_init_check "${name}=${value}" "${other}=set"
            [ "${status}" -eq 1 ]
            [[ "${output}" == *"empty or CHANGE_ME"* ]]
        done
    done
}

@test "the Pocket ID client credentials are SOPS-encrypted" {
    local name
    for name in MEMOS_OIDC_CLIENT_ID MEMOS_OIDC_CLIENT_SECRET; do
        grep -Eq "^${name}=ENC\[AES256_GCM,data:[^]]+\]$" \
            "${REPO_ROOT}/services/memos/secret.sops.env"
    done
}
