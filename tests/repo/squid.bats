#!/usr/bin/env bats
# Every Squid domain allowlist in the repository matches the requested hostname
# only. Without -n, dstdomain falls back to a reverse-DNS lookup for an
# IP-literal request, so a public IP whose PTR record names an allowed host
# passes the allowlist.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
}

@test "squid: every dstdomain ACL sets -n" {
    local conf missing="" count=0
    while IFS= read -r -d '' conf; do
        grep -q '^http_port ' "${REPO_ROOT}/${conf}" || continue
        count=$((count + 1))
        missing+="$(awk -v f="${conf}" '$1 == "acl" && $3 == "dstdomain" && $4 != "-n" { print f ": " $0 }' "${REPO_ROOT}/${conf}")"
    done < <(git -C "${REPO_ROOT}" ls-files -z -- 'services/*.conf')
    [ "${count}" -gt 0 ]
    [ -z "${missing}" ] || {
        printf '%s\n' "${missing}"
        false
    }
}
