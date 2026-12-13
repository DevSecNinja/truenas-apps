#!/usr/bin/env bats
# Tests for the svlazext host-status allowlist resolver (dynamic home IP).

setup() {
  ROOT="${BATS_TEST_DIRNAME}/../.."
  SCRIPT="${ROOT}/scripts/host-status-allowlist.sh"
  WORK="$(mktemp -d)"
  mkdir -p "${WORK}/bin"
  export PATH="${WORK}/bin:${PATH}"
  export ALLOWLIST_FILE="${WORK}/rules/host-status-allow.yml"
  export STATE_DIR="${WORK}/state"
  export ENV_FILE="${WORK}/env"
  export STATUS_ALLOWED_HOSTNAME="home.secret-host.invalid"
  export NOW_EPOCH=1000000
  export ANSWER_A="" ANSWER_AAAA="" CURL_FAIL="" AAAA_FAIL=""

  # Fake curl: answers per record type from ANSWER_A / ANSWER_AAAA.
  cat >"${WORK}/bin/curl" <<'EOF'
#!/bin/sh
[ -n "${CURL_FAIL}" ] && exit 22
case "$*" in
*type=AAAA*) [ -n "${AAAA_FAIL}" ] && exit 22; ip="${ANSWER_AAAA}" ;;
*) ip="${ANSWER_A}" ;;
esac
if [ -n "${ip}" ]; then
  printf '{"Status":0,"Answer":[{"name":"x","type":1,"data":"%s"}]}' "${ip}"
else
  printf '{"Status":0}'
fi
exit 0
EOF
  chmod +x "${WORK}/bin/curl"
}

teardown() {
  rm -rf "${WORK}"
}

@test "allowlist: writes the resolved public IP and logs without secrets" {
  export ANSWER_A="93.184.216.34" ANSWER_AAAA="2606:2800:220:1::1"
  run bash "${SCRIPT}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "host-status-allowlist: allowlist updated" ]
  grep -q '"93.184.216.34/32"' "${ALLOWLIST_FILE}"
  grep -q '"2606:2800:220:1::1/128"' "${ALLOWLIST_FILE}"
  ! grep -q 'secret-host' "${ALLOWLIST_FILE}"
  [ -z "$(ls "${WORK}/rules" | grep -v '^host-status-allow.yml$')" ]
}

@test "allowlist: unchanged answer does not rewrite the file" {
  export ANSWER_A="93.184.216.34"
  bash "${SCRIPT}"
  touch -d '2001-01-01' "${ALLOWLIST_FILE}"
  before="$(stat -c %Y "${ALLOWLIST_FILE}")"
  run bash "${SCRIPT}"
  [ "${status}" -eq 0 ]
  [ -z "${output}" ]
  [ "$(stat -c %Y "${ALLOWLIST_FILE}")" -eq "${before}" ]
}

@test "allowlist: changed answer is rewritten" {
  export ANSWER_A="93.184.216.34"
  bash "${SCRIPT}"
  export ANSWER_A="198.51.101.7"
  run bash "${SCRIPT}"
  [ "${output}" = "host-status-allowlist: allowlist updated" ]
  grep -q '"198.51.101.7/32"' "${ALLOWLIST_FILE}"
  ! grep -q '93.184.216.34' "${ALLOWLIST_FILE}"
}

@test "allowlist: failure within grace keeps the last known good value" {
  export ANSWER_A="93.184.216.34"
  bash "${SCRIPT}"
  export CURL_FAIL=1 NOW_EPOCH=$((1000000 + 3600))
  run bash "${SCRIPT}"
  [ "${status}" -eq 0 ]
  grep -q '"93.184.216.34/32"' "${ALLOWLIST_FILE}"
}

@test "allowlist: failure past grace fails closed with the sentinel" {
  export ANSWER_A="93.184.216.34"
  bash "${SCRIPT}"
  export CURL_FAIL=1 NOW_EPOCH=$((1000000 + 86401))
  run bash "${SCRIPT}"
  [ "${status}" -eq 0 ]
  grep -q '"192.0.2.1/32"' "${ALLOWLIST_FILE}"
  ! grep -q '93.184.216.34' "${ALLOWLIST_FILE}"
}

@test "allowlist: first run with a failing lookup fails closed" {
  export CURL_FAIL=1
  run bash "${SCRIPT}"
  [ "${status}" -eq 0 ]
  grep -q '"192.0.2.1/32"' "${ALLOWLIST_FILE}"
}

@test "allowlist: private, loopback and link-local answers are rejected" {
  for ip in 10.0.0.5 192.168.1.10 172.16.0.1 127.0.0.1 169.254.1.1 100.64.0.1 0.0.0.0 999.1.1.1; do
    rm -rf "${STATE_DIR}" "${WORK}/rules"
    export ANSWER_A="${ip}" ANSWER_AAAA=""
    run bash "${SCRIPT}"
    grep -q '"192.0.2.1/32"' "${ALLOWLIST_FILE}"
    ! grep -q "${ip}/32" "${ALLOWLIST_FILE}"
  done
  for ip in ::1 fe80::1 fd00::1; do
    rm -rf "${STATE_DIR}" "${WORK}/rules"
    export ANSWER_A="" ANSWER_AAAA="${ip}"
    run bash "${SCRIPT}"
    grep -q '"192.0.2.1/32"' "${ALLOWLIST_FILE}"
    ! grep -q "${ip}/128" "${ALLOWLIST_FILE}"
  done
}

@test "allowlist: a private answer does not replace a good value within grace" {
  export ANSWER_A="93.184.216.34"
  bash "${SCRIPT}"
  export ANSWER_A="10.1.2.3" NOW_EPOCH=$((1000000 + 60))
  run bash "${SCRIPT}"
  grep -q '"93.184.216.34/32"' "${ALLOWLIST_FILE}"
}

@test "allowlist: hostname is read from the env file" {
  unset STATUS_ALLOWED_HOSTNAME
  printf 'DOMAINNAME=x\nSTATUS_ALLOWED_HOSTNAME="home.secret-host.invalid"\n' >"${ENV_FILE}"
  export ANSWER_A="93.184.216.34"
  run bash "${SCRIPT}"
  [ "${status}" -eq 0 ]
  grep -q '"93.184.216.34/32"' "${ALLOWLIST_FILE}"
}

@test "allowlist: missing hostname is an error and writes nothing" {
  unset STATUS_ALLOWED_HOSTNAME
  run bash "${SCRIPT}"
  [ "${status}" -eq 1 ]
  [ ! -f "${ALLOWLIST_FILE}" ]
}

@test "allowlist: a failed AAAA lookup keeps the last known good dual-stack set" {
  export ANSWER_A="93.184.216.34" ANSWER_AAAA="2606:2800:220:1::1"
  run "${SCRIPT}"
  export AAAA_FAIL=1 NOW_EPOCH=$((1000000 + 60))
  run "${SCRIPT}"
  [ "${status}" -eq 0 ]
  grep -q "2606:2800:220:1::1/128" "${ALLOWLIST_FILE}"
  grep -q "93.184.216.34/32" "${ALLOWLIST_FILE}"
}
