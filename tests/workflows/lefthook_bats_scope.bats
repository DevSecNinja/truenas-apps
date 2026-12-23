#!/usr/bin/env bats

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    SCRIPT="${REPO_ROOT}/scripts/lefthook-bats.sh"
    FULL_SUITE="$("${SCRIPT}" --print some/unknown/path)"
}

# Each path must be selected. A .bats file also counts as selected when its own
# directory is (bats runs every file in a directory it is given, but does not
# recurse without --recursive, so higher ancestors don't count). Other selected
# paths are allowed.
assert_selects() {
    local path
    for path in "$@"; do
        grep -Fxq -- "${path}" <<<"${output}" && continue
        [[ "${path}" == *.bats ]] && grep -Fxq -- "${path%/*}" <<<"${output}" && continue
        printf 'expected %s in the selection:\n%s\n' "${path}" "${output}"
        return 1
    done
}

assert_skips() {
    local path
    for path in "$@"; do
        if grep -Fxq -- "${path}" <<<"${output}"; then
            printf 'did not expect %s in the selection:\n%s\n' "${path}" "${output}"
            return 1
        fi
    done
}

@test "a single service change selects only its test directory" {
    run "${SCRIPT}" --print services/pocket-id/config/verify-backup.sh
    [ "${status}" -eq 0 ]
    [ "${output}" = "tests/pocket-id" ]
}

@test "several areas select each directory once" {
    run "${SCRIPT}" --print tests/immich/a.bats services/immich/config/x.yaml scripts/dccd.sh
    [ "${status}" -eq 0 ]
    [ "${output}" = $'tests/dccd/unit\ntests/immich' ]
}

@test "shared scripts fall back to the full suite" {
    run "${SCRIPT}" --print scripts/sops-common.sh tests/immich/a.bats
    [ "${status}" -eq 0 ]
    [ "${output}" = "${FULL_SUITE}" ]
}

@test "unknown paths fall back to the full suite" {
    local listed
    listed="$(sed -n '/^full_suite=(/,/^)/s/^ \{4\}\([^ #][^ ]*\)$/\1/p' "${SCRIPT}")"
    [ "$(printf '%s\n' "${listed}" | wc -l)" -gt 1 ]
    [ "${FULL_SUITE}" = "${listed}" ]
}

@test "changes covered by other hooks select nothing" {
    run "${SCRIPT}" --print scripts/lefthook-bats.sh
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
}

@test "#1317: the DCCD diagnostics helper also selects the Pocket ID tests" {
    run "${SCRIPT}" --print tests/dccd/helpers/diagnostics.bash
    [ "${status}" -eq 0 ]
    [ "${output}" = "${FULL_SUITE}" ]
}

@test "#1317: Compose-only changes select the tests that check every Compose file" {
    local every_compose=(
        tests/dccd/unit/compose_image_discovery.bats
        tests/traefik/config.bats
        tests/traefik/egress_proxy.bats
        tests/traefik/networks.bats
    )
    local test_file
    for test_file in "${every_compose[@]}"; do
        [ -f "${REPO_ROOT}/${test_file}" ]
    done

    run "${SCRIPT}" --print services/pocket-id/compose.yaml
    [ "${status}" -eq 0 ]
    assert_selects "${every_compose[@]}" tests/pocket-id
    assert_skips tests/dccd/unit tests/immich

    run "${SCRIPT}" --print services/gatus/compose.yaml
    [ "${status}" -eq 0 ]
    assert_selects "${every_compose[@]}"
    # grep --include='compose*.yaml' scans for exclusive network membership.
    assert_selects tests/openclaw/karakeep-gateway.bats tests/dawarich/compose.bats
    assert_skips tests/pocket-id tests/traefik

    run "${SCRIPT}" --print services/karakeep/compose.yaml services/immich/compose.yaml
    [ "${status}" -eq 0 ]
    assert_selects tests/dccd/unit tests/immich tests/openclaw
}

@test "Compose changes select the tests that read that Compose file" {
    run "${SCRIPT}" --print services/traefik/compose.yaml
    [ "${status}" -eq 0 ]
    assert_selects tests/immich tests/pocket-id tests/traefik tests/dozzle tests/dawarich tests/airtrail/integration

    run "${SCRIPT}" --print services/adguard/compose.yaml
    [ "${status}" -eq 0 ]
    assert_selects tests/dccd/unit tests/pocket-id tests/airtrail/integration
    assert_skips tests/immich
}

@test "a service's other files select the tests that read them" {
    # tests/traefik/config.bats checks the Forward Auth portal config.
    run "${SCRIPT}" --print services/traefik-forward-auth/config/config.yaml
    [ "${status}" -eq 0 ]
    assert_selects tests/traefik-forward-auth tests/traefik
    assert_skips tests/pocket-id
}

