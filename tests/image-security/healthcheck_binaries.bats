#!/usr/bin/env bats
# Tests for scripts/gha-healthcheck-binaries.sh: which programs a Compose
# healthcheck runs, the lookup in an image's file list, and the check of the
# services whose image changed, with a fake crane that exports a local tree.
# shellcheck disable=SC2016 # Healthcheck tests and the fake crane are literal shell text.

bats_require_minimum_version 1.5.0

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    SCRIPT="${REPO_ROOT}/scripts/gha-healthcheck-binaries.sh"
    WORK="$(mktemp -d "${BATS_TMPDIR}/healthcheck.XXXXXX")"
    # shellcheck source=../../scripts/gha-healthcheck-binaries.sh disable=SC1091
    source "${SCRIPT}"
}

teardown() {
    rm -rf "${WORK}"
}

programs() {
    healthcheck_programs "$1" | tr '\n' ' '
}

@test "a CMD test runs its first word, also an absolute path or a shell builtin name" {
    [ "$(programs '["CMD", "/opt/drawio/healthcheck.sh"]')" = "/opt/drawio/healthcheck.sh " ]
    [ "$(programs '["CMD", "test", "-d", "/backup"]')" = "test " ]
}

@test "a CMD-SHELL test runs /bin/sh and the first word of each command, without builtins" {
    [ "$(programs '["CMD-SHELL", "wget --spider http://127.0.0.1:8080 || exit 1"]')" = "/bin/sh wget " ]
    [ "$(programs '["CMD-SHELL", "test -d /backup"]')" = "/bin/sh " ]
    [ "$(programs '["CMD-SHELL", "curl -sf http://x/ | grep -q ok; true && exec node check.js"]')" = "/bin/sh curl grep node " ]
    [ "$(programs '["CMD-SHELL", "command -v printf"]')" = "/bin/sh " ]
}

@test "operators inside quoted arguments do not split the command, and escapes are reported" {
    [ "$(programs "[\"CMD-SHELL\", \"curl -sf http://x/ | grep -Eq 'UP|READY;OK'\"]")" = "/bin/sh curl grep " ]
    [ "$(programs '["CMD-SHELL", "python3 -c \"import a; a.run()\" || exit 1"]')" = "/bin/sh python3 " ]
    [ "$(programs '["CMD-SHELL", "python3 -c \"print(\\\"UP|READY\\\")\""]')" = '/bin/sh ?python3 -c "print(\"UP|READY\")" ' ]
}

@test "a string test is CMD-SHELL and variable assignments before a command are skipped" {
    [ "$(programs '"PGPASSWORD=\"${DB_PASSWORD}\" psql -h 127.0.0.1 -tAc SELECT"')" = "/bin/sh psql " ]
}

@test "a command word that needs expansion is reported, in CMD and CMD-SHELL, and NONE runs nothing" {
    [ "$(programs '["CMD-SHELL", "$HEALTH_CMD --quiet"]')" = "/bin/sh ?\$HEALTH_CMD " ]
    [ "$(programs '["CMD", "${HEALTHCHECK_BIN}", "--quiet"]')" = "?\${HEALTHCHECK_BIN} " ]
    [ -z "$(programs '["NONE"]')" ]
}

@test "a bare name is found in a bin directory or the image's PATH, and /bin or /sbin through merged /usr" {
    printf '%s\n' bin usr/bin/sh usr/sbin/ip usr/local/bin/node opt/app/check usr/opt/app/other app/bin/hc >"${WORK}/files"
    image_has "${WORK}/files" node
    image_has "${WORK}/files" hc /usr/bin:/app/bin/
    image_has "${WORK}/files" /bin/sh
    image_has "${WORK}/files" /sbin/ip
    image_has "${WORK}/files" /opt/app/check
    run ! image_has "${WORK}/files" hc
    run ! image_has "${WORK}/files" wget /usr/bin:/app/bin
    run ! image_has "${WORK}/files" /opt/app/missing
    run ! image_has "${WORK}/files" /opt/app/other
}

@test "a changed image fails without the healthcheck's program and passes with it, unchanged images are not read" {
    mkdir -p "${WORK}/bin" "${WORK}/image/usr/bin" "${WORK}/image/app/bin" "${WORK}/repo/services/drawio"
    touch "${WORK}/image/usr/bin/sh" "${WORK}/image/app/bin/app-healthcheck"
    # Fake crane: "config" prints an image PATH with /app/bin; "export IMAGE -"
    # writes the local tree as a tar and logs the image.
    {
        printf '#!/bin/bash\n'
        printf 'if [ "$1" = config ]; then echo %s; exit; fi\n' "'{\"config\":{\"Env\":[\"PATH=/app/bin:/usr/bin\"]}}'"
        printf 'echo "$2" >>"%s/crane.log"\ntar -c -C "%s/image" .\n' "${WORK}" "${WORK}"
    } >"${WORK}/bin/crane"
    chmod +x "${WORK}/bin/crane"
    compose() {
        printf -- '---\nservices:\n  drawio:\n    image: docker.io/jgraph/drawio:%s\n' "$1"
        printf '    healthcheck:\n      test: ["CMD-SHELL", "%s --spider http://127.0.0.1:8080 || exit 1"]\n' "${2:-wget}"
        printf '  other:\n    image: docker.io/library/busybox:1\n    healthcheck:\n      test: ["CMD", "missing"]\n'
    }
    cd "${WORK}/repo"
    git init -q -b main . && git config user.email t@example.invalid && git config user.name t
    compose 32.8.8 >services/drawio/compose.yaml
    git add . && git commit -qm base
    compose 33.0.3 >services/drawio/compose.yaml
    git commit -qam bump
    PATH="${WORK}/bin:${PATH}" run bash "${SCRIPT}" HEAD^1
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"::error::drawio: healthcheck uses wget, which is not in docker.io/jgraph/drawio:33.0.3"* ]]
    [[ "${output}" == *"drawio: /bin/sh found"* ]]
    [ "$(cat "${WORK}/crane.log")" = "docker.io/jgraph/drawio:33.0.3" ]
    compose 33.0.4 app-healthcheck >services/drawio/compose.yaml
    git commit -qam fix
    PATH="${WORK}/bin:${PATH}" run bash "${SCRIPT}" HEAD^1
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"drawio: app-healthcheck found in docker.io/jgraph/drawio:33.0.4"* ]]
}
