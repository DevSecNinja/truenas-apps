#!/usr/bin/env bats
# Mocked coverage for the host-init.sh Avahi coexistence block and the
# transient systemd path unit that re-applies it after TrueNAS rewrites the
# config (the file does not exist yet when Post Init runs).

TEST_PROJECT_ROOT="$(cd "$(dirname "${BATS_TEST_FILENAME}")/../.." && pwd)"

load "${TEST_PROJECT_ROOT}/tests/libs/bats-support/load"
load "${TEST_PROJECT_ROOT}/tests/libs/bats-assert/load"
load "${TEST_PROJECT_ROOT}/tests/libs/bats-file/load"

setup() {
  TEST_TMPDIR="$(mktemp -d "${BATS_TMPDIR}/host-init-test.XXXXXX")"
  MOCK_LOG="${TEST_TMPDIR}/calls.log"
  MOCK_STATE="${TEST_TMPDIR}/state"
  mkdir -p "${MOCK_STATE}" "${TEST_TMPDIR}/etc/avahi"
  : >"${MOCK_LOG}"
  export LOG_COLOR=never LOG_JOURNAL=never

  # shellcheck source=../../scripts/host-init.sh disable=SC1091
  source "${TEST_PROJECT_ROOT}/scripts/host-init.sh"
  set +euo pipefail

  AVAHI_CONF="${TEST_TMPDIR}/etc/avahi/avahi-daemon.conf"
  AVAHI_LOCK="${TEST_TMPDIR}/host-init-avahi.lock"
  AVAHI_SETTLE_SECONDS=0
}

teardown() {
  rm -rf "${TEST_TMPDIR}"
}

# Shell functions shadow the real systemd tools, including inside subshells.
systemctl() {
  printf 'systemctl %s\n' "$*" >>"${MOCK_LOG}"
  case "$1" in
  is-active) [[ -f "${MOCK_STATE}/active-${*: -1}" ]] ;;
  restart)
    if [[ -f "${MOCK_STATE}/restart-fails-once" ]]; then
      rm -f "${MOCK_STATE}/restart-fails-once"
      return 1
    fi
    touch "${MOCK_STATE}/active-$2"
    ;;
  *) return 0 ;;
  esac
}

systemd-run() {
  printf 'systemd-run %s\n' "$*" >>"${MOCK_LOG}"
  local arg unit="" kind=""
  for arg in "$@"; do
    case "${arg}" in
    --unit=*) unit="${arg#--unit=}" ;;
    --path-property=*) kind="path" ;;
    --on-active=*) kind="timer" ;;
    *) ;;
    esac
  done
  touch "${MOCK_STATE}/active-${unit}.${kind}"
}

# What TrueNAS middleware renders: no disallow-other-stacks key and a Docker
# bridge deny-list next to the allow-list.
write_truenas_avahi_conf() {
  printf '%s\n' \
    '[server]' \
    'use-ipv4=yes' \
    'allow-interfaces=eno1' \
    'deny-interfaces=br-0123456789ab,br-ba9876543210' \
    '' \
    '[publish]' \
    'publish-hinfo=no' \
    >"${AVAHI_CONF}"
}

# The Post Init sequence from main(), without the NIC/sysctl/Incus blocks.
boot_avahi() {
  schedule_avahi_reapply
  apply_avahi_locked
}

count_calls() {
  grep -c -- "$1" "${MOCK_LOG}" || true
}

@test "boot with missing config arms the path watcher and does not touch avahi" {
  run boot_avahi

  assert_success
  assert_output --partial "Armed host-init-avahi.path"
  assert_output --partial "not found yet"
  assert_file_not_exists "${AVAHI_CONF}"
  run cat "${MOCK_LOG}"
  assert_line "systemd-run --quiet --unit=host-init-avahi --description=Re-apply host-init Avahi coexistence fix --path-property=PathChanged=${TEST_TMPDIR}/etc/avahi /bin/bash ${TEST_PROJECT_ROOT}/scripts/host-init.sh --avahi-reapply"
  assert_line "systemd-run --quiet --unit=host-init-avahi-reconcile --description=Re-apply host-init Avahi coexistence fix --on-active=5min --on-unit-active=5min /bin/bash ${TEST_PROJECT_ROOT}/scripts/host-init.sh --avahi-reapply"
  refute_line --partial "restart avahi-daemon"
}

