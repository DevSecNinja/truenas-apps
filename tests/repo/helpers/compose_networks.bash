#!/usr/bin/env bash
# Shared by the isolation tests: who joins a Docker network across stacks.

# network_members ROOT NETWORK prints "<stack>/<service>" for every service in
# ROOT/services/*/compose*.yaml that joins the Docker network named NETWORK,
# comma-separated and sorted. All compose files of a stack (base and
# overrides) are read together:
# - a network key resolves through its top-level "name", so an alias such as
#   "key: {name: NETWORK, external: true}" counts;
# - a service without "networks" or "network_mode" in any of the stack's
#   files joins the implicit "default" network, which can be renamed too;
# - every service keeps its stack, so a reused service name in another stack
#   is reported as that stack's member.
network_members() {
    local root="$1" want="$2" dir stack f
    local names='(.networks // {}) | to_entries[] | .key + " " + (.value.name // .key)'
    local services='(.services // {}) | keys | .[]'
    local modes='(.services // {}) | to_entries[] | select(.value.network_mode != null) | .key'
    # $s is a yq variable, not a shell expansion.
    # shellcheck disable=SC2016
    local pairs='(.services // {}) | to_entries[] | .key as $s
        | (.value.networks // [])
        | ((select(tag == "!!map") | keys | .[]), (select(tag == "!!seq") | .[]))
        | $s + " " + .'
    for dir in "${root}"/services/*/; do
        stack="$(basename "${dir}")"
        for f in "${dir}"compose*.yaml; do
            [ -e "${f}" ] || continue
            yq -r "${names}" "${f}" | sed 's/^/N /'
            yq -r "${services}" "${f}" | sed 's/^/D /'
            yq -r "${modes}" "${f}" | sed 's/^/M /'
            yq -r "${pairs}" "${f}" | sed 's/^/S /'
        done | awk -v want="${want}" -v stack="${stack}" '
            $1 == "N" { name[$2] = $3 }
            $1 == "D" { declared[$2] = 1 }
            $1 == "M" { moded[$2] = 1 }
            $1 == "S" { joined[$2] = 1; pair[$2 " " $3] = 1 }
            END {
                for (s in declared)
                    if (!(s in joined) && !(s in moded)) pair[s " default"] = 1
                for (p in pair) {
                    split(p, f, " ")
                    n = (f[2] in name) ? name[f[2]] : f[2]
                    if (n == want) print stack "/" f[1]
                }
            }'
    done | sort -u | paste -sd, -
}
