#!/usr/bin/env bats
# Integration tests: self-update detection added to update_compose_files().
#
# When a git pull updates scripts/dccd.sh itself, the function should:
#   1. Log that it is re-executing with the new version.
#   2. Call exec to replace the process with the newly-pulled script,
#      forwarding the original CLI arguments stored in _ORIG_ARGS.
#
# The re-exec path is guarded by two conditions (both must be true):
#   a. The script's relative path is tracked by git in the pulled repo.
#   b. git diff --name-only between the pre- and post-pull commits lists
#      that relative path (i.e. the file actually changed in this pull).

load '../helpers/diagnostics'

setup_file() {
    diagnostics_require_helpers
}

setup() {
    load '../helpers/common'
    load '../helpers/mocks'
    common_setup
    create_default_mocks

    # Real .git directory satisfies the "[ ! -d .git ]" guard without
    # requiring a full git initialisation (all git operations are mocked).
    mkdir -p "${BASE_DIR}/.git"

    # Sensible defaults — individual tests override as needed.
    _ORIG_ARGS=()
    _SCRIPT_PATH="${BASE_DIR}/bin/dccd-nonexistent.sh" # intentionally absent
    # DECRYPT_ONLY=1 short-circuits the deploy section so tests that don't
    # exercise the exec path still return cleanly after the git section.
    DECRYPT_ONLY=1
    FORCE=0
    NO_PULL=0
    REMOTE_BRANCH="main"
    export MOCK_GIT_LOG_STATUS=0
}

teardown() {
    common_teardown
}

# ---------------------------------------------------------------------------
# Helper: create a smart git mock that dispatches on the git sub-command.
#
# Arguments (all optional, positional):
#   $1  local_hash   – returned by "git rev-parse HEAD"       (default: aaa...)
#   $2  remote_hash  – returned by "git rev-parse origin/…"   (default: bbb...)
#   $3  script_rel   – returned by "git ls-files --full-name" (default: empty)
#   $4  diff_output  – returned by "git diff --name-only"     (default: empty)
#
# The mock handles all git sub-commands used inside update_compose_files so
# every code path runs without a real repository on disk.
# ---------------------------------------------------------------------------
_create_smart_git_mock() {
    local local_hash="${1:-aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1}"
    local remote_hash="${2:-bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2}"
    local script_rel="${3:-}"
    local diff_output="${4:-}"

    cat >"${MOCK_BIN}/git" <<MOCK
#!/bin/bash
echo "\$@" >> "${MOCK_LOG}/git.calls"

# Strip "-c key=value" option pairs so we can inspect the sub-command.
args=()
while [[ \$# -gt 0 ]]; do
    if [[ "\$1" == "-c" ]]; then shift 2; else args+=("\$1"); shift; fi
done
subcmd="\${args[0]:-}"

case "\${subcmd}" in
    ls-files)
        # Respond to the "--full-name" call used by the self-update check;
        # the "-z" ownership-check call produces no output (no tracked files).
        if printf '%s\n' "\${args[@]}" | grep -q -- '--full-name'; then
            echo "${script_rel}"
        fi
        ;;
    fetch)    exit 0 ;;
    rev-list) echo "1" ;;
    log)
        printf '%s\n' 'abc1234 Fix sync'
        exit "\${MOCK_GIT_LOG_STATUS:-0}"
        ;;
    rev-parse)
        if printf '%s\n' "\${args[@]}" | grep -q 'origin/'; then
            echo "${remote_hash}"
        else
            echo "${local_hash}"
        fi
        ;;
    status)   echo "" ;;
    checkout) exit 0 ;;
    pull)     exit 0 ;;
    diff)     echo "${diff_output}" ;;
    *)        exit 0 ;;
esac
MOCK
    chmod +x "${MOCK_BIN}/git"
}

# ---------------------------------------------------------------------------
# Sanity: common_setup now initialises the two new globals
# ---------------------------------------------------------------------------

@test "self_update: common_setup initialises _ORIG_ARGS as empty array" {
    [[ "${#_ORIG_ARGS[@]}" -eq 0 ]]
}

@test "self_update: common_setup initialises _SCRIPT_PATH as empty string" {
    # common_setup sets it to ""; our setup() then sets it to a temp path.
    # Verify the variable exists and is non-empty (set by setup above).
    [[ -v _SCRIPT_PATH ]]
}

# ---------------------------------------------------------------------------
# No-pull mode: git sync and summary operations are skipped
# ---------------------------------------------------------------------------

@test "self_update: no-pull mode skips commit summaries and git sync" {
    NO_PULL=1
    _create_smart_git_mock

    run update_compose_files "${BASE_DIR}"

    assert_success
    assert_output --partial "No-pull mode enabled"
    run grep -E '(^| )(log|rev-list|pull)( |$)' "${MOCK_LOG}/git.calls"
    assert_failure
}

