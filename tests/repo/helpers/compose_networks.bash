#!/usr/bin/env bash
# Shared by the isolation tests: who joins a Docker network across stacks.

# network_members ROOT NETWORK prints "<stack>/<service>" for every service in
# ROOT/services/*/compose*.yaml that joins the Docker network named NETWORK on
# any host, comma-separated and sorted. Each stack is evaluated per host
# variant: compose.yaml alone, and compose.yaml with each compose.<host>.yaml
# override (later files win, as in Compose). The result is the union:
# - a network key resolves through its top-level "name", so an alias such as
#   "key: {name: NETWORK, external: true}" counts;
# - a service without "networks" or "network_mode" in the variant joins the
#   implicit "default" network, which can be renamed too;
# - custom tags such as "networks: !override [...]" are read by node kind;
# - every service keeps its stack, so a reused service name in another stack
#   is reported as that stack's member;
# - a service with "network_mode: service:<member>" (same stack) or
#   "container:<member's container_name>" (any stack) shares that member's
#   network namespace and address, so it is reported too.
network_members() {
    local root="$1" want="$2" dir base override
    for dir in "${root}"/services/*/; do
        base="${dir}compose.yaml"
        if [ -e "${base}" ]; then
            _network_members_variant "${want}" "${dir}" "${base}"
        fi
        for override in "${dir}"compose.*.yaml; do
            [ -e "${override}" ] || continue
            if [ -e "${base}" ]; then
                _network_members_variant "${want}" "${dir}" "${base}" "${override}"
            else
                _network_members_variant "${want}" "${dir}" "${override}"
            fi
        done
    done | awk '
        $1 == "J" { member[$2] = 1 }
        $1 == "K" { cname[$3] = $2 }
        $1 == "P" { share[$2] = $3 }
        $1 == "C" { cshare[$2] = $3 }
        END {
            do {
                added = 0
                for (s in share)
                    if (!(s in member) && (share[s] in member)) { member[s] = 1; added = 1 }
                for (s in cshare)
                    if (!(s in member) && (cshare[s] in cname) && (cname[cshare[s]] in member)) { member[s] = 1; added = 1 }
            } while (added)
            for (s in member) print s
        }' | sort -u | paste -sd, -
}

# _network_members_variant NETWORK STACK_DIR FILE... evaluates one host
# variant made of FILE... in order.
_network_members_variant() {
    local want="$1" stack f
    stack="$(basename "$2")"
    shift 2
    local names='(.networks // {}) | to_entries[] | .key + " " + (.value.name // .key)'
    local services='(.services // {}) | keys | .[]'
    local modes='(.services // {}) | to_entries[] | select(.value.network_mode != null) | .key + " " + .value.network_mode'
    local cnames='(.services // {}) | to_entries[] | select(.value.container_name != null) | .key + " " + .value.container_name'
    # $s is a yq variable, not a shell expansion.
    # shellcheck disable=SC2016
    local pairs='(.services // {}) | to_entries[] | .key as $s
        | (.value.networks // [])
        | ((select(kind == "map") | keys | .[]), (select(kind == "seq") | .[]))
        | $s + " " + .'
    for f in "$@"; do
        yq -r "${names}" "${f}" | sed 's/^/N /'
        yq -r "${services}" "${f}" | sed 's/^/D /'
        yq -r "${modes}" "${f}" | sed 's/^/M /'
        yq -r "${cnames}" "${f}" | sed 's/^/K /'
        yq -r "${pairs}" "${f}" | sed 's/^/S /'
    done | awk -v want="${want}" -v stack="${stack}" '
        $1 == "N" { name[$2] = $3 }
        $1 == "D" { declared[$2] = 1 }
        $1 == "M" { moded[$2] = $3 }
        $1 == "K" { cname[$2] = $3 }
        $1 == "S" { joined[$2] = 1; pair[$2 " " $3] = 1 }
        END {
            for (s in declared)
                if (!(s in joined) && !(s in moded)) pair[s " default"] = 1
            for (p in pair) {
                split(p, f, " ")
                n = (f[2] in name) ? name[f[2]] : f[2]
                if (n == want) print "J " stack "/" f[1]
            }
            for (s in cname) print "K " stack "/" s " " cname[s]
            for (s in moded) {
                if (moded[s] ~ /^service:/) print "P " stack "/" s " " stack "/" substr(moded[s], 9)
                else if (moded[s] ~ /^container:/) print "C " stack "/" s " " substr(moded[s], 11)
            }
        }'
}
