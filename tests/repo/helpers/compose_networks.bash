#!/usr/bin/env bash
# Shared by the isolation tests: who joins a Docker network across stacks.

# network_members ROOT NETWORK prints "<stack>/<service>" for every service in
# ROOT/services/*/compose*.yaml that joins the Docker network named NETWORK,
# comma-separated and sorted. A Compose network key is resolved through its
# top-level "name" (aliases such as "key: {name: NETWORK, external: true}"),
# within the whole stack so an override file sees its base file's names, and
# every service keeps its stack, so a reused service name in another stack is
# reported as that stack's member.
network_members() {
    local root="$1" want="$2" dir stack f
    local names='(.networks // {}) | to_entries[] | .key + " " + (.value.name // .key)'
    # $s is a yq variable, not a shell expansion.
    # shellcheck disable=SC2016
    local pairs='(.services // {}) | to_entries[] | .key as $s
        | (.value.networks // [])
        | ((select(tag == "!!map") | keys | .[]), (select(tag == "!!seq") | .[]))
        | $s + " " + .'
    for dir in "${root}"/services/*/; do
        stack="$(basename "${dir}")"
        {
            for f in "${dir}"compose*.yaml; do
                [ -e "${f}" ] || continue
                yq -r "${names}" "${f}" | sed 's/^/N /'
            done
            for f in "${dir}"compose*.yaml; do
                [ -e "${f}" ] || continue
                yq -r "${pairs}" "${f}" | sed 's/^/S /'
            done
        } | awk -v want="${want}" -v stack="${stack}" '
            $1 == "N" { name[$2] = $3; next }
            { n = ($3 in name) ? name[$3] : $3; if (n == want) print stack "/" $2 }'
    done | sort -u | paste -sd, -
}
