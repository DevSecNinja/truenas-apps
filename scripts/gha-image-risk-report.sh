#!/bin/bash
# Non-blocking image risk report for the weekly Trivy scan. Called by
# scripts/gha-trivy-image-scan.sh; policy in
# docs/ARCHITECTURE.md#image-risk-report.
#
# Usage: gha-image-risk-report.sh EXPOSURE_JSON [IMAGE TRIVY_JSON]...
#
# EXPOSURE_JSON is the output of scripts/image-exposure.sh. Each TRIVY_JSON is
# a HIGH,CRITICAL scan of IMAGE without --ignore-unfixed, run with
# --show-suppressed. The report lists every CRITICAL, fixed or not, and every
# HIGH that is in the CISA KEV catalog or has an EPSS score at or above
# EPSS_THRESHOLD. Each row gets a likelihood from the image's exposure tier and
# its exploitation evidence. It also checks that every .trivyignore.yaml entry
# that suppressed a finding declares an exposure at least as high as the
# image's derived tier.
#
# The report never fails the scan. A feed that cannot be fetched is reported
# as unavailable and raises a warning. Output goes to $GITHUB_STEP_SUMMARY, or
# stdout outside GitHub Actions.

set -euo pipefail

_RISK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KEV_URL="${KEV_URL:-https://www.cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json}"
EPSS_URL="${EPSS_URL:-https://api.first.org/data/v1/epss}"
EPSS_THRESHOLD="${EPSS_THRESHOLD:-0.1}"
IGNOREFILE="${IGNOREFILE:-${_RISK_DIR}/../.trivyignore.yaml}"

