#!/usr/bin/env bats
# Tests for scripts/openclaw-ha-token.sh with a stubbed `docker` (the Home
# Assistant helper) and a stubbed `sops`. Neither the real `op` CLI nor a real
# Home Assistant is ever used. The helper's HA API logic is not exercised here;
# it needs a live Home Assistant (see services/openclaw/README.md).

FAKE_TOKEN="fake-ha-token-for-tests-only-0123456789"
ADMIN_PASSWORD_VALUE="correct-horse-battery-staple"

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
    bash "${REPO_ROOT}/tests/setup_libs.sh"
  fi
  load "${REPO_ROOT}/tests/libs/bats-support/load"
  load "${REPO_ROOT}/tests/libs/bats-assert/load"

  SCRIPT="${REPO_ROOT}/scripts/openclaw-ha-token.sh"
  WORK="$(mktemp -d "${BATS_TMPDIR}/ha-token.XXXXXX")"
  MOCK_LOG="${WORK}/log"
  mkdir -p "${MOCK_LOG}" "${WORK}/bin"
  export MOCK_LOG FAKE_TOKEN

  unset SOPS_AGE_KEY SOPS_AGE_KEY_CMD
  export PATH="${WORK}/bin:${PATH}"
  export SOPS_BIN="${WORK}/bin/sops"
  export SOPS_AGE_KEY_FILE="${WORK}/age.key"
  export OPENCLAW_SECRET_FILE="${WORK}/secret.sops.env"
  export OPENCLAW_HA_TOKEN_TTY="${WORK}/tty"
  export OPENCLAW_HA_TOKEN_BASE_DIR="${WORK}"
  : >"${SOPS_AGE_KEY_FILE}"

  cat >"${OPENCLAW_SECRET_FILE}" <<'EOF'
OTHER_SECRET=ENC[AES256_GCM,data:abc,tag:def,type:str]
sops_version=3.13.3
sops_mac=ENC[AES256_GCM,data:mac,tag:tag,type:str]
EOF
  printf 'admin\n%s\n\n' "${ADMIN_PASSWORD_VALUE}" >"${OPENCLAW_HA_TOKEN_TTY}"

  cat >"${WORK}/bin/docker" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${MOCK_LOG}/docker.calls"
case "$1" in
    info) exit 0 ;;
    inspect) echo "${MOCK_HA_RUNNING:-true}"; exit 0 ;;
    exec) ;;
    *) exit 1 ;;
esac
shift
interactive=0
if [ "$1" = -i ]; then
    interactive=1
    shift
fi
if [ "${interactive}" -eq 0 ]; then
    exit "${MOCK_AIOHTTP_RC:-0}"
fi
mapfile -t lines
mode="${lines[0]}"
printf '%s\n' "${lines[@]}" >"${MOCK_LOG}/helper.stdin.${mode}"
printf 'helper:%s\n' "${mode}" >>"${MOCK_LOG}/events"
if [ "${mode}" = provision ]; then
    [ -z "${MOCK_PROVISION_RC:-}" ] || { echo "ERROR:login_invalid_credentials" >&2; exit 1; }
    echo "TOKEN=${FAKE_TOKEN}"
    echo "TOKEN_ID=abc123"
else
    [ -z "${MOCK_REVOKE_RC:-}" ] || { echo "ERROR:command_failed" >&2; exit 1; }
    echo "REVOKED=2"
fi
MOCK

  cat >"${WORK}/bin/sops" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${MOCK_LOG}/sops.calls"
operation=""
variable=""
file=""
skip=0
for argument do
    if [ "${skip}" -eq 1 ]; then
        skip=0
        continue
    fi
    case "${argument}" in
        decrypt|set) operation="${argument}" ;;
        --input-type|--output-type) skip=1 ;;
        --extract) skip=1 ;;
        --value-stdin) ;;
        \[\"*\"\]) variable="${argument#\[\"}"; variable="${variable%\"\]}" ;;
        *) file="${argument}" ;;
    esac
done
for argument do
    case "${argument}" in
        \[\"*\"\]) variable="${argument#\[\"}"; variable="${variable%\"\]}" ;;
    esac
done
case "${operation}" in
    decrypt)
        [ -z "${MOCK_DECRYPT_RC:-}" ] || exit "${MOCK_DECRYPT_RC}"
        if [ -n "${variable}" ]; then
            value="$(sed -n "s/^${variable}=ENC\[AES256_GCM,\(.*\)\]$/\1/p" "${file}")"
            [ -n "${value}" ] || exit 1
            printf '%s\n' "${value}"
        fi
        ;;
    set)
        printf 'sops:set\n' >>"${MOCK_LOG}/events"
        [ -z "${MOCK_SET_RC:-}" ] || exit "${MOCK_SET_RC}"
        IFS= read -r value
        value="${value#\"}"
        value="${value%\"}"
        grep -v "^${variable}=" "${file}" >"${file}.next" || true
        printf '%s=ENC[AES256_GCM,%s]\n' "${variable}" "${value}" >>"${file}.next"
        mv -f "${file}.next" "${file}"
        ;;
    *) exit 1 ;;
