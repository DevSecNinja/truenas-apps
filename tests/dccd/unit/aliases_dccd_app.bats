#!/usr/bin/env bats

load '../helpers/diagnostics'

setup_file() {
    diagnostics_require_helpers
}

setup() {
    load '../helpers/common'
    SHELL_UNDER_TEST=bash
    MODE=-t
    FAIL_APP=""
}

# Source the real helper in a clean shell; stub only its deployment command.
run_alias() {
    local -a options=(-f)
    if [[ "${SHELL_UNDER_TEST}" = bash ]]; then
        options=(--noprofile --norc)
    fi
    # shellcheck disable=SC2016 # The child shell expands this script's variables.
    run env -u BASH_ENV -u ENV -u SHELLOPTS -u BASHOPTS \
        "${SHELL_UNDER_TEST}" "${options[@]}" -c '
      hostname() { printf "%s\n" synthetic-host; }
      source "$1"
      APPS_DIR="/synthetic/apps with spaces"
      case "$2" in
        -t) DCCD_MODE=(-t) ;;
        -S) DCCD_MODE=(-S "unit server") ;;
      esac
      FAIL_APP="$3"
      bash() {
        local arg app=""
        printf "call"
        printf " <%s>" "$@"
        printf "\n"
        for arg in "$@"; do app="${arg}"; done
        if [ -n "${FAIL_APP}" ] && [ "${app}" = "${FAIL_APP}" ]; then
          return 23
        fi
      }
      shift 3
      dccd_app "$@"
    ' alias-test "${REPO_ROOT}/scripts/aliases.sh" "${MODE}" "${FAIL_APP}" "$@"
}

expected_calls() {
    local app
    for app in "$@"; do
        printf 'call </synthetic/apps with spaces/scripts/dccd.sh> <-d> </synthetic/apps with spaces> <-k> </synthetic/apps with spaces/age.key> <-x> <shared>'
        case "${MODE}" in
        -t) printf ' <-t>' ;;
        -S) printf ' <-S> <unit server>' ;;
        *) return 1 ;;
        esac
        printf ' <-f> <-a> <%s>\n' "${app}"
    done
}

@test "dccd_app: preserves single-app arguments" {
    run_alias traefik
    assert_success
    assert_output "$(expected_calls traefik)"
}

@test "dccd_app: deploys positional apps separately in argument order" {
    run_alias dozzle drawio traefik
    assert_success
    assert_output "$(expected_calls dozzle drawio traefik)"
}

@test "dccd_app: accepts comma-separated and mixed positional apps" {
    run_alias dozzle,drawio traefik,gatus
    assert_success
    assert_output "$(expected_calls dozzle drawio traefik gatus)"
}

@test "dccd_app: forwards server mode and preserves its argument" {
    MODE=-S
    run_alias dozzle drawio
    assert_success
    assert_output "$(expected_calls dozzle drawio)"
}

@test "dccd_app: rejects missing or empty input without deploying" {
    local input
    run_alias
    assert_failure 1
    assert_output --partial "Usage: dccd-app"
    refute_output --partial "call"
    for input in "" ",,"; do
        run_alias "${input}"
        assert_failure 1
        assert_output --partial "Usage: dccd-app"
        refute_output --partial "call"
    done
}

@test "dccd_app: ignores empty comma segments alongside valid apps" {
    run_alias "" ",dozzle,," "drawio,"
    assert_success
    assert_output "$(expected_calls dozzle drawio)"
}

@test "dccd_app: reports and preserves the first failure without deploying later apps" {
    FAIL_APP=broken
    run_alias broken healthy
    assert_failure 23
    assert_output "$(expected_calls broken)"$'\n'"ERROR: dccd-app failed for 'broken' (exit 23)."
}

@test "dccd_app: does not expand app names as filesystem globs" {
    # scripts/dccd* matches tracked files in the test working directory.
    run_alias 'scripts/dccd*' drawio
    assert_success
    assert_output "$(expected_calls 'scripts/dccd*' drawio)"
}

@test "dccd_app: default Zsh deploys single, positional and mixed apps separately" {
    command -v zsh >/dev/null || skip "zsh is unavailable"
    SHELL_UNDER_TEST=zsh
    run_alias traefik
    assert_success
    assert_output "$(expected_calls traefik)"
    run_alias dozzle drawio
    assert_success
    assert_output "$(expected_calls dozzle drawio)"
    MODE=-S
    run_alias dozzle,drawio traefik,gatus
    assert_success
    assert_output "$(expected_calls dozzle drawio traefik gatus)"
}

@test "dccd_app: default Zsh rejects empty input and preserves deployment failure" {
    command -v zsh >/dev/null || skip "zsh is unavailable"
    SHELL_UNDER_TEST=zsh
    run_alias ",,"
    assert_failure 1
    refute_output --partial "call"
    FAIL_APP=broken
    run_alias broken healthy
    assert_failure 23
    assert_output "$(expected_calls broken)"$'\n'"ERROR: dccd-app failed for 'broken' (exit 23)."
}

_assert_whitespace_apps() {
    local input
    MODE=-S
    for input in $' dozzle\tdrawio\ntraefik\rgatus ' $' dozzle ,\tdrawio,\ntraefik,\rgatus '; do
        run_alias "${input}" " adguard "
        assert_success
        assert_output "$(expected_calls dozzle drawio traefik gatus adguard)"
    done
    run_alias $' \t\n\r ' $'\t\r\n'
    assert_failure 1
    assert_output --partial "Usage: dccd-app"
    refute_output --partial "call"
}

@test "dccd_app: Bash normalizes quoted whitespace and commas and rejects whitespace-only input" {
    _assert_whitespace_apps
}

@test "dccd_app: default Zsh normalizes quoted whitespace and commas and rejects whitespace-only input" {
    command -v zsh >/dev/null || skip "zsh is unavailable"
    SHELL_UNDER_TEST=zsh
    _assert_whitespace_apps
}
