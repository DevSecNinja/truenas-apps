#!/usr/bin/env bats
# Offline tests for services/traefik-forward-auth/config/envsubst.sh and the
# config templates: the home template offers Entra ID + Pocket ID, the svlazext
# template stays Entra-only, both serve only DOMAINNAME through server.domains,
# both keep the portal name "main" with a per-server display name,
# and missing secrets fail the init container loudly.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    TFA_DIR="${REPO_ROOT}/services/traefik-forward-auth"
    TFA_TEMPLATES_DIR="${TFA_DIR}/config"
    TFA_OUTPUT_DIR="$(mktemp -d "${BATS_TMPDIR}/tfa-out.XXXXXX")"
    export TFA_TEMPLATES_DIR TFA_OUTPUT_DIR

    export AUTH_SUBDOMAIN=auth COOKIE_NAME_PREFIX=_test DOMAINNAME=example.test
    export TRAEFIK_FORWARD_AUTH_SECRET=signing AZURE_TENANT_ID=tenant
    export AZURE_CLIENT_ID=entra-id AZURE_CLIENT_SECRET=entra-secret
    export POCKET_ID_CLIENT_ID=pocket-id-client POCKET_ID_CLIENT_SECRET=pocket-id-secret
    unset TFA_CONFIG_TEMPLATE
}

teardown() {
    rm -rf "${TFA_OUTPUT_DIR}"
}

@test "default template offers Entra ID and Pocket ID in the main portal" {
    run sh "${TFA_DIR}/config/envsubst.sh"
    [ "${status}" -eq 0 ]
    grep -q 'microsoftEntraID:' "${TFA_OUTPUT_DIR}/config.yaml"
    grep -q 'pocketID:' "${TFA_OUTPUT_DIR}/config.yaml"
    grep -q 'endpoint: "https://id.example.test"' "${TFA_OUTPUT_DIR}/config.yaml"
    grep -q 'clientID: "pocket-id-client"' "${TFA_OUTPUT_DIR}/config.yaml"
}

@test "default template fails when the Pocket ID secrets are missing" {
    unset POCKET_ID_CLIENT_ID POCKET_ID_CLIENT_SECRET
    run sh "${TFA_DIR}/config/envsubst.sh"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *'unresolved placeholders'* ]]
    [[ "${output}" == *'POCKET_ID_CLIENT_ID'* ]] || [[ "${output}" == *'POCKET_ID_CLIENT_SECRET'* ]]
}

@test "secret values with backslash, ampersand and pipe are substituted literally" {
    export POCKET_ID_CLIENT_SECRET='a\b&c|d\1'
    run sh "${TFA_DIR}/config/envsubst.sh"
    [ "${status}" -eq 0 ]
    grep -qF 'clientSecret: "a\b&c|d\1"' "${TFA_OUTPUT_DIR}/config.yaml"
}

@test "svlazext template is Entra-only and does not need Pocket ID secrets" {
    unset POCKET_ID_CLIENT_ID POCKET_ID_CLIENT_SECRET
    TFA_CONFIG_TEMPLATE=config.svlazext.yaml run sh "${TFA_DIR}/config/envsubst.sh"
    [ "${status}" -eq 0 ]
    grep -q 'microsoftEntraID:' "${TFA_OUTPUT_DIR}/config.yaml"
    run grep -c 'pocketID' "${TFA_OUTPUT_DIR}/config.yaml"
    [ "${output}" = "0" ]
}

@test "unknown template name fails" {
    TFA_CONFIG_TEMPLATE=missing.yaml run sh "${TFA_DIR}/config/envsubst.sh"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *'config template not found'* ]]
}

@test "svlazext compose override selects the Entra-only template" {
    grep -q 'TFA_CONFIG_TEMPLATE: config.svlazext.yaml' "${TFA_DIR}/compose.svlazext.yaml"
}

@test "portal keeps the name main and sets a per-server display name" {
    command -v yq >/dev/null || {
        printf 'Required tool missing: yq\n' >&2
        return 1
    }
    for pair in 'config.yaml|Home Lab' 'config.svlazext.yaml|Home Lab (Azure)'; do
        template="${pair%%|*}"
        display_name="${pair#*|}"
        # Called directly, not via run, so BATS shows the renderer's error on failure
        TFA_CONFIG_TEMPLATE="${template}" sh "${TFA_DIR}/config/envsubst.sh"
        # Renaming the portal would change its URLs and sign everyone out. Read the
        # display name from the portal that defaultPortal selects, not any portal.
        run yq -r '.defaultPortal as $d | [$d] + [.portals[] | select(.name == $d) | .displayName] | join("|")' \
            "${TFA_OUTPUT_DIR}/config.yaml"
        [ "${status}" -eq 0 ]
        [ "${output}" = "main|${display_name}" ] || {
            printf '%s: expected "main|%s", got "%s"\n' "${template}" "${display_name}" "${output}" >&2
            return 1
        }
    done
}

@test "both templates restrict forward auth to DOMAINNAME via server.domains" {
    for template in config.yaml config.svlazext.yaml; do
        TFA_CONFIG_TEMPLATE="${template}" run sh "${TFA_DIR}/config/envsubst.sh"
        [ "${status}" -eq 0 ]
        run grep -c -- '- domain: ' "${TFA_OUTPUT_DIR}/config.yaml"
        [ "${output}" = "1" ]
        grep -qx '    - domain: "example.test"' "${TFA_OUTPUT_DIR}/config.yaml"
        grep -qx '      authHost: "auth.example.test"' "${TFA_OUTPUT_DIR}/config.yaml"
        # The deprecated options must not come back: v4 refuses cookies.domain next to server.domains
        run grep -cE '^\s+(hostname|domain):' "${TFA_OUTPUT_DIR}/config.yaml"
        [ "${output}" = "0" ]
    done
}