@test "shared DNS records and the collector configs select only the tests that read them" {
    run "${SCRIPT}" --print services/adguard/config/unbound/conf.d/a-records.conf
    [ "${status}" -eq 0 ]
    assert_selects tests/pocket-id tests/airtrail/integration
    [ "${output}" != "${FULL_SUITE}" ]

    run "${SCRIPT}" --print services/vmagent/config/scrape.yml
    [ "${status}" -eq 0 ]
    assert_selects tests/airtrail/integration
    [ "${output}" != "${FULL_SUITE}" ]

    run "${SCRIPT}" --print services/alloy/config/metrics.alloy
    [ "${status}" -eq 0 ]
    [ "${output}" != "${FULL_SUITE}" ]
}

@test "server compose overrides also select the dccd unit suite" {
    run "${SCRIPT}" --print services/traefik-forward-auth/compose.svlazext.yaml services/alloy/compose.svlazext.yaml
    [ "${status}" -eq 0 ]
    assert_selects tests/dccd/unit tests/traefik-forward-auth
}

@test "renamed and new test directories select themselves" {
    local path expected
    while read -r path expected; do
        [ -f "${REPO_ROOT}/${path}" ] || {
            echo "${path} is missing; update this case"
            return 1
        }
        run "${SCRIPT}" --print "${path}"
        [ "${output}" = "${expected}" ] || {
            echo "${path} selected '${output}', expected '${expected}'"
            return 1
        }
    done <<'EOF'
tests/pocket-id/config.bats tests/pocket-id
tests/airtrail/integration/compose.bats tests/airtrail/integration
tests/dozzle/mcp.bats tests/dozzle
tests/dawarich/compose.bats tests/dawarich
tests/traefik/egress_proxy.bats tests/traefik
EOF

    run "${SCRIPT}" --print services/airtrail/config/squid/squid.conf
    [ "${output}" = "tests/airtrail/integration" ]
}

@test "tool pins select the full suite" {
    local pin
    for pin in .mise.toml mise.lock; do
        run "${SCRIPT}" --print "${pin}"
        [ "${output}" = "${FULL_SUITE}" ] || {
            echo "${pin} does not select the full suite"
            return 1
        }
    done
}

@test "every shared test helper and setup script selects the full suite" {
    local helper helpers
    helpers="$(cd "${REPO_ROOT}" && find tests -path tests/libs -prune -o -path '*/helpers/*' -type f -print)"
    [ -n "${helpers}" ]
    while IFS= read -r helper; do
        run "${SCRIPT}" --print "${helper}"
        [ "${output}" = "${FULL_SUITE}" ] || {
            echo "${helper} does not select the full suite"
            return 1
        }
    done <<<"${helpers}"

    run "${SCRIPT}" --print tests/setup_libs.sh
    [ "${output}" = "${FULL_SUITE}" ]
}

# Prints every directory under tests/ in repository $1 that holds .bats files
# but that nothing runs, plus every directory a hook runs that does not exist.
# The coverage is derived, so a new test directory needs no edit to a shared
# list. A directory is covered when:
# - pre-commit runs it: it is in the lefthook-bats.sh full suite, or a
#   pre-commit command in .lefthook.toml passes it to `bats` as a whole
#   argument (tests/<dir> or "$PWD/tests/<dir>", not an option value or glob); or
# - only CI runs it: an */integration directory (CI runs every directory not
#   under an e2e directory, see scripts/gha-run-bats.sh), an E2E directory
#   named in a test-dirs input of .github/workflows/test.yml, or a directory
#   holding a .ci-only file that says why it has no pre-commit hook.
uncovered_bats_dirs() {
    local root="$1" full hooked ci_e2e dir dirs
    full="$("${root}/scripts/lefthook-bats.sh" --print)"
    # Unknown argument shapes are not credited, so the check fails rather than passes.
    hooked="$(yq -p toml -o yaml '.["pre-commit"].commands[].run' "${root}/.lefthook.toml" |
        grep -oE '(^|[[:space:]])bats([[:space:]]+[^[:space:];&|]+)+' |
        while read -r -a args; do
            local arg prev="" dir_re='^"?(\$PWD/)?(tests/[[:alnum:]_./-]*[[:alnum:]_-])/?"?$'
            for arg in "${args[@]:1}"; do
                [[ "${prev}" != -* && "${arg}" =~ ${dir_re} ]] && echo "${BASH_REMATCH[2]}"
                prev="${arg}"
            done
        done || true)"
    ci_e2e="$(yq '.jobs[].with."test-dirs" | select(. != null)' "${root}/.github/workflows/test.yml" | tr -s '[:space:]' '\n')"

    while IFS= read -r dir; do
        [ -z "${dir}" ] || [ -d "${root}/${dir}" ] || echo "${dir} (run but missing)"
    done <<<"$(printf '%s\n' "${full}" "${hooked}" | LC_ALL=C sort -u)"

    dirs="$(cd "${root}" && find tests -path tests/libs -prune -o -name '*.bats' -print | sed 's|/[^/]*$||' | LC_ALL=C sort -u)"
    while IFS= read -r dir; do
        [ -n "${dir}" ] || continue
        grep -Fxq -- "${dir}" <<<"$(printf '%s\n' "${full}" "${hooked}")" && continue
        # CI's automatic discovery skips everything under an e2e directory, so
        # neither the integration rule nor a marker can excuse one.
        if [[ "/${dir}/" == */e2e/* ]]; then
            grep -Fxq -- "${dir}" <<<"${ci_e2e}" || echo "${dir}"
            continue
        fi
        [[ "${dir}" == */integration || -f "${root}/${dir}/.ci-only" ]] || echo "${dir}"
    done <<<"${dirs}"
}

