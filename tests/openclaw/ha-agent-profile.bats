#!/usr/bin/env bats
# Tests for scripts/openclaw-ha-agent-profile.sh with a stubbed `docker`. No real
# Docker, OpenClaw or `op` CLI is used. The stub only models `config get` and
# `config set` closely enough to check the call order, the batch that is sent,
# the guard and the recovery paths; the real OpenClaw behavior needs a live
# gateway (see services/openclaw/README.md).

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
  printf '\x89PNG\r\n\x1a\nfake image body' >"${WORK}/logo.png"

  export PATH="${WORK}/bin:${PATH}"
  export MOCK_LOG MOCK_DATA="${DATA}"
  export OPENCLAW_PROFILE_SUDO=""
  export OPENCLAW_PROFILE_BASE_DIR="${WORK}"
  export OPENCLAW_PROFILE_DATA_DIR="${DATA}"
  OPENCLAW_PROFILE_UID="$(id -u)"
  OPENCLAW_PROFILE_GID="$(id -g)"
  export OPENCLAW_PROFILE_UID OPENCLAW_PROFILE_GID
  export OPENCLAW_PROFILE_HEALTH_INTERVAL=0
  export OPENCLAW_PROFILE_HEALTH_ATTEMPTS=2

  cat >"${WORK}/bin/docker" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${MOCK_LOG}/docker.calls"
case "$1" in
    info) exit 0 ;;
    inspect)
        case "$*" in
            *Config.Image*) echo "ghcr.io/openclaw/openclaw:test" ;;
            *State.Running*) echo "${MOCK_RUNNING:-false}" ;;
            *)
                if [ -n "${MOCK_HEALTH_FILE:-}" ]; then
                    cat "${MOCK_HEALTH_FILE}"
                else
                    echo "${MOCK_HEALTH:-healthy}"
                fi
                ;;
        esac
        exit 0
        ;;
    stop)
        [ -n "${MOCK_STOP_EDITS:-}" ] && printf 'edited-while-running\n' >>"${MOCK_DATA}/openclaw.json"
        [ -n "${MOCK_STOP_WS_EDIT:-}" ] && printf 'edited-in-ui\n' >>"${MOCK_DATA}/workspace-ha/AGENTS.md"
        exit 0
        ;;
    start) exit "${MOCK_START_RC:-0}" ;;
    run) ;;
    *) exit 1 ;;
esac
args=("$@")
for i in "${!args[@]}"; do
    [ "${args[$i]}" = "dist/index.js" ] && sub=("${args[@]:$((i + 1))}")
done
if [ "${sub[0]} ${sub[1]}" = "config set" ]; then
    printf '%s\n' "${sub[3]}" >"${MOCK_LOG}/batch"
    touch "${MOCK_LOG}/set.done"
    printf 'changed\n' >>"${MOCK_DATA}/openclaw.json"
    exit "${MOCK_SET_RC:-0}"
fi
if [ "${sub[0]} ${sub[1]}" = "config get" ]; then
    if [ -n "${MOCK_GET_FAIL:-}" ] && [[ "${sub[2]}" != agents.entries.home-assistant.@(identity|description|recommendedPrompts) ]]; then
        echo "connection refused" >&2
        exit 1
    fi
    if [ -n "${MOCK_GET_ABSENT:-}" ] && [ "${sub[2]}" = "bindings" ]; then
        printf '{"ok":false,"error":{"type":"cli_error","message":"Config path is valid but unset: bindings"}}\n'
        exit 1
    fi
    if [ -n "${MOCK_GET_UNKNOWN:-}" ] && [ "${sub[2]}" = "bindings" ]; then
        printf '{"ok":false,"error":{"type":"cli_error","message":"Config path not found: bindings"}}\n'
        exit 1
    fi
    if [ -f "${MOCK_LOG}/set.done" ] && [ -n "${MOCK_TOOLS_CHANGE:-}" ] && [ "${sub[2]}" = "agents.entries.home-assistant.tools" ]; then
        echo '{"allow":["changed"]}'
    else
        printf '{"value":"%s"}\n' "${sub[2]}"
    fi
    exit 0
fi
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

@test "apply installs the managed blocks and keeps existing content" {
  run bash "${SCRIPT}" apply
  assert_success
  [ ! -e "${WS}/avatars" ]
  run grep -c 'Keep this line.' "${WS}/AGENTS.md"
  assert_output "1"
  run grep -c 'truenas-apps:ha-profile:start' "${WS}/AGENTS.md"
  assert_output "1"
  run grep -c 'truenas-apps:ha-profile:start' "${WS}/SOUL.md"
  assert_output "1"
  run cmp "${WS}/IDENTITY.md" "${WORK}/IDENTITY.original"
  assert_success
}

