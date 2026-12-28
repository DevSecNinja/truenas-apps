#!/bin/bash
# Checks the proposed and approved image vulnerability exceptions recorded in
# service READMEs (the text-block template in
# docs/ARCHITECTURE.md#exception-risk-statements). Every proposed block
# (`Status: PROPOSED...` with an `Image:` line), and every approved block that
# uses any template field, must state Impact, Exposure, Reachability,
# Exploitation, Likelihood and Risk. Exposure must start with a tier from
# scripts/image-exposure.sh; Likelihood and Risk with low, medium or high.
# Approved blocks recorded before the template keep their format until renewal.
# Approval fields are not checked. Agents fill them in only from the owner's
# explicit chat decision, quoted verbatim with its date.
#
# Usage: check-exception-statements.sh [README...]  (default: services/*/README.md)

set -euo pipefail

if [[ "$#" -eq 0 ]]; then
    root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    set -- "${root}"/services/*/README.md
fi

status=0
for readme in "$@"; do
    [[ -f "${readme}" ]] || continue
    # Prints "<line>: <problem>" for every incomplete exception block.
    problems="$(awk '
        function check(   f, n) {
            if (!(has["Status"] && has["Image"])) return
            # Proposals use the full template. A block approved before the
            # template, with none of its fields, keeps its format until renewal.
            n = ("Impact" in has) + ("Exposure" in has) + ("Reachability" in has) + ("Exploitation" in has) + ("Likelihood" in has) + ("Risk" in has)
            if (toupper(val["Status"]) !~ /^PROPOSED/ && n == 0) return
            split("Impact Exposure Reachability Exploitation Likelihood Risk", fields, " ")
            for (f = 1; f in fields; f++)
                if (!(fields[f] in has) || val[fields[f]] == "")
                    printf "%d: missing %s:\n", start, fields[f]
            if (val["Exposure"] != "" && val["Exposure"] !~ /^(isolated|private|public-gated|public-app-auth|public-open)([ ,;:(]|$)/)
                printf "%d: Exposure must start with a tier\n", start
            if (val["Exploitation"] != "" && !(val["Exploitation"] ~ /KEV/ && val["Exploitation"] ~ /EPSS/ && val["Exploitation"] ~ /\([0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\)/))
                printf "%d: Exploitation must state KEV and EPSS with the date checked (YYYY-MM-DD)\n", start
            if (val["Likelihood"] != "" && tolower(val["Likelihood"]) !~ /^(low|medium|high)([ ,;:(]|$)/)
                printf "%d: Likelihood must start with low, medium or high\n", start
            if (val["Risk"] != "" && tolower(val["Risk"]) !~ /^(low|medium|high)([ ,;:(]|$)/)
                printf "%d: Risk must start with low, medium or high\n", start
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
        # A fenced block may end at end of file.
        END { if (inblock) check() }
    ' "${readme}")"
    if [[ -n "${problems}" ]]; then
        while IFS= read -r line; do
            printf '%s:%s\n' "${readme}" "${line}" >&2
        done <<<"${problems}"
        status=1
    fi
done

if [[ "${status}" -ne 0 ]]; then
    printf 'Exception blocks must state impact, likelihood and risk: see docs/ARCHITECTURE.md#exception-risk-statements\n' >&2
fi
exit "${status}"