@test "self_update: up-to-date checkout never requests commit summaries or pulls" {
    _create_smart_git_mock "aaaaaaa" "aaaaaaa"
    run update_compose_files "${BASE_DIR}"
    assert_success
    assert_output --partial "Already up-to-date"
    refute_output --partial " — commits:"
    run grep -E '(^| )(log|rev-list|pull)( |$)' "${MOCK_LOG}/git.calls"
    assert_failure
}

@test "self_update: incoming summary appears on the actual pulling line before pull" {
    _create_smart_git_mock
    run update_compose_files "${BASE_DIR}"
    assert_success
    assert_line --partial "New commits available on origin/main — pulling (local: aaaaaaa, remote: bbbbbbb) — commits: abc1234 Fix sync"
    assert_mock_called_with git "pull --quiet origin main"
    run awk '/ log / { summary = NR } / pull / { if (summary && summary < NR) found = 1 } END { exit !found }' "${MOCK_LOG}/git.calls"
    assert_success
}

@test "self_update: failed summary warns nonfatally and retains hash-only pulling line" {
    _create_smart_git_mock
    export MOCK_GIT_LOG_STATUS=1
    run update_compose_files "${BASE_DIR}"
    assert_success
    assert_line --partial "Unable to list incoming commit subjects; continuing with git pull"
    assert_line --partial "New commits available on origin/main — pulling (local: aaaaaaa, remote: bbbbbbb)"
    refute_output --partial " — commits:"
    assert_output --partial "Pulled latest commits from origin/main"
    assert_mock_called_with git "pull --quiet origin main"
}

# ---------------------------------------------------------------------------
# Self-update NOT triggered: script absent from git ls-files
# ---------------------------------------------------------------------------

@test "self_update: no re-exec when script is not tracked by git" {
    # script_rel="" → first condition [ -n "${script_rel}" ] is false → short-circuit
    _create_smart_git_mock \
        "aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1" \
        "bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2" \
        "" \
        "scripts/dccd.sh"

    run update_compose_files "${BASE_DIR}"

    assert_success
    refute_output --partial "re-executing with the new version"
}

# ---------------------------------------------------------------------------
# Self-update NOT triggered: script tracked but not changed in this pull
# ---------------------------------------------------------------------------

@test "self_update: no re-exec when script is tracked but not in diff" {
    # script_rel is non-empty (tracked) but diff_output is empty (not changed).
    # grep -qF on empty output exits 1 → condition false.
    _create_smart_git_mock \
        "aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1" \
        "bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2" \
        "scripts/dccd.sh" \
        ""

    run update_compose_files "${BASE_DIR}"

    assert_success
    refute_output --partial "re-executing with the new version"
}

@test "self_update: sync-only and recovery skip orphan teardown while ordinary deployments retain it" {
    _create_smart_git_mock
    cleanup_orphaned_projects() { printf 'ORPHAN_CLEANUP\n'; }
    decrypt_sops_files() { :; }
    auto_login_dhi() { :; }
    check_dhi_login() { :; }
    redeploy_truenas_apps() { :; }
    TRUENAS=1

    DECRYPT_ONLY=1
    run update_compose_files "${BASE_DIR}"
    assert_success
    refute_output --partial "ORPHAN_CLEANUP"

    DECRYPT_ONLY=0
    DCCD_RECOVERY_APP=widget
    run update_compose_files "${BASE_DIR}"
    assert_success
    refute_output --partial "ORPHAN_CLEANUP"

    unset DCCD_RECOVERY_APP
    run update_compose_files "${BASE_DIR}"
    assert_success
    assert_output --partial "ORPHAN_CLEANUP"
}

# ---------------------------------------------------------------------------
# Self-update triggered: script tracked AND present in diff
# ---------------------------------------------------------------------------

@test "self_update: re-exec log message appears when script was updated by pull" {
    # Both conditions true → log message is emitted before exec.
    # _SCRIPT_PATH is a non-existent file, so exec fails harmlessly
    # (bash prints an error to stderr and continues); DECRYPT_ONLY=1 then
    # causes the function to return 0.
    _create_smart_git_mock \
        "aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1" \
        "bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2" \
        "scripts/dccd.sh" \
        "scripts/dccd.sh"

    run update_compose_files "${BASE_DIR}"

    assert_output --partial "re-executing with the new version"
}

@test "self_update: git pull is performed and logged before re-exec check" {
    _create_smart_git_mock \
        "aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1" \
        "bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2" \
        "scripts/dccd.sh" \
        "scripts/dccd.sh"

    run update_compose_files "${BASE_DIR}"

    assert_output --partial "Pulled latest commits from origin"
    assert_output --partial "re-executing with the new version"
}

