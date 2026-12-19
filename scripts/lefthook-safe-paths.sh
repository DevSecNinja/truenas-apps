#!/usr/bin/env bash
# Rejects staged paths that are unsafe for Lefthook's stage_fixed, which
# re-stages fixes with `git add --force -- <paths>`. Git expands *, ? and [ in
# a pathspec as globs and reads a leading : as pathspec magic, even after --,
# so such a path could stage unrelated changes. Run it in front of every
# stage_fixed command: a rejected path is then neither formatted nor re-staged.
#
# Usage: bash scripts/lefthook-safe-paths.sh <path>...
set -euo pipefail

status=0
for path in "$@"; do
    case "${path}" in
    :* | *[\*\?\[]*)
        printf 'lefthook-safe-paths: rename %s: git would read it as a pathspec pattern\n' "${path}" >&2
        status=1
        ;;
    *) ;;
    esac
done
exit "${status}"