@test "apply sends only identity, description and recommendedPrompts" {
  run bash "${SCRIPT}" apply
  assert_success
  run python3 -c '
import json, sys
batch = json.load(open(sys.argv[1]))
paths = [item["path"] for item in batch]
assert paths == [
    "agents.entries.home-assistant.identity",
    "agents.entries.home-assistant.description",
    "agents.entries.home-assistant.recommendedPrompts",
], paths
values = {item["path"]: item["value"] for item in batch}
identity = values["agents.entries.home-assistant.identity"]
assert identity["name"] == "Home Assistant"
assert identity["emoji"] == "\U0001F3E0"
assert "avatar" not in identity, identity
assert values["agents.entries.home-assistant.description"] == "Read-only home insights"
prompts = values["agents.entries.home-assistant.recommendedPrompts"]
assert 0 < len(prompts) <= 3 and all(0 < len(p) <= 128 for p in prompts), prompts
' "${MOCK_LOG}/batch"
  assert_success
}

@test "--avatar installs the file and sets identity.avatar" {
  run bash "${SCRIPT}" --avatar "${WORK}/logo.png" apply
  assert_success
  cmp "${WS}/avatars/home-assistant.png" "${WORK}/logo.png"
  run python3 -c '
import json, sys
batch = json.load(open(sys.argv[1]))
identity = batch[0]["value"]
assert identity["avatar"] == "avatars/home-assistant.png", identity
assert identity["name"] == "Home Assistant"
' "${MOCK_LOG}/batch"
  assert_success
}

@test "an avatar that is not a PNG is refused before anything changes" {
  printf 'not an image' >"${WORK}/bad.png"
  run bash "${SCRIPT}" --avatar "${WORK}/bad.png" apply
  assert_failure
  assert_output --partial "must be a PNG"
  [ ! -e "${MOCK_LOG}/docker.calls" ]
  [ ! -e "${WS}/avatars" ]
}

@test "an avatar over the size limit is refused" {
  head -c 2097200 /dev/zero >>"${WORK}/logo.png"
  run bash "${SCRIPT}" --avatar "${WORK}/logo.png" apply
  assert_failure
  assert_output --partial "at most"
}

