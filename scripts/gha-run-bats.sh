#!/usr/bin/env bash
# CI: run BATS with TAP output and a JUnit report (report.xml) in the working
# directory. BATS_ARGS and TEST_DIRS are whitespace-separated lists from the
# reusable workflow inputs. BATS_JOBS (default 1, "auto" for every CPU) runs
# that many test files in parallel when GNU parallel is installed; without it
# the suite runs serially. Status lines go to stderr so stdout stays pure TAP.
set -euo pipefail

bats_jobs="${BATS_JOBS-1}"
if [[ "${bats_jobs}" == "auto" ]]; then
    bats_jobs="$(nproc)"
fi
# Four digits at most, so the count can never overflow the comparison below.
if [[ ! "${bats_jobs}" =~ ^[1-9][0-9]{0,3}$ ]]; then
    echo "::error::BATS_JOBS must be 'auto' or an integer from 1 to 9999, got '${BATS_JOBS-}'" >&2
    exit 2
fi

# BATS_JOBS is the only way to set parallelism: a --jobs in BATS_ARGS would
# override it and bypass the serial fallback. The array is split on every
# space, tab and newline, and bats receives exactly the words checked here.
# Bats unpacks bundled short options (-Tj 8 becomes -T -j 8), so any
# single-dash word containing j is rejected too.
read -r -d '' -a extra_args <<<"${BATS_ARGS:-}" || true
for arg in "${extra_args[@]}"; do
    if [[ "${arg}" == --jobs || "${arg}" == --jobs=* || "${arg}" =~ ^-[^-]*j ]]; then
        echo "::error::Set parallelism with the jobs input, not '${arg}' in bats-args" >&2
        exit 2
    fi
done

jobs_args=()
if ((bats_jobs > 1)); then
    parallel_version="$(parallel --version 2>/dev/null)" || parallel_version=""
    if [[ "${parallel_version}" == "GNU parallel"* ]]; then
        # Tests within a file stay sequential: bats waits for a free
        # within-file slot by polling with `sleep 1`, which costs more than it
        # saves for short tests.
        jobs_args=(--jobs "${bats_jobs}" --no-parallelize-within-files)
        echo "Running BATS test files in ${bats_jobs} parallel jobs" >&2
    else
        echo "::warning::GNU parallel is not installed; running BATS serially instead of in ${bats_jobs} jobs" >&2
    fi
fi

# shellcheck disable=SC2086 # TEST_DIRS is intentionally word-split.
mise exec -- bats \
    --formatter tap \
    --report-formatter junit \
    --output . \
    "${jobs_args[@]}" \
    "${extra_args[@]}" \
    ${TEST_DIRS:-}
