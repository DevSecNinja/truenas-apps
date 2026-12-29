#!/usr/bin/env bats
# Unit tests for cleanup_unused_images()

NOW=2000000000
DAY=86400

setup() {
    load '../helpers/common'
    load '../helpers/mocks'
    common_setup
    create_default_mocks
    export DCCD_STATE_DIR="${BASE_DIR}/state"
    mkdir -p "${DCCD_STATE_DIR}"
    RECORD="${DCCD_STATE_DIR}/unused-images"
    : >"${MOCK_LOG}/images"
    : >"${MOCK_LOG}/used"
    : >"${MOCK_LOG}/removed"

    # date: a fixed epoch for +%s, the log timestamp otherwise.
    printf '%s\n' '#!/bin/bash' "[ \"\$1\" = +%s ] && { echo ${NOW}; exit 0; }" \
        'echo "2026-01-01 00:00:00"' >"${MOCK_BIN}/date"
    chmod +x "${MOCK_BIN}/date"

    # Docker mock driven by files in MOCK_LOG: images ("<id>|<compose project>|<refs>"
    # per image), used (the image ID of every container, running or stopped),
    # removed (IDs removed so far) and rm_fails (IDs that refuse removal).
    cat >"${MOCK_BIN}/docker" <<'MOCK'
#!/bin/bash
echo "$@" >>"${MOCK_LOG}/docker.calls"
images() { grep -vFf <(cat "${MOCK_LOG}/removed"; echo '#none#') "${MOCK_LOG}/images"; }
case "$1 $2" in
"image ls")
    [ -f "${MOCK_LOG}/ls_fails" ] && exit 1
    if [[ " $* " == *" --filter "* ]]; then
        images | awk -F'|' '$2 != "" { print $1 }'
    else
        images | cut -d'|' -f1
    fi
    ;;
"ps --all")
    [ -f "${MOCK_LOG}/ps_fails" ] && exit 1
    [ -s "${MOCK_LOG}/used" ] && echo "container1"
    ;;
"inspect --format") cat "${MOCK_LOG}/used" ;;
"image inspect")
    line=$(images | grep -F "${*: -1}|" | head -n 1)
    [ -n "${line}" ] || exit 1
    [ "$3" = --format ] && echo "${line##*|}"
    ;;
"image rm")
    ref="$3"
    line=$(images | awk -F'|' -v r="${ref}" '$1 == r || index(" " $3 " ", " " r " ") { print; exit }')
    [ -n "${line}" ] || exit 1
    id="${line%%|*}"
    grep -qxF "${id}" "${MOCK_LOG}/rm_fails" 2>/dev/null && exit 1
    echo "${id}" >>"${MOCK_LOG}/removed"
    ;;
esac
exit 0
MOCK
    chmod +x "${MOCK_BIN}/docker"
    # common_setup disables errexit; every assertion below must count.
    set -e
}

teardown() {
    common_teardown
}

id_of() {
    printf 'sha256:%064d' "$1"
}

add_image() {
    printf '%s|%s|%s\n' "$(id_of "$1")" "$2" "$3" >>"${MOCK_LOG}/images"
}

record() {
    printf '%s\t%s\n' "$(id_of "$1")" "$2" >>"${RECORD}"
}

refute_removed() {
    run grep -F "image rm" "${MOCK_LOG}/docker.calls"
    assert_failure
}

@test "cleanup_unused_images: an image first seen unused is recorded and kept" {
    add_image 1 "" "docker.io/library/redis:8"
    run cleanup_unused_images
    assert_success
    assert_output --partial "Kept 1 unused image(s) as rollback copies until they have been unused for 14 days"
    refute_removed
    assert_equal "$(cat "${RECORD}")" "$(id_of 1)"$'\t'"${NOW}"
}

@test "cleanup_unused_images: keeps a rollback copy unused for less than 14 days" {
    add_image 1 "" "docker.io/library/redis:8"
    record 1 $((NOW - 14 * DAY + 1))
    run cleanup_unused_images
    assert_success
    refute_removed
    assert_equal "$(cat "${RECORD}")" "$(id_of 1)"$'\t'"$((NOW - 14 * DAY + 1))"
}

@test "cleanup_unused_images: removes an image unused for 14 days by tag and digest and logs it" {
    add_image 1 "" "docker.io/library/redis:8 docker.io/library/redis@sha256:abc"
    record 1 $((NOW - 14 * DAY))
    run cleanup_unused_images
    assert_success
    assert_output --partial "Removed image docker.io/library/redis:8 docker.io/library/redis@sha256:abc (000000000000), unused for at least 14 days"
    assert_mock_called_with docker "image rm docker.io/library/redis:8"
    run grep -F -- "--force" "${MOCK_LOG}/docker.calls"
    assert_failure
    run grep -F "prune" "${MOCK_LOG}/docker.calls"
    assert_failure
}

@test "cleanup_unused_images: removes an expired untagged image by ID" {
    add_image 2 "" ""
    record 2 $((NOW - 30 * DAY))
    run cleanup_unused_images
    assert_success
    assert_output --partial "Removed image <untagged> (000000000000)"
    assert_mock_called_with docker "image rm $(id_of 2)"
}

@test "cleanup_unused_images: never touches an image a stopped one-shot or backup sidecar uses, and forgets its record" {
    add_image 3 "" "docker.io/nfrastack/db-backup@sha256:def"
    add_image 4 "" "docker.io/library/busybox:stable"
    id_of 3 >"${MOCK_LOG}/used"
    printf '\n' >>"${MOCK_LOG}/used"
    record 3 $((NOW - 90 * DAY))
    record 4 $((NOW - 90 * DAY))
    run cleanup_unused_images
    assert_success
    run grep -F "image rm docker.io/nfrastack" "${MOCK_LOG}/docker.calls"
    assert_failure
    assert_mock_called_with docker "image rm docker.io/library/busybox:stable"
    run grep -F "$(id_of 3)" "${RECORD}"
    assert_failure
}

