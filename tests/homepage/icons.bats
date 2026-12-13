#!/usr/bin/env bats
# Homepage service tiles use the project's official logo. A generic Material
# Design (mdi-) or Simple Icons (si-) glyph is allowed only when the project
# has no logo, and the label must say why on the same line:
#   - homepage.icon=mdi-test-tube-#ffffff # generic-icon: <reason>
# The reason travels with the label, so no line-number allowlist is needed.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
}

# Prints every mdi-/si- icon line in the given files that lacks a
# `# generic-icon: <reason>` comment. Covers compose labels in list
# (homepage.icon=) and map (homepage.icon:) form and services.yaml icon: keys.
find_unexplained_generic_icons() {
    local icon_re="(homepage\\.icon[=:]|^[[:space:]]*(-[[:space:]]+)?icon:)[[:space:]]*[\"']?(mdi|si)-"
    local reason_re="#[[:space:]]*generic-icon:[[:space:]]*[^[:space:]]"
    grep -HnE "${icon_re}" "$@" | grep -vE "${reason_re}" || true
}

@test "generic Homepage icons carry a generic-icon reason comment" {
    local files found
    shopt -s nullglob
    files=("${REPO_ROOT}"/services/*/compose*.yaml "${REPO_ROOT}/services/homepage/config/services.yaml")
    shopt -u nullglob
    [ "${#files[@]}" -gt 1 ]
    found="$(find_unexplained_generic_icons "${files[@]}")"
    if [ -n "${found}" ]; then
        printf 'use the project logo or add "# generic-icon: <reason>":\n%s\n' "${found}"
        return 1
    fi
}

@test "unexplained mdi- and si- icons are flagged" {
    local fixture="${BATS_TEST_TMPDIR}/compose.yaml"
    cat >"${fixture}" <<'EOF'
    labels:
      - homepage.icon=mdi-robot-outline
      - homepage.icon=si-outline # Simple Icons brand glyph
      homepage.icon: "mdi-gauge-#ffffff"
    - App:
        icon: si-github
EOF
    run find_unexplained_generic_icons "${fixture}"
    [ "${status}" -eq 0 ]
    [ "${#lines[@]}" -eq 4 ]
}

@test "project logos and explained generic icons pass" {
    local fixture="${BATS_TEST_TMPDIR}/compose.yaml"
    cat >"${fixture}" <<'EOF'
    labels:
      - homepage.icon=sh-openclaw
      - homepage.icon=traefik.svg
      - homepage.icon=https://example.com/icon.png
      - homepage.icon=mdi-test-tube-#ffffff # generic-icon: upstream has no logo
      homepage.icon: mdi-gauge #generic-icon: no project logo
    - App:
        icon: si-github # generic-icon: external bookmark
EOF
    run find_unexplained_generic_icons "${fixture}"
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
}
