#!/usr/bin/env bats
# The dprint pre-commit hook re-stages its fixes (stage_fixed), so its scope
# must match what CI's `dprint check` covers and must skip files it would damage.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
}

# Prints the lines of one [pre-commit.commands.<name>] table in .lefthook.toml.
lefthook_command() {
    awk -v header="[pre-commit.commands.$1]" '
        $0 == header { found = 1; next }
        found && /^\[/ { exit }
        found { print }
    ' "${REPO_ROOT}/.lefthook.toml"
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
    # A commit staging only dprint.json-excluded files makes dprint exit 14 without this.
    grep -qE '^run[[:space:]]*=.*dprint fmt --allow-no-files -- \{staged_files\}' <<<"${command}"
}

@test "dprint config excludes the docs/services symlinks" {
    # docs/ has its own dprint.json, which owns that subtree, so the exclude lives there.
    # Formatting a symlink placeholder (core.symlinks=false) appends a newline to its target.
    grep -qF '"services/**"' "${REPO_ROOT}/docs/dprint.json"
}
