#!/usr/bin/env bats
# Unit tests for the dps-bad helper in scripts/aliases.sh.

load '../helpers/diagnostics'

setup_file() {
    diagnostics_require_helpers
}

setup() {
    load '../helpers/common'
    SHELL_UNDER_TEST=bash
    PS_ROWS=""
    PS_RC=0
}

# Source the real helper in a clean shell; stub sudo and docker. docker ps
# prints PS_ROWS in the helper's Names|State|Status format.
run_dps_bad() {
    local -a options=(-f)
    if [[ "${SHELL_UNDER_TEST}" = bash ]]; then
        options=(--noprofile --norc)
    fi
    # shellcheck disable=SC2016 # The child shell expands this script's variables.
    run env -u BASH_ENV -u ENV -u SHELLOPTS -u BASHOPTS \
        "${SHELL_UNDER_TEST}" "${options[@]}" -c '
      source "$1"
      PS_ROWS="$2"
      PS_RC="$3"
      sudo() { "$@"; }
      docker() {
        case "$1" in
          ps) [ "${PS_RC}" -eq 0 ] || return "${PS_RC}"; printf "%s" "${PS_ROWS}" ;;
          logs) printf "log"; printf " <%s>" "$@"; printf "\n" ;;
        esac
      }
      shift 3
      dps_bad "$@"
    ' dps-bad-test "${REPO_ROOT}/scripts/aliases.sh" "${PS_ROWS}" "${PS_RC}" "$@"
}

mixed_rows() {
    printf '%s\n' \
        'gatus|running|Up 2 hours (healthy)' \
        'immich-server|running|Up 3 minutes (unhealthy)' \
        'traefik-init|exited|Exited (0) 2 hours ago' \
        'content-init|exited|Exited (0) 2 hours ago' \
        'memos-init|exited|Exited (1) 5 minutes ago' \
        'adguard|restarting|Restarting (2) 10 seconds ago' \
        'zombie|dead|Dead' \
        'slow-boot|running|Up 12 minutes (health: starting)' \
        'fresh-boot|running|Up 2 minutes (health: starting)' \
        'dozzle|running|Up 4 days'
}

expected_table() {
    printf '%-13s  %-10s  %-4s  %s\n' \
        NAME PROBLEM EXIT STATUS \
        adguard restarting 2 'Restarting (2) 10 seconds ago' \
        immich-server unhealthy - 'Up 3 minutes (unhealthy)' \
        memos-init exited 1 'Exited (1) 5 minutes ago' \
        slow-boot starting - 'Up 12 minutes (health: starting)' \
        zombie dead - Dead
}

_assert_mixed() {
    PS_ROWS="$(mixed_rows)"
    run_dps_bad
    assert_failure 1
    assert_output "$(expected_table)"
    refute_output --partial "init  "$'\t'
    refute_output --partial "traefik-init"
    refute_output --partial "content-init"
    refute_output --partial "fresh-boot"
}

@test "dps_bad: lists unhealthy, non-zero exited, restarting, dead and long-starting containers" {
    _assert_mixed
}

@test "dps_bad: default Zsh lists the same problem containers" {
    command -v zsh >/dev/null || skip "zsh is unavailable"
    SHELL_UNDER_TEST=zsh
    _assert_mixed
}

_assert_healthy() {
    PS_ROWS=$'gatus|running|Up 2 hours (healthy)\ntraefik-init|exited|Exited (0) 2 hours ago\ndozzle|running|Up 4 days\n'
    run_dps_bad
    assert_success
    assert_output "All containers healthy."
}

@test "dps_bad: reports all healthy and succeeds when nothing needs attention" {
    _assert_healthy
}

@test "dps_bad: default Zsh reports all healthy" {
    command -v zsh >/dev/null || skip "zsh is unavailable"
    SHELL_UNDER_TEST=zsh
    _assert_healthy
}

@test "dps_bad: -l prints the requested log tail for each problem container" {
    PS_ROWS=$'gatus|running|Up 2 hours (healthy)\nmemos-init|exited|Exited (1) 5 minutes ago\nimmich-server|running|Up 3 minutes (unhealthy)\n'
    run_dps_bad -l 5
    assert_failure 1
    assert_line '==> immich-server (last 5 log lines) <=='
    assert_line 'log <logs> <--tail> <5> <immich-server>'
    assert_line '==> memos-init (last 5 log lines) <=='
    assert_line 'log <logs> <--tail> <5> <memos-init>'
    refute_output --partial "gatus"
}

@test "dps_bad: -l defaults to 20 log lines" {
    PS_ROWS=$'memos-init|exited|Exited (1) 5 minutes ago\n'
    run_dps_bad -l
    assert_failure 1
    assert_line 'log <logs> <--tail> <20> <memos-init>'
}

@test "dps_bad: rejects unknown or malformed arguments" {
    local -a args
    for args in "-x" "-l abc" "-l 5 extra" "foo bar"; do
        # shellcheck disable=SC2086 # Intentional splitting into separate arguments.
        run_dps_bad ${args}
        assert_failure 2
        assert_output "Usage: dps-bad [-l [lines]]"
    done
}

@test "dps_bad: returns 2 when docker ps fails" {
    PS_RC=1
    run_dps_bad
    assert_failure 2
    assert_output "ERROR: docker ps failed."
}
