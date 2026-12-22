#!/usr/bin/env bats
# Unit tests for cleanup_local_builds()

setup() {
    load '../helpers/common'
    load '../helpers/mocks'
    common_setup
    create_default_mocks
    mkdir -p "${BASE_DIR}/services/gatus" "${BASE_DIR}/services/_bootstrap"
    : >"${MOCK_LOG}/images"
    : >"${MOCK_LOG}/used"

    # Docker mock driven by two files: images ("<id>|<project>|<service>|<tags>"
    # per Compose-labelled image) and used (the image ID of every container).
    cat >"${MOCK_BIN}/docker" <<'MOCK'
#!/bin/bash
echo "$@" >>"${MOCK_LOG}/docker.calls"
case "$1 $2" in
    "image ls") cut -d'|' -f1 "${MOCK_LOG}/images" ;;
    "ps --all")
        [ -f "${MOCK_LOG}/ps_fails" ] && exit 1
        [ -s "${MOCK_LOG}/used" ] && echo "container1"
        ;;
    "inspect --format") cat "${MOCK_LOG}/used" ;;
    "image inspect")
        line=$(grep -F "${*: -1}|" "${MOCK_LOG}/images" | head -n 1)
        echo "${line#*|}"
        ;;
    "image rm") ;;
    "builder prune") printf 'ID\tRECLAIMABLE\nabc\ttrue\nTotal:\t1.5GB\n' ;;
esac
exit 0
MOCK
    chmod +x "${MOCK_BIN}/docker"
}

teardown() {
    common_teardown
}

@test "cleanup_local_builds: removes an unused build of a managed project by tag" {
    echo "sha256:aaaaaaaaaaaaaaaa|gatus|gatus-sidecar|gatus-gatus-sidecar:latest" >"${MOCK_LOG}/images"
    run cleanup_local_builds
    assert_success
    assert_mock_called_with "docker" "image rm gatus-gatus-sidecar:latest"
    assert_output --partial "Removed unused local build gatus-gatus-sidecar:latest (aaaaaaaaaaaa) of gatus/gatus-sidecar"
}

@test "cleanup_local_builds: removes an untagged earlier build by ID" {
    echo "sha256:bbbbbbbbbbbbbbbb|gatus|gatus-sidecar|" >"${MOCK_LOG}/images"
    run cleanup_local_builds
    assert_success
    assert_mock_called_with "docker" "image rm sha256:bbbbbbbbbbbbbbbb"
    assert_output --partial "Removed unused local build <untagged>"
}

@test "cleanup_local_builds: keeps a build that a running or stopped container uses" {
    echo "sha256:aaaaaaaaaaaaaaaa|gatus|gatus-sidecar|gatus-gatus-sidecar:latest" >"${MOCK_LOG}/images"
    echo "sha256:aaaaaaaaaaaaaaaa" >"${MOCK_LOG}/used"
    run cleanup_local_builds
    assert_success
    run grep -F "image rm" "${MOCK_LOG}/docker.calls"
    assert_failure
}

@test "cleanup_local_builds: ignores Compose images of projects dccd does not manage" {
    echo "sha256:cccccccccccccccc|someone-else|web|someone-else-web:latest" >"${MOCK_LOG}/images"
    run cleanup_local_builds
    assert_success
    run grep -F "image rm" "${MOCK_LOG}/docker.calls"
    assert_failure
}

@test "cleanup_local_builds: uses the ix- project names in TrueNAS mode" {
    TRUENAS=1
    {
        echo "sha256:aaaaaaaaaaaaaaaa|ix-gatus|gatus-sidecar|ix-gatus-gatus-sidecar:latest"
        echo "sha256:dddddddddddddddd|gatus|gatus-sidecar|gatus-gatus-sidecar:latest"
        echo "sha256:eeeeeeeeeeeeeeee|ix-bootstrap|init|ix-bootstrap-init:latest"
    } >"${MOCK_LOG}/images"
    run cleanup_local_builds
    assert_success
    assert_mock_called_with "docker" "image rm ix-gatus-gatus-sidecar:latest"
    assert_mock_called_with "docker" "image rm ix-bootstrap-init:latest"
    run grep -F "image rm gatus-gatus-sidecar" "${MOCK_LOG}/docker.calls"
    assert_failure
}

@test "cleanup_local_builds: covers projects torn down earlier in this run" {
    echo "sha256:ffffffffffffffff|retired|app|retired-app:latest" >"${MOCK_LOG}/images"
    _REMOVED_PROJECTS=("retired")
    run cleanup_local_builds
    assert_success
    assert_mock_called_with "docker" "image rm retired-app:latest"
}

@test "cleanup_local_builds: removes nothing when containers cannot be listed" {
    echo "sha256:aaaaaaaaaaaaaaaa|gatus|gatus-sidecar|gatus-gatus-sidecar:latest" >"${MOCK_LOG}/images"
    touch "${MOCK_LOG}/ps_fails"
    run cleanup_local_builds
    assert_success
    assert_output --partial "Local build cleanup skipped: unable to list containers"
    run grep -E "image rm|builder prune" "${MOCK_LOG}/docker.calls"
    assert_failure
}

@test "cleanup_local_builds: prunes week-old build cache and never prunes globally" {
    run cleanup_local_builds
    assert_success
    assert_mock_called_with "docker" "builder prune --all --force --filter until=168h"
    assert_output --partial "Pruned build cache unused for 7 days (Total: 1.5GB)"
    run grep -E "image prune|system prune|rm --force|rm -f" "${MOCK_LOG}/docker.calls"
    assert_failure
}