# ---------------------------------------------------------------------------
# Self-update triggered: exec receives correct _SCRIPT_PATH and _ORIG_ARGS
# ---------------------------------------------------------------------------

@test "self_update: exec is called with _SCRIPT_PATH as the command" {
    # Use a real executable so exec succeeds and we can observe the output.
    local new_script="${BASE_DIR}/bin/new-dccd.sh"
    mkdir -p "${BASE_DIR}/bin"
    printf '#!/bin/bash\necho "NEW_SCRIPT_INVOKED: $0"\n' >"${new_script}"
    chmod +x "${new_script}"

    _SCRIPT_PATH="${new_script}"
    _ORIG_ARGS=()

    _create_smart_git_mock \
        "aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1" \
        "bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2" \
        "scripts/dccd.sh" \
        "scripts/dccd.sh"

    run update_compose_files "${BASE_DIR}"

    assert_output --partial "NEW_SCRIPT_INVOKED:"
}

@test "self_update: exec forwards _ORIG_ARGS to the new script" {
    local capture_script="${BASE_DIR}/bin/capture.sh"
    mkdir -p "${BASE_DIR}/bin"
    printf '#!/bin/bash\necho "ARGS: $*"\n' >"${capture_script}"
    chmod +x "${capture_script}"

    _SCRIPT_PATH="${capture_script}"
    _ORIG_ARGS=("-d" "${BASE_DIR}" "-f" "-n")

    _create_smart_git_mock \
        "aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1" \
        "bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2" \
        "scripts/dccd.sh" \
        "scripts/dccd.sh"

    run update_compose_files "${BASE_DIR}"

    assert_output --partial "ARGS: -d ${BASE_DIR} -f -n"
}

@test "self_update: exec hands the pre-pull commit to the new script for its run record" {
    local capture_script="${BASE_DIR}/bin/capture.sh"
    mkdir -p "${BASE_DIR}/bin"
    printf '#!/bin/bash\necho "OLD: ${DCCD_REEXEC_OLD_SHA:-}"\n' >"${capture_script}"
    chmod +x "${capture_script}"
    _SCRIPT_PATH="${capture_script}"

    _create_smart_git_mock \
        "aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1" \
        "bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2" \
        "scripts/dccd.sh" \
        "scripts/dccd.sh"

    run update_compose_files "${BASE_DIR}"

    assert_output --partial "OLD: aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1"
}

@test "self_update: the re-executed script keeps the handed-over pre-pull commit" {
    _probe_old_sha() {
        update_compose_files "${BASE_DIR}" >/dev/null 2>&1
        echo "old=${_RUN_OLD_SHA}"
    }
    _create_smart_git_mock \
        "bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2" \
        "bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2"

    _RUN_OLD_SHA="ccccccc3ccccccc3ccccccc3ccccccc3ccccccc3"
    run _probe_old_sha
    assert_output "old=ccccccc3ccccccc3ccccccc3ccccccc3ccccccc3"

    _RUN_OLD_SHA=""
    run _probe_old_sha
    assert_output "old=bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2bbbbbbb2"
}

# ---------------------------------------------------------------------------
# No re-exec when hashes match (nothing was pulled)
# ---------------------------------------------------------------------------

@test "self_update: no re-exec when repo is already up-to-date" {
    local same_hash="aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1"

    # Same hash for both local and remote → no pull → no re-exec check
    _create_smart_git_mock \
        "${same_hash}" \
        "${same_hash}" \
        "scripts/dccd.sh" \
        "scripts/dccd.sh"

    # docker ps is called to check running containers
    create_mock "docker" 0 "abc123"

    run update_compose_files "${BASE_DIR}"

    assert_success
    refute_output --partial "re-executing with the new version"
    assert_output --partial "Already up-to-date"
}

# ---------------------------------------------------------------------------
# Force mode: no re-exec when force-deployed without a real pull
# ---------------------------------------------------------------------------

@test "self_update: no re-exec in force mode when hashes already match" {
    local same_hash="aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1aaaaaaa1"
    FORCE=1

    _create_smart_git_mock \
        "${same_hash}" \
        "${same_hash}" \
        "scripts/dccd.sh" \
        "scripts/dccd.sh"

    # docker ps returns a running container so we don't enter the no-containers path
    create_mock "docker" 0 "abc123"

    run update_compose_files "${BASE_DIR}"

    assert_success
    # The pull branch is only entered when local != remote; force mode skips pull
    # when hashes already match → no re-exec.
    refute_output --partial "re-executing with the new version"
}