if [[ "$#" -lt 1 || $((($# - 1) % 2)) -ne 0 ]]; then
    printf 'Usage: %s EXPOSURE_JSON [IMAGE TRIVY_JSON]...\n' "$0" >&2
    exit 2
fi
exposure="$1"
shift

# The summary goes to fd 3: appending to /dev/stdout fails when stdout is a pipe.
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    exec 3>>"${GITHUB_STEP_SUMMARY}"
else
    exec 3>&1
fi

tmp="$(mktemp -d)"
trap 'rm -rf -- "${tmp}"' EXIT

fetch() {
    curl -fsSL --retry 3 --retry-delay 5 --max-time 60 "$1"
}

# Findings and .trivyignore.yaml suppressions, one JSON object per line.
: >"${tmp}/findings.jsonl"
: >"${tmp}/ignored.jsonl"
while [[ "$#" -gt 0 ]]; do
    jq -c --arg image "$1" '
        .Results[]? | .Vulnerabilities[]?
        | {image: $image, id: .VulnerabilityID, severity: .Severity,
           status: (.Status // ""), fixed: (.FixedVersion // ""),
           pkg: .PkgName, installed: .InstalledVersion}' "$2" >>"${tmp}/findings.jsonl"
    jq -c --arg image "$1" '
        .Results[]? | . as $result | .ExperimentalModifiedFindings[]? | select(.Status == "ignored")
        | {image: $image, id: .Finding.VulnerabilityID, pkg: .Finding.PkgName,
           path: (.Finding.PkgPath // (if $result.Class == "lang-pkgs" then $result.Target else "" end)),
           target: ($result.Target // ""), purl: (.Finding.PkgIdentifier.PURL // "")}' \
        "$2" >>"${tmp}/ignored.jsonl"
    shift 2
done

mapfile -t cves < <(jq -r 'select(.id | test("^CVE-[0-9]{4}-[0-9]+$")) | .id' "${tmp}/findings.jsonl" | sort -u)

kev_status="ok"
if fetch "${KEV_URL}" >"${tmp}/kev-raw.json" 2>"${tmp}/kev.err" &&
    jq -e '(.vulnerabilities | length) > 0' "${tmp}/kev-raw.json" >/dev/null 2>&1; then
    jq '.vulnerabilities | map({key: .cveID, value: {added: .dateAdded,
        ransomware: (.knownRansomwareCampaignUse == "Known")}}) | from_entries' \
        "${tmp}/kev-raw.json" >"${tmp}/kev.json"
else
    kev_status="unavailable"
    printf '{}\n' >"${tmp}/kev.json"
    echo "::warning::CISA KEV catalog unavailable; the image risk report has no KEV data"
fi

# FIRST answers up to 100 CVEs per request.
epss_status="ok"
printf '{}\n' >"${tmp}/epss.json"
for ((i = 0; i < ${#cves[@]}; i += 100)); do
    batch="$(printf '%s,' "${cves[@]:i:100}")"
    if fetch "${EPSS_URL}?cve=${batch%,}" >"${tmp}/epss-batch.json" 2>"${tmp}/epss.err" &&
        jq -e '.data | type == "array"' "${tmp}/epss-batch.json" >/dev/null 2>&1; then
        jq -s '.[0] + (.[1].data | map({key: .cve, value: {score: (.epss | tonumber),
            percentile: (.percentile | tonumber)}}) | from_entries)' \
            "${tmp}/epss.json" "${tmp}/epss-batch.json" >"${tmp}/epss-merged.json"
        mv "${tmp}/epss-merged.json" "${tmp}/epss.json"
    else
        epss_status="incomplete"
    fi
done
if [[ "${epss_status}" != "ok" ]]; then
    echo "::warning::FIRST EPSS scores incomplete; some image risk report rows have no EPSS score"
fi

if [[ -f "${IGNOREFILE}" ]]; then
    # Read through stdin: mise runs from this directory, so relative paths break.
    (cd "${_RISK_DIR}" && mise exec -- yq -o=json '.vulnerabilities // []' -) <"${IGNOREFILE}" >"${tmp}/ignorefile.json"
else
    printf '[]\n' >"${tmp}/ignorefile.json"
fi

# shellcheck disable=SC2016 # jq program, not shell expansions.
program='
def tiers: ["isolated", "private", "public-gated", "public-app-auth", "public-open"];
def rank: . as $t | if $t == "unknown" then 4 else (tiers | index($t)) // 4 end;
def levels: ["Low", "Medium", "High"];
# Likelihood by exposure tier and exploitation evidence (kev, epss, none).
def likelihood($tier; $evidence):
  {
    "isolated":        {"kev": "Low",    "epss": "Low",    "none": "Low"},
    "private":         {"kev": "Medium", "epss": "Low",    "none": "Low"},
    "public-gated":    {"kev": "Medium", "epss": "Medium", "none": "Low"},
    "public-app-auth": {"kev": "High",   "epss": "Medium", "none": "Medium"},
    "public-open":     {"kev": "High",   "epss": "High",   "none": "Medium"}
  }[if $tier == "unknown" then "public-open" else $tier end][$evidence];

($exposure[0] // []) as $exp
| ($kev[0]) as $kev
| ($epss[0]) as $epss
| ($threshold | tonumber) as $thr
| ($exp | group_by(.image) | map({key: .[0].image, value: {
      tier: (map(.tier) | max_by(rank)),
      containers: (map("\(.host):\(.app)/\(.service)") | unique)}}) | from_entries) as $byimage
| def image_tier($img): $byimage[$img].tier // "unknown";

[ $findings[]
  | . as $f
  | ($kev[$f.id]) as $k
  | ($epss[$f.id]) as $e
  | (if $k != null then "kev" elif ($e.score // 0) >= $thr then "epss" else "none" end) as $evidence
  | select($f.severity == "CRITICAL" or ($f.severity == "HIGH" and $evidence != "none"))
  | image_tier($f.image) as $tier
  | $f + {tier: $tier, evidence: $evidence, kev: $k, epss: $e,
          likelihood: likelihood($tier; $evidence),
          containers: ($byimage[$f.image].containers // [])}
]
| group_by([.image, .id])
# The CRITICAL occurrence represents the group, and an unfixed CRITICAL
# package keeps the row unfixed even when sibling packages have a fix.
| map((sort_by(if .severity == "CRITICAL" then 0 else 1 end) | .[0]) + {
    packages: (map("\(.pkg) \(.installed)") | unique),
    fixed: (map(.fixed | select(. != "")) | unique | join(", ")),
    unfixed_pkgs: (map(select(.fixed == "") | .pkg) | unique),
    unfixed_critical: any(.[]; .severity == "CRITICAL" and .fixed == ""),
    status: (map(.status) | unique | join(", "))})
| sort_by([-(.likelihood as $l | levels | index($l)), (if .kev then 0 else 1 end),
           -(.tier | rank), -(.epss.score // 0), .id, .image]) as $rows

| [ $ignored[] as $s
    | image_tier($s.image) as $tier
    # Only live entries count. Trivy matches paths against the package path or
    # the result target, and purls against the package URL.
    | [$ignorefile[0][]
        | select(.id == $s.id and ((.expired_at // "9999-12-31") | tostring) >= $today)
        | select(((.paths // []) | length == 0
                  or any(.[]; . == $s.path or . == $s.target))
             and ((.purls // []) | length == 0 or any(.[]; . == $s.purl)))] as $entries
    | ([$entries[].likelihood.exposure // empty] | max_by(rank)) as $declared
    # Entries recorded before the structured fields state impact and
    # likelihood in their statement text; they carry no tier to compare.
    | (any($entries[]; .likelihood == null
           and ((.statement // "") | test("Impact") and test("Likelihood")))) as $prose
    | $s + {tier: $tier, declared: ($declared // (if $prose then "statement text" else "missing" end)),
            result: (if $declared != null then
                       (if ($declared | rank) >= ($tier | rank) then "ok" else "under-declared" end)
                     elif $prose then "statement only"
                     else "missing exposure" end)}
  ] | unique_by([.image, .id, .path]) as $checks

| {rows: $rows, checks: $checks}
'

jq -n \
    --slurpfile exposure "${exposure}" \
    --slurpfile kev "${tmp}/kev.json" \
    --slurpfile epss "${tmp}/epss.json" \
    --slurpfile findings "${tmp}/findings.jsonl" \
    --slurpfile ignored "${tmp}/ignored.jsonl" \
    --slurpfile ignorefile "${tmp}/ignorefile.json" \
    --arg threshold "${EPSS_THRESHOLD}" \
    --arg today "${TODAY:-$(date -u +%Y-%m-%d)}" \
    "${program}" >"${tmp}/report.json"

# Markdown table rows; every cell has pipes escaped and newlines folded.
# shellcheck disable=SC2016 # jq program, not shell expansions.
rows="$(jq -r '
    def cell: tostring | gsub("\\|"; "\\|") | gsub("\n"; " ");
    def list: if length > 3 then (.[:3] | join(", ")) + ", +\(length - 3) more" else join(", ") end;
    .rows[] | [
      .likelihood, .tier, .image, .id, .severity,
      (if .fixed == "" then "none (\(.status))"
       elif (.unfixed_pkgs | length) > 0 then "\(.fixed); none for \(.unfixed_pkgs | join(", "))"
       else .fixed end),
      (if .kev then "yes, \(.kev.added)" + (if .kev.ransomware then ", ransomware" else "" end) else "no" end),
      (if .epss then "\(.epss.score * 1000 | round / 1000) (p\(.epss.percentile * 100 | round))" else "n/a" end),
      (.packages | list), (.containers | list)
    ] | map(cell) | "| " + join(" | ") + " |"' "${tmp}/report.json")"
# shellcheck disable=SC2016 # jq program, not shell expansions.
checks="$(jq -r '
    def cell: tostring | gsub("\\|"; "\\|") | gsub("\n"; " ");
    .checks[] | [.result, .image, .id, (if .path == "" then .pkg else .path end), .tier, .declared]
    | map(cell) | "| " + join(" | ") + " |"' "${tmp}/report.json")"

count() { jq -r "$1" "${tmp}/report.json"; }
total="$(count '.rows | length')"
high="$(count '[.rows[] | select(.likelihood == "High")] | length')"
medium="$(count '[.rows[] | select(.likelihood == "Medium")] | length')"
unfixed="$(count '[.rows[] | select(.unfixed_critical)] | length')"
in_kev="$(count '[.rows[] | select(.kev)] | length')"
drift="$(count '[.checks[] | select(.result == "under-declared" or .result == "missing exposure")] | length')"

{
    printf '## Image risk report (non-blocking)\n\n'
    printf 'Every CRITICAL finding, fixed or not, plus HIGH findings in CISA KEV or with EPSS >= %s. ' "${EPSS_THRESHOLD}"
    printf 'Likelihood combines the image'"'"'s highest exposure tier with exploitation evidence; '
    printf 'reachability of the vulnerable code is not assessed. '
    printf 'See [Image Risk Report](https://github.com/DevSecNinja/truenas-apps/blob/main/docs/ARCHITECTURE.md#image-risk-report).\n\n'
    printf -- '- Feeds: CISA KEV %s, FIRST EPSS %s.\n' "${kev_status}" "${epss_status}"
    printf -- '- %s finding(s): %s High, %s Medium likelihood; %s unfixed CRITICAL; %s in KEV.\n\n' \
        "${total}" "${high}" "${medium}" "${unfixed}" "${in_kev}"
    if [[ -n "${rows}" ]]; then
        printf '| Likelihood | Tier | Image | Vulnerability | Severity | Fix | KEV | EPSS | Package | Containers |\n'
        printf '| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |\n'
        printf '%s\n' "${rows}"
    else
        printf 'No findings.\n'
    fi
    printf '\n## Exception exposure check\n\n'
    if [[ -n "${checks}" ]]; then
        # shellcheck disable=SC2016 # Markdown code spans, not command substitution.
        printf 'Each `.trivyignore.yaml` entry that suppressed a finding must declare `likelihood.exposure` '
        printf 'at least as high as the image'"'"'s derived tier.\n\n'
        printf '| Result | Image | Vulnerability | Path | Derived tier | Declared exposure |\n'
        printf '| --- | --- | --- | --- | --- | --- |\n'
        printf '%s\n' "${checks}"
    else
        # shellcheck disable=SC2016 # Markdown code span, not command substitution.
        printf 'No finding was suppressed by `.trivyignore.yaml`.\n'
    fi
} >&3

if [[ "${high}" -gt 0 ]]; then
    echo "::warning::${high} high-likelihood image finding(s); see the image risk report in the job summary"
fi
if [[ "${drift}" -gt 0 ]]; then
    echo "::warning::${drift} .trivyignore.yaml suppression(s) declare a lower exposure than the image's tier; see the job summary"
fi
