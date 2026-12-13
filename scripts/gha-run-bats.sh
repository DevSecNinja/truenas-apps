#!/usr/bin/env bash
# CI: run BATS with TAP output and a JUnit report (report.xml) in the working
# directory. BATS_ARGS and TEST_DIRS are whitespace-separated lists from the
# reusable workflow inputs.
set -euo pipefail

# shellcheck disable=SC2086 # Both inputs are intentionally word-split.
mise exec -- bats \
    --formatter tap \
    --report-formatter junit \
    --output . \
    ${BATS_ARGS:-} \
    ${TEST_DIRS:-}
