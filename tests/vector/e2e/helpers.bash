#!/usr/bin/env bash
# Shared by the opt-in Vector E2E tests. They need a container runtime and
# pull public images, so they run in the E2E job on GitHub Actions, or locally
# with VECTOR_E2E=1. Never pulls DHI: the upstream image is the same Vector
# release as the deployed dhi.io/vector.

# shellcheck disable=SC2034 # used by the test files that source this helper
VECTOR_TEST_IMAGE="docker.io/timberio/vector:0.64.0-distroless-libc@sha256:f75f686abdee401e65ea3c09f8d7cb404ee26b06716ff205b83c2835ceba1ad3"

vector_e2e_enabled() {
  [[ "${GITHUB_ACTIONS:-}" == "true" || "${VECTOR_E2E:-}" == "1" ]]
}

vector_e2e_cli() {
  command -v docker || command -v podman || true
}
