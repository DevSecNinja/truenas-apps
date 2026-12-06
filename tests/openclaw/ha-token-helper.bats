#!/usr/bin/env bats
# Exercises scripts/lib/openclaw-ha-token.py against an in-memory fake of the
# Home Assistant auth API (tests/openclaw/helpers/fake_ha). The fake enforces
# Home Assistant's rule of one long-lived token per client name.

setup() {
  command -v python3 >/dev/null || skip "python3 is not installed"
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
    bash "${REPO_ROOT}/tests/setup_libs.sh"
  fi
  load "${REPO_ROOT}/tests/libs/bats-support/load"
  load "${REPO_ROOT}/tests/libs/bats-assert/load"

  HELPER="${REPO_ROOT}/scripts/lib/openclaw-ha-token.py"
  WORK="$(mktemp -d "${BATS_TMPDIR}/ha-helper.XXXXXX")"
  export FAKE_HA_STATE="${WORK}/state.json"
  export PYTHONPATH="${REPO_ROOT}/tests/openclaw/helpers/fake_ha"
  export PYTHONDONTWRITEBYTECODE=1
}

teardown() {
  [ -z "${WORK:-}" ] || rm -rf "${WORK}"
}

run_helper() {
  local mode="$1" mfa="${2:-}" keep="${3:-}"
  printf '%s\nadmin\nadmin-password\n%s\nopenclaw-password\n%s\n' "${mode}" "${mfa}" "${keep}" |
    python3 "${HELPER}" openclaw openclaw-ha-readonly
}

token_names() {
  python3 -c 'import json,sys; print(" ".join(sorted(t["client_name"] for t in json.load(open(sys.argv[1]))["tokens"])))' "${FAKE_HA_STATE}"
}

token_count() {
  python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["tokens"]))' "${FAKE_HA_STATE}"
}

@test "provision creates the user and a uniquely named token" {
  run run_helper provision
  assert_success
  assert_output --partial "TOKEN=header."
  assert_output --partial "TOKEN_ID=token-1"
  run token_names
  assert_output --regexp '^openclaw-ha-readonly-[0-9]+-[0-9a-f]{6}$'
}

@test "rotation succeeds although a token already exists, then revokes the old one" {
  run run_helper provision
  assert_success
  run run_helper provision
  assert_success
  assert_output --partial "TOKEN_ID=token-2"
  [ "$(token_count)" = "2" ]

  run run_helper revoke "" token-2
  assert_success
  assert_output "REVOKED=1"
  [ "$(token_count)" = "1" ]
}

@test "recovery after a failed SOPS write leaves no duplicate once revoked" {
  # First run: token issued but never stored (the write failed, no revoke ran).
  run run_helper provision
  assert_success
  # Re-run: a new token is issued and the orphan is cleaned up.
  run run_helper provision
  assert_success
  run run_helper revoke "" token-2
  assert_success
  [ "$(token_count)" = "1" ]
}

@test "revoke also removes a legacy unsuffixed token but never unrelated tokens" {
  run run_helper provision
  assert_success
  python3 - "${FAKE_HA_STATE}" <<'PY'
import json, sys
path = sys.argv[1]
state = json.load(open(path))
for index, name in enumerate(["openclaw-ha-readonly", "someone-elses-token"], start=10):
    state["tokens"].append({"id": f"token-{index}", "type": "long_lived_access_token", "client_name": name})
json.dump(state, open(path, "w"))
PY
  run run_helper revoke "" token-1
  assert_success
  assert_output "REVOKED=1"
  run token_names
  assert_output --partial "someone-elses-token"
  refute_output --partial "openclaw-ha-readonly "
}

@test "an owner with several MFA methods selects TOTP and uses the code" {
  export FAKE_HA_MFA=1
  run run_helper provision 123456
  assert_success
  assert_output --partial "TOKEN_ID=token-1"
}

@test "revoke-stored keeps only the stored token" {
  run run_helper provision
  assert_success
  run run_helper provision
  assert_success
  stored_jwt="$(printf '%s\n' "${output}" | sed -n 's/^TOKEN=//p')"
  [ "$(token_count)" = "2" ]

  run run_helper revoke-stored "" "${stored_jwt}"
  assert_success
  assert_output "REVOKED=1"
  [ "$(token_count)" = "1" ]
}

@test "revoke-stored refuses to revoke when the stored token is unknown" {
  run run_helper provision
  assert_success
  old_jwt="$(printf '%s\n' "${output}" | sed -n 's/^TOKEN=//p')"
  run run_helper provision
  assert_success
  run run_helper revoke "" token-2
  assert_success
  [ "$(token_count)" = "1" ]

  run run_helper revoke-stored "" "${old_jwt}"
  assert_failure
  assert_output --partial "ERROR:stored_token_not_found"
  [ "$(token_count)" = "1" ]
}

@test "an MFA owner without a code fails with a fixed error code" {
  export FAKE_HA_MFA=1
  run run_helper provision ""
  assert_failure
  assert_output --partial "ERROR:login_mfa_code_required"
  refute_output --partial "admin-password"
}

@test "wrong admin credentials fail without echoing them" {
  run bash -c "printf 'provision\nadmin\nwrong\n\nopenclaw-password\n\n' | python3 '${HELPER}' openclaw openclaw-ha-readonly"
  assert_failure
  assert_output --partial "ERROR:login_invalid_credentials"
  refute_output --partial "wrong"
}
