#!/usr/bin/env bats
# Unit tests for report_cd_status_to_gatus() and url_encode_simple()

setup() {
    load '../helpers/common'
    load '../helpers/mocks'
    common_setup
    create_default_mocks
}

teardown() {
    common_teardown
}

# --- url_encode_simple tests ---

@test "url_encode_simple: encodes spaces as %20" {
    run url_encode_simple "hello world"
    assert_output "hello%20world"
}

@test "url_encode_simple: encodes ampersand" {
    run url_encode_simple "a&b"
    assert_output "a%26b"
}

@test "url_encode_simple: encodes equals" {
    run url_encode_simple "key=val"
    assert_output "key%3Dval"
}

@test "url_encode_simple: encodes hash" {
    run url_encode_simple "test#anchor"
    assert_output "test%23anchor"
}

@test "url_encode_simple: encodes forward slash" {
    run url_encode_simple "path/to/file"
    assert_output "path%2Fto%2Ffile"
}

@test "url_encode_simple: passes through plain text" {
    run url_encode_simple "simple"
    assert_output "simple"
}

@test "url_encode_simple: encodes multiple special chars" {
    run url_encode_simple "a & b = c"
    assert_output "a%20%26%20b%20%3D%20c"
}

# --- report_cd_status_to_gatus tests ---

@test "report_cd_status_to_gatus: returns silently when GATUS_URL empty" {
    GATUS_URL=""
    run report_cd_status_to_gatus "true" "" "10s"
    assert_success
    assert_output ""
}

@test "report_cd_status_to_gatus: returns silently when GATUS_CD_TOKEN empty" {
    GATUS_URL="https://gatus.example.com"
    unset GATUS_CD_TOKEN
    run report_cd_status_to_gatus "true" "" "10s"
    assert_success
    assert_output ""
}

@test "report_cd_status_to_gatus: calls curl with correct URL" {
    GATUS_URL="https://gatus.example.com"
    export GATUS_CD_TOKEN="test-token"
    create_mock "curl" 0 ""
    run report_cd_status_to_gatus "true" "" "10s"
    assert_success
    assert_output --partial "CD status"
    assert_mock_called_with "curl" "Webhooks_docker-compose-cd"
}

@test "report_cd_status_to_gatus: includes error message when provided" {
    GATUS_URL="https://gatus.example.com"
    export GATUS_CD_TOKEN="test-token"
    create_mock "curl" 0 ""
    run report_cd_status_to_gatus "false" "deploy failed" "5s"
    assert_success
    assert_mock_called_with "curl" "error="
}

@test "report_cd_status_to_gatus: warns on curl failure" {
    GATUS_URL="https://gatus.example.com"
    export GATUS_CD_TOKEN="test-token"
    create_mock "curl" 1 "connection refused"
    run report_cd_status_to_gatus "false" "" "5s"
    assert_success
    assert_output --partial "WARNING: Failed to report"
}

@test "report_cd_status_to_gatus: uses dig for DNS resolution" {
    GATUS_URL="https://gatus.example.com"
    export GATUS_CD_TOKEN="test-token"
    GATUS_DNS_SERVER="1.1.1.1"
    create_mock "dig" 0 "10.0.0.1"
    create_mock "curl" 0 ""
    run report_cd_status_to_gatus "true" "" "10s"
    assert_success
    assert_mock_called "dig"
}

@test "report_cd_status_to_gatus: passes the token on stdin, never on argv or in the environment" {
    set -e # common_setup disables errexit; fail on any assertion
    # sudo's log_subcmds audit (TrueNAS 24.10-25.10) logs each child's argv and env.
    GATUS_URL="https://gatus.example.com"
    GATUS_CD_TOKEN='synthetic"cd\token'
    # shellcheck disable=SC2016 # Expansion occurs inside the generated PATH stub.
    printf '%s\n' '#!/bin/bash' 'printf "%s\n" "$*" >> "${MOCK_LOG}/curl.calls"' \
        'env > "${MOCK_LOG}/curl.env"' 'cat > "${MOCK_LOG}/curl.stdin"' >"${MOCK_BIN}/curl"
    chmod +x "${MOCK_BIN}/curl"
    run report_cd_status_to_gatus "true" "" "10s"
    assert_success
    assert_output --partial "reported to Gatus"
    assert_mock_called_with "curl" "--config -"
    run grep -F "synthetic" "${MOCK_LOG}/curl.calls" "${MOCK_LOG}/curl.env"
    assert_failure
    run cat "${MOCK_LOG}/curl.stdin"
    assert_output 'header = "Authorization: Bearer synthetic\"cd\\token"'
}

# --- read_dotenv_value / unexport_secret_vars tests ---

@test "read_dotenv_value: reads the last assignment into an unexported variable" {
    set -e # common_setup disables errexit; fail on any assertion
    local env_file="${BATS_TEST_TMPDIR}/test.env"
    printf '%s\n' 'OTHER=1' 'SYNTH_TOKEN=first' '# SYNTH_TOKEN=comment' 'SYNTH_TOKEN="a b=c"' >"${env_file}"
    printf 'SYNTH_LAST=no-newline\r' >>"${env_file}"
    unset SYNTH_VALUE SYNTH_LAST
    read_dotenv_value "${env_file}" SYNTH_TOKEN SYNTH_VALUE
    [[ "${SYNTH_VALUE}" == "a b=c" ]]
    run bash -c 'printf "%s" "${SYNTH_VALUE-unset}"'
    assert_output "unset"
    read_dotenv_value "${env_file}" SYNTH_LAST SYNTH_LAST
    [[ "${SYNTH_LAST}" == "no-newline" ]]
}

@test "read_dotenv_value: returns 1 and leaves the variable alone when the key is absent" {
    set -e # common_setup disables errexit; fail on any assertion
    local env_file="${BATS_TEST_TMPDIR}/test.env"
    printf '%s\n' 'SYNTH_TOKEN_EXTRA=1' >"${env_file}"
    SYNTH_VALUE="kept"
    run read_dotenv_value "${env_file}" SYNTH_TOKEN SYNTH_VALUE
    assert_failure 1
    [[ "${SYNTH_VALUE}" == "kept" ]]
}

@test "unexport_secret_vars: keeps secret values local but hides them from children" {
    set -e # common_setup disables errexit; fail on any assertion
    export SYNTH_API_TOKEN="t" SYNTH_DB_PASSWORD="p" SYNTH_PASSPHRASE="s" SYNTH_CLIENT_SECRET="c"
    export SOPS_AGE_KEY_FILE="/synthetic/age.key" SYNTH_PLAIN="visible"
    unexport_secret_vars
    [[ "${SYNTH_API_TOKEN}" == "t" ]]
    # shellcheck disable=SC2016 # Expanded by the child shell.
    run bash -c 'printf "%s|" "${SYNTH_API_TOKEN-}" "${SYNTH_DB_PASSWORD-}" "${SYNTH_PASSPHRASE-}" "${SYNTH_CLIENT_SECRET-}" "${SOPS_AGE_KEY_FILE-}" "${SYNTH_PLAIN-}"'
    assert_output "||||/synthetic/age.key|visible|"
}
