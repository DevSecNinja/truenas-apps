#!/usr/bin/env bats
# Homepage service tiles and bookmarks use the project's official logo. A
# generic Material Design (mdi-) or Simple Icons (si-) glyph is allowed only
# when no usable logo exists (and for group headings, which are categories),
# and the line must say why:
#   - homepage.icon=mdi-test-tube-#ffffff # generic-icon: <reason>
# The reason travels with the label, so no line-number allowlist is needed.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
}

# Prints every mdi-/si- icon line in the given files that lacks a
# `# generic-icon: <reason>` comment. Covers compose labels in list
# (homepage.icon=) and map (homepage.icon:) form and icon: keys in the
# services, bookmarks and settings (group layout) files, with or without
# quoted keys and values.
find_unexplained_generic_icons() {
    local icon_re="(homepage\\.icon[\"']?[=:]|^[[:space:]]*(-[[:space:]]+)?[\"']?icon[\"']?:)[[:space:]]*[\"']?(mdi|si)-"
    local reason_re="#[[:space:]]*generic-icon:[[:space:]]*[^[:space:]]"
    grep -HnE "${icon_re}" "$@" | grep -vE "${reason_re}" || true
}

@test "generic Homepage icons carry a generic-icon reason comment" {
    local files found config_file config="${REPO_ROOT}/services/homepage/config"
    shopt -s nullglob
    files=("${REPO_ROOT}"/services/*/compose*.yaml
        "${config}/services.yaml" "${config}/bookmarks.yaml" "${config}/settings.yaml")
    shopt -u nullglob
    [ "${#files[@]}" -gt 3 ]
    for config_file in services bookmarks settings; do
        [ -f "${config}/${config_file}.yaml" ]
    done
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
      - "homepage.icon=mdi-robot-outline"
      "homepage.icon": mdi-gauge
      'homepage.icon': si-outline
    - App:
        icon: si-github
        "icon": si-github
    - 'icon': mdi-clock-outline
EOF
    run find_unexplained_generic_icons "${fixture}"
    [ "${status}" -eq 0 ]
    [ "${#lines[@]}" -eq 9 ]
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
      "homepage.icon": sh-mosquitto
    - App:
        icon: si-github # generic-icon: external bookmark
        "icon": "mdi-gauge" # generic-icon: no project logo
EOF
    run find_unexplained_generic_icons "${fixture}"
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
}
