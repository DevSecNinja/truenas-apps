#!/usr/bin/env bats
# Offline guards for GitHub Actions pins. zizmor's ref-version-mismatch audit
# compares each SHA pin with the ref named in its comment. A branch comment
# such as `# main` drifts as soon as the branch moves, and file:line ignores in
# a zizmor config silently cover the wrong line once a workflow is edited.
# DevSecNinja/.github pins therefore name a release tag, and zizmor configs
# never ignore findings by line number.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    WORKFLOWS_DIR="${REPO_ROOT}/.github/workflows"
}

@test "zizmor configs contain no file:line ignores" {
    local config matches found=""
    for config in zizmor.yml zizmor.yaml .github/zizmor.yml .github/zizmor.yaml; do
        [ -f "${REPO_ROOT}/${config}" ] || continue
        matches="$(grep -nE "^[[:space:]]*-[[:space:]]*[\"']?[^[:space:]]+\\.ya?ml:[0-9]+" \
            "${REPO_ROOT}/${config}" || true)"
        [ -z "${matches}" ] || found+="${config}:"$'\n'"${matches}"$'\n'
    done
    if [ -n "${found}" ]; then
        printf 'line-number ignores:\n%s' "${found}"
        return 1
    fi
}

@test "DevSecNinja/.github SHA pins carry a release tag comment" {
    local pins bad workflows
    # YAML may quote the reference, and GitHub matches the owner and repo
    # case-insensitively, so neither may bypass the guard.
    local ref_re="^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*[\"']?DevSecNinja/\\.github/[^@[:space:]\"']+@[0-9a-f]{40}"
    local tag_re="@[0-9a-f]{40}[\"']?[[:space:]]+#[[:space:]]*v[0-9]+\\.[0-9]+\\.[0-9]+[[:space:]]*\$"
    shopt -s nullglob
    workflows=("${WORKFLOWS_DIR}"/*.yml "${WORKFLOWS_DIR}"/*.yaml)
    shopt -u nullglob
    [ "${#workflows[@]}" -gt 0 ]
    pins="$(grep -HniE "${ref_re}" "${workflows[@]}" || true)"
    [ -n "${pins}" ]
    bad="$(grep -viE "${tag_re}" <<<"${pins}" || true)"
    if [ -n "${bad}" ]; then
        printf 'pins without a # vX.Y.Z tag comment:\n%s\n' "${bad}"
        return 1
    fi
}
