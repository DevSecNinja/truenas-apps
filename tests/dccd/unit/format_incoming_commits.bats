#!/usr/bin/env bats

load '../helpers/diagnostics'

setup_file() {
    diagnostics_require_helpers
}

setup() {
    load '../helpers/common'
    load '../helpers/mocks'
    common_setup
    # shellcheck disable=SC2034 # Consumed by the sourced format_incoming_commits function.
    GIT_OPTS=(-c "safe.directory=${BASE_DIR}" -c "core.filemode=false")
}

teardown() {
    common_teardown
}

_mock_commits() {
    export MOCK_COMMIT_COUNT="$1" MOCK_COMMIT_SUBJECTS="${2:-}"
    export MOCK_COUNT_STATUS="${3:-0}" MOCK_LOG_STATUS="${4:-0}"
    # shellcheck disable=SC2016 # Expand these literals only when the generated mock runs.
    printf '%s\n' '#!/bin/bash' \
        'printf "%s\n" "$*" >> "${MOCK_LOG}/git.calls"' \
        'while [[ "$1" == "-c" ]]; do shift 2; done' \
        'case "$1" in' \
        'rev-list) printf "%s\n" "$MOCK_COMMIT_COUNT"; exit "$MOCK_COUNT_STATUS" ;;' \
        'log) printf "%s\n" "$MOCK_COMMIT_SUBJECTS"; exit "$MOCK_LOG_STATUS" ;;' \
        '*) exit 99 ;; esac' >"${MOCK_BIN}/git"
    chmod +x "${MOCK_BIN}/git"
}

@test "format_incoming_commits: returns exactly one short SHA and subject with safe git options" {
    _mock_commits 1 "abc1234 Fix sync"
    run format_incoming_commits "old..new"
    assert_success
    assert_output "abc1234 Fix sync"
    assert_mock_called_with git "-c safe.directory=${BASE_DIR} -c core.filemode=false rev-list --count old..new"
    assert_mock_called_with git "-c safe.directory=${BASE_DIR} -c core.filemode=false log --no-color --no-show-signature --no-notes --no-patch --format=%h %s --max-count=5 old..new"
}

@test "assert_mock_called_with: treats leading hyphens literally and rejects absent options" {
    _mock_commits 0
    run format_incoming_commits "same..same"
    assert_success
    assert_mock_called_with git "-c safe.directory=${BASE_DIR}"
    run assert_mock_called_with git "-c safe.directory=absent"
    assert_failure
}

@test "format_incoming_commits: joins exactly five commits without overflow suffix" {
    _mock_commits 5 $'aaaaaaa One\nbbbbbbb Two\nccccccc Three\nddddddd Four\neeeeeee Five'
    run format_incoming_commits "old..new"
    assert_success
    assert_output "aaaaaaa One; bbbbbbb Two; ccccccc Three; ddddddd Four; eeeeeee Five"
}

@test "format_incoming_commits: counts overflow beyond five commits" {
    _mock_commits 8 $'aaaaaaa One\nbbbbbbb Two\nccccccc Three\nddddddd Four\neeeeeee Five'
    run format_incoming_commits "old..new"
    assert_success
    assert_output "aaaaaaa One; bbbbbbb Two; ccccccc Three; ddddddd Four; eeeeeee Five; +3 more"
}

@test "format_incoming_commits: strips CR ESC BEL tab DEL but preserves inert shell literals" {
    # shellcheck disable=SC2016 # Deliberately unexpanded subjects test against shell execution.
    local literals='%s $(touch dollar) `touch backtick`'
    cd "${BASE_DIR}" || fail "Cannot enter isolated fixture directory"
    _mock_commits 1 "abc1234 "$'A\rB\eC\aD\tE\177F '"${literals}"
    run format_incoming_commits "old..new"
    assert_success
    assert_output "abc1234 ABCDEF ${literals}"
    assert_file_not_exists "${BASE_DIR}/dollar"
    assert_file_not_exists "${BASE_DIR}/backtick"
}

@test "format_incoming_commits: caps each line at 200 characters and adds ellipsis only beyond boundary" {
    local boundary retained
    printf -v boundary '%0200d' 0
    printf -v retained '%0197d' 0
    _mock_commits 2 "${boundary}
${boundary}x"
    run format_incoming_commits "old..new"
    assert_success
    assert_output "${boundary}; ${retained}..."
}

@test "format_incoming_commits: propagates failed count without requesting log" {
    _mock_commits 0 "" 1
    run format_incoming_commits "old..new"
    assert_failure
    assert_output ""
    run grep -E '(^| )log( |$)' "${MOCK_LOG}/git.calls"
    assert_failure
}

@test "format_incoming_commits: propagates failed log without emitting partial summaries" {
    _mock_commits 1 "abc1234 Partial" 0 1
    run format_incoming_commits "old..new"
    assert_failure
    assert_output ""
}

@test "format_incoming_commits: empty commit range returns none without requesting log" {
    _mock_commits 0
    run format_incoming_commits "same..same"
    assert_success
    assert_output "none"
    assert_mock_called_with git "rev-list --count same..same"
    run grep -E '(^| )log( |$)' "${MOCK_LOG}/git.calls"
    assert_failure
}

@test "format_incoming_commits: strips all UTF-8 C1 controls but preserves ordinary UTF-8 in both locales" {
    local code byte controls="" locale_name
    for ((code = 128; code <= 159; code++)); do
        printf -v byte '\\x%02x' "${code}"
        printf -v byte '%b' "\\xc2${byte}"
        controls+="${byte}"
    done
    _mock_commits 1 "abc1234 ${controls}café 日本語${controls}"
    for locale_name in C C.UTF-8; do
        # shellcheck disable=SC2030 # BATS isolates this test's locale from other tests.
        export LC_ALL="${locale_name}"
        run format_incoming_commits "old..new"
        assert_success
        assert_output "abc1234 café 日本語"
    done
}

_assert_utf8_boundary() {
    local ascii expected locale_name
    if [[ -n "$1" ]]; then
        printf -v ascii '%0196d' 0
    else
        printf -v ascii '%0199d' 0
    fi
    expected="${ascii}é"
    if [[ -n "$1" ]]; then expected+='...'; fi
    _mock_commits 1 "${ascii}é$1"
    for locale_name in C C.UTF-8; do
        # shellcheck disable=SC2031 # Each BATS test sets its own locale before running the formatter.
        export LC_ALL="${locale_name}"
        run format_incoming_commits "old..new"
        assert_success
        assert_output "${expected}"
    done
}

@test "format_incoming_commits: preserves 199 ASCII characters plus é at the boundary in inherited C and UTF-8 locales" {
    _assert_utf8_boundary ""
}

@test "format_incoming_commits: truncates overflow after whole é in inherited C and UTF-8 locales" {
    _assert_utf8_boundary more
}
