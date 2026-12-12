#!/usr/bin/env bash
# Smoke tests for the copilot-host image. Runs the image as UID 3135 with a
# read-only root filesystem, no capabilities and no network. No login,
# registration or Copilot session takes place.
#
# Usage: tests/copilot-host/image-smoke.sh IMAGE [EXPECTED_CLI_VERSION]
# Set CONTAINER_RUNTIME=podman to use Podman instead of Docker.
set -euo pipefail

image="${1:?usage: image-smoke.sh IMAGE [EXPECTED_CLI_VERSION]}"
expected_version="${2:-}"
runtime="${CONTAINER_RUNTIME:-docker}"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
host_repo="${repo_root}"
if command -v cygpath >/dev/null; then
    # Git Bash on Windows: pass native paths to the container runtime.
    export MSYS2_ARG_CONV_EXCL='*'
    host_repo="$(cygpath -m "${repo_root}")"
fi
# Fresh named volumes start with the image's 3135-owned directories, like the
# init-prepared bind mounts in Compose.
volume_prefix="copilot-host-smoke-$$"
cleanup() { "${runtime}" volume rm -f "${volume_prefix}-home" "${volume_prefix}-workspace" >/dev/null 2>&1 || true; }
trap cleanup EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() {
    printf 'FAIL %s\n' "$1" >&2
    failures=$((failures + 1))
}

run_image() {
    "${runtime}" run --rm --network none --read-only --cap-drop ALL \
        --security-opt no-new-privileges --user 3135:3135 \
        --tmpfs /tmp:rw,nosuid,nodev,mode=1777,size=256m \
        -v "${volume_prefix}-home:/home/copilot" -v "${volume_prefix}-workspace:/workspace" \
        -v "${host_repo}/services/copilot-host/config:/opt/copilot-host:ro" \
        -e TMPDIR=/tmp -w /workspace "$@"
}

version="$(run_image "${image}" --version 2>&1 | head -n 1)"
if [[ ${version} =~ ^GitHub\ Copilot\ CLI\ ([0-9][^ ]*)\.$ ]]; then
    if [[ -z ${expected_version} || ${BASH_REMATCH[1]} == "${expected_version}" ]]; then
        pass "CLI version ${BASH_REMATCH[1]}"
    else
        fail "CLI version ${BASH_REMATCH[1]} != expected ${expected_version}"
    fi
else
    fail "unexpected --version output: ${version}"
fi

rename_output="$(run_image "${image}" --environment-host smoke 2>&1 || true)"
if grep -q 'renamed to --host-environment' <<<"${rename_output}"; then
    pass "--environment-host is rejected as renamed"
else
    fail "--environment-host was not rejected as renamed"
fi

# Runs before any marker exists in the fresh home volume.
# shellcheck disable=SC2016 # Expanded inside the container.
guard_output="$(run_image --entrypoint /bin/sh "${image}" -c \
    'rm -f "${HOME}/.copilot-host-bootstrapped"; sh /opt/copilot-host/host.sh serve; echo "rc=$?"' 2>&1 || true)"
if grep -q 'Not bootstrapped' <<<"${guard_output}" && grep -q '^rc=78$' <<<"${guard_output}"; then
    pass "serve without bootstrap exits 78 before starting the CLI"
else
    fail "missing-bootstrap guard: ${guard_output}"
fi

# shellcheck disable=SC2016 # Expanded inside the container.
host_output="$(run_image --entrypoint /bin/sh "${image}" -c \
    'echo x > "${HOME}/.copilot-host-bootstrapped"; sh /opt/copilot-host/host.sh serve; echo "rc=$?"' 2>&1 || true)"
if grep -q 'Not authenticated' <<<"${host_output}" && grep -q '^rc=1$' <<<"${host_output}"; then
    pass "host flags parse; unauthenticated start fails fast"
else
    fail "host start did not fail on authentication: ${host_output}"
fi

# shellcheck disable=SC2016 # Expanded inside the container.
if run_image --entrypoint /usr/bin/bash "${image}" --norc --noprofile -c '
    set -euo pipefail
    [ "$(id -u):$(id -g)" = "3135:3135" ]
    if touch /etc/smoke 2>/dev/null; then echo "root filesystem is writable"; exit 1; fi
    for tool in apk apt dpkg gh node npm python3 perl gcc cc make; do
        if command -v "${tool}" >/dev/null; then echo "unexpected ${tool}"; exit 1; fi
    done
    bash -l -c true
    rm -rf smoke smoke-clone
    git init -q -b main smoke
    git -C smoke -c user.name=smoke -c user.email=smoke@example.invalid commit -q --allow-empty -m init
    git clone -q smoke smoke-clone
    [ "$(git -C smoke-clone rev-list --count HEAD)" = 1 ]
    rm -rf smoke smoke-clone
'; then
    pass "non-root read-only shell and git smoke; no package manager or extra runtimes"
else
    fail "shell/git smoke or runtime tool check"
fi

if ((failures > 0)); then
    printf '%d check(s) failed\n' "${failures}" >&2
    exit 1
fi
