#!/usr/bin/env bats
# E2E tests: cleanup_unused_images against a real Docker engine. Removes only
# the two images this test pulls; never run it against a shared image store.
#
# Skip locally unless DCCD_E2E=1 is set.

OLD_IMAGE=docker.io/library/busybox:1.35.0
KEPT_IMAGE=docker.io/library/busybox:1.37.0
CONTAINER=e2e-unused-images-oneshot

setup() {
    load '../helpers/common'
    common_setup

    if [ "${GITHUB_ACTIONS:-}" != "true" ] && [ "${DCCD_E2E:-}" != "1" ]; then
        return 0
    fi

    rm -rf "${MOCK_BIN}"
    export PATH="${ORIGINAL_PATH:-${PATH}}"
    # common_setup sources dccd.sh with SUDO cleared; CI runs Docker as the user.
    SUDO=""
}

teardown() {
    # Setup created nothing when the test is skipped; never touch Docker then.
    if [ "${GITHUB_ACTIONS:-}" = "true" ] || [ "${DCCD_E2E:-}" = "1" ]; then
        docker rm -f "${CONTAINER}" >/dev/null 2>&1 || true
    fi
    common_teardown
}

@test "e2e_unused_images: removes an image unused for 14 days and keeps one a stopped one-shot uses" {
    if [ "${GITHUB_ACTIONS:-}" != "true" ] && [ "${DCCD_E2E:-}" != "1" ]; then
        skip "E2E tests are skipped locally — set DCCD_E2E=1 to run"
    fi
    # common_setup disables errexit; every assertion below must count.
    set -e

    docker pull --quiet "${OLD_IMAGE}"
    docker pull --quiet "${KEPT_IMAGE}"
    docker run --name "${CONTAINER}" "${KEPT_IMAGE}" true
    local old_id kept_id old
    old_id=$(docker image inspect --format '{{.Id}}' "${OLD_IMAGE}")
    kept_id=$(docker image inspect --format '{{.Id}}' "${KEPT_IMAGE}")
    # Docker prefixes image IDs with sha256:; Podman does not.
    old_id="sha256:${old_id#sha256:}"
    kept_id="sha256:${kept_id#sha256:}"
    old=$(($(date +%s) - 15 * 86400))
    export DCCD_STATE_DIR="${BASE_DIR}/state"
    mkdir -p "${DCCD_STATE_DIR}"
    printf '%s\t%s\n' "${old_id}" "${old}" "${kept_id}" "${old}" >"${DCCD_STATE_DIR}/unused-images"

    run cleanup_unused_images
    assert_success
    # Docker logs the familiar name (busybox:1.35.0), Podman the full one.
    assert_output --regexp "Removed image ([^ ]+ )*(docker\.io/library/)?busybox:1\.35\.0 "

    run docker image inspect "${old_id}"
    assert_failure
    run docker image inspect "${kept_id}"
    assert_success
    run grep -F "${kept_id}" "${DCCD_STATE_DIR}/unused-images"
    assert_failure
}
