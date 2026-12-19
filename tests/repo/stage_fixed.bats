#!/usr/bin/env bats
# Lefthook stage_fixed commands re-stage their fixes, so their scope and guards
# must hold in the staged configuration. Every config is read from the Git index
# (`git show :<path>`) so the result reflects what will be committed.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    SAFE_PATHS="${REPO_ROOT}/scripts/lefthook-safe-paths.sh"
}

staged() {
    git -C "${REPO_ROOT}" show ":$1"
}

# Prints the lines of one [pre-commit.commands.<name>] table in the staged .lefthook.toml.
lefthook_command() {
    staged .lefthook.toml | awk -v header="[pre-commit.commands.$1]" '
        $0 == header { found = 1; next }
        found && /^\[/ { exit }
        found { print }
    '
}

@test "dprint hook globs cover root-level and nested Markdown" {
    local glob
    glob="$(lefthook_command dprint | grep -E '^glob[[:space:]]*=')"
    # Lefthook's default matcher needs a directory for "**/", so root files need "*.md".
    [[ "${glob}" == *'"*.md"'* ]]
    [[ "${glob}" == *'"**/*.md"'* ]]
}

@test "dprint hook re-stages fixes and tolerates excluded-only commits" {
    local command
    command="$(lefthook_command dprint)"
    grep -qE '^stage_fixed[[:space:]]*=[[:space:]]*true' <<<"${command}"
    # A commit staging only dprint.json-excluded files makes dprint exit 14 without --allow-no-files.
    grep -qE '^run[[:space:]]*=.*dprint fmt --allow-no-files -- \{staged_files\}' <<<"${command}"
}

@test "docs dprint config excludes the docs/services symlinks" {
    command -v jq >/dev/null || skip "jq is required"
    # docs/ has its own dprint.json, which owns that subtree, so the exclude lives there.
    # Formatting a symlink placeholder (core.symlinks=false) appends a newline to its target.
    staged docs/dprint.json | jq -e '
        ((.excludes // []) | index("services/**")) != null
        and ((.includes // []) | index("services/**")) == null
    ' >/dev/null
}

@test "every stage_fixed command checks its paths before changing files" {
    local name names failures=""
    names="$(staged .lefthook.toml | sed -nE 's/^\[pre-commit\.commands\.([^]]+)\]$/\1/p')"
    for name in ${names}; do
        lefthook_command "${name}" | grep -qE '^stage_fixed[[:space:]]*=[[:space:]]*true' || continue
        lefthook_command "${name}" \
            | grep -qE '^run[[:space:]]*=[[:space:]]*"bash scripts/lefthook-safe-paths\.sh \{staged_files\} && ' \
            || failures+="${name}"$'\n'
    done
    if [ -n "${failures}" ]; then
        printf 'start these stage_fixed runs with "bash scripts/lefthook-safe-paths.sh {staged_files} && ":\n%s' "${failures}"
        return 1
    fi
}

@test "lefthook-safe-paths accepts ordinary paths" {
    run bash "${SAFE_PATHS}" README.md "docs/a b.md" services/app/compose.yaml
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
}

@test "lefthook-safe-paths rejects pathspec globs and magic" {
    local path
    for path in 'docs/a[1].md' 'a*.md' 'a?.md' ':top.md'; do
        run bash "${SAFE_PATHS}" README.md "${path}"
        [ "${status}" -eq 1 ]
        [[ "${output}" == *"rename ${path}:"* ]]
    done
}