@test "cleanup_unused_images: leaves images Compose built to cleanup_local_builds" {
    add_image 5 "gatus" "gatus-sidecar:latest"
    record 5 $((NOW - 90 * DAY))
    run cleanup_unused_images
    assert_success
    refute_removed
}

@test "cleanup_unused_images: removes nothing when containers cannot be listed" {
    add_image 1 "" "docker.io/library/redis:8"
    record 1 $((NOW - 90 * DAY))
    touch "${MOCK_LOG}/ps_fails"
    run cleanup_unused_images
    assert_success
    assert_output --partial "Unused image cleanup skipped: unable to list containers"
    refute_removed
}

@test "cleanup_unused_images: removes nothing when images cannot be listed" {
    touch "${MOCK_LOG}/ls_fails"
    run cleanup_unused_images
    assert_success
    assert_output --partial "Unused image cleanup skipped: unable to list images"
    refute_removed
}

@test "cleanup_unused_images: removes nothing when the record cannot be saved" {
    add_image 1 "" "docker.io/library/redis:8"
    record 1 $((NOW - 90 * DAY))
    chmod a-w "${DCCD_STATE_DIR}"
    [ ! -w "${DCCD_STATE_DIR}" ] || skip "running as a user that ignores directory permissions"
    run cleanup_unused_images
    chmod u+w "${DCCD_STATE_DIR}"
    assert_success
    assert_output --partial "Unused image cleanup skipped: unable to write"
    refute_removed
}

# dccd.sh runs under set -euo pipefail; a bad record must not abort it.
strict_cleanup() {
    set -euo pipefail
    cleanup_unused_images
    echo "cleanup returned"
}

@test "cleanup_unused_images: a failed record write keeps the previous record and removes nothing in strict mode" {
    add_image 1 "" "docker.io/library/redis:8"
    record 1 $((NOW - 90 * DAY))
    # mktemp succeeds, but the file it names cannot be written (as on a full disk).
    mkdir -p "${BATS_TEST_TMPDIR}/ro"
    chmod 555 "${BATS_TEST_TMPDIR}/ro"
    [ ! -w "${BATS_TEST_TMPDIR}/ro" ] || skip "running as a user that ignores directory permissions"
    printf '%s\n' '#!/bin/bash' "echo '${BATS_TEST_TMPDIR}/ro/unused-images.tmp'" >"${MOCK_BIN}/mktemp"
    chmod +x "${MOCK_BIN}/mktemp"
    run strict_cleanup
    chmod 755 "${BATS_TEST_TMPDIR}/ro"
    assert_success
    assert_output --partial "Unused image cleanup skipped: unable to write"
    assert_output --partial "cleanup returned"
    refute_removed
    assert_equal "$(cat "${RECORD}")" "$(id_of 1)"$'\t'"$((NOW - 90 * DAY))"
}

@test "cleanup_unused_images: an unreadable record restarts the clock without aborting a strict-mode run" {
    add_image 1 "" "docker.io/library/redis:8"
    record 1 $((NOW - 90 * DAY))
    chmod 000 "${RECORD}"
    [ ! -r "${RECORD}" ] || skip "running as a user that ignores file permissions"
    run strict_cleanup
    assert_success
    assert_output --partial "cleanup returned"
    refute_removed
    assert_equal "$(cat "${RECORD}")" "$(id_of 1)"$'\t'"${NOW}"
}

@test "cleanup_unused_images: a missing record restarts the clock and removes nothing" {
    add_image 1 "" "docker.io/library/redis:8"
    add_image 2 "" ""
    run strict_cleanup
    assert_success
    refute_removed
    assert_equal "$(wc -l <"${RECORD}")" 2
}

@test "cleanup_unused_images: keeps its record in the user's state directory, outside the checkout" {
    unset DCCD_STATE_DIR XDG_STATE_HOME
    export HOME="${BATS_TEST_TMPDIR}/home"
    add_image 1 "" "docker.io/library/redis:8"
    run cleanup_unused_images
    assert_success
    assert_file_exists "${HOME}/.local/state/dccd/unused-images"
    run find "${BASE_DIR}" -name 'unused-images*' -not -path "${BASE_DIR}/state/*"
    assert_output ""
}

@test "cleanup_unused_images: removes nothing when no state directory can be determined" {
    unset DCCD_STATE_DIR HOME
    add_image 1 "" "docker.io/library/redis:8"
    run cleanup_unused_images
    assert_success
    assert_output --partial "Unused image cleanup skipped: neither DCCD_STATE_DIR nor HOME is set"
    refute_removed
}

@test "cleanup_unused_images: a failed removal is logged and keeps its record for the next run" {
    add_image 1 "" "docker.io/library/redis:8"
    record 1 $((NOW - 90 * DAY))
    id_of 1 >"${MOCK_LOG}/rm_fails"
    run cleanup_unused_images
    assert_success
    assert_output --partial "Could not remove unused image docker.io/library/redis:8 (000000000000)"
    assert_equal "$(cat "${RECORD}")" "$(id_of 1)"$'\t'"$((NOW - 90 * DAY))"
}

@test "cleanup_unused_images: ignores malformed record lines" {
    add_image 1 "" "docker.io/library/redis:8"
    printf '%s\n' "garbage" "$(id_of 1)"$'\tnot-a-number' >"${RECORD}"
    run cleanup_unused_images
    assert_success
    refute_removed
    assert_equal "$(cat "${RECORD}")" "$(id_of 1)"$'\t'"${NOW}"
}
