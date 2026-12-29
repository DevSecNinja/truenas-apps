#!/usr/bin/env bats
# Tests for scripts/gha-image-risk-report.sh with a fake curl serving the KEV
# and EPSS fixtures. proxy is public-open; db is used by an isolated and a
# private container; new has no exposure entry.

bats_require_minimum_version 1.5.0

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    SCRIPT="${REPO_ROOT}/scripts/gha-image-risk-report.sh"
    FIXTURES="${BATS_TEST_DIRNAME}/fixtures/report"
    WORK="$(mktemp -d "${BATS_TMPDIR}/risk.XXXXXX")"
    mkdir -p "${WORK}/bin"
    cp "${FIXTURES}/fake-curl.bash" "${WORK}/bin/curl"
    chmod +x "${WORK}/bin/curl"
    export PATH="${WORK}/bin:${PATH}"
    export FAKE_CURL_FIXTURES="${FIXTURES}" FAKE_CURL_LOG="${WORK}/curl.log"
    export IGNOREFILE="${FIXTURES}/trivyignore.yaml"
    export GITHUB_STEP_SUMMARY="${WORK}/summary.md" TODAY=2026-12-17
    unset FAKE_CURL_FAIL
}

teardown() {
    rm -rf "${WORK}"
}

report() {
    run bash "${SCRIPT}" "${FIXTURES}/exposure.json" \
        example.test/proxy:1 "${FIXTURES}/proxy.json" \
        example.test/db:1 "${FIXTURES}/db.json" \
        example.test/new:1 "${FIXTURES}/unknown.json"
}

# Prints "<likelihood> <tier> <vulnerability>" for each row, in order.
rows() {
    awk -F' \\| ' '/^\| (High|Medium|Low) \|/ { sub(/^\| /, "", $1); print $1, $2, $4 }' "${GITHUB_STEP_SUMMARY}"
}

@test "rows are ranked by likelihood, KEV, tier and EPSS" {
    report
    [ "${status}" -eq 0 ]
    [ "$(rows)" = "High public-open CVE-2026-0001
High public-open CVE-2026-0006
High public-open CVE-2026-0002
Medium private CVE-2026-0004
Medium unknown CVE-2026-0005" ]
}

@test "unfixed CRITICAL findings are listed; HIGH needs KEV or EPSS at the threshold" {
    report
    [[ "${output}" == *"::warning::3 high-likelihood image finding(s)"* ]]
    grep -q '| CVE-2026-0004 | CRITICAL | none (affected) | yes, 2026-11-02 | n/a | libqux 4.0, libqux-dev 4.0 |' \
        "${GITHUB_STEP_SUMMARY}"
    grep -q '| CVE-2026-0001 | HIGH | 1.1 | yes, 2026-12-01, ransomware | 0.9 (p99) |' "${GITHUB_STEP_SUMMARY}"
    grep -q '5 finding(s): 3 High, 2 Medium likelihood; 2 unfixed CRITICAL; 2 in KEV.' "${GITHUB_STEP_SUMMARY}"
    run ! grep -q 'CVE-2026-0003' "${GITHUB_STEP_SUMMARY}"
}

@test "the exception check flags an exposure below the image's tier" {
    report
    [[ "${output}" == *"::warning::1 .trivyignore.yaml suppression(s)"* ]]
    grep -q '| under-declared | example.test/proxy:1 | CVE-2026-0009 | usr/local/bin/helper | public-open | private |' \
        "${GITHUB_STEP_SUMMARY}"
    grep -q '| ok | example.test/db:1 | CVE-2026-0009 | usr/local/bin/helper | private | private |' \
        "${GITHUB_STEP_SUMMARY}"
    run ! grep -q 'CVE-2026-0010' "${GITHUB_STEP_SUMMARY}"
}

@test "EPSS is requested once for the CVEs found" {
    report
    [ "$(grep -c 'epss' "${FAKE_CURL_LOG}")" -eq 1 ]
    grep -q 'cve=CVE-2026-0001,CVE-2026-0002,CVE-2026-0003,CVE-2026-0004,CVE-2026-0005,CVE-2026-0006$' "${FAKE_CURL_LOG}"
}

@test "an unavailable feed is reported and does not fail the report" {
    export FAKE_CURL_FAIL=kev,epss
    report
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"::warning::CISA KEV catalog unavailable"* ]]
    [[ "${output}" == *"::warning::FIRST EPSS scores incomplete"* ]]
    grep -q 'Feeds: CISA KEV unavailable, FIRST EPSS incomplete.' "${GITHUB_STEP_SUMMARY}"
    # Without exploitation data only the CRITICAL rows remain.
    [ "$(rows)" = "Medium unknown CVE-2026-0005
Medium public-open CVE-2026-0006
Low private CVE-2026-0004" ]
}

@test "a CVE group keeps its CRITICAL severity and names packages still without a fix" {
    report
    grep -q '| High | public-open | example.test/proxy:1 | CVE-2026-0006 | CRITICAL | 6.1; none for mixed-js |' \
        "${GITHUB_STEP_SUMMARY}"
}

@test "the exception check skips expired entries and matches the result target or purl" {
    report
    # The expired public-open entry does not hide the under-declared live one.
    grep -q '| under-declared | example.test/proxy:1 | CVE-2026-0009 |' "${GITHUB_STEP_SUMMARY}"
    grep -q '| ok | example.test/db:1 | CVE-2026-0012 | app/node_modules/widget/package.json | private | private |' \
        "${GITHUB_STEP_SUMMARY}"
    grep -q '| statement only | example.test/db:1 | CVE-2026-0011 | libold | private | statement text |' \
        "${GITHUB_STEP_SUMMARY}"
    # Neither the target match nor the statement-only entry adds a warning.
    [[ "${output}" == *"::warning::1 .trivyignore.yaml suppression(s)"* ]]
}