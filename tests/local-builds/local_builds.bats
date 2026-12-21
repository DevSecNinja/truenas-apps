#!/usr/bin/env bats
# Local builds (`build:` in a Compose service) are allowed only with a local
# build exception in the service README. See
# docs/ARCHITECTURE.md#image-selection-local-builds-by-exception.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    CHECK="${REPO_ROOT}/scripts/check-local-builds.sh"
    WORK="$(mktemp -d "${BATS_TMPDIR}/local-builds.XXXXXX")"
    mkdir -p "${WORK}/app"
    cat >"${WORK}/app/compose.yaml" <<'EOF'
---
services:
  app:
    image: docker.io/library/busybox:1.37.0@sha256:0000000000000000000000000000000000000000000000000000000000000000
  app-sidecar:
    build: https://github.com/example/sidecar.git#0123456789abcdef0123456789abcdef01234567
EOF
    export CHECK_LOCAL_BUILDS_TODAY=2027-01-15
}

teardown() {
    rm -rf "${WORK}"
}

# Writes a README with one exception block for <service> expiring on <date>.
write_exception() {
    cat >"${WORK}/app/README.md" <<EOF
# App

\`\`\`text
Status:            PROPOSED - NOT APPROVED
Build:             $1 (services/app/compose.yaml)
Source:            https://github.com/example/sidecar.git#0123456789abcdef0123456789abcdef01234567
Reason:            upstream publishes no image
Impact:            low; reads nothing sensitive
Exposure:          isolated; internal network only
Likelihood:        low; pinned first-party source
Risk:              low
Proposed expiry:   $2, or when the CI-built image lands
Approved by:
Approval date:
Review date:
\`\`\`
EOF
}

@test "the repository has no local build without an exception" {
    # The real date, so an expired repository exception fails.
    run env -u CHECK_LOCAL_BUILDS_TODAY bash "${CHECK}"
    [ "${status}" -eq 0 ]
}

@test "a build: service without an exception fails" {
    run bash "${CHECK}" "${WORK}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"service app-sidecar uses build: without a local build exception"* ]]
}

@test "a build: in a host override needs an exception too" {
    write_exception app-sidecar 2027-01-31
    cat >"${WORK}/app/compose.svlazext.yaml" <<'EOF'
---
services:
  app:
    build: .
EOF
    run bash "${CHECK}" "${WORK}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"compose.svlazext.yaml: service app uses build:"* ]]
}

@test "a build: inherited through a YAML merge key needs an exception too" {
    write_exception app-sidecar 2027-01-31
    cat >"${WORK}/app/compose.yaml" <<'EOF'
---
x-local: &local
  build: .
services:
  app:
    <<: *local
  app-sidecar:
    build: https://github.com/example/sidecar.git#0123456789abcdef0123456789abcdef01234567
EOF
    run bash "${CHECK}" "${WORK}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"compose.yaml: service app uses build:"* ]]
}

@test "a complete, unexpired exception passes" {
    write_exception app-sidecar 2027-01-31
    run bash "${CHECK}" "${WORK}"
    [ "${status}" -eq 0 ]
}

@test "an expired exception fails" {
    write_exception app-sidecar 2027-01-14
    run bash "${CHECK}" "${WORK}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"expired on 2027-01-14"* ]]
}

@test "an exception without impact, likelihood or expiry fails" {
    write_exception app-sidecar 2027-01-31
    sed -i -e '/^Impact:/d' -e 's/^Likelihood: .*/Likelihood:/' -e '/^Proposed expiry:/d' "${WORK}/app/README.md"
    run bash "${CHECK}" "${WORK}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"missing Impact:"* ]]
    [[ "${output}" == *"missing Likelihood:"* ]]
    [[ "${output}" == *"missing an Expiry:"* ]]
}

@test "an exception for a service without build: fails" {
    write_exception app 2027-01-31
    run bash "${CHECK}" "${WORK}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"local build exception for app, which no longer uses build:"* ]]
    [[ "${output}" == *"service app-sidecar uses build: without a local build exception"* ]]
}
