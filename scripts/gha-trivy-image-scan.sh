#!/bin/bash
# Called by .github/workflows/image-security.yml (trivy-image-scan job).
# Reads all image: references from services/*/compose.yaml, runs a Trivy
# vulnerability scan against each image, then merges all per-image SARIF outputs
# into a single sarif-output/trivy-images.sarif containing one combined run.
#
# GitHub Code Scanning rejects SARIF files with more than 20 runs, and also
# rejects multiple runs sharing the same tool+category. Merging into a single
# run avoids both limits and lets GitHub auto-close findings when images are
# removed or vulnerabilities are fixed upstream.
#
# That auto-close also closes the alerts of an image whose scan failed, so any
# failed scan fails the script without writing the merged SARIF: the workflow
# then skips the upload and the existing alerts stay open. dhi.io images need
# a login (DOCKERHUB_USERNAME / DOCKERHUB_TOKEN, as for dccd.sh). Without
# those credentials they're reported as unscanned and skipped, not failed.
# Their results go to sarif-output/trivy-images-dhi.sarif (category
# trivy-images-dhi), which a run without credentials doesn't write, so it
# doesn't close their alerts.
#
# The merged run has no per-image field, so each result's message ends with an
# "Image: <reference>" line. The message isn't part of an alert's identity, so
# adding it doesn't reopen or duplicate alerts.
#
# dhi.io images are scanned with the VEX statements Docker publishes for its
# hardened images (https://docs.docker.com/dhi/how-to/scan/#trivy), so findings
# Docker marks not_affected are suppressed. The VEX repository is downloaded
# once per run, and only dhi.io scans use it: it also carries broad package
# statements that would suppress findings in other images. Each dhi.io scan
# also gets that image's own VEX document, because Trivy names the image
# repository_url=dhi.io/<name> while the repository index uses dhi.io, so the
# repository alone misses image-level statements. A failed VEX download fails
# the dhi.io scans. Trivy downloads the repository through the GitHub API, so
# the workflow passes DHI_VEX_GITHUB_TOKEN: unauthenticated requests from a
# shared runner IP hit the API rate limit. The script gives that token to the
# download only, as GITHUB_TOKEN. Every suppressed finding is listed in the
# job summary ($GITHUB_STEP_SUMMARY), or on stdout outside GitHub Actions.
# Every dhi.io scan also runs a second, language-package pass, so the
# application binary that DHI installs from its own .deb package is scanned
# too (see scan_image).
#
# A registry rate limit (TOOMANYREQUESTS or HTTP 429) is transient, so a
# rate-limited Trivy scan is retried up to TRIVY_RATE_LIMIT_RETRIES times
# (default 3), waiting TRIVY_RATE_LIMIT_BACKOFF seconds (default 30) and
# doubling the wait each time. Any other error, or a rate limit that outlasts
# the retries, still fails that scan. For a dhi.io image each pass is retried
# on its own.
#
# The SARIF scan above is the gate and stays CRITICAL and fixable only. After
# the gate loop, each image that passed it gets a non-blocking JSON scan
# (HIGH,CRITICAL, fixed or not, with the same ignore file and VEX), so the extra
# registry pulls cannot affect a gate scan. scripts/gha-image-risk-report.sh joins
# with each image's exposure tier (scripts/image-exposure.sh), the CISA KEV
# catalog and FIRST EPSS scores. Failures there only raise warnings: the
# report must never fail the scan or change which alerts open or close. The
# report is opt-in with IMAGE_RISK_REPORT=true, which the workflow sets.

set -euo pipefail

_TRIVY_SCAN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/log.sh disable=SC1091
. "${_TRIVY_SCAN_DIR}/lib/log.sh"
# shellcheck disable=SC2034
LOG_TAG="trivy-image-scan"

# sarif-tmp/ holds the per-image working files; sarif-output/ holds only the
# final merged trivy-images.sarif that the workflow uploads.
mkdir -p sarif-tmp sarif-output

# Large images (e.g. unifi) can exceed Trivy's default 5m analysis timeout, and
# a timeout now fails the whole scan.
export TRIVY_TIMEOUT="${TRIVY_TIMEOUT:-15m}"
# One cache for the vulnerability database and the DHI VEX repository, so the
# VEX documents can be located after the download.
export TRIVY_CACHE_DIR="${TRIVY_CACHE_DIR:-${XDG_CACHE_HOME:-${HOME}/.cache}/trivy}"

DHI_VEX_REPO_NAME="dhi"
DHI_VEX_REPO_URL="https://github.com/docker-hardened-images/advisories"

