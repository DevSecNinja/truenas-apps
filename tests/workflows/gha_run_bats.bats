#!/usr/bin/env bats
# scripts/gha-run-bats.sh: BATS_JOBS turns into bats' --jobs only when GNU
# parallel is installed, and the run falls back to serial otherwise. PATH holds
# only stubs, so a real `parallel` on the host cannot leak into a case.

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
    BATS_JOBS=0 run_script
    [ "${status}" -eq 2 ]
    [[ "${output}" == *"BATS_JOBS must be a positive integer or 'auto', got '0'"* ]]
    [ ! -e "${BATS_TEST_TMPDIR}/bats.args" ]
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
    TEST_DIRS=auto run_script
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Discovered 3 BATS test directories"* ]]
    [ "$(cat "${BATS_TEST_TMPDIR}/bats.args")" = "exec -- bats --formatter tap --report-formatter junit --output . tests/alpha tests/alpha/unit tests/zeta" ]
}

@test "auto without any BATS directory fails before running bats" {
    auto_fixture tests/libs/bats-assert/test tests/dccd/e2e
    TEST_DIRS=auto run_script
    [ "${status}" -eq 2 ]
    [[ "${output}" == *"TEST_DIRS=auto found no BATS test directories under tests/"* ]]
    [ ! -e "${BATS_TEST_TMPDIR}/bats.args" ]
}
