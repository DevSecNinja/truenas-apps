#!/usr/bin/env bash
#
# Runs a lefthook formatter command that has `stage_fixed = true`. Synced by
# config-sync from DevSecNinja/.github; the convention is documented in
# config-sync/templates/README.md#formatter-hooks-and-stage_fixed there.
#
#   run = "bash scripts/lefthook-stage-fixed.sh 'mise exec -- dprint fmt --' {staged_files}"
#   stage_fixed = true
#
# Arg 1: the formatter command as one string. It is split on whitespace and
# never evaluated, so it can't hold quotes or shell syntax. End it with `--`
# when the tool accepts it, so a path starting with `-` isn't read as an option.
# Other args: the paths to format.
#
# stage_fixed re-stages the paths with `git add -- <paths>`, which is why:
# - It fails, before anything is formatted, on a path that Git reads as a
#   pathspec pattern even after `--` (`*`, `?`, `[`, `\` or a leading `:`):
#   re-staging it could stage unrelated changes. A failed command stages nothing.
# - It leaves out symlinks: mode 120000 in the index, or a symlink in the
#   working tree, the path itself or one of its parent directories. With
#   core.symlinks=false a symlink is a plain text file holding its target, and
#   a formatter that appends a newline would get a broken target committed. A
#   symlink in the working tree (with symlinks on, or a staged file or
#   directory replaced by an unstaged link) would have the formatter follow it
#   and rewrite its target, which can be outside the repository.
# It runs nothing when no path is left, because formatters such as dprint and
# yamlfmt format the whole repository when they get no paths.
# It runs under Bash 3.2, the /bin/bash on macOS.

set -euo pipefail

if [ "$#" -lt 1 ] || [ -z "${1//[[:space:]]/}" ]; then
    echo "usage: lefthook-stage-fixed.sh '<command>' <path>..." >&2
    exit 2
fi
read -r -a command <<<"$1"
shift

status=0
for path in "$@"; do
    case "${path}" in
    :* | *[\*\?\[\\]*)
        printf 'lefthook-stage-fixed: rename %s: git would read it as a pathspec pattern\n' "${path}" >&2
        status=1
        ;;
    *) ;;
    esac
done
[ "${status}" -eq 0 ] || exit "${status}"
[ "$#" -gt 0 ] || exit 0

# Plain arrays and string comparison only: macOS ships Bash 3.2, which has no
# associative arrays and treats an empty "${array[@]}" as unbound under set -u.
symlinks=()
while IFS= read -r -d '' entry; do
    if [ "${entry%% *}" = "120000" ]; then
        symlinks+=("${entry#*$'\t'}")
    fi
done < <(GIT_LITERAL_PATHSPECS=1 git ls-files --stage -z -- "$@")

# True when $1 or one of its parent directories is a symlink in the working
# tree: the formatter would follow it and could write outside the repository.
through_symlink() {
    local current="$1"
    while [ -n "${current}" ]; do
        [ ! -L "${current}" ] || return 0
        case "${current}" in
        */*) current="${current%/*}" ;;
        *) current="" ;;
        esac
    done
    return 1
}

paths=()
for path in "$@"; do
    is_symlink=0
    if through_symlink "${path}"; then
        is_symlink=1
    fi
    for symlink in ${symlinks[@]+"${symlinks[@]}"}; do
        if [ "${symlink}" = "${path}" ]; then
            is_symlink=1
            break
        fi
    done
    [ "${is_symlink}" -eq 1 ] || paths+=("${path}")
done
[ "${#paths[@]}" -gt 0 ] || exit 0

exec "${command[@]}" "${paths[@]}"
