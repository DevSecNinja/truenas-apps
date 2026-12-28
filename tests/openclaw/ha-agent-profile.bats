#!/usr/bin/env bats
# Tests for scripts/openclaw-ha-agent-profile.sh. The script only edits the
# managed blocks in the home-assistant workspace, so no Docker, OpenClaw or
# `op` CLI is used; a `docker` stub records any call so the tests can prove
# there is none. See services/openclaw/README.md.

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
    bash "${REPO_ROOT}/tests/setup_libs.sh"
  fi
  load "${REPO_ROOT}/tests/libs/bats-support/load"
  load "${REPO_ROOT}/tests/libs/bats-assert/load"

  SCRIPT="${REPO_ROOT}/scripts/openclaw-ha-agent-profile.sh"
  WORK="$(mktemp -d "${BATS_TMPDIR}/ha-profile.XXXXXX")"
  DATA="${WORK}/data"
  WS="${DATA}/workspace-ha"
  MOCK_LOG="${WORK}/log"
  mkdir -p "${WS}" "${MOCK_LOG}" "${WORK}/bin"
  printf '{ original: true }\n' >"${DATA}/openclaw.json"
  printf '# Existing operating instructions\n\nKeep this line.\n' >"${WS}/AGENTS.md"
  printf '# Existing identity\n- Name: Old\n' >"${WS}/IDENTITY.md"
  cp "${WS}/IDENTITY.md" "${WORK}/IDENTITY.original"

  export PATH="${WORK}/bin:${PATH}"
  export MOCK_LOG WS
  export OPENCLAW_PROFILE_SUDO=""
  export OPENCLAW_PROFILE_BASE_DIR="${WORK}"
  export OPENCLAW_PROFILE_DATA_DIR="${DATA}"
  OPENCLAW_PROFILE_UID="$(id -u)"
  OPENCLAW_PROFILE_GID="$(id -g)"
  export OPENCLAW_PROFILE_UID OPENCLAW_PROFILE_GID

  cat >"${WORK}/bin/docker" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${MOCK_LOG}/docker.calls"
exit 1
MOCK
  chmod +x "${WORK}/bin/docker"
  cat >"${WORK}/bin/chown" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${MOCK_LOG}/chown.calls"
MOCK
  chmod +x "${WORK}/bin/chown"
}

teardown() {
  rm -rf "${WORK}"
}

# A real-`install` wrapper that fails for SOUL.md, after AGENTS.md was written.
fail_soul_install() {
  cat >"${WORK}/bin/install" <<'MOCK'
#!/usr/bin/env bash
case "${*: -1}" in */SOUL.md) exit 1 ;; esac
exec /usr/bin/install "$@"
MOCK
  chmod +x "${WORK}/bin/install"
}

@test "apply installs the managed blocks, keeps existing content and leaves openclaw.json and Docker alone" {
  run bash "${SCRIPT}" apply
  assert_success
  run grep -c 'Keep this line.' "${WS}/AGENTS.md"
  assert_output "1"
  run grep -c 'truenas-apps:ha-profile:start' "${WS}/AGENTS.md"
  assert_output "1"
  run grep -c 'truenas-apps:ha-profile:start' "${WS}/SOUL.md"
  assert_output "1"
  run cmp "${WS}/IDENTITY.md" "${WORK}/IDENTITY.original"
  assert_success
  run cat "${DATA}/openclaw.json"
  assert_output "{ original: true }"
  [ ! -e "${MOCK_LOG}/docker.calls" ]
}

@test "the removed config options are refused" {
  run bash "${SCRIPT}" --avatar "${WORK}/logo.png" apply
  [ "${status}" -eq 2 ]
  run bash "${SCRIPT}" --no-guard apply
  [ "${status}" -eq 2 ]
}

@test "a second apply gives the same files" {
  run bash "${SCRIPT}" apply
  assert_success
  cp "${WS}/AGENTS.md" "${WORK}/agents.first"
  cp "${WS}/SOUL.md" "${WORK}/soul.first"
  run bash "${SCRIPT}" apply
  assert_success
  cmp "${WS}/AGENTS.md" "${WORK}/agents.first"
  cmp "${WS}/SOUL.md" "${WORK}/soul.first"
}

@test "an unbalanced marker stops before anything is written" {
  printf '# Notes\n<!-- truenas-apps:ha-profile:start -->\nhalf a block\n' >"${WS}/AGENTS.md"
  cp "${WS}/AGENTS.md" "${WORK}/agents.original"
  run bash "${SCRIPT}" apply
  assert_failure
  assert_output --partial "unbalanced"
  cmp "${WS}/AGENTS.md" "${WORK}/agents.original"
  [ ! -e "${WS}/SOUL.md" ]
}

@test "an invalid marker in SOUL.md stops before the workspace changes" {
  printf '<!-- truenas-apps:ha-profile:end -->\n<!-- truenas-apps:ha-profile:start -->\n' >"${WS}/SOUL.md"
  cp "${WS}/AGENTS.md" "${WORK}/agents.original"
  run bash "${SCRIPT}" apply
  assert_failure
  cmp "${WS}/AGENTS.md" "${WORK}/agents.original"
}

