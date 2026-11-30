#!/usr/bin/env bats
# Unit tests for discover_compose_files(), the default-mode (no -t/-S) Compose
# file discovery. It uses the real find and sort.

setup() {
    load '../helpers/common'
    load '../helpers/mocks'
    common_setup
}

teardown() {
    common_teardown
}

@test "discover_compose_files: finds every Compose file name, sorted" {
    mkdir -p "${BASE_DIR}/services/a" "${BASE_DIR}/services/b" "${BASE_DIR}/other"
    touch "${BASE_DIR}/services/a/compose.yaml" "${BASE_DIR}/services/b/compose.yml" \
        "${BASE_DIR}/other/docker-compose.yaml" "${BASE_DIR}/docker-compose.yml"

    cd "${BASE_DIR}"
    run discover_compose_files
    assert_success
    assert_output "$(printf '%s\n' ./docker-compose.yml ./other/docker-compose.yaml \
        ./services/a/compose.yaml ./services/b/compose.yml)"
}

@test "discover_compose_files: never returns files under tests/, data/ or backups/" {
    mkdir -p "${BASE_DIR}/services/app/data/nested" "${BASE_DIR}/services/app/backups" \
        "${BASE_DIR}/tests/host/scenario"
    touch "${BASE_DIR}/services/app/compose.yaml" \
        "${BASE_DIR}/services/app/data/nested/compose.yaml" \
        "${BASE_DIR}/services/app/backups/compose.yaml" \
        "${BASE_DIR}/tests/host/scenario/compose.yaml"

    cd "${BASE_DIR}"
    run discover_compose_files
    assert_success
    assert_output "./services/app/compose.yaml"
}

@test "discover_compose_files: only the top-level tests/ is skipped" {
    mkdir -p "${BASE_DIR}/services/tests"
    touch "${BASE_DIR}/services/tests/compose.yaml"

    cd "${BASE_DIR}"
    run discover_compose_files
    assert_success
    assert_output "./services/tests/compose.yaml"
}