# Kept unexported, so only the VEX download sees the token.
dhi_vex_github_token="${DHI_VEX_GITHUB_TOKEN:-}"
unset DHI_VEX_GITHUB_TOKEN

TRIVY_RATE_LIMIT_RETRIES="${TRIVY_RATE_LIMIT_RETRIES:-3}"
TRIVY_RATE_LIMIT_BACKOFF="${TRIVY_RATE_LIMIT_BACKOFF:-30}"

# Runs a Trivy command, and retries it with backoff while it fails on a
# registry rate limit. Returns the status of the last attempt.
retry_rate_limited() {
    local attempt=1 delay="${TRIVY_RATE_LIMIT_BACKOFF}" errlog status
    errlog="$(mktemp)"
    while true; do
        status=0
        "$@" 2>"${errlog}" || status=$?
        cat "${errlog}" >&2
        if [[ "${status}" -eq 0 || "${attempt}" -gt "${TRIVY_RATE_LIMIT_RETRIES}" ]] ||
            ! grep -qiE 'toomanyrequests|429 Too Many Requests' "${errlog}"; then
            rm -f "${errlog}"
            return "${status}"
        fi
        log_warn "Registry rate limit for ${*: -1}; retry ${attempt} of ${TRIVY_RATE_LIMIT_RETRIES} in ${delay}s"
        sleep "${delay}"
        attempt=$((attempt + 1))
        delay=$((delay * 2))
    done
}

have_dhi_credentials=false
if [ -n "${DOCKERHUB_USERNAME:-}" ] && [ -n "${DOCKERHUB_TOKEN:-}" ]; then
    have_dhi_credentials=true
    if ! printf '%s' "${DOCKERHUB_TOKEN}" |
        docker login dhi.io --username "${DOCKERHUB_USERNAME}" --password-stdin >/dev/null; then
        echo "::error::docker login dhi.io failed; dhi.io images will fail to scan"
    fi
fi

# Trivy reads its VEX repository list from $XDG_DATA_HOME/.trivy/vex. Set it
# for Trivy only: mise also derives its data directory from XDG_DATA_HOME.
dhi_vex_home=""
dhi_vex_index=""
cleanup() {
    if [[ -n "${dhi_vex_home}" ]]; then
        rm -rf "${dhi_vex_home}"
    fi
}
trap cleanup EXIT

trivy_with_dhi_vex() {
    mise exec -- env "XDG_DATA_HOME=${dhi_vex_home}" trivy "$@"
}

# Writes the results of several SARIF files as one run: combine_sarif OUTPUT FILE...
# Each input numbers its rules from 0, so a result's ruleIndex is only valid in
# its own file. It is dropped; ruleId identifies the rule in the merged run.
combine_sarif() {
    local output="$1"
    shift
    # shellcheck disable=SC2312
    jq -s '{
        "version": "2.1.0",
        "$schema": "https://json.schemastore.org/sarif-2.1.0.json",
        "runs": [{
            "tool": {
                "driver": (.[0].runs[0].tool.driver + {
                    "rules": ([.[].runs[].tool.driver.rules[]?] | unique_by(.id))
                })
            },
            "results": [.[].runs[].results[] | del(.ruleIndex)],
            "artifacts": ([.[].runs[].artifacts[]?] | unique_by(.location.uri))
        }]
    }' "$@" >"${output}"
}

# Succeeds when FILE holds exactly one Trivy report in FORMAT: a SARIF log with
# at least one run, or a JSON report. valid_pass FORMAT FILE
valid_pass() {
    jq -e -s --arg format "$1" '
        length == 1 and (.[0] | type == "object") and
        if $format == "sarif"
        then (.[0].runs | type == "array" and length > 0 and all(.[]; type == "object"))
        else (.[0] | has("SchemaVersion"))
        end' "$2" >/dev/null 2>&1
}