@test "a symlinked managed file is rejected before anything is written" {
  mkdir -p "${WORK}/shared"
  printf '# shared\n' >"${WORK}/shared/SOUL.md"
  ln -s ../shared/SOUL.md "${WS}/SOUL.md"
  run bash "${SCRIPT}" apply
  assert_failure
  assert_output --partial "is a symlink"
  run find "${DATA}" -maxdepth 1 -name 'ha-agent-profile-backup-*'
  assert_output ""
}

@test "a file edited while the profile is prepared stops the apply without overwriting it" {
  # The backup copy is the last step before the check; the edit lands in between.
  cat >"${WORK}/bin/mv" <<'MOCK'
#!/usr/bin/env bash
printf 'edited-in-ui\n' >>"${WS}/AGENTS.md"
exec /bin/mv "$@"
MOCK
  chmod +x "${WORK}/bin/mv"
  run bash "${SCRIPT}" apply
  assert_failure
  assert_output --partial "changed while the profile was prepared"
  run grep -c 'edited-in-ui' "${WS}/AGENTS.md"
  assert_output "1"
  run grep -c 'ha-profile' "${WS}/AGENTS.md"
  assert_output "0"
  [ ! -e "${WS}/SOUL.md" ]
}

@test "a failed install restores the workspace files" {
  cp "${WS}/AGENTS.md" "${WORK}/agents.original"
  fail_soul_install
  run bash "${SCRIPT}" apply
  assert_failure
  assert_output --partial "Restoring the workspace files"
  cmp "${WS}/AGENTS.md" "${WORK}/agents.original"
  [ ! -e "${WS}/SOUL.md" ]
}

@test "a finished apply leaves a complete backup for the service user and no partial directory" {
  run bash "${SCRIPT}" apply
  assert_success
  run find "${DATA}" -maxdepth 1 -name '.ha-agent-profile-backup-partial-*'
  assert_output ""
  run bash -c "ls '${DATA}'/ha-agent-profile-backup-*/"
  assert_output "AGENTS.md
SOUL.md.absent"
  run grep -c "^-R ${OPENCLAW_PROFILE_UID}:${OPENCLAW_PROFILE_GID} .*/\.ha-agent-profile-backup-partial-" "${MOCK_LOG}/chown.calls"
  assert_output "1"
}

@test "rollback restores the files and removes what the apply created" {
  run bash "${SCRIPT}" apply
  assert_success
  run bash "${SCRIPT}" rollback
  assert_success
  run grep -c 'ha-profile' "${WS}/AGENTS.md"
  assert_output "0"
  [ ! -e "${WS}/SOUL.md" ]
  run cmp "${WS}/IDENTITY.md" "${WORK}/IDENTITY.original"
  assert_success
}

@test "rollback never restores openclaw.json from a backup of the earlier script version" {
  local old="${DATA}/ha-agent-profile-backup-20261201-000000-1"
  mkdir -p "${old}"
  printf '{ pre_migration: true }\n' >"${old}/openclaw.json"
  printf '# old agents\n' >"${old}/AGENTS.md"
  : >"${old}/SOUL.md.absent"
  : >"${old}/IDENTITY.md.absent"
  : >"${old}/avatar.png.absent"
  run bash "${SCRIPT}" rollback "${old}"
  assert_success
  run cat "${DATA}/openclaw.json"
  assert_output "{ original: true }"
  run cat "${WS}/AGENTS.md"
  assert_output "# old agents"
  [ ! -e "${MOCK_LOG}/docker.calls" ]
}

@test "an incomplete backup is refused" {
  mkdir -p "${DATA}/ha-agent-profile-backup-99999999-999999-1"
  printf '# x\n' >"${DATA}/ha-agent-profile-backup-99999999-999999-1/AGENTS.md"
  run bash "${SCRIPT}" rollback
  assert_failure
  assert_output --partial "incomplete"
}

@test "a failed rollback says the profile is partly restored" {
  run bash "${SCRIPT}" apply
  assert_success
  rm -f "${WS}/SOUL.md"
  mkdir -p "${WS}/SOUL.md/keep"
  run bash "${SCRIPT}" rollback
  assert_failure
  assert_output --partial "rollback is incomplete"
}

@test "rollback refuses a directory outside the backup naming scheme" {
  mkdir -p "${DATA}/elsewhere"
  : >"${DATA}/elsewhere/AGENTS.md"
  : >"${DATA}/elsewhere/SOUL.md"
  run bash "${SCRIPT}" rollback "${DATA}/elsewhere"
  assert_failure
  assert_output --partial "must be a"
}

@test "the profile text grants nothing and names no secret" {
  run grep -rIiE 'token|password|sops|op://' "${REPO_ROOT}/services/openclaw/ha-agent"
  assert_failure
}