# A minimal repository: a stub mapper whose full suite is tests/area-unit, one
# hook per supported run style, and an E2E job.
make_fixture() {
    FIXTURE="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "${FIXTURE}/scripts" "${FIXTURE}/.github/workflows"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" tests/area-unit\n' >"${FIXTURE}/scripts/lefthook-bats.sh"
    chmod +x "${FIXTURE}/scripts/lefthook-bats.sh"
    cat >"${FIXTURE}/.lefthook.toml" <<'EOF'
[pre-commit.commands.bats]
run = "bash scripts/lefthook-bats.sh {staged_files}"

[pre-commit.commands.area-hook-tests]
run = "bash tests/setup_libs.sh && TERM=${TERM:-dumb} timeout 300 mise exec -- bats tests/area-hook"

[pre-commit.commands.area-quoted-tests]
run = "TERM=${TERM:-dumb} mise exec -- bats \"$PWD/tests/area-quoted/integration\""

# Only tests/area-hook is a whole-directory argument here.
[pre-commit.commands.not-run]
run = "mise exec -- bats --filter tests/orphan tests/area-hook; echo \"bats tests/echoed\"; bats tests/globbed/*/*.bats"
EOF
    cat >"${FIXTURE}/.github/workflows/test.yml" <<'EOF'
---
jobs:
  unit-integration:
    with:
      test-dirs: auto
  e2e:
    with:
      test-dirs: "tests/dccd/e2e tests/area/e2e"
EOF
    local dir
    for dir in "$@"; do
        mkdir -p "${FIXTURE}/${dir}"
        touch "${FIXTURE}/${dir}/a.bats"
    done
}

@test "new bats directories are covered by a hook, CI or a .ci-only file without a shared list" {
    make_fixture tests/area-unit tests/area-hook tests/area-quoted/integration \
        tests/area/integration tests/area/e2e tests/area-host
    echo "Runs only on the host." >"${FIXTURE}/tests/area-host/.ci-only"

    run uncovered_bats_dirs "${FIXTURE}"
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
}

@test "uncovered bats directories and missing hook directories are still caught" {
    # Hooks run tests/area-hook and tests/area-quoted/integration, which are missing. bats does
    # not recurse, so tests/area-unit/nested is not run. An option value, an echoed command and a
    # glob credit nothing. CI skips everything under e2e, which no marker or integration name excuses.
    make_fixture tests/area-unit tests/area-unit/nested tests/orphan tests/echoed tests/globbed \
        tests/other/e2e tests/other/e2e/integration tests/other/e2e/unit
    echo "Runs only on the host." >"${FIXTURE}/tests/other/e2e/.ci-only"
    echo "Runs only on the host." >"${FIXTURE}/tests/other/e2e/unit/.ci-only"

    run uncovered_bats_dirs "${FIXTURE}"
    [ "${status}" -eq 0 ]
    [ "${output}" = "$(printf '%s\n' 'tests/area-hook (run but missing)' 'tests/area-quoted/integration (run but missing)' \
        tests/area-unit/nested tests/echoed tests/globbed tests/orphan \
        tests/other/e2e tests/other/e2e/integration tests/other/e2e/unit)" ]
}

@test "every bats directory runs in a pre-commit hook or CI" {
    local dirs
    dirs="$(cd "${REPO_ROOT}" && find tests -path tests/libs -prune -o -name '*.bats' -print)"
    [ -n "${dirs}" ]

    run uncovered_bats_dirs "${REPO_ROOT}"
    [ "${status}" -eq 0 ]
    [ -z "${output}" ] || {
        printf 'Not run anywhere: %s\n' "${output}"
        echo 'Add a pre-commit hook that runs `bats <dir>` in .lefthook.toml, add the directory to full_suite in scripts/lefthook-bats.sh,'
        echo 'list an */e2e directory in a test-dirs input of .github/workflows/test.yml, or add <dir>/.ci-only saying why only CI runs it.'
        return 1
    }
}

@test "the bats hook glob covers every service Compose file, shared helper and tool pin" {
    local globs
    globs="$(yq -p toml -o yaml '.["pre-commit"].commands.bats.glob[]' "${REPO_ROOT}/.lefthook.toml")"
    grep -Fxq 'services/*/compose*.yaml' <<<"${globs}"
    grep -Fxq 'tests/*/helpers/**' <<<"${globs}"
    grep -Fxq 'tests/setup_libs.sh' <<<"${globs}"
    grep -Fxq '.mise.toml' <<<"${globs}"
    grep -Fxq 'mise.lock' <<<"${globs}"
    grep -Fxq 'services/airtrail/**' <<<"${globs}"
    grep -Fxq 'tests/airtrail/**' <<<"${globs}"
    grep -Fxq 'services/adguard/config/unbound/**' <<<"${globs}"
    grep -Fxq 'services/vmagent/config/**' <<<"${globs}"
}