# Scans one image: scan_image IMAGE FORMAT OUTPUT TRIVY_ARG...
#
# dhi.io images install their application from DHI's own .deb packages. In its
# default precise mode Trivy drops every language package that an OS package
# installed, so it never scanned the app binary (the Go binary in
# dhi.io/traefik, for example). A dhi.io image therefore gets two passes: OS
# packages as before, then language packages only with --detection-priority
# comprehensive, which keeps those files and matches them against upstream
# advisories. Both passes go into one output file, so callers still see one
# scan per image, and a failure in either pass fails the image.
scan_image() {
    local image="$1" format="$2" output="$3" status=0
    shift 3
    if [[ "${image}" != dhi.io/* ]]; then
        retry_rate_limited mise exec -- trivy image "$@" --format "${format}" --output "${output}" "${image}"
        return
    fi
    if ! retry_rate_limited trivy_with_dhi_vex image "$@" --pkg-types os \
        --format "${format}" --output "${output}.os" "${image}"; then
        status=1
    elif ! retry_rate_limited trivy_with_dhi_vex image "$@" --pkg-types library --detection-priority comprehensive \
        --format "${format}" --output "${output}.lib" "${image}"; then
        status=1
    elif ! valid_pass "${format}" "${output}.os" || ! valid_pass "${format}" "${output}.lib"; then
        # jq -s would silently drop an empty pass and close its alerts.
        status=1
    elif [[ "${format}" == sarif ]]; then
        combine_sarif "${output}" "${output}.os" "${output}.lib" 2>/dev/null || status=1
    else
        jq -s '.[0] + {"Results": [.[].Results // [] | .[]]}' \
            "${output}.os" "${output}.lib" >"${output}" 2>/dev/null || status=1
    fi
    rm -f "${output}.os" "${output}.lib"
    return "${status}"
}

# Configures the DHI VEX repository as the only one and downloads it once.
prepare_dhi_vex() {
    dhi_vex_home="$(mktemp -d)"
    mkdir -p "${dhi_vex_home}/.trivy/vex"
    printf 'repositories:\n  - name: %s\n    url: %s\n    enabled: true\n' \
        "${DHI_VEX_REPO_NAME}" "${DHI_VEX_REPO_URL}" >"${dhi_vex_home}/.trivy/vex/repository.yaml"
    log_state "Downloading the DHI VEX repository"
    if ! (
        [[ -z "${dhi_vex_github_token}" ]] || export GITHUB_TOKEN="${dhi_vex_github_token}"
        trivy_with_dhi_vex vex repo download
    ); then
        echo "::error::DHI VEX repository download failed; dhi.io images are not scanned"
        return 1
    fi
    dhi_vex_index="$(find "${TRIVY_CACHE_DIR}/vex/repositories/${DHI_VEX_REPO_NAME}" \
        -mindepth 2 -maxdepth 2 -name index.json -print -quit 2>/dev/null)" || true
    if [[ -z "${dhi_vex_index}" ]]; then
        echo "::error::DHI VEX repository has no index.json; dhi.io images are not scanned"
        return 1
    fi
}

# Prints the image's own DHI VEX document, or nothing when the index has none.
dhi_image_vex_document() {
    local name="${1#dhi.io/}" location document
    name="${name%%@*}"
    name="${name%%:*}"
    location="$(jq -r --arg id "pkg:oci/${name}?repository_url=dhi.io" \
        'first(.packages[] | select(.id == $id) | .location) // empty' "${dhi_vex_index}")" || return 1
    [[ -n "${location}" ]] || return 0
    # The location comes from downloaded data: keep it inside the repository.
    if [[ "${location}" == /* || "${location}" == *..* ]]; then
        echo "::error::Unexpected DHI VEX location for ${1}: ${location}" >&2
        return 1
    fi
    document="$(dirname "${dhi_vex_index}")/${location}"
    if [[ ! -f "${document}" ]]; then
        echo "::error::DHI VEX document missing for ${1}: ${location}" >&2
        return 1
    fi
    printf '%s\n' "${document}"
}

failed=()
unscanned=()
suppressed_reports=()
dhi_vex_ready=false

# SC2312: set -o pipefail (via set -euo pipefail above) already surfaces pipeline
# failures — the per-stage warning is a false positive in this context.
# shellcheck disable=SC2312
mapfile -t images < <(
    grep -rh 'image:' services/*/compose.yaml |
        grep -v '^[[:space:]]*#' |
        sed 's/.*image:[[:space:]]*//' |
        tr -d "'" |
        sort -u
)

if [[ "${have_dhi_credentials}" == true && " ${images[*]} " == *" dhi.io/"* ]]; then
    if prepare_dhi_vex; then
        dhi_vex_ready=true
    fi
fi

scan_args=(--scanners vuln --ignore-unfixed --severity CRITICAL --ignorefile .trivyignore.yaml)
risk_scan_args=(--scanners vuln --severity "HIGH,CRITICAL" --ignorefile .trivyignore.yaml --show-suppressed)
# Images whose gate scan succeeded, and the image-level DHI VEX document of
# each dhi.io one, for the risk scans after the gate loop.
risk_images=()
declare -A risk_vex=()

for full_image in "${images[@]}"; do
    vex_args=()
    if [[ "${full_image}" == dhi.io/* ]]; then
        if [[ "${have_dhi_credentials}" == false ]]; then
            unscanned+=("${full_image}")
            continue
        fi
        if [[ "${dhi_vex_ready}" == false ]]; then
            failed+=("${full_image}")
            continue
        fi
        if ! image_vex="$(dhi_image_vex_document "${full_image}")"; then
            failed+=("${full_image}")
            continue
        fi
        vex_args=(--vex repo --skip-vex-repo-update)
        if [[ -n "${image_vex}" ]]; then
            vex_args+=(--vex "${image_vex}")
        else
            log_warn "No image-level DHI VEX document for ${full_image}; package-level statements still apply"
        fi
    fi
    slug=$(echo "${full_image}" | tr '/:@' '_' | tr -cd '[:alnum:]_-')
    outfile="sarif-tmp/${slug}.sarif"
    log_state "Scanning ${full_image}"
    if scan_image "${full_image}" sarif "${outfile}" "${scan_args[@]}" "${vex_args[@]}"; then
        # Validate that the output is parseable SARIF before keeping it, and
        # name the image in every result. Trivy may write a partial or empty
        # file on non-fatal errors.
        if jq -e --arg image "${full_image}" '
            if (.runs[0] | type) == "object"
            then .runs[].results[]?.message.text += "\nImage: " + $image
            else error("no SARIF run")
            end' "${outfile}" >"${outfile}.tmp" 2>/dev/null; then
            mv "${outfile}.tmp" "${outfile}"
        else
            echo "::error::${outfile} is not valid SARIF for ${full_image}"
            rm -f "${outfile}" "${outfile}.tmp"
            failed+=("${full_image}")
            continue
        fi
    else
        echo "::error::trivy scan failed for ${full_image}"
        rm -f "${outfile}"
        failed+=("${full_image}")
        continue
    fi
    risk_images+=("${full_image}")
    if [[ "${full_image}" == dhi.io/* ]]; then
        risk_vex["${full_image}"]="${image_vex}"
    fi
    # Same scan as JSON with the suppressed findings, for the audit summary.
    # SARIF would carry them as results and open alerts for them.
    if [[ "${#vex_args[@]}" -gt 0 ]]; then
        report="sarif-tmp/${slug}.suppressed.json"
        if scan_image "${full_image}" json "${report}" \
            "${scan_args[@]}" "${vex_args[@]}" --show-suppressed &&
            jq -e '.Results | type == "array" or . == null' "${report}" >/dev/null 2>&1; then
            suppressed_reports+=("${full_image}" "${report}")
        else
            echo "::error::trivy suppressed-findings report failed for ${full_image}"
            failed+=("${full_image}")
        fi
    fi
done

# Lists every suppressed finding, so each VEX or .trivyignore decision stays
# reviewable.
write_suppressed_summary() {
    local summary="${GITHUB_STEP_SUMMARY:-/dev/stdout}" rows="" count i
    for ((i = 0; i < ${#suppressed_reports[@]}; i += 2)); do
        rows+="$(jq -r --arg image "${suppressed_reports[i]}" '
            .Results[]?.ExperimentalModifiedFindings[]?
            | [$image, .Finding.PkgName, .Finding.InstalledVersion,
               .Finding.VulnerabilityID, .Finding.Severity, .Status,
               .Statement, .Source]
            | map(tostring | gsub("\\|"; "\\|") | gsub("\n"; " "))
            | "| " + join(" | ") + " |"' "${suppressed_reports[i + 1]}")"
        [[ -z "${rows}" || "${rows}" == *$'\n' ]] || rows+=$'\n'
    done
    count="$(printf '%s' "${rows}" | grep -c '^|')" || true
    {
        printf '## Suppressed image findings\n\n'
        if [[ -z "${rows}" ]]; then
            printf 'No findings were suppressed.\n'
        else
            printf '| Image | Package | Installed | Vulnerability | Severity | Status | Statement | Source |\n'
            printf '| --- | --- | --- | --- | --- | --- | --- | --- |\n'
            printf '%s' "${rows}"
        fi
    } >>"${summary}"
    log_result "Listed ${count:-0} suppressed finding(s) in the job summary"
}

if [ "${#suppressed_reports[@]}" -gt 0 ]; then
    write_suppressed_summary
fi

# Non-blocking risk report. It runs only after every gate scan, so its extra
# registry pulls cannot rate-limit a gate scan, and nothing in it changes the
# exit status or the SARIF output.
run_risk_report() {
    local exposure_file="sarif-tmp/exposure.json" image slug report risk_reports=() vex_args
    [[ "${IMAGE_RISK_REPORT:-false}" == true ]] || return 0
    # Without exposure every image ranks as unknown, which the report treats as public-open.
    if ! bash "${_TRIVY_SCAN_DIR}/image-exposure.sh" >"${exposure_file}"; then
        echo "::warning::Image exposure derivation failed; the risk report ranks every image as unknown"
        printf '[]\n' >"${exposure_file}"
    fi
    for image in "${risk_images[@]}"; do
        vex_args=()
        if [[ "${image}" == dhi.io/* ]]; then
            vex_args=(--vex repo --skip-vex-repo-update)
            [[ -z "${risk_vex["${image}"]:-}" ]] || vex_args+=(--vex "${risk_vex["${image}"]}")
        fi
        slug=$(echo "${image}" | tr '/:@' '_' | tr -cd '[:alnum:]_-')
        report="sarif-tmp/${slug}.risk.json"
        log_state "Risk scan ${image}"
        if scan_image "${image}" json "${report}" "${risk_scan_args[@]}" "${vex_args[@]}" &&
            jq -e '.Results | type == "array" or . == null' "${report}" >/dev/null 2>&1; then
            risk_reports+=("${image}" "${report}")
        else
            echo "::warning::Risk report scan failed for ${image}; it is missing from the image risk report"
        fi
    done
    if ! bash "${_TRIVY_SCAN_DIR}/gha-image-risk-report.sh" "${exposure_file}" "${risk_reports[@]}"; then
        echo "::warning::Image risk report failed; the scan result is unaffected"
    fi
}

if [ "${#unscanned[@]}" -gt 0 ]; then
    echo "::warning::Not scanned, no dhi.io credentials (set DOCKERHUB_USERNAME and DOCKERHUB_TOKEN): ${unscanned[*]}"
fi

if [ "${#failed[@]}" -gt 0 ]; then
    run_risk_report || true
    echo "::error::${#failed[@]} image scan(s) failed; not writing the merged SARIF, so no alert closes on a partial scan: ${failed[*]}"
    exit 1
fi

merge_sarif() {
    local output="$1"
    shift
    # Merge per-image SARIF files into one file with a single combined run.
    # GitHub rejects SARIF with >20 runs, and also rejects multiple runs under
    # the same tool+category — a single merged run avoids both constraints.
    combine_sarif "${output}" "$@"
    log_result "Merged $# SARIF file(s) into ${output}"
}

# dhi.io images (slug prefix dhiio_) get their own file and category,
# trivy-images-dhi. It's written on every complete scan (empty once no dhi.io
# image is left, so retired images' alerts close), and left out only when
# dhi.io images were skipped for missing credentials, so their alerts stay
# open instead of closing as fixed.
# shellcheck disable=SC2312
mapfile -t sarif_files < <(find sarif-tmp -name '*.sarif' ! -name 'dhiio_*' | sort)
# shellcheck disable=SC2312
mapfile -t dhi_files < <(find sarif-tmp -name 'dhiio_*.sarif' | sort)

# A minimal valid SARIF without results, so the upload-sarif action does not
# error and the category's remaining alerts close.
write_empty_sarif() {
    # SC2016: $schema is a JSON key, not a shell variable — single quotes are correct.
    # shellcheck disable=SC2016
    printf '{"version":"2.1.0","$schema":"https://json.schemastore.org/sarif-2.1.0.json","runs":[{"tool":{"driver":{"name":"Trivy"}},"results":[]}]}\n' >"$1"
}

if [ "${#sarif_files[@]}" -eq 0 ]; then
    log_warn "No valid SARIF files produced — all scans skipped or failed"
    write_empty_sarif sarif-output/trivy-images.sarif
else
    merge_sarif sarif-output/trivy-images.sarif "${sarif_files[@]}"
fi
if [ "${#unscanned[@]}" -eq 0 ]; then
    if [ "${#dhi_files[@]}" -gt 0 ]; then
        merge_sarif sarif-output/trivy-images-dhi.sarif "${dhi_files[@]}"
    else
        write_empty_sarif sarif-output/trivy-images-dhi.sarif
    fi
fi

run_risk_report || true

# Remove the per-image working files; sarif-output/ now has only the merged files.
rm -rf sarif-tmp
