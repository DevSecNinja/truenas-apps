#!/usr/bin/env bats
# Exception records must state impact, likelihood and risk: the
# .trivyignore.yaml schema and the README exception-block check.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    WORK="$(mktemp -d "${BATS_TMPDIR}/exceptions.XXXXXX")"
}

teardown() {
    rm -rf "${WORK}"
}

schema() {
    (cd "${REPO_ROOT}" && mise exec -- check-jsonschema --schemafile "$1" "$2")
}

@test "the repository's .trivyignore.yaml and image-exposure.yaml match their schemas" {
    run schema trivyignore.schema.json .trivyignore.yaml
    [ "${status}" -eq 0 ]
    run schema image-exposure.schema.json image-exposure.yaml
    [ "${status}" -eq 0 ]
}

@test "an ignore entry without impact or a dated exploitation check fails the schema" {
    cat >"${WORK}/ignore.yaml" <<'EOF'
---
vulnerabilities:
  - id: CVE-2026-0001
    paths:
      - usr/bin/tool
    statement: Tool never reaches the code.
    likelihood:
      exposure: private
      reachability: Tool never reaches the code.
      exploitation: Not in KEV.
      rating: low
    risk: low
    expired_at: 2027-03-01
EOF
    run schema trivyignore.schema.json "${WORK}/ignore.yaml"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"'impact' is a required property"* ]]
    [[ "${output}" == *"exploitation"* ]]
}

@test "an ignore entry with an unknown exposure tier fails the schema" {
    sed 's/exposure: private/exposure: lan/' "${BATS_TEST_DIRNAME}/fixtures/report/trivyignore.yaml" >"${WORK}/ignore.yaml"
    run schema trivyignore.schema.json "${WORK}/ignore.yaml"
    [ "${status}" -ne 0 ]
}

@test "the repository's README exception blocks are complete" {
    run bash "${REPO_ROOT}/scripts/check-exception-statements.sh"
    [ "${status}" -eq 0 ]
}

@test "an exception block without likelihood and risk fails the README check" {
    cat >"${WORK}/README.md" <<'EOF'
# App

```text
Status:            PROPOSED - NOT APPROVED
Image:             example.test/app:1@sha256:0000
Covers:            CVE-2026-0001 in usr/bin/tool
Impact:            Remote code execution in the parser.
Exposure:          lan only
Approved by:
```
EOF
    run bash "${REPO_ROOT}/scripts/check-exception-statements.sh" "${WORK}/README.md"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"missing Reachability:"* ]]
    [[ "${output}" == *"missing Exploitation:"* ]]
    [[ "${output}" == *"missing Likelihood:"* ]]
    [[ "${output}" == *"missing Risk:"* ]]
    [[ "${output}" == *"Exposure must start with a tier"* ]]
}

@test "an exception block without a dated KEV and EPSS check fails the README check" {
    cat >"${WORK}/README.md" <<'EOF'
# App

```text
Status:            PROPOSED - NOT APPROVED
Image:             example.test/app:1@sha256:0000
Impact:            Remote code execution in the parser.
Exposure:          private (app-rtr on svlnas)
Reachability:      Parser runs on every upload.
Exploitation:      unknown
Likelihood:        medium
Risk:              medium
```
EOF
    run bash "${REPO_ROOT}/scripts/check-exception-statements.sh" "${WORK}/README.md"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"Exploitation must state KEV and EPSS with the date checked"* ]]
}

@test "a complete exception block passes the README check" {
    cat >"${WORK}/README.md" <<'EOF'
# App

```text
Status:            PROPOSED - NOT APPROVED
Image:             example.test/app:1@sha256:0000
Covers:            CVE-2026-0001 in usr/bin/tool
Impact:            Remote code execution in the parser.
Exposure:          public-gated (app-rtr behind Forward Auth)
Reachability:      Parser runs on every upload.
Exploitation:      Not in CISA KEV; EPSS 0.002 (2026-12-16)
Likelihood:        medium
Risk:              medium: high impact, medium likelihood
Approved by:
Approval date:
```

```text
Not an exception block, so it is not checked.
```
EOF
    run bash "${REPO_ROOT}/scripts/check-exception-statements.sh" "${WORK}/README.md"
    [ "${status}" -eq 0 ]
}

@test "an exception block left open at end of file is still checked" {
    printf '%s\n' '# App' '' '```text' 'Status:            PROPOSED - NOT APPROVED' \
        'Image:             example.test/app:1@sha256:0000' >"${WORK}/README.md"
    run bash "${REPO_ROOT}/scripts/check-exception-statements.sh" "${WORK}/README.md"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"missing Impact:"* ]]
}

@test "an approved block recorded before the template keeps its format" {
    cat >"${WORK}/README.md" <<'EOF'
# App

```text
Status:            ACCEPTED BY OWNER 2026-12-16
Image:             example.test/app:1@sha256:0000
Covers:            CVE-2026-0001 in usr/bin/tool
Approved by:       owner
```
EOF
    run bash "${REPO_ROOT}/scripts/check-exception-statements.sh" "${WORK}/README.md"
    [ "${status}" -eq 0 ]
}

@test "a purls-scoped entry may state impact and likelihood in its statement" {
    cat >"${WORK}/ignore.yaml" <<'EOF'
---
vulnerabilities:
  - id: CVE-2026-0001
    purls:
      - "pkg:deb/debian/libfoo@1.0?arch=amd64"
    statement: >-
      libfoo is never loaded. Impact: memory disclosure. Likelihood: none.
    expired_at: 2027-03-01
EOF
    run schema trivyignore.schema.json "${WORK}/ignore.yaml"
    [ "${status}" -eq 0 ]
    # Without either form, or half of the structured fields, it fails.
    sed -i 's/ Impact: memory disclosure. Likelihood: none.//' "${WORK}/ignore.yaml"
    run schema trivyignore.schema.json "${WORK}/ignore.yaml"
    [ "${status}" -ne 0 ]
    printf '    impact: Memory disclosure to the submitter.\n' >>"${WORK}/ignore.yaml"
    run schema trivyignore.schema.json "${WORK}/ignore.yaml"
    [ "${status}" -ne 0 ]
}