#!/usr/bin/env bash
# CI: run BATS with TAP output and a JUnit report (report.xml) in the working
# directory. BATS_ARGS and TEST_DIRS are whitespace-separated lists from the
# reusable workflow inputs. BATS_JOBS (default 1, "auto" for every CPU) runs
# that many test files in parallel when GNU parallel is installed; without it
# the suite runs serially.
set -euo pipefail

bats_jobs="${BATS_JOBS:-1}"
if [[ "${bats_jobs}" == "auto" ]]; then
    bats_jobs="$(nproc)"
fi
if [[ ! "${bats_jobs}" =~ ^[1-9][0-9]*$ ]]; then
    echo "::error::BATS_JOBS must be a positive integer or 'auto', got '${BATS_JOBS:-}'" >&2
    exit 2
fi

jobs_args=()
if ((bats_jobs > 1)); then
    parallel_version="$(parallel --version 2>/dev/null)" || parallel_version=""
    if [[ "${parallel_version}" == "GNU parallel"* ]]; then
        # Tests within a file stay sequential: bats waits for a free
        # within-file slot by polling with `sleep 1`, which costs more than it
        # saves for short tests.
        jobs_args=(--jobs "${bats_jobs}" --no-parallelize-within-files)
        echo "Running BATS test files in ${bats_jobs} parallel jobs"
    else
        echo "::warning::GNU parallel is not installed; running BATS serially instead of in ${bats_jobs} jobs"
    fi
fi

# shellcheck disable=SC2086 # Both inputs are intentionally word-split.
mise exec -- bats \
    --formatter tap \
    --report-formatter junit \
    --output . \
    "${jobs_args[@]}" \
    ${BATS_ARGS:-} \
    ${TEST_DIRS:-}
