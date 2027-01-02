#!/bin/bash
# Called by .github/workflows/lint.yml (healthcheck-binaries job) on pull
# requests that change an image: line. For each service in
# services/*/compose.yaml whose image differs from BASE (default origin/main),
# lists the new image's files with crane and fails when a program its
# healthcheck runs is missing. jgraph/drawio 33.0.3 dropped wget, which our
# healthcheck ran, and the container went unhealthy after deploy (#1973).
#
# A CMD test runs its first word. A CMD-SHELL test runs /bin/sh and the first
# word of each command (split on ; && || | outside quotes); shell builtins and
# VAR=value prefixes are skipped. A word with $, quotes or backticks, or a
# command with a backslash escape, can't be checked statically and is
# reported, as is an image crane can't read (dhi.io needs a login). A bare
# name is looked up in the image's PATH and the usual bin and sbin
# directories, an absolute /bin or /sbin path also under merged /usr.
set -euo pipefail

BUILTINS=" : . [ [[ cd command echo eval exit export false printf read set test true type "
BIN_DIRS=(bin sbin usr/bin usr/sbin usr/local/bin usr/local/sbin)

# Prints the programs a Compose healthcheck test (JSON) runs, one per line.
# A word that can't be checked statically is prefixed with "?".
healthcheck_programs() {
    local -a test words
    local segment word
    mapfile -t test < <(jq -r 'if type == "string" then "CMD-SHELL", . else .[] end' <<<"$1")
    case "${test[0]:-NONE}" in
    CMD)
        word="${test[1]:-}"
        # Compose interpolates ${VAR} at deploy time; its value is unknown here.
        [[ -n "${word}" && "${word}" != *[\$\'\"\`]* ]] || word="?${word}"
        printf '%s\n' "${word}"
        ;;
    CMD-SHELL)
        printf '/bin/sh\n'
        # Escaped quotes defeat the quote handling below; don't guess.
        if [[ "${test[*]:1}" == *\\* ]]; then
            printf '?%s\n' "${test[*]:1}"
            return
        fi
        # The sed empties quoted strings before splitting, so an operator inside
        # one (grep -E 'A|B') doesn't split the command.
        while IFS= read -r segment; do
            read -ra words <<<"${segment}"
            for word in "${words[@]}"; do
                [[ ! "${word}" =~ ^[A-Za-z_][A-Za-z0-9_]*= && "${word}" != exec ]] || continue
                [[ "${BUILTINS}" != *" ${word} "* ]] || break
                [[ "${word}" != *[\$\'\"\`]* ]] || word="?${word}"
                printf '%s\n' "${word}"
                break
            done
        done < <(sed -E "s/'[^']*'/''/g; s/\"[^\"]*\"/\"\"/g; s/(\|\||&&|[;|])/\n/g" <<<"${test[*]:1}")
        ;;
    *) ;; # NONE, or no test: nothing runs.
    esac
}

# Succeeds when the file list (paths without a leading /) has PROGRAM. A bare
# name is also looked up in IMAGE_PATH, the image's colon-separated PATH.
image_has() {
    local listing="$1" program="$2" dir patterns=() path_dirs=()
    if [[ "${program}" == /bin/* || "${program}" == /sbin/* ]]; then
        # Merged /usr: /bin/sh is usr/bin/sh behind a bin -> usr/bin symlink.
        patterns=(-e "${program#/}" -e "usr/${program#/}")
    elif [[ "${program}" == /* ]]; then
        patterns=(-e "${program#/}")
    else
        IFS=: read -ra path_dirs <<<"${3:-}"
        for dir in "${BIN_DIRS[@]}" "${path_dirs[@]}"; do
            dir="${dir#/}"
            [[ -z "${dir}" ]] || patterns+=(-e "${dir%/}/${program}")
        done
    fi
    grep -qxF "${patterns[@]}" "${listing}"
}

main() {
    local base file service image program image_path failed=0
    base="$(git merge-base "${1:-origin/main}" HEAD)"
    # Global, so the EXIT trap still sees it after main returns.
    tmp="$(mktemp -d)"
    trap 'rm -rf -- "${tmp}"' EXIT
    while IFS= read -r file; do
        [[ -f "${file}" ]] || continue
        yq -o=json '.services // {}' "${file}" >"${tmp}/head.json"
        git show "${base}:${file}" 2>/dev/null | yq -o=json '.services // {}' >"${tmp}/base.json" || echo '{}' >"${tmp}/base.json"
        while IFS=$'\t' read -r service image; do
            if ! crane export "${image}" - 2>"${tmp}/crane.err" | tar -t 2>/dev/null | sed 's|^\./||; s|/$||' >"${tmp}/files"; then
                echo "::warning::${service}: healthcheck not checked, crane could not read ${image%@*}: $(tail -n1 "${tmp}/crane.err")"
                continue
            fi
            # No Compose file here overrides PATH, so the image's own PATH applies.
            image_path="$(crane config "${image}" 2>/dev/null |
                jq -r '.config.Env[]? | select(startswith("PATH=")) | ltrimstr("PATH=")' 2>/dev/null)" || image_path=""
            while IFS= read -r program; do
                if [[ "${program}" == \?* ]]; then
                    echo "::warning::${service}: healthcheck word ${program#\?} can't be checked statically"
                elif ! image_has "${tmp}/files" "${program}" "${image_path}"; then
                    echo "::error::${service}: healthcheck uses ${program}, which is not in ${image%@*}"
                    failed=1
                else
                    echo "${service}: ${program} found in ${image%@*}"
                fi
            done < <(healthcheck_programs "$(jq -c --arg s "${service}" '.[$s].healthcheck.test' "${tmp}/head.json")" | sort -u)
        done < <(jq -r --slurpfile base "${tmp}/base.json" 'to_entries[]
            | select(.value.image and .value.healthcheck.test and .value.healthcheck.disable != true
                and .value.image != $base[0][.key].image) | [.key, .value.image] | @tsv' "${tmp}/head.json")
    done < <(git diff --name-only "${base}" HEAD -- 'services/*/compose.yaml')
    return "${failed}"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
