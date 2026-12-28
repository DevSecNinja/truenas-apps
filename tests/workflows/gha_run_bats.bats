#!/usr/bin/env bats
# scripts/gha-run-bats.sh: BATS_JOBS turns into bats' --jobs only when GNU
# parallel is installed, and the run falls back to serial otherwise. PATH holds
# only stubs, so a real `parallel` on the host cannot leak into a case.

bats_require_minimum_version 1.5.0

setup() {
    SCRIPT="${BATS_TEST_DIRNAME}/../../scripts/gha-run-bats.sh"
    STUBS="${BATS_TEST_TMPDIR}/bin"
    mkdir -p "${STUBS}"
    printf '#!%s\nprintf "%%s\\n" "$*" >"%s/bats.args"\n' "${BASH}" "${BATS_TEST_TMPDIR}" >"${STUBS}/mise"
    printf '#!%s\necho 6\n' "${BASH}" >"${STUBS}/nproc"
    chmod +x "${STUBS}/mise" "${STUBS}/nproc"
    export TEST_DIRS="tests/a tests/b"
    unset BATS_ARGS BATS_JOBS
}

stub_parallel() {
    printf '#!%s\necho "%s"\n' "${BASH}" "$1" >"${STUBS}/parallel"
    chmod +x "${STUBS}/parallel"
}

run_script() {
    run env PATH="${STUBS}" "${BASH}" "${SCRIPT}"
}

@test "without BATS_JOBS the suite runs serially with TAP and JUnit output" {
    stub_parallel "GNU parallel 20231122"
    run_script
    [ "${status}" -eq 0 ]
    [ "$(cat "${BATS_TEST_TMPDIR}/bats.args")" = "exec -- bats --formatter tap --report-formatter junit --output . tests/a tests/b" ]
}

@test "auto runs one test file per CPU without within-file parallelism" {
    stub_parallel "GNU parallel 20231122"
    BATS_JOBS=auto BATS_ARGS="--filter x" run_script
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Running BATS test files in 6 parallel jobs"* ]]
    [ "$(cat "${BATS_TEST_TMPDIR}/bats.args")" = "exec -- bats --formatter tap --report-formatter junit --output . --jobs 6 --no-parallelize-within-files --filter x tests/a tests/b" ]
}

@test "a missing GNU parallel falls back to serial with a warning" {
    BATS_JOBS=4 run_script
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"::warning::GNU parallel is not installed; running BATS serially instead of in 4 jobs"* ]]
    [ "$(cat "${BATS_TEST_TMPDIR}/bats.args")" = "exec -- bats --formatter tap --report-formatter junit --output . tests/a tests/b" ]
}

@test "a non-GNU parallel (moreutils) also falls back to serial" {
    stub_parallel "parallel: invalid option -- '-'"
    BATS_JOBS=4 run_script
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"::warning::GNU parallel is not installed"* ]]
    [[ "$(cat "${BATS_TEST_TMPDIR}/bats.args")" != *--jobs* ]]
}

@test "an invalid BATS_JOBS fails before running bats" {
    stub_parallel "GNU parallel 20231122"
    for value in 0 "" 10000 99999999999999999999 4x; do
        BATS_JOBS="${value}" run_script
        [ "${status}" -eq 2 ]
        [[ "${output}" == *"BATS_JOBS must be 'auto' or an integer from 1 to 9999, got '${value}'"* ]]
        [ ! -e "${BATS_TEST_TMPDIR}/bats.args" ]
    done
}

@test "a --jobs flag in BATS_ARGS is rejected so it cannot bypass the fallback" {
    for flag in "--jobs 8" "--jobs=8" "-j 8" "-j8" "-Tj 8" "-pTj 8" "-jT 8"; do
        BATS_JOBS=4 BATS_ARGS="--filter x ${flag}" run_script
        [ "${status}" -eq 2 ]
        [[ "${output}" == *"::error::Set parallelism with the jobs input, not '${flag%% *}' in bats-args"* ]]
        [ ! -e "${BATS_TEST_TMPDIR}/bats.args" ]
    done
}

