#!/bin/bash
# Fails when a Compose service builds its image on the host (`build:`) without
# a local build exception in its service README, the text-block template in
# docs/ARCHITECTURE.md#image-selection-local-builds-by-exception. A block names
# the service on its `Build:` line and must state Status, Source, Reason,
# Impact, Exposure, Likelihood, Risk and an Expiry (or Proposed expiry) date
# that has not passed. A block whose service no longer uses `build:` fails too,
# so a retired exception cannot linger. Approval fields are not checked.
#
# Usage: check-local-builds.sh [services-dir]  (default: services)
# CHECK_LOCAL_BUILDS_TODAY=YYYY-MM-DD overrides today's date (UTC) for tests.

set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
services_dir="${1:-${root}/services}"
today="${CHECK_LOCAL_BUILDS_TODAY:-$(date -u +%Y-%m-%d)}"

if ! command -v yq >/dev/null 2>&1; then
    printf 'check-local-builds: yq is required (mise exec -- bash %s)\n' "$0" >&2
    exit 2
fi

shopt -s nullglob
status=0

fail() {
    printf '%s\n' "$1" >&2
    status=1
}

for app_dir in "${services_dir}"/*/; do
    app_dir="${app_dir%/}"
    readme="${app_dir}/README.md"

    # "<service><TAB><compose file>" for every service with a build: key,
    # including one inherited through a YAML anchor or merge key (<<: *x).
    builds=""
    for compose in "${app_dir}"/compose*.yaml "${app_dir}"/compose*.yml; do
        if ! found="$(yq -r 'explode(.) | .services // {} | to_entries | .[] | select((.value // {}) | has("build")) | .key' "${compose}")"; then
            fail "${compose}: yq could not parse the file"
            continue
        fi
        while IFS= read -r svc; do
            [[ -n "${svc}" ]] && builds+="${svc}"$'\t'"${compose}"$'\n'
        done <<<"${found}"
    done

    # "B<TAB><service><TAB><line>" per exception block and
    # "P<TAB><line><TAB><problem>" per incomplete field.
    blocks=""
    if [[ -f "${readme}" ]]; then
        blocks="$(awk -v today="${today}" '
            function check(   f, svc, expiry, d) {
                if (!("Build" in has)) return
                svc = val["Build"]
                sub(/[[:space:](].*/, "", svc)
                printf "B\t%s\t%d\n", svc, start
                split("Status Source Reason Impact Exposure Likelihood Risk", fields, " ")
                for (f = 1; f in fields; f++)
                    if (!(fields[f] in has) || val[fields[f]] == "")
                        printf "P\t%d\tmissing %s:\n", start, fields[f]
                if (val["Exposure"] != "" && val["Exposure"] !~ /^(isolated|private|public-gated|public-app-auth|public-open)([ ,;:(]|$)/)
                    printf "P\t%d\tExposure must start with a tier\n", start
                if (val["Likelihood"] != "" && tolower(val["Likelihood"]) !~ /^(low|medium|high)([ ,;:(]|$)/)
                    printf "P\t%d\tLikelihood must start with low, medium or high\n", start
                if (val["Risk"] != "" && tolower(val["Risk"]) !~ /^(low|medium|high)([ ,;:(]|$)/)
                    printf "P\t%d\tRisk must start with low, medium or high\n", start
                expiry = ("Expiry" in has) ? val["Expiry"] : val["Proposed expiry"]
                if (!match(expiry, /[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/)) {
                    printf "P\t%d\tmissing an Expiry: (or Proposed expiry:) date (YYYY-MM-DD)\n", start
                } else {
                    d = substr(expiry, RSTART, RLENGTH)
                    if (d < today)
                        printf "P\t%d\texpired on %s: renew it with the owner or remove the build\n", start, d
                }
            }
            /^```text[[:space:]]*$/ { inblock = 1; start = NR; delete has; delete val; next }
            inblock && /^```[[:space:]]*$/ { check(); inblock = 0; next }
            inblock && match($0, /^[A-Z][A-Za-z ]*:/) {
                key = substr($0, 1, RLENGTH - 1)
                rest = substr($0, RLENGTH + 1)
                sub(/^[[:space:]]+/, "", rest)
                sub(/[[:space:]]+$/, "", rest)
                has[key] = 1
                val[key] = rest
            }
            END { if (inblock) check() }
        ' "${readme}")"
    fi

    while IFS=$'\t' read -r svc compose; do
        [[ -n "${svc}" ]] || continue
        if [[ $'\n'"${blocks}" != *$'\nB\t'"${svc}"$'\t'* ]]; then
            fail "${compose}: service ${svc} uses build: without a local build exception in ${readme}"
        fi
    done <<<"${builds}"

    while IFS=$'\t' read -r kind a b; do
        case "${kind}" in
        B)
            if [[ $'\n'"${builds}" != *$'\n'"${a}"$'\t'* ]]; then
                fail "${readme}:${b}: local build exception for ${a}, which no longer uses build:; remove the block"
            fi
            ;;
        P) fail "${readme}:${a}: ${b}" ;;
        *) ;;
        esac
    done <<<"${blocks}"
done

if [[ "${status}" -ne 0 ]]; then
    printf 'Local builds need an exception: see docs/ARCHITECTURE.md#image-selection-local-builds-by-exception\n' >&2
fi
exit "${status}"
