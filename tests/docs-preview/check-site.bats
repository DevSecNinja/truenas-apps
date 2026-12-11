#!/usr/bin/env bats
# Offline tests for scripts/gha-docs-preview-check-site.sh: the bound a pull
# request documentation build must pass before its static site is uploaded for
# the trusted preview publisher.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    SCRIPT="${REPO_ROOT}/scripts/gha-docs-preview-check-site.sh"
    SITE="$(mktemp -d "${BATS_TMPDIR}/docs-site.XXXXXX")"
    printf '<html></html>\n' >"${SITE}/index.html"
    unset MAX_FILES MAX_FILE_BYTES MAX_TOTAL_BYTES
}

teardown() {
    rm -rf "${SITE}"
}

@test "accepts a small static site and reports its size" {
    mkdir -p "${SITE}/assets"
    printf 'body{}\n' >"${SITE}/assets/main.css"
    run bash "${SCRIPT}" "${SITE}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"2 files"* ]]
}

@test "requires a site directory argument" {
    run bash "${SCRIPT}"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"usage"* ]]
}

@test "rejects a missing site directory" {
    run bash "${SCRIPT}" "${SITE}/missing"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"site directory not found"* ]]
}

@test "rejects a site without index.html at its root" {
    rm "${SITE}/index.html"
    mkdir -p "${SITE}/sub"
    printf '<html></html>\n' >"${SITE}/sub/index.html"
    run bash "${SCRIPT}" "${SITE}"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"no index.html"* ]]
}

@test "rejects a symlinked index.html" {
    rm "${SITE}/index.html"
    printf '<html></html>\n' >"${SITE}/real.html"
    ln -s real.html "${SITE}/index.html"
    run bash "${SCRIPT}" "${SITE}"
    [ "${status}" -ne 0 ]
}

@test "rejects symlinks anywhere in the site" {
    mkdir -p "${SITE}/assets"
    ln -s /etc/hostname "${SITE}/assets/link"
    run bash "${SCRIPT}" "${SITE}"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"only regular files and directories"* ]]
}

@test "rejects a site with more files than the limit" {
    printf 'a' >"${SITE}/a.txt"
    printf 'b' >"${SITE}/b.txt"
    MAX_FILES=2 run bash "${SCRIPT}" "${SITE}"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"more than the limit of 2"* ]]
}

@test "accepts a site exactly at the file limit" {
    printf 'a' >"${SITE}/a.txt"
    MAX_FILES=2 run bash "${SCRIPT}" "${SITE}"
    [ "${status}" -eq 0 ]
}

@test "rejects a file larger than the per-file limit" {
    head -c 30 /dev/zero >"${SITE}/big.bin"
    MAX_FILE_BYTES=20 run bash "${SCRIPT}" "${SITE}"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"largest file is 30 bytes"* ]]
}

@test "rejects a site larger than the total limit" {
    head -c 8 /dev/zero >"${SITE}/a.bin"
    head -c 8 /dev/zero >"${SITE}/b.bin"
    MAX_TOTAL_BYTES=20 run bash "${SCRIPT}" "${SITE}"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"more than the limit of 20"* ]]
}

@test "rejects a non-numeric limit instead of ignoring it" {
    MAX_FILES=many run bash "${SCRIPT}" "${SITE}"
    [ "${status}" -ne 0 ]
    [[ "${output}" == *"non-negative integers"* ]]
}
