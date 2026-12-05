#!/usr/bin/env bats
# Tests for the svlazext host-status producer script and read-only CGI.

setup() {
  ROOT="${BATS_TEST_DIRNAME}/../.."
  PRODUCER="${ROOT}/scripts/host-status-producer.sh"
  CGI="${ROOT}/services/host-status/config/www/cgi-bin/status"
  WORK="$(mktemp -d)"
  mkdir -p "${WORK}/bin" "${WORK}/stamps"
  export PATH="${WORK}/bin:${PATH}"
  export STATUS_FILE="${WORK}/out/status.json"
  export APT_STAMP_DIR="${WORK}/stamps"
  export REBOOT_REQUIRED_FILE="${WORK}/reboot-required"

  cat >"${WORK}/bin/docker" <<'EOF'
#!/bin/sh
if [ "$1" = "ps" ]; then
    printf 'a\nb\nc\n'
    exit 0
fi
case "$4" in
a) echo '/web|running|healthy|0' ;;
b) echo '/web-init|exited|none|0' ;;
c) echo "/${DOCKER_C:-db|running|healthy|0}" ;;
esac
EOF
  cat >"${WORK}/bin/apt-get" <<'EOF'
#!/bin/sh
echo 'Inst libfoo [1] (2 Debian-Security:12/stable-security [arm64])'
echo 'Inst bar [1] (2 Debian:12/stable [arm64])'
EOF
  chmod +x "${WORK}/bin/docker" "${WORK}/bin/apt-get"
}

teardown() {
  rm -rf "${WORK}"
}

@test "producer: writes ok snapshot and ignores exited init containers" {
  run bash "${PRODUCER}"
  [ "${status}" -eq 0 ]
  run cat "${STATUS_FILE}"
  [[ "${output}" == '{"health":"ok"'* ]]
  [[ "${output}" == *'"containers_total":3'* ]]
  [[ "${output}" == *'"containers_unhealthy":0'* ]]
  [[ "${output}" == *'"problem_containers":[]'* ]]
  [[ "${output}" == *'"pending_upgrades":2'* ]]
  [[ "${output}" == *'"pending_security_upgrades":1'* ]]
  [[ "${output}" == *'"reboot_required":false'* ]]
}

@test "producer: unhealthy container degrades health and reboot flag is reported" {
  export DOCKER_C='db|running|unhealthy|0'
  touch "${REBOOT_REQUIRED_FILE}"
  run bash "${PRODUCER}"
  [ "${status}" -eq 0 ]
  run cat "${STATUS_FILE}"
  [[ "${output}" == '{"health":"degraded"'* ]]
  [[ "${output}" == *'"containers_unhealthy":1'* ]]
  [[ "${output}" == *'"name":"db"'* ]]
  [[ "${output}" == *'"reboot_required":true'* ]]
}

@test "cgi: fresh snapshot reports ok with age and timestamp" {
  bash "${PRODUCER}"
  REQUEST_METHOD=GET run sh "${CGI}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *'"status":"ok"'* ]]
  [[ "${output}" == *'"age_seconds":'* ]]
  [[ "${output}" == *'"timestamp":'* ]]
}

@test "cgi: stale snapshot reports stale" {
  bash "${PRODUCER}"
  touch -d '10 minutes ago' "${STATUS_FILE}"
  REQUEST_METHOD=GET run sh "${CGI}"
  [[ "${output}" == *'"status":"stale"'* ]]
}

@test "cgi: missing snapshot reports unknown" {
  REQUEST_METHOD=GET run sh "${CGI}"
  [[ "${output}" == *'"status":"unknown"'* ]]
}

@test "cgi: non-GET methods are rejected with 405" {
  bash "${PRODUCER}"
  REQUEST_METHOD=POST run sh "${CGI}"
  [[ "${output}" == *'405 Method Not Allowed'* ]]
}