esac
MOCK
  chmod +x "${WORK}/bin/docker" "${WORK}/bin/sops"
}

teardown() {
  rm -rf "${WORK}"
}

stored_value() {
  sed -n 's/^HOME_ASSISTANT_TOKEN=ENC\[AES256_GCM,\(.*\)\]$/\1/p' "${1:-${OPENCLAW_SECRET_FILE}}"
}

@test "--help prints usage" {
  run bash "${SCRIPT}" --help
  assert_success
  assert_output --partial "Usage: bash scripts/openclaw-ha-token.sh"
}

@test "success stores the token, then revokes old tokens in that order" {
  run bash "${SCRIPT}"
  assert_success
  [ "$(stored_value)" = "${FAKE_TOKEN}" ]
  run cat "${MOCK_LOG}/events"
  assert_output $'helper:provision\nsops:set\nhelper:revoke'
}

@test "the token and passwords never reach output or any argv" {
  run bash "${SCRIPT}"
  assert_success
  refute_output --partial "${FAKE_TOKEN}"
  refute_output --partial "${ADMIN_PASSWORD_VALUE}"
  run grep -rF -e "${FAKE_TOKEN}" -e "${ADMIN_PASSWORD_VALUE}" "${MOCK_LOG}/docker.calls" "${MOCK_LOG}/sops.calls"
  assert_failure
}

@test "credentials travel over stdin and the keep id reaches the revoke phase" {
  run bash "${SCRIPT}"
  assert_success
  run sed -n '1,3p' "${MOCK_LOG}/helper.stdin.provision"
  assert_output $'provision\nadmin\n'"${ADMIN_PASSWORD_VALUE}"
  random_password="$(sed -n '5p' "${MOCK_LOG}/helper.stdin.provision")"
  [[ "${random_password}" =~ ^[0-9a-f]{64}$ ]]
  [ "$(sed -n '5p' "${MOCK_LOG}/helper.stdin.revoke")" = "${random_password}" ]
  [ "$(sed -n '6p' "${MOCK_LOG}/helper.stdin.revoke")" = "abc123" ]
}

@test "the pre-existing secrets in the file are preserved" {
  run bash "${SCRIPT}"
  assert_success
  run grep -c '^OTHER_SECRET=ENC' "${OPENCLAW_SECRET_FILE}"
  assert_output "1"
}

@test "--output leaves the target untouched and writes the new file" {
  before="$(cat "${OPENCLAW_SECRET_FILE}")"
  run bash "${SCRIPT}" --output "${WORK}/out.env"
  assert_success
  [ "$(cat "${OPENCLAW_SECRET_FILE}")" = "${before}" ]
  [ "$(stored_value "${WORK}/out.env")" = "${FAKE_TOKEN}" ]
  assert_output --partial "repository secret is unchanged"
  assert_output --partial "Import "
  refute_output --partial "Next: run 'dccd-app openclaw'"
  run cat "${MOCK_LOG}/events"
  assert_output $'helper:provision\nsops:set'
}

@test "--revoke-old revokes everything except the stored token" {
  stored="$(printf 'HOME_ASSISTANT_TOKEN=ENC[AES256_GCM,%s]\n' "${FAKE_TOKEN}")"
  printf '%s\n' "${stored}" >>"${OPENCLAW_SECRET_FILE}"
  run bash "${SCRIPT}" --revoke-old
  assert_success
  run cat "${MOCK_LOG}/events"
  assert_output "helper:revoke-stored"
  [ "$(sed -n '6p' "${MOCK_LOG}/helper.stdin.revoke-stored")" = "${FAKE_TOKEN}" ]
}

@test "--revoke-old fails without a stored token and revokes nothing" {
  run bash "${SCRIPT}" --revoke-old
  assert_failure
  [ ! -e "${MOCK_LOG}/events" ]
}

