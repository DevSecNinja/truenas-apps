#!/usr/bin/env bats
# The Renovate agent configuration must match its schema, and the schema must
# refuse the settings the design forbids: write phases outside the modes that
# allow them, a verifier without a pinned App ID (RAS-05), a soak below 14
# days, delegation classes other than stuck automerge PRs (RAS-01), and
# stale-image exceptions without an owner approval and expiry.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    WORK="$(mktemp -d "${BATS_TMPDIR}/renovate-agent-config.XXXXXX")"
    SCHEMA="${REPO_ROOT}/.github/renovate-agent.schema.json"
    CONFIG="${REPO_ROOT}/.github/renovate-agent.yaml"
}

teardown() {
    rm -rf "${WORK}"
}

schema() {
    (cd "${REPO_ROOT}" && mise exec -- check-jsonschema --schemafile "${SCHEMA}" "$1")
}

# Writes a copy of the repository config, edited by the sed expression in $1,
# to ${WORK}/config.yaml.
variant() {
    sed "$1" "${CONFIG}" >"${WORK}/config.yaml"
}

@test "the repository's renovate-agent.yaml matches its schema" {
    run schema "${CONFIG}"
    [ "${status}" -eq 0 ]
}

@test "the repository config starts in report mode with every write phase off" {
    run grep -E '^mode: report$' "${CONFIG}"
    [ "${status}" -eq 0 ]
    for phase in holds rollback delegated_merges; do
        run grep -E "^  ${phase}: false$" "${CONFIG}"
        [ "${status}" -eq 0 ]
    done
}

@test "holds are refused in report mode" {
    variant 's/^  holds: false$/  holds: true/'
    run schema "${WORK}/config.yaml"
    [ "${status}" -ne 0 ]
}

@test "rollback and delegated merges are refused in propose mode, holds are not" {
    variant 's/^mode: report$/mode: propose/; s/^  rollback: false$/  rollback: true/'
    run schema "${WORK}/config.yaml"
    [ "${status}" -ne 0 ]
    variant 's/^mode: report$/mode: propose/; s/^  delegated_merges: false$/  delegated_merges: true/'
    run schema "${WORK}/config.yaml"
    [ "${status}" -ne 0 ]
    variant 's/^mode: report$/mode: propose/; s/^  holds: false$/  holds: true/'
    run schema "${WORK}/config.yaml"
    [ "${status}" -eq 0 ]
}

@test "an enabled verifier needs a numeric app_id" {
    variant 's/^  enabled: false$/  enabled: true/'
    run schema "${WORK}/config.yaml"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"'app_id' is a required property"* ]]
    variant 's/^  enabled: false$/  enabled: true\n  app_id: "1234"/'
    run schema "${WORK}/config.yaml"
    [ "${status}" -ne 0 ]
    variant 's/^  enabled: false$/  enabled: true\n  app_id: 1234/'
    run schema "${WORK}/config.yaml"
    [ "${status}" -eq 0 ]
}

@test "a soak below 14 days is refused" {
    variant 's/^  min_soak_days: 14$/  min_soak_days: 5/'
    run schema "${WORK}/config.yaml"
    [ "${status}" -ne 0 ]
}

@test "only stuck automerge PRs can be a delegation class" {
    variant 's/^  classes: \[\]$/  classes: [security]/'
    run schema "${WORK}/config.yaml"
    [ "${status}" -ne 0 ]
    variant 's/^  classes: \[\]$/  classes: [stuck-automerge]/'
    run schema "${WORK}/config.yaml"
    [ "${status}" -eq 0 ]
}

@test "a stale-image exception needs an expiry and the owner's approval" {
    variant 's/^  ignore: \[\]$/  ignore:\n    - image: docker.io\/nfrastack\/db-backup:4.9.2\n      reason: Validated v4 compatibility line/'
    run schema "${WORK}/config.yaml"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"'expires' is a required property"* ]]
    [[ "${output}" == *"'approved' is a required property"* ]]
}

@test "unknown keys are refused" {
    variant 's/^mode: report$/mode: report\nexpedite: true/'
    run schema "${WORK}/config.yaml"
    [ "${status}" -ne 0 ]
}
