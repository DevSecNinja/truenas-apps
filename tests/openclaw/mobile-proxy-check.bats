#!/usr/bin/env bats
# Tests for services/openclaw/mobile-proxy-check.sh, which openclaw-init runs to
# fail closed when the mobile proxy header settings are missing or malformed.

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
    bash "${REPO_ROOT}/tests/setup_libs.sh"
  fi
  load "${REPO_ROOT}/tests/libs/bats-support/load"
  load "${REPO_ROOT}/tests/libs/bats-assert/load"

  SCRIPT="${REPO_ROOT}/services/openclaw/mobile-proxy-check.sh"
  VALID_TOKEN="test-only-0123456789abcdefABCDEF_~+/="
  unset OPENCLAW_MOBILE_PROXY_HEADER OPENCLAW_MOBILE_PROXY_TOKEN
}

check() {
  run sh "${SCRIPT}"
}

@test "accepts a valid token with the default header" {
  export OPENCLAW_MOBILE_PROXY_TOKEN="${VALID_TOKEN}"
  check
  assert_success
  assert_output "OpenClaw mobile proxy header settings are valid"
}

@test "accepts a custom header name" {
  export OPENCLAW_MOBILE_PROXY_TOKEN="${VALID_TOKEN}"
  export OPENCLAW_MOBILE_PROXY_HEADER="X-My-Mobile-Key"
  check
  assert_success
}

@test "rejects a missing token" {
  check
  assert_failure
  assert_output --partial "OPENCLAW_MOBILE_PROXY_TOKEN is empty or an unresolved sentinel"
}

@test "rejects sentinel tokens" {
  for sentinel in CHANGE_ME GENERATE; do
    export OPENCLAW_MOBILE_PROXY_TOKEN="${sentinel}"
    check
    assert_failure
    assert_output --partial "unresolved sentinel"
  done
}

@test "rejects a short token without printing it" {
  export OPENCLAW_MOBILE_PROXY_TOKEN="short-secret-value"
  check
  assert_failure
  assert_output --partial "at least 32 characters"
  refute_output --partial "short-secret-value"
}

@test "rejects token characters that would break the Traefik rule" {
  for bad in '`' '$' ' ' ',' ')'; do
    export OPENCLAW_MOBILE_PROXY_TOKEN="${VALID_TOKEN}${bad}"
    check
    assert_failure
    assert_output --partial "may contain only"
    refute_output --partial "${VALID_TOKEN}"
  done
}

@test "rejects malformed header names" {
  export OPENCLAW_MOBILE_PROXY_TOKEN="${VALID_TOKEN}"
  for bad in 'X Token' 'X-Token`' 'X_Token' '-X-Token' 'X-Token:'; do
    export OPENCLAW_MOBILE_PROXY_HEADER="${bad}"
    check
    assert_failure
    assert_output --partial "only letters, digits and hyphens"
  done
}

@test "rejects reserved header names case-insensitively" {
  export OPENCLAW_MOBILE_PROXY_TOKEN="${VALID_TOKEN}"
  for reserved in Authorization cookie Host Upgrade Sec-WebSocket-Key X-Forwarded-User X-Real-IP User-Agent content-type; do
    export OPENCLAW_MOBILE_PROXY_HEADER="${reserved}"
    check
    assert_failure
    assert_output --partial "reserved header name"
  done
}
