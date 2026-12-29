#!/usr/bin/env bats
# Server overrides (services/<app>/compose.<server>.yaml) must keep the
# config-change labels that dccd.sh relies on.
#
# `labels: !override` (or `!reset`) replaces the whole base label list, so a
# base `config.sha256=${CONFIG_HASH:-}` label silently disappears on that host
# and config edits stop recreating the container. These checks render the
# effective (merged) Compose model offline, so they cover every merge tag.

setup_file() {
    command -v jq >/dev/null || {
        printf 'Required tool missing: jq\n' >&2
        return 1
    }
    if docker-cli-plugin-docker-compose version >/dev/null 2>&1; then
        export OVERRIDE_COMPOSE_PROVIDER=docker-cli-plugin-docker-compose
    elif docker-compose version >/dev/null 2>&1; then
        export OVERRIDE_COMPOSE_PROVIDER=docker-compose
    elif docker compose version >/dev/null 2>&1; then
        export OVERRIDE_COMPOSE_PROVIDER=docker
    else
        printf 'Required working Compose provider missing: docker-cli-plugin-docker-compose, docker-compose or docker compose\n' >&2
        return 1
    fi
}

setup() {
    load '../helpers/common'
    OVERRIDE_TMPDIR="$(mktemp -d "${BATS_TMPDIR}/dccd-override.XXXXXX")"
}

teardown() {
    if [[ -n "${OVERRIDE_TMPDIR:-}" ]]; then
        rm -rf "${OVERRIDE_TMPDIR}"
    fi
}

_render_labels() {
    local -a compose_command=("${OVERRIDE_COMPOSE_PROVIDER}")
    if [[ "${OVERRIDE_COMPOSE_PROVIDER}" == docker ]]; then
        compose_command+=(compose)
    fi
    local -a file_args=()
    local file
    for file in "$@"; do
        file_args+=(-f "${file}")
    done
    local rendered
    rendered="$(CONFIG_HASH=override-test-hash DOMAINNAME=example.test \
        "${compose_command[@]}" "${file_args[@]}" config --format json 2>/dev/null)" || {
        printf 'compose config failed for: %s\n' "$*"
        return 1
    }
    jq -ce '.services | map_values(.labels // {} | {sha: .["config.sha256"], watch: .["config.watch"]})' <<<"${rendered}"
}

# Print one line per service whose base config-change label is lost or changed
# by the override, and fail if there is any.
_check_override() {
    local base="$1" override="$2"
    local base_labels merged_labels problems
    base_labels="$(_render_labels "${base}")" || {
        printf '%s\n' "${base_labels}"
        return 1
    }
    merged_labels="$(_render_labels "${base}" "${override}")" || {
        printf '%s\n' "${merged_labels}"
        return 1
    }
    problems="$(jq -rn --argjson base "${base_labels}" --argjson merged "${merged_labels}" '
        $base | to_entries[] | select(.value.sha != null) | .key as $svc |
        ($merged[$svc] // {}) as $m |
        (if $m.sha != .value.sha then "\($svc): config.sha256 is missing or differs from the base" else empty end),
        (if .value.watch != null and $m.watch != .value.watch then "\($svc): config.watch differs from the base" else empty end)
            ')" || return 1
    if [[ -n "${problems}" ]]; then
        printf '%s\n' "${problems}"
        return 1
    fi
}

@test "server overrides keep the base config.sha256 and config.watch labels" {
    local override app_dir result failures=""
    local -i checked=0
    while IFS= read -r override; do
        app_dir="$(dirname "${override}")"
        checked+=1
        if ! result="$(_check_override "${app_dir}/compose.yaml" "${override}")"; then
            failures+="${override#"${REPO_ROOT}/"}:"$'\n'"${result}"$'\n'
        fi
    done < <(find "${REPO_ROOT}/services" -mindepth 2 -maxdepth 2 -name 'compose.*.yaml' | sort)

    [[ "${checked}" -gt 0 ]] || fail "no server overrides found"
    [[ -z "${failures}" ]] || fail "${failures}"
}

@test "the check flags a labels: !override that drops config.sha256" {
    cat >"${OVERRIDE_TMPDIR}/compose.yaml" <<'YAML'
---
services:
  app:
    image: docker.io/library/busybox:1.38.0
    labels:
      - "homepage.name=App"
      - "config.watch=config/app.yml"
      - "config.sha256=${CONFIG_HASH:-}"
YAML
    cat >"${OVERRIDE_TMPDIR}/compose.dropped.yaml" <<'YAML'
---
services:
  app:
    labels: !override
      - "homepage.name=App (other host)"
YAML
    cat >"${OVERRIDE_TMPDIR}/compose.kept.yaml" <<'YAML'
---
services:
  app:
    labels: !override
      - "homepage.name=App (other host)"
      - "config.watch=config/app.yml"
      - "config.sha256=${CONFIG_HASH:-}"
YAML

    run _check_override "${OVERRIDE_TMPDIR}/compose.yaml" "${OVERRIDE_TMPDIR}/compose.dropped.yaml"
    assert_failure
    assert_line "app: config.sha256 is missing or differs from the base"
    assert_line "app: config.watch differs from the base"

    run _check_override "${OVERRIDE_TMPDIR}/compose.yaml" "${OVERRIDE_TMPDIR}/compose.kept.yaml"
    assert_success
    assert_output ""
}