@test "boot with config present applies the fix now and still arms the watcher" {
  write_truenas_avahi_conf

  run boot_avahi

  assert_success
  assert_output --partial "Armed host-init-avahi.path"
  assert_output --partial "Set Avahi disallow-other-stacks=no and restarted avahi-daemon"
  assert_output --partial "Removed redundant deny-interfaces line"
  assert_file_contains "${AVAHI_CONF}" '^disallow-other-stacks=no$'
  assert_file_contains "${AVAHI_CONF}" '^allow-interfaces=eno1$'
  run grep -c '^deny-interfaces=' "${AVAHI_CONF}"
  assert_output "0"
  assert_file_not_exists "${AVAHI_CONF}.host-init.bak"
  assert_equal "$(count_calls 'systemctl restart avahi-daemon')" "1"
}

@test "a second run changes nothing and does not re-arm the path or timer" {
  write_truenas_avahi_conf
  boot_avahi >/dev/null 2>&1
  local before
  before="$(cat "${AVAHI_CONF}")"

  run boot_avahi

  assert_success
  assert_output --partial "host-init-avahi.path already active"
  assert_output --partial "host-init-avahi-reconcile.timer already active"
  assert_output --partial "Avahi already configured"
  assert_equal "$(cat "${AVAHI_CONF}")" "${before}"
  assert_equal "$(count_calls 'systemd-run')" "2"
  assert_equal "$(count_calls 'systemctl restart avahi-daemon')" "1"
}

@test "--avahi-reapply fixes the config TrueNAS writes after Post Init" {
  boot_avahi >/dev/null 2>&1
  write_truenas_avahi_conf
  touch "${MOCK_STATE}/active-avahi-daemon"

  run main --avahi-reapply

  assert_success
  assert_output --partial "Set Avahi disallow-other-stacks=no and restarted avahi-daemon"
  assert_file_contains "${AVAHI_CONF}" '^disallow-other-stacks=no$'
  assert_equal "$(count_calls 'systemd-run')" "2"
}

@test "--avahi-reapply repairs a regenerated config and converges quietly" {
  printf '%s\n' '[server]' '#disallow-other-stacks=no' 'allow-interfaces=eno1' >"${AVAHI_CONF}"
  touch "${MOCK_STATE}/active-avahi-daemon"
  main --avahi-reapply >/dev/null 2>&1
  write_truenas_avahi_conf

  run main --avahi-reapply

  assert_success
  assert_file_contains "${AVAHI_CONF}" '^disallow-other-stacks=no$'
  run grep -c '^deny-interfaces=' "${AVAHI_CONF}"
  assert_output "0"

  # The reconcile timer's no-op runs log at debug level only.
  run main --avahi-reapply
  assert_success
  assert_output ""
  assert_equal "$(count_calls 'systemctl restart avahi-daemon')" "2"
}

@test "a failed avahi restart restores the original config" {
  write_truenas_avahi_conf
  local original
  original="$(cat "${AVAHI_CONF}")"
  touch "${MOCK_STATE}/restart-fails-once"

  run apply_avahi_locked

  assert_success
  assert_output --partial "avahi-daemon failed to restart; restoring"
  assert_output --partial "Restored avahi-daemon"
  assert_equal "$(cat "${AVAHI_CONF}")" "${original}"
  assert_file_not_exists "${AVAHI_CONF}.host-init.bak"
}

@test "an unknown option prints usage and fails" {
  run main --bogus

  assert_failure 2
  assert_output --partial "--avahi-reapply"
}
