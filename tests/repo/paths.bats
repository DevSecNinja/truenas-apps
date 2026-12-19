#!/usr/bin/env bats
# Repository path guards, checked against the Git index so a pre-commit run
# sees the staged state and CI sees the checked-out commit.
#
# Symlinks: docs/services/*.md link to services/<app>/README.md for MkDocs.
# On a core.symlinks=false checkout they are plain text files holding the
# target path, so a formatter can append a newline that `git add` (or a
# hook's stage_fixed) then commits as a broken target.
#
# Pathspec globs: Lefthook's stage_fixed re-stages files with
# `git add --force -- <paths>`, which expands *, ? and [ as globs and reads a
# leading : as pathspec magic. A path like that could stage unrelated changes.
# scripts/lefthook-safe-paths.sh blocks them at commit time; this catches any
# that reach the tree another way.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
}

# Prints "<mode> <blob> <path>" for every index entry.
index_entries() {
    local entry meta path
    while IFS= read -r -d '' entry; do
        meta="${entry%%$'\t'*}"
        path="${entry#*$'\t'}"
        printf '%s %s\n' "${meta% *}" "${path}"
    done < <(git -C "${REPO_ROOT}" ls-files -s -z)
}

# Sets BLOB_CONTENT to a blob's exact content. A variable, not stdout, because
# command substitution would strip the trailing newline this suite looks for.
read_blob() {
    BLOB_CONTENT="$(
        git -C "${REPO_ROOT}" cat-file blob "$1"
        printf x
    )"
    BLOB_CONTENT="${BLOB_CONTENT%x}"
}

# Resolves a relative link target against the link's directory.
resolve_link() {
    local link_dir=$1 target=$2 part
    local -a parts=() out=()
    [ "${link_dir}" = "." ] && link_dir=""
    IFS=/ read -r -a parts <<<"${link_dir:+${link_dir}/}${target}"
    for part in "${parts[@]}"; do
        case "${part}" in
            "" | .) ;;
            ..)
                [ "${#out[@]}" -gt 0 ] || return 1
                unset 'out[${#out[@]}-1]'
                ;;
            *) out+=("${part}") ;;
        esac
    done
    local IFS=/
    printf '%s' "${out[*]}"
}

@test "symlink targets have no line breaks and resolve to a tracked file" {
    local mode blob path target resolved failures=""
    declare -A tracked=()
    while read -r mode blob path; do
        [ "${mode}" = "120000" ] || tracked["${path}"]=1
    done < <(index_entries)
    while read -r mode blob path; do
        [ "${mode}" = "120000" ] || continue
        read_blob "${blob}"
        target="${BLOB_CONTENT}"
        if [[ "${target}" == *$'\n'* || "${target}" == *$'\r'* ]]; then
            failures+="${path}: target contains a line break"$'\n'
            continue
        fi
        if [[ "${target}" == /* ]] || ! resolved="$(resolve_link "$(dirname "${path}")" "${target}")" \
            || [ -z "${tracked[${resolved}]:-}" ]; then
            failures+="${path}: target ${target} is not a tracked file"$'\n'
        fi
    done < <(index_entries)
    if [ -n "${failures}" ]; then
        printf 'broken symlinks (recreate with scripts/generate-docs-symlinks.sh):\n%s' "${failures}"
        return 1
    fi
}

@test "docs/services pages are symlinks to their service README" {
    local mode blob path name target count=0 failures=""
    while read -r mode blob path; do
        [[ "${path}" == docs/services/* ]] || continue
        count=$((count + 1))
        name="${path#docs/services/}"
        name="${name%.md}"
        if [ "${mode}" != "120000" ]; then
            failures+="${path}: mode ${mode}, expected symlink 120000"$'\n'
            continue
        fi
        read_blob "${blob}"
        target="${BLOB_CONTENT}"
        if [ "${target}" != "../../services/${name}/README.md" ]; then
            failures+="${path}: target ${target@Q}, expected ../../services/${name}/README.md"$'\n'
        fi
    done < <(index_entries)
    [ "${count}" -gt 0 ]
    if [ -n "${failures}" ]; then
        printf 'docs/services entries must be generated symlinks:\n%s' "${failures}"
        return 1
    fi
}

@test "staged changes keep existing symlinks intact" {
    git -C "${REPO_ROOT}" rev-parse --verify --quiet HEAD >/dev/null || skip "no HEAD commit"
    local meta path old_mode new_mode old_blob new_blob status failures=""
    while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
        read -r old_mode new_mode old_blob new_blob status <<<"${meta#:}"
        [ "${old_mode}" = "120000" ] || continue
        [ "${status}" = "D" ] && continue
        if [ "${new_mode}" != "120000" ]; then
            failures+="${path}: symlink changed to mode ${new_mode}"$'\n'
        elif [ "${new_blob}" != "${old_blob}" ]; then
            failures+="${path}: symlink target changed"$'\n'
        fi
    done < <(git -C "${REPO_ROOT}" diff --cached --raw --no-renames --no-abbrev -z HEAD)
    if [ -n "${failures}" ]; then
        printf 'staged symlink changes (restore with git checkout HEAD -- <path>):\n%s' "${failures}"
        return 1
    fi
}

@test "tracked paths contain no pathspec glob characters or leading colon" {
    local path found=""
    while IFS= read -r -d '' path; do
        [[ "${path}" == :* || "${path}" == *[\*\?\[]* ]] && found+="${path}"$'\n'
    done < <(git -C "${REPO_ROOT}" ls-files -z)
    if [ -n "${found}" ]; then
        printf 'rename these; lefthook stage_fixed would read them as git pathspec patterns:\n%s' "${found}"
        return 1
    fi
}
