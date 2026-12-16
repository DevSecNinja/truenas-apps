#!/usr/bin/env bash
# Shared harness for tests/aliases/alias_matrix.bats.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
if [ -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
  load "${REPO_ROOT}/tests/libs/bats-support/load"
  load "${REPO_ROOT}/tests/libs/bats-assert/load"
  load "${REPO_ROOT}/tests/libs/bats-file/load"
else
  # Allow callers with a separately provisioned BATS_LIB_PATH; never fetch
  # test dependencies implicitly from a test helper.
  bats_load_library bats-support
  bats_load_library bats-assert
  bats_load_library bats-file
fi

ALL_ALIAS_SHELLS=(bash zsh fish)
case "${SHELL_UNDER_TEST:-all}" in
all) ALIAS_SHELLS=("${ALL_ALIAS_SHELLS[@]}") ;;
bash | zsh | fish) ALIAS_SHELLS=("${SHELL_UNDER_TEST}") ;;
*)
  echo "SHELL_UNDER_TEST must be bash, zsh, fish or all (got '${SHELL_UNDER_TEST}')" >&2
  return 1
  ;;
esac

# Require every selected shell before any test runs; don't silently pass a
# partial matrix. The reusable CI workflow selects one shell per job.
harness_require_shells() {
  local shell_name
  for shell_name in "${ALIAS_SHELLS[@]}"; do
    if ! command -v "${shell_name}" >/dev/null 2>&1; then
      if [ -n "${CI:-}" ]; then
        echo "alias matrix requires ${shell_name}, but it is unavailable" >&2
        return 1
      fi
      skip "alias matrix requires ${shell_name}"
    fi
  done
}

# Write an executable that logs argv as angle-bracket-delimited fields.
_harness_stub() {
  local path="$1" body="${2:-}"
  cat >"${path}" <<EOF
#!/usr/bin/env bash
{ printf '%s' "\${0##*/}"; printf ' <%s>' "\$@"; printf '\n'; } >>"\${CALL_LOG}"
${body}
exit 0
EOF
  chmod +x "${path}"
}

# A private fixture checkout whose path intentionally contains a space.
harness_setup() {
  APPS="${BATS_TEST_TMPDIR}/apps dir"
  STUB_BIN="${BATS_TEST_TMPDIR}/bin"
  export CALL_LOG="${BATS_TEST_TMPDIR}/calls.log"
  export STUB_DOCKER="${BATS_TEST_TMPDIR}/docker-responses.bash"
  mkdir -p "${APPS}/scripts" "${APPS}/services/alpha" "${APPS}/services/beta" \
    "${APPS}/services/shared" "${STUB_BIN}"
  : >"${CALL_LOG}"
  : >"${APPS}/services/alpha/secret.sops.env"

  # STUB_FAIL names an app (dccd.sh, exit 23) or file (sops, exit 1).
  # shellcheck disable=SC2016 # The stub body expands when the generated script runs.
  _harness_stub "${APPS}/scripts/dccd.sh" \
    '[ -n "${STUB_FAIL:-}" ] && [ "${!#}" = "${STUB_FAIL}" ] && exit 23'
  _harness_stub "${APPS}/scripts/truenas-destroy-app.sh"
  # shellcheck disable=SC2016 # The stub body expands when the generated script runs.
  _harness_stub "${APPS}/scripts/generate-sops-rules.sh" \
    '[ "${STUB_FAIL:-}" = generate-sops-rules ] && exit 1'
  # shellcheck disable=SC2016 # The stub body expands when the generated script runs.
  _harness_stub "${STUB_BIN}/sops" \
    '[ -n "${STUB_FAIL:-}" ] && [ "${!#}" = "${STUB_FAIL}" ] && exit 1'
  _harness_stub "${STUB_BIN}/op" 'exit 99'
  # sudo delegates to a per-test scripted Docker response.
  # shellcheck disable=SC2016 # The stub body expands when the generated script runs.
  _harness_stub "${STUB_BIN}/sudo" \
    '[ -f "${STUB_DOCKER}" ] && source "${STUB_DOCKER}" "$@"'

  export PATH="${STUB_BIN}:${PATH}"
  export ALIASES_APPS_DIR="${APPS}"
  unset ALIASES_SERVER DCCD_CHECK_BACKUPS STUB_FAIL HELPER_INPUT
  ALIASES_SH="${ALIASES_SH_OVERRIDE:-${REPO_ROOT}/scripts/aliases.sh}"
  ALIASES_FISH="${ALIASES_FISH_OVERRIDE:-${REPO_ROOT}/scripts/aliases.fish}"
  stub_docker ''
}

harness_teardown() {
  rm -rf "${BATS_TEST_TMPDIR}"
}

# Script body is data-only patterns over "$*" followed by shell case arms.
stub_docker() {
  printf 'case "$*" in\n%s\nesac\n' "$1" >"${STUB_DOCKER}"
}

# Execute a user-facing helper/alias with clean shell startup files. printf %q
# ensures arguments (including spaces and glob characters) remain literal.
run_helper() {
  local name="$1" command
  shift
  printf -v command '%q ' "${name}" "$@"
  # shellcheck disable=SC2016 # Expanded inside the clean child shell.
  case "${SHELL_UNDER_TEST}" in
  bash)
    run --separate-stderr env -u BASH_ENV -u ENV bash --noprofile --norc \
      -c 'shopt -s expand_aliases; source "$1" || exit; printf "%s\n" "${HELPER_INPUT:-}" | eval "$2"' \
      helper "${ALIASES_SH}" "${command}"
    ;;
  zsh)
    run --separate-stderr zsh -f \
      -c 'source "$1" || exit; printf "%s\n" "${HELPER_INPUT:-}" | eval "$2"' \
      helper "${ALIASES_SH}" "${command}"
    ;;
  fish)
    run --separate-stderr fish --no-config \
      -c 'source $argv[1]; or exit 99; set -l command (string join -- " " (string escape -- $argv[2..-1])); printf "%s\n" "$HELPER_INPUT" | eval $command' \
      -- "${ALIASES_FISH}" "${name}" "$@"
    ;;
  *)
    echo "Unsupported shell: ${SHELL_UNDER_TEST}" >&2
    return 2
    ;;
  esac
}

# Render expected external argv in the same readable, unambiguous format.
call() {
  local name="$1"
  shift
  printf '%s' "${name}"
  printf ' <%s>' "$@"
  printf '\n'
}

dccd_call() {
  call dccd.sh -d "${APPS}" -k "${APPS}/age.key" -x shared "$@"
}

assert_stderr() {
  # shellcheck disable=SC2034 # assert_output reads this dynamically scoped variable.
  local output="${stderr}"
  assert_output "$@"
}

assert_calls() {
  assert_file_exists "${CALL_LOG}"
  assert_equal "$(cat "${CALL_LOG}")" "$1"
}
