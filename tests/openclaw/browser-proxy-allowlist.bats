#!/usr/bin/env bats
# Unit tests for services/openclaw/config/browser-proxy/entrypoint.pl with a
# stub Squid binary. Every domain here is synthetic (*.example / *.test): the
# real allowlist is a SOPS secret and must never appear in the repository.
# Squid's ACL behaviour is covered by tests/dccd/e2e/browser_proxy_real.bats.

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
    bash "${REPO_ROOT}/tests/setup_libs.sh"
  fi
  load "${REPO_ROOT}/tests/libs/bats-support/load"
  load "${REPO_ROOT}/tests/libs/bats-assert/load"

  command -v perl >/dev/null || skip "perl is required"
  ENTRYPOINT="${REPO_ROOT}/services/openclaw/config/browser-proxy/entrypoint.pl"
  WORK="$(mktemp -d "${BATS_TMPDIR}/browser-proxy.XXXXXX")"
  export ALLOWLIST_FILE="${WORK}/allowed-domains.txt"
  export SQUID_BIN="${WORK}/squid-stub"
  cat >"${SQUID_BIN}" <<'STUB'
#!/bin/sh
printf 'stub-squid args=%s allowlist-env=[%s]\n' "$*" "${OPENCLAW_BROWSER_ALLOWED_DOMAINS:-}"
printf 'stub-squid-stderr-must-be-discarded\n' >&2
STUB
  chmod +x "${SQUID_BIN}"
}

teardown() {
  rm -rf "${WORK}"
}

run_entrypoint() {
  OPENCLAW_BROWSER_ALLOWED_DOMAINS="$1" run perl "${ENTRYPOINT}" -N -f /etc/squid/squid.conf
}

@test "browser-proxy: unset allowlist fails closed before Squid starts" {
  unset OPENCLAW_BROWSER_ALLOWED_DOMAINS
  run perl "${ENTRYPOINT}" -N
  assert_failure
  assert_output --partial "refusing to start"
  refute_output --partial "stub-squid"
  [ ! -s "${ALLOWLIST_FILE}" ]
}

@test "browser-proxy: empty and separator-only allowlists fail closed" {
  local value
  for value in "" "   " "," " , ,, "; do
    run_entrypoint "${value}"
    assert_failure
    assert_output --partial "refusing to start"
    refute_output --partial "stub-squid"
  done
}

@test "browser-proxy: malformed entries fail closed and are never echoed" {
  local value
  for value in "secret-one.example,bad_name.example" "has space.example" "1.2.3.4" \
    "[::1]" "localhost" "*.test" "*.*.example" "a..example" "-a.example" \
    "http://secret-two.example" "secret-three.example/path" "user@secret-four.example" \
    "secret-five.example:443" "secret-six.example,"$'\xc3\xa9'".example"; do
    run_entrypoint "${value}"
    assert_failure
    assert_output --partial "malformed"
    refute_output --partial "secret-"
    refute_output --partial "stub-squid"
    [ ! -s "${ALLOWLIST_FILE}" ]
  done
}

@test "browser-proxy: reports only the position of a malformed entry" {
  run_entrypoint "ok.example,bad_name.example"
  assert_failure
  assert_output --partial "entry 2"
  refute_output --partial "bad_name"
}

@test "browser-proxy: renders a normalized, deduplicated ACL file" {
  run_entrypoint " Host.Example , *.Wild.test,host.example,.dot.example "
  assert_success
  run cat "${ALLOWLIST_FILE}"
  assert_output $'.dot.example\n.wild.test\nhost.example'
}

@test "browser-proxy: wildcard entries absorb covered names" {
  run_entrypoint "a.wild.test,*.wild.test,wild.test,x.y.wild.test,other.example"
  assert_success
  run cat "${ALLOWLIST_FILE}"
  assert_output $'.wild.test\nother.example'
}

@test "browser-proxy: starts Squid with the given arguments, no secret in its environment, stderr discarded" {
  run_entrypoint "secret-seven.example"
  assert_success
  assert_output --partial "stub-squid args=-N -f /etc/squid/squid.conf allowlist-env=[]"
  refute_output --partial "secret-seven"
  refute_output --partial "must-be-discarded"
}

@test "browser-proxy: allowlist file is private to its owner" {
  run_entrypoint "mode.example"
  assert_success
  run stat -c %a "${ALLOWLIST_FILE}"
  assert_output "600"
}
