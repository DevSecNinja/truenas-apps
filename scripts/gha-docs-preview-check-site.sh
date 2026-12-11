#!/usr/bin/env bash
# Bounds the static site that a pull request documentation build hands to the
# trusted preview publisher (.github/workflows/docs-preview-build.yml).
#
# Usage:
#   bash scripts/gha-docs-preview-check-site.sh SITE_DIR
#
# The site must hold index.html at its root and only regular files and
# directories (no symlinks, devices or sockets), within the file count and size
# limits. The defaults match the central Pages preview publisher
# (DevSecNinja/.github pages-preview-publish.yml), so a site that passes here
# is not refused for its size there. Override them with MAX_FILES,
# MAX_FILE_BYTES and MAX_TOTAL_BYTES.
set -euo pipefail

site_dir="${1:-}"
max_files="${MAX_FILES:-20000}"
max_file_bytes="${MAX_FILE_BYTES:-26214400}"
max_total_bytes="${MAX_TOTAL_BYTES:-524288000}"

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

[[ -n "${site_dir}" ]] || fail "usage: $0 SITE_DIR"
[[ -d "${site_dir}" ]] || fail "site directory not found: ${site_dir}"

for limit in "${max_files}" "${max_file_bytes}" "${max_total_bytes}"; do
    [[ "${limit}" =~ ^[0-9]+$ ]] || fail "limits must be non-negative integers, got: ${limit}"
done

[[ -f "${site_dir}/index.html" && ! -L "${site_dir}/index.html" ]] || fail "the site has no index.html at its root"

non_regular="$(find "${site_dir}" ! -type f ! -type d -print -quit)"
[[ -z "${non_regular}" ]] || fail "only regular files and directories are allowed, found: ${non_regular}"

read -r files total_bytes largest_bytes < <(
    find "${site_dir}" -type f -printf '%s\n' |
        awk '{ n++; total += $1; if ($1 > largest) largest = $1 } END { printf "%d %d %d\n", n, total, largest }'
)

((files <= max_files)) || fail "the site has ${files} files, more than the limit of ${max_files}"
((largest_bytes <= max_file_bytes)) || fail "the largest file is ${largest_bytes} bytes, more than the limit of ${max_file_bytes}"
((total_bytes <= max_total_bytes)) || fail "the site is ${total_bytes} bytes, more than the limit of ${max_total_bytes}"

echo "Docs preview site: ${files} files, ${total_bytes} bytes, largest file ${largest_bytes} bytes."