@test "--revoke-old cannot be combined with --output" {
  run bash "${SCRIPT}" --revoke-old --output "${WORK}/out.env"
  assert_failure
  assert_output --partial "cannot be combined"
}

@test "an overlapping run is refused while the deployment lock is held" {
  if ! command -v flock >/dev/null 2>&1; then
    skip "flock is not available"
  fi
  exec 8>>"${WORK}/.dccd.lock"
  flock --exclusive --nonblock 8
  run bash "${SCRIPT}"
  assert_failure
  assert_output --partial "Cannot take the deployment lock"
  [ ! -e "${MOCK_LOG}/events" ]
  [ ! -e "${MOCK_LOG}/docker.calls" ]
  exec 8>&-
}

@test "a paused recovery blocks the run before Home Assistant is touched" {
  if ! command -v flock >/dev/null 2>&1; then
    skip "flock is not available"
  fi
  printf 'openclaw\nsnapshot\n' >"${WORK}/.dccd-maintenance"
  run bash "${SCRIPT}"
  assert_failure
  assert_output --partial "Deployments are paused"
  [ ! -e "${MOCK_LOG}/events" ]
  [ ! -e "${MOCK_LOG}/docker.calls" ]
}

@test "stops before touching Home Assistant when the age key is missing" {
  export SOPS_AGE_KEY_FILE="${WORK}/missing.key"
  run bash "${SCRIPT}"
  assert_failure
  assert_output --partial "Age key not readable"
  assert_output --partial "Manual fallback"
  [ ! -e "${MOCK_LOG}/docker.calls" ]
}

@test "stops when the target cannot be decrypted" {
  export MOCK_DECRYPT_RC=1
  run bash "${SCRIPT}"
  assert_failure
  assert_output --partial "cannot decrypt"
  [ ! -e "${MOCK_LOG}/docker.calls" ]
}

@test "stops when the target is not a SOPS-encrypted file" {
  printf 'HOME_ASSISTANT_TOKEN=plain\n' >"${OPENCLAW_SECRET_FILE}"
  run bash "${SCRIPT}"
  assert_failure
  assert_output --partial "not a SOPS-encrypted dotenv file"
  [ ! -e "${MOCK_LOG}/events" ]
}

@test "stops when the Home Assistant container is not running" {
  export MOCK_HA_RUNNING=false
  run bash "${SCRIPT}"
  assert_failure
  assert_output --partial "is not running"
  [ ! -e "${MOCK_LOG}/events" ]
}

@test "requires an interactive terminal for the credentials" {
  export OPENCLAW_HA_TOKEN_TTY="${WORK}/no-such-tty"
  run bash "${SCRIPT}"
  assert_failure
  assert_output --partial "interactive terminal is required"
  [ ! -e "${MOCK_LOG}/events" ]
}

@test "rejects an empty password" {
  printf 'admin\n\n\n' >"${OPENCLAW_HA_TOKEN_TTY}"
  run bash "${SCRIPT}"
  assert_failure
  assert_output --partial "Username and password are required"
  [ ! -e "${MOCK_LOG}/events" ]
}

@test "a provisioning failure leaves SOPS untouched" {
  before="$(cat "${OPENCLAW_SECRET_FILE}")"
  export MOCK_PROVISION_RC=1
  run bash "${SCRIPT}"
  assert_failure
  assert_output --partial "nothing was changed in SOPS"
  [ "$(cat "${OPENCLAW_SECRET_FILE}")" = "${before}" ]
  run cat "${MOCK_LOG}/events"
  assert_output "helper:provision"
}

@test "a SOPS write failure does not revoke anything and keeps the file" {
  before="$(cat "${OPENCLAW_SECRET_FILE}")"
  export MOCK_SET_RC=1
  run bash "${SCRIPT}"
  assert_failure
  assert_output --partial "is unchanged"
  [ "$(cat "${OPENCLAW_SECRET_FILE}")" = "${before}" ]
  run grep -c 'helper:revoke' "${MOCK_LOG}/events"
  assert_output "0"
  run ls "${WORK}"
  refute_output --partial "ha-token."
}

@test "a revoke failure keeps the stored token and exits non-zero" {
  export MOCK_REVOKE_RC=1
  run bash "${SCRIPT}"
  assert_failure 3
  assert_output --partial "revoking the previous tokens failed"
  [ "$(stored_value)" = "${FAKE_TOKEN}" ]
}

@test "the helper is valid Python" {
  command -v python3 >/dev/null || skip "python3 is not installed"
  run python3 -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "${REPO_ROOT}/scripts/lib/openclaw-ha-token.py"
  assert_success
}