@test "a --jobs flag on a later line or after a tab in BATS_ARGS is also rejected" {
    for args in $'--filter x\n--jobs 8' $'--filter x\n\n-j8\n' $'--filter x\t--jobs=8'; do
        BATS_JOBS=1 BATS_ARGS="${args}" run_script
        [ "${status}" -eq 2 ]
        [[ "${output}" == *"::error::Set parallelism with the jobs input"* ]]
        [ ! -e "${BATS_TEST_TMPDIR}/bats.args" ]
    done
}

@test "bats receives every word of a multiline BATS_ARGS exactly as checked" {
    BATS_ARGS=$'--filter jobs\n--filter-tags unit\t-Tp\n' run_script
    [ "${status}" -eq 0 ]
    [ "$(cat "${BATS_TEST_TMPDIR}/bats.args")" = "exec -- bats --formatter tap --report-formatter junit --output . --filter jobs --filter-tags unit -Tp tests/a tests/b" ]
}

@test "status lines go to stderr so stdout stays pure TAP" {
    stub_parallel "GNU parallel 20231122"
    BATS_JOBS=4 run --separate-stderr env PATH="${STUBS}" "${BASH}" "${SCRIPT}"
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
    [[ "${stderr}" == *"Running BATS test files in 4 parallel jobs"* ]]
    rm "${STUBS}/parallel"
    BATS_JOBS=4 run --separate-stderr env PATH="${STUBS}" "${BASH}" "${SCRIPT}"
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
    [[ "${stderr}" == *"::warning::GNU parallel is not installed"* ]]
}

# TEST_DIRS=auto needs find and sort next to the stubs, run from a fixture tree.
auto_fixture() {
    ln -s "$(command -v find)" "${STUBS}/find"
    ln -s "$(command -v sort)" "${STUBS}/sort"
    FIXTURE="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "${FIXTURE}/tests"
    for dir in "$@"; do
        mkdir -p "${FIXTURE}/${dir}"
        touch "${FIXTURE}/${dir}/x.bats"
    done
    cd "${FIXTURE}"
}

@test "auto runs every tests/ directory with .bats files, sorted, without tests/libs and e2e" {
    auto_fixture tests/zeta tests/alpha/unit tests/alpha/e2e tests/libs/bats-support/test tests/alpha
    mkdir -p tests/no-bats && touch tests/no-bats/run.sh
    TEST_DIRS=auto run --separate-stderr env PATH="${STUBS}" "${BASH}" "${SCRIPT}"
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
    [[ "${stderr}" == *"Discovered 3 BATS test directories"* ]]
    [ "$(cat "${BATS_TEST_TMPDIR}/bats.args")" = "exec -- bats --formatter tap --report-formatter junit --output . tests/alpha tests/alpha/unit tests/zeta" ]
}

@test "auto without any BATS directory fails before running bats" {
    auto_fixture tests/libs/bats-assert/test tests/dccd/e2e
    TEST_DIRS=auto run_script
    [ "${status}" -eq 2 ]
    [[ "${output}" == *"TEST_DIRS=auto found no BATS test directories under tests/"* ]]
    [ ! -e "${BATS_TEST_TMPDIR}/bats.args" ]
}

@test "auto fails when find fails, even after listing a directory" {
    auto_fixture tests/alpha
    rm "${STUBS}/find"
    printf '#!%s\necho tests/alpha/x.bats\nexit 1\n' "${BASH}" >"${STUBS}/find"
    chmod +x "${STUBS}/find"
    TEST_DIRS=auto run_script
    [ "${status}" -eq 2 ]
    [[ "${output}" == *"TEST_DIRS=auto could not list BATS test directories under tests/"* ]]
    [ ! -e "${BATS_TEST_TMPDIR}/bats.args" ]
}