@test "apply stops the gateway before the config write and starts it afterwards" {
  run bash "${SCRIPT}" apply
  assert_success
  run grep -nE '^(stop|start) |config set' "${MOCK_LOG}/docker.calls"
  assert_line --index 0 --partial "stop openclaw"
  assert_line --index 1 --partial "config set"
  assert_line --index 2 --partial "start openclaw"
  run grep -c -- '--network none' "${MOCK_LOG}/docker.calls"
  [ "${output}" -gt 0 ]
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

@test "an unbalanced marker stops before the gateway is touched" {
  printf '# Notes\n<!-- truenas-apps:ha-profile:start -->\nhalf a block\n' >"${WS}/AGENTS.md"
  run bash "${SCRIPT}" apply
  assert_failure
  assert_output --partial "unbalanced"
  run grep -c '^stop ' "${MOCK_LOG}/docker.calls"
  assert_output "0"
}

@test "a failed config write restores openclaw.json and the workspace and starts the gateway" {
  cp "${WS}/AGENTS.md" "${WORK}/agents.original"
  MOCK_SET_RC=1 run bash "${SCRIPT}" --avatar "${WORK}/logo.png" apply
  assert_failure
  run cat "${DATA}/openclaw.json"
  assert_output "{ original: true }"
  cmp "${WS}/AGENTS.md" "${WORK}/agents.original"
  [ ! -e "${WS}/SOUL.md" ]
  [ ! -e "${WS}/avatars/home-assistant.png" ]
  run grep -c '^start ' "${MOCK_LOG}/docker.calls"
  assert_output "1"
}

@test "the guard fails and restores when a protected setting changes" {
  cp "${WS}/AGENTS.md" "${WORK}/agents.original"
  MOCK_TOOLS_CHANGE=1 run bash "${SCRIPT}" apply
  assert_failure
  run cat "${DATA}/openclaw.json"
  assert_output "{ original: true }"
  cmp "${WS}/AGENTS.md" "${WORK}/agents.original"
  [ ! -e "${WS}/SOUL.md" ]
}

@test "a protected setting that cannot be read fails closed and restores" {
  cp "${WS}/AGENTS.md" "${WORK}/agents.original"
  MOCK_GET_FAIL=1 run bash "${SCRIPT}" apply
  assert_failure
  assert_output --partial "Could not read"
  [ ! -e "${MOCK_LOG}/set.done" ]
  cmp "${WS}/AGENTS.md" "${WORK}/agents.original"
  [ ! -e "${WS}/SOUL.md" ]
  run grep -c '^start ' "${MOCK_LOG}/docker.calls"
  assert_output "1"
}

@test "a protected setting that is simply not set is not a read failure" {
  MOCK_GET_ABSENT=1 run bash "${SCRIPT}" apply
  assert_success
}

@test "an unknown path or a free-text not-found error is a read failure" {
  MOCK_GET_UNKNOWN=1 run bash "${SCRIPT}" apply
  assert_failure
  assert_output --partial "Could not read"
  [ ! -e "${MOCK_LOG}/set.done" ]
}

@test "a config edit made while the gateway was running is kept by a failed apply" {
  MOCK_STOP_EDITS=1 MOCK_SET_RC=1 run bash "${SCRIPT}" apply
  assert_failure
  run grep -c 'edited-while-running' "${DATA}/openclaw.json"
  assert_output "1"
}

@test "an incomplete backup is never selected and is refused before the gateway stops" {
  mkdir -p "${DATA}/ha-agent-profile-backup-99999999-999999-1"
  cp "${DATA}/openclaw.json" "${DATA}/ha-agent-profile-backup-99999999-999999-1/openclaw.json"
  run bash "${SCRIPT}" rollback
  assert_failure
  assert_output --partial "incomplete"
  run grep -c '^stop ' "${MOCK_LOG}/docker.calls"
  assert_output "0"
}

@test "the backup directory is handed to the service user" {
  run bash "${SCRIPT}" apply
  assert_success
  run grep -c "^-R ${OPENCLAW_PROFILE_UID}:${OPENCLAW_PROFILE_GID} .*/\.ha-agent-profile-backup-partial-" "${MOCK_LOG}/chown.calls"
  assert_output "1"
}

@test "a failed recovery start of the gateway is reported" {
  MOCK_SET_RC=1 MOCK_START_RC=1 run bash "${SCRIPT}" apply
  assert_failure
  assert_output --partial "Could not start the gateway"
}

@test "a symlinked managed file is rejected before the gateway stops" {
  mkdir -p "${WORK}/shared"
  printf '# shared\n' >"${WORK}/shared/SOUL.md"
  ln -s ../shared/SOUL.md "${WS}/SOUL.md"
  run bash "${SCRIPT}" apply
  assert_failure
  assert_output --partial "is a symlink"
  run grep -c '^stop ' "${MOCK_LOG}/docker.calls"
  assert_output "0"
}

@test "--no-guard does not call an unreadable comparison unchanged" {
  MOCK_GET_FAIL=1 run bash "${SCRIPT}" --no-guard apply
  assert_success
  assert_output --partial "nothing is verified"
  refute_output --partial "are unchanged"
}

@test "a failed rollback says the profile is partly restored" {
  run bash "${SCRIPT}" apply
  assert_success
  rm -f "${WS}/SOUL.md"
  mkdir -p "${WS}/SOUL.md/keep"
  run bash "${SCRIPT}" rollback
  assert_failure
  assert_output --partial "rollback is incomplete"
  refute_output --partial "pre-run configuration"
}

@test "a workspace edit saved while the gateway was running is kept" {
  MOCK_STOP_WS_EDIT=1 run bash "${SCRIPT}" apply
  assert_success
  run grep -c 'edited-in-ui' "${WS}/AGENTS.md"
  assert_output "1"
  run grep -c 'ha-profile:start' "${WS}/AGENTS.md"
  assert_output "1"
}

@test "recovery restores nothing while the gateway cannot be confirmed stopped" {
  MOCK_SET_RC=1 MOCK_RUNNING=true run bash "${SCRIPT}" apply
  assert_failure
  assert_output --partial "could not be confirmed stopped"
  run grep -c 'changed' "${DATA}/openclaw.json"
  assert_output "1"
  run grep -c '^start ' "${MOCK_LOG}/docker.calls"
  assert_output "0"
}

@test "a TERM signal during the health wait triggers the recovery" {
  echo starting >"${WORK}/health"
  OPENCLAW_PROFILE_HEALTH_ATTEMPTS=60 OPENCLAW_PROFILE_HEALTH_INTERVAL=1 MOCK_HEALTH_FILE="${WORK}/health" bash "${SCRIPT}" apply >"${WORK}/out" 2>&1 &
  pid=$!
  # Only wait_healthy inspects Health.Status, so its first probe marks the start
  # of the health wait that the signal must interrupt.
  for _ in $(seq 1 50); do
    grep -q "Health.Status" "${MOCK_LOG}/docker.calls" 2>/dev/null && break
    sleep 0.2
  done
  if ! grep -q "Health.Status" "${MOCK_LOG}/docker.calls" 2>/dev/null; then
    kill -TERM "${pid}" 2>/dev/null || true
    wait "${pid}" || true
    fail "The apply never started the health wait"
  fi
  kill -TERM "${pid}"
  # Bash defers the TERM trap until the in-flight probe or sleep returns and
  # then exits 143 whatever that probe saw, so only the recovery's restart
  # wait depends on this.
  echo healthy >"${WORK}/health"
  rc=0
  wait "${pid}" || rc=$?
  [ "${rc}" -eq 143 ]
  run cat "${DATA}/openclaw.json"
  assert_output "{ original: true }"
  run cat "${WORK}/out"
  assert_output --partial "healthy again with the pre-run configuration"
}

@test "a finished apply leaves a complete backup and no partial directory" {
  run bash "${SCRIPT}" apply
  assert_success
  run find "${DATA}" -maxdepth 1 -name '.ha-agent-profile-backup-partial-*'
  assert_output ""
  run find "${DATA}" -maxdepth 1 -name 'ha-agent-profile-backup-*'
  assert_output --partial "ha-agent-profile-backup-"
}

@test "an invalid marker in SOUL.md stops before the workspace or gateway changes" {
  printf '<!-- truenas-apps:ha-profile:end -->\n<!-- truenas-apps:ha-profile:start -->\n' >"${WS}/SOUL.md"
  cp "${WS}/AGENTS.md" "${WORK}/agents.original"
  run bash "${SCRIPT}" --avatar "${WORK}/logo.png" apply
  assert_failure
  cmp "${WS}/AGENTS.md" "${WORK}/agents.original"
  [ ! -e "${WS}/avatars" ]
  run grep -c '^stop ' "${MOCK_LOG}/docker.calls"
  assert_output "0"
}

@test "--no-guard only reports a protected setting change" {
  MOCK_TOOLS_CHANGE=1 run bash "${SCRIPT}" --no-guard apply
  assert_success
  assert_output --partial "differs"
}

@test "a gateway that never becomes healthy is stopped, restored and restarted" {
  cp "${WS}/AGENTS.md" "${WORK}/agents.original"
  MOCK_HEALTH=starting run bash "${SCRIPT}" apply
  assert_failure
  assert_output --partial "did not become healthy"
  run cat "${DATA}/openclaw.json"
  assert_output "{ original: true }"
  cmp "${WS}/AGENTS.md" "${WORK}/agents.original"
  run grep -c '^stop ' "${MOCK_LOG}/docker.calls"
  assert_output "2"
  run grep -c '^start ' "${MOCK_LOG}/docker.calls"
  assert_output "2"
}

@test "rollback restores the files and removes what the apply created" {
  run bash "${SCRIPT}" --avatar "${WORK}/logo.png" apply
  assert_success
  run bash "${SCRIPT}" rollback
  assert_success
  run cat "${DATA}/openclaw.json"
  assert_output "{ original: true }"
  run grep -c 'ha-profile' "${WS}/AGENTS.md"
  assert_output "0"
  [ ! -e "${WS}/SOUL.md" ]
  [ ! -e "${WS}/avatars/home-assistant.png" ]
  run cmp "${WS}/IDENTITY.md" "${WORK}/IDENTITY.original"
  assert_success
}

@test "rollback refuses a directory outside the backup naming scheme" {
  mkdir -p "${DATA}/elsewhere"
  : >"${DATA}/elsewhere/openclaw.json"
  run bash "${SCRIPT}" rollback "${DATA}/elsewhere"
  assert_failure
  assert_output --partial "must be a"
}

@test "the profile text grants nothing and names no secret" {
  run grep -rIiE 'token|password|sops|op://' "${REPO_ROOT}/services/openclaw/ha-agent"
  assert_failure
}
