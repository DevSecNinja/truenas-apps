#!/usr/bin/env bats
# Rules for the Renovate agent workflows (design section 5.1, security review
# RAS-02 and RAS-11): no pull_request_target, nothing checked out from a PR,
# deny-all top-level permissions, event data never interpolated into run:,
# the renovate-act environment only in renovate-agent-* workflows whose
# jobs use first-party actions only, and a job that can call Copilot holds
# no other write scope, environment or secret (RAS-10).

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    WORKFLOWS="${REPO_ROOT}/.github/workflows"
    shopt -s nullglob
    AGENT=("${WORKFLOWS}"/renovate-agent-*.yml)
    shopt -u nullglob
}

@test "renovate agent workflows: there is at least one" {
    [ "${#AGENT[@]}" -gt 0 ]
}

@test "renovate agent workflows: never pull_request_target, always deny-all top-level permissions" {
    local file
    for file in "${AGENT[@]}"; do
        run yq -r '.on | keys | join(",")' "${file}"
        refute_output --partial 'pull_request_target'
        run yq -o=json -I=0 '.permissions' "${file}"
        assert_output '{}'
    done
}

@test "renovate agent workflows: no expression is interpolated into a run: script" {
    local file
    for file in "${AGENT[@]}"; do
        run yq -r '.jobs[].steps[]?.run // ""' "${file}"
        refute_output --partial '${{'
    done
}

@test "renovate agent workflows: checkouts never take a PR ref and never keep credentials" {
    local file
    for file in "${AGENT[@]}"; do
        run yq -r '.jobs[].steps[]? | select(.uses // "" | test("^actions/checkout@")) | .with.ref // ""' "${file}"
        assert_output ''
        run yq -r '.jobs[].steps[]? | select(.uses // "" | test("^actions/checkout@")) | .with["persist-credentials"]' "${file}"
        refute_output --partial 'true'
        refute_output --partial 'null'
    done
}

@test "renovate agent workflows: renovate-act appears only in renovate-agent-* workflows" {
    run grep -rlE 'renovate-act([^a-z-]|$)' "${WORKFLOWS}"
    local file
    for file in ${output}; do
        [[ "$(basename "${file}")" == renovate-agent-* ]] || fail "renovate-act used outside the agent: ${file}"
    done
}

@test "renovate agent workflows: jobs with an environment use first-party actions only" {
    local file allowed='^(actions/(checkout|create-github-app-token|upload-artifact|download-artifact)|DevSecNinja/\.github/actions/harden-runner)@[0-9a-f]{40}$'
    for file in "${AGENT[@]}"; do
        run yq -r '.jobs[] | select(has("environment")) | .steps[]? | select(has("uses")) | .uses' "${file}"
        assert_success
        local uses
        for uses in ${output}; do
            [[ "${uses}" =~ ${allowed} ]] || fail "$(basename "${file}"): ${uses} in an environment job"
        done
    done
}

@test "renovate agent workflows: a job that can call Copilot can write nothing and holds no secret" {
    local file
    for file in "${AGENT[@]}"; do
        # Any write scope besides copilot-requests, an environment or a secret.
        # A job that calls a reusable workflow (`uses:`) only grants an upper
        # bound; the called workflow's jobs are checked themselves.
        run yq -r '.jobs | to_entries[] | select(.value | has("uses") | not)
            | select(.value.permissions["copilot-requests"] == "write")
            | select((.value.permissions | to_entries | map(select(.key != "copilot-requests" and .value == "write")) | length > 0)
                or (.value | has("environment")) or (.value | to_json(0) | test("secrets\\.")))
            | .key' "${file}"
        assert_success
        assert_output ''
    done
}
