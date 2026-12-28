#!/usr/bin/env bats
# Source-layout contract plus offline execution of the actual monitor consumers.
# No Renovate reimplementation: upstream extraction/update is checked separately.
# shellcheck disable=SC2030,SC2031 # BATS test cases intentionally have isolated environments.

load '../helpers/diagnostics'
load '../helpers/compose_image_discovery'

setup_file() {
  diagnostics_require_helpers || return
  local tool root
  for tool in yq jq git; do
    command -v "${tool}" || return 1
  done
  root="$(cd "${BATS_TEST_DIRNAME}/../../.." && pwd)"
  # shellcheck disable=SC2312 # git and grep form the checked tracked-file inventory.
  DISCOVERY_COMPOSE_FILES="$(git -C "${root}" ls-files -- \
    '*compose*.yaml' '*compose*.yml' |
    grep -E '(^|/)(docker-)?compose[^/]*\.ya?ml$')" || return
  export DISCOVERY_COMPOSE_FILES
}

setup() {
  discovery_setup
}

teardown() {
  discovery_teardown
}

@test "compose_image_discovery: actual app and migration resolve to the same complete shared pin" {
  run yq --yaml-fix-merge-anchor-to-spec=true -o=json 'explode(.)' \
    "${REPO_ROOT}/services/open-archiver/compose.yaml"
  assert_success
  local document="${output}"
  run jq -e --arg image "${DISCOVERY_IMAGE}" '
        (.["x-app"] | keys) == ["image"] and
        (.services["open-archiver"].image == $image) and
        (.services["open-archiver-migrate"].image == $image) and
        ($image | test("^ghcr.io/devsecninja/truenas-apps/open-archiver:[0-9a-f]{40}@sha256:[0-9a-f]{64}$"))
    ' <<<"${document}"
  assert_success
  assert_output true
}

@test "compose_image_discovery: actual shared pin occurs once as an unquoted standalone image line" {
  local compose="${REPO_ROOT}/services/open-archiver/compose.yaml"
  run grep -F "${DISCOVERY_IMAGE}" "${compose}"
  assert_success
  assert_output "  image: ${DISCOVERY_IMAGE}"
  run grep -A 1 -x 'x-app: &app-image' "${compose}"
  assert_success
  assert_output "x-app: &app-image"$'\n'"  image: ${DISCOVERY_IMAGE}"
  run grep -x '    <<: \*app-image' "${compose}"
  assert_success
  assert_output $'    <<: *app-image\n    <<: *app-image'
  run grep -E '^[[:space:]]*image:[[:space:]]*[&*]' "${compose}"
  assert_failure 1
}

@test "compose_image_discovery: every tracked Compose scanner input equals its YAML-resolved image set" {
  local relative discovered resolved count=0
  [[ -n "${DISCOVERY_COMPOSE_FILES}" ]] || fail "No tracked Compose files found"
  while IFS= read -r relative; do
    assert_file_exists "${REPO_ROOT}/${relative}"
    run discovery_resolved_images "${REPO_ROOT}/${relative}"
    assert_success
    resolved="${output}"
    run discovery_scanner_images "${REPO_ROOT}/${relative}"
    assert_success
    discovered="${output}"
    if [[ "${discovered}" != "${resolved}" ]]; then
      fail "${relative}: monitor input must equal resolved images (no omissions, aliases, anchors, or comment tokens)
scanner: ${discovered}
resolved: ${resolved}"
    fi
    count=$((count + 1))
  done <<<"${DISCOVERY_COMPOSE_FILES}"
  # Do not freeze the current stack count; new tracked templates join the audit.
  [[ "${count}" -gt 0 ]] || fail "Compose audit did not inspect any files"
}

@test "compose_image_discovery: old scalar fixture resolves but feeds anchor and alias tokens to monitors" {
  local fixture="${DISCOVERY_FIXTURES}/scalar.compose" reference
  run discovery_resolved_images "${fixture}"
  assert_success
  reference="${output}"
  run discovery_scanner_images "${fixture}"
  assert_success
  assert_output "&app-image ${reference}"$'\n''*app-image'
  refute_output "${reference}"
  # The discovery-safe standalone literal does not exist in the old layout.
  run grep -E '^[[:space:]]+image:[[:space:]]+ghcr[.]io/' "${fixture}"
  assert_failure 1
}

@test "compose_image_discovery: supported same-line mapping yields one image and unchanged resolved consumers" {
  local resolved
  run discovery_resolved_images "${DISCOVERY_FIXTURES}/scalar.compose"
  assert_success
  resolved="${output}"
  run discovery_resolved_images "${DISCOVERY_FIXTURES}/mapping.compose"
  assert_success
  assert_output "${resolved}"
  run discovery_scanner_images "${DISCOVERY_FIXTURES}/mapping.compose"
  assert_success
  assert_output "${resolved}"
}

@test "gha_trivy_image_scan: shared mapping scans exactly one complete reference and retains its SARIF" {
  discovery_mock_monitors
  run bash "${REPO_ROOT}/scripts/gha-trivy-image-scan.sh"
  assert_success
  assert_output --partial "Scanning ${DISCOVERY_IMAGE}"
  assert_output --partial "Merged 1 SARIF file(s)"
  run get_mock_call_count trivy
  assert_output 1
  run get_mock_call_count mise
  assert_output 1
  local slug="${DISCOVERY_IMAGE//[\/:@]/_}"
  slug="${slug//[^[:alnum:]_-]/}"
  run get_mock_call_args trivy
  assert_output "image --scanners vuln --ignore-unfixed --severity CRITICAL --ignorefile .trivyignore.yaml --format sarif --output sarif-tmp/${slug}.sarif ${DISCOVERY_IMAGE}"
  refute_output --partial '&app-image'
  refute_output --partial '*app-image'
  assert_dir_exists "${DISCOVERY_TMPDIR}/sarif-output"
  assert_file_exists "${DISCOVERY_TMPDIR}/sarif-output/trivy-images.sarif"
  run jq -c '[(.runs | length), (.runs[0].results | length), .runs[0].results[0].ruleId]' \
    "${DISCOVERY_TMPDIR}/sarif-output/trivy-images.sarif"
  assert_success
  assert_output '[1,1,"fixture-image"]'
  run jq -r '.runs[0].results[0].message.text' "${DISCOVERY_TMPDIR}/sarif-output/trivy-images.sarif"
  assert_success
  assert_output "offline fixture finding"$'\n'"Image: ${DISCOVERY_IMAGE}"
  # No dhi.io image and none skipped: an empty dhi.io report closes retired alerts.
  run jq -c '.runs[0].results' "${DISCOVERY_TMPDIR}/sarif-output/trivy-images-dhi.sarif"
  assert_success
  assert_output '[]'
  discovery_assert_no_network_fallback
}

@test "gha_trivy_image_scan: the opt-in risk report runs after the gate and never changes its result" {
  discovery_mock_monitors
  export IMAGE_RISK_REPORT=true
  run bash "${REPO_ROOT}/scripts/gha-trivy-image-scan.sh"
  # Every report dependency is blocked by the mocks: it only warns.
  assert_success
  assert_output --partial "Merged 1 SARIF file(s)"
  assert_output --partial "::warning::Image exposure derivation failed"
  assert_output --partial "::warning::Risk report scan failed for ${DISCOVERY_IMAGE}"
  local gate_line risk_line
  gate_line="$(grep -n "Scanning ${DISCOVERY_IMAGE}" <<<"${output}" | cut -d: -f1)"
  risk_line="$(grep -n "Risk scan ${DISCOVERY_IMAGE}" <<<"${output}" | cut -d: -f1)"
  [[ -n "${gate_line}" && -n "${risk_line}" && "${gate_line}" -lt "${risk_line}" ]] ||
    fail "risk scan must follow the gate scan (gate ${gate_line}, risk ${risk_line})"
  run jq -c '[.runs[0].results[].ruleId]' "${DISCOVERY_TMPDIR}/sarif-output/trivy-images.sarif"
  assert_output '["fixture-image"]'
}

@test "gha_trivy_image_scan: a failed scan fails without writing the merged SARIF" {
  discovery_mock_monitors
  export DISCOVERY_TRIVY_FAIL=1
  run bash "${REPO_ROOT}/scripts/gha-trivy-image-scan.sh"
  assert_failure
  assert_output --partial "::error::trivy scan failed for ${DISCOVERY_IMAGE}"
  assert_output --partial "1 image scan(s) failed"
  assert_file_not_exists "${DISCOVERY_TMPDIR}/sarif-output/trivy-images.sarif"
  discovery_assert_no_network_fallback
}

@test "gha_trivy_image_scan: an empty SARIF file counts as a failed scan" {
  discovery_mock_monitors
  : >"${DISCOVERY_TMPDIR}/empty.sarif"
  export DISCOVERY_SARIF="${DISCOVERY_TMPDIR}/empty.sarif"
  run bash "${REPO_ROOT}/scripts/gha-trivy-image-scan.sh"
  assert_failure
  assert_output --partial "is not valid SARIF for ${DISCOVERY_IMAGE}"
  assert_file_not_exists "${DISCOVERY_TMPDIR}/sarif-output/trivy-images.sarif"
  discovery_assert_no_network_fallback
}

@test "gha_trivy_image_scan: dhi.io images without credentials are reported unscanned, not failed" {
  discovery_mock_monitors
  unset DOCKERHUB_USERNAME DOCKERHUB_TOKEN
  mkdir -p services/dhi-fixture
  printf 'services:\n  app:\n    image: dhi.io/redis:8-debian13\n' >services/dhi-fixture/compose.yaml
  run bash "${REPO_ROOT}/scripts/gha-trivy-image-scan.sh"
  assert_success
  assert_output --partial "::warning::Not scanned, no dhi.io credentials"
  assert_output --partial "dhi.io/redis:8-debian13"
  refute_output --partial "Scanning dhi.io/"
  run get_mock_call_count trivy
  assert_output 1
  assert_file_exists "${DISCOVERY_TMPDIR}/sarif-output/trivy-images.sarif"
  assert_file_not_exists "${DISCOVERY_TMPDIR}/sarif-output/trivy-images-dhi.sarif"
  discovery_assert_no_network_fallback
}

@test "gha_trivy_image_scan: with dhi.io credentials, dhi.io results go to their own report" {
  discovery_mock_monitors
  export DOCKERHUB_USERNAME=fixture-user DOCKERHUB_TOKEN=fixture-token DISCOVERY_DHI_USER=fixture-user
  export DISCOVERY_DHI_IMAGE="dhi.io/redis:8-debian13"
  export DISCOVERY_DHI_SARIF="${DISCOVERY_FIXTURES}/scan-dhi.sarif"
  export DISCOVERY_DHI_JSON="${DISCOVERY_FIXTURES}/scan-dhi.json"
  export GITHUB_STEP_SUMMARY="${DISCOVERY_TMPDIR}/summary.md"
  mkdir -p services/dhi-fixture
  printf 'services:\n  app:\n    image: %s\n' "${DISCOVERY_DHI_IMAGE}" >services/dhi-fixture/compose.yaml
  run bash "${REPO_ROOT}/scripts/gha-trivy-image-scan.sh"
  assert_success
  refute_output --partial "Not scanned"
  assert_output --partial "Listed 2 suppressed finding(s) in the job summary"
  run get_mock_call_count docker
  assert_output 1
  # One VEX download, the plain image scan, and the OS and binary passes of
  # the dhi.io SARIF and JSON scans.
  run get_mock_call_count mise
  assert_output 6
  run get_mock_call_count trivy
  assert_output 1
  # Only the DHI repository is configured, and only dhi.io scans use it.
  run yq -o=json -I=0 '.' "${MOCK_LOG}/vex-repository.yaml"
  assert_output '{"repositories":[{"name":"dhi","url":"https://github.com/docker-hardened-images/advisories","enabled":true}]}'
  local slug="${DISCOVERY_DHI_IMAGE//[\/:@]/_}" vex gate
  slug="${slug//[^[:alnum:]_-]/}"
  vex="${DISCOVERY_TMPDIR}/.cache/trivy/vex/repositories/dhi/0.1/pkg/oci/dhi.io/redis/dhi-redis.vex.json"
  gate="--scanners vuln --ignore-unfixed --severity CRITICAL --ignorefile .trivyignore.yaml --vex repo --skip-vex-repo-update --vex ${vex}"
  run cat "${MOCK_LOG}/trivy-vex.calls"
  assert_output "trivy vex repo download
trivy image ${gate} --pkg-types os --format sarif --output sarif-tmp/${slug}.sarif.os ${DISCOVERY_DHI_IMAGE}
trivy image ${gate} --pkg-types library --detection-priority comprehensive --format sarif --output sarif-tmp/${slug}.sarif.lib ${DISCOVERY_DHI_IMAGE}
trivy image ${gate} --show-suppressed --pkg-types os --format json --output sarif-tmp/${slug}.suppressed.json.os ${DISCOVERY_DHI_IMAGE}
trivy image ${gate} --show-suppressed --pkg-types library --detection-priority comprehensive --format json --output sarif-tmp/${slug}.suppressed.json.lib ${DISCOVERY_DHI_IMAGE}"
  run jq -c '[.runs[0].results[].ruleId]' "${DISCOVERY_TMPDIR}/sarif-output/trivy-images.sarif"
  assert_output '["fixture-image"]'
  # Both passes of the image land in its dhi.io report.
  run jq -c '[(.runs | length), [.runs[0].results[].ruleId], [.runs[0].tool.driver.rules[].id]]' \
    "${DISCOVERY_TMPDIR}/sarif-output/trivy-images-dhi.sarif"
  assert_output '[1,["fixture-dhi","fixture-dhi-binary"],["fixture-dhi","fixture-dhi-binary"]]'
  # Each pass numbers its rules from 0; a kept ruleIndex would point at the wrong rule.
  run jq -c '[.runs[0].results[] | has("ruleIndex")]' "${DISCOVERY_TMPDIR}/sarif-output/trivy-images-dhi.sarif"
  assert_output '[false,false]'
  run jq -r '.runs[0].results[1].message.text' "${DISCOVERY_TMPDIR}/sarif-output/trivy-images-dhi.sarif"
  assert_output "offline dhi binary fixture finding"$'\n'"Image: ${DISCOVERY_DHI_IMAGE}"
  run grep -F "| ${DISCOVERY_DHI_IMAGE} |" "${GITHUB_STEP_SUMMARY}"
  assert_output "| ${DISCOVERY_DHI_IMAGE} | fixture-pkg | 1.0.0+dhi1 | CVE-0000-0001 | CRITICAL | not_affected | vulnerable_code_not_present | VEX Repository: dhi (https://github.com/docker-hardened-images/advisories) |
| ${DISCOVERY_DHI_IMAGE} | stdlib | v1.0.0 | CVE-0000-0002 | CRITICAL | not_affected | vulnerable_code_not_in_execute_path | VEX Repository: dhi (https://github.com/docker-hardened-images/advisories) |"
  # The pass files are merged and removed.
  run find "${DISCOVERY_TMPDIR}" -name '*.os' -o -name '*.lib'
  assert_output ''
  # The temporary VEX config home is removed on exit.
  run cat "${MOCK_LOG}/vex-home"
  assert_success
  assert_dir_not_exists "${output}"
}

@test "gha_trivy_image_scan: a failed dhi.io binary pass fails the image without writing SARIF" {
  discovery_mock_monitors
  export DOCKERHUB_USERNAME=fixture-user DOCKERHUB_TOKEN=fixture-token DISCOVERY_DHI_USER=fixture-user
  export DISCOVERY_DHI_SARIF="${DISCOVERY_FIXTURES}/scan-dhi.sarif" DISCOVERY_DHI_LIB_FAIL=1
  mkdir -p services/dhi-fixture
  printf 'services:\n  app:\n    image: dhi.io/redis:8-debian13\n' >services/dhi-fixture/compose.yaml
  run bash "${REPO_ROOT}/scripts/gha-trivy-image-scan.sh"
  assert_failure
  assert_output --partial "::error::trivy scan failed for dhi.io/redis:8-debian13"
  assert_output --partial "1 image scan(s) failed"
  assert_file_not_exists "${DISCOVERY_TMPDIR}/sarif-output/trivy-images.sarif"
  assert_file_not_exists "${DISCOVERY_TMPDIR}/sarif-output/trivy-images-dhi.sarif"
}

@test "gha_trivy_image_scan: an empty dhi.io binary pass fails the image instead of being dropped" {
  discovery_mock_monitors
  export DOCKERHUB_USERNAME=fixture-user DOCKERHUB_TOKEN=fixture-token DISCOVERY_DHI_USER=fixture-user
  export DISCOVERY_DHI_SARIF="${DISCOVERY_FIXTURES}/scan-dhi.sarif"
  mkdir -p services/dhi-fixture
  printf 'services:\n  app:\n    image: dhi.io/redis:8-debian13\n' >services/dhi-fixture/compose.yaml
  : >"${DISCOVERY_TMPDIR}/empty.sarif"
  printf '{"version":"2.1.0","runs":[]}\n' >"${DISCOVERY_TMPDIR}/no-runs.sarif"
  local pass
  for pass in empty no-runs; do
    export DISCOVERY_DHI_LIB_SARIF="${DISCOVERY_TMPDIR}/${pass}.sarif"
    run bash "${REPO_ROOT}/scripts/gha-trivy-image-scan.sh"
    assert_failure
    assert_output --partial "::error::trivy scan failed for dhi.io/redis:8-debian13"
    assert_file_not_exists "${DISCOVERY_TMPDIR}/sarif-output/trivy-images-dhi.sarif"
  done
}

@test "gha_trivy_image_scan: a rate-limited dhi.io binary pass is retried on its own" {
  discovery_mock_monitors
  export DOCKERHUB_USERNAME=fixture-user DOCKERHUB_TOKEN=fixture-token DISCOVERY_DHI_USER=fixture-user
  export DISCOVERY_DHI_SARIF="${DISCOVERY_FIXTURES}/scan-dhi.sarif" DISCOVERY_DHI_JSON="${DISCOVERY_FIXTURES}/scan-dhi.json"
  export DISCOVERY_DHI_LIB_RATE_LIMITS=1 TRIVY_RATE_LIMIT_BACKOFF=0
  mkdir -p services/dhi-fixture
  printf 'services:\n  app:\n    image: dhi.io/redis:8-debian13\n' >services/dhi-fixture/compose.yaml
  run bash "${REPO_ROOT}/scripts/gha-trivy-image-scan.sh"
  assert_success
  assert_output --partial "Registry rate limit for dhi.io/redis:8-debian13; retry 1 of 3"
  run grep -cF -- '--pkg-types os --format sarif' "${MOCK_LOG}/trivy-vex.calls"
  assert_output 1
  run grep -cF -- '--pkg-types library --detection-priority comprehensive --format sarif' "${MOCK_LOG}/trivy-vex.calls"
  assert_output 2
  run jq -c '[.runs[0].results[].ruleId]' "${DISCOVERY_TMPDIR}/sarif-output/trivy-images-dhi.sarif"
  assert_output '["fixture-dhi","fixture-dhi-binary"]'
}

@test "gha_trivy_image_scan: a failed DHI VEX download fails the dhi.io scans without writing SARIF" {
  discovery_mock_monitors
  export DOCKERHUB_USERNAME=fixture-user DOCKERHUB_TOKEN=fixture-token DISCOVERY_DHI_USER=fixture-user
  export DISCOVERY_VEX_FAIL=1
  mkdir -p services/dhi-fixture
  printf 'services:\n  app:\n    image: dhi.io/redis:8-debian13\n' >services/dhi-fixture/compose.yaml
  run bash "${REPO_ROOT}/scripts/gha-trivy-image-scan.sh"
  assert_failure
  assert_output --partial "::error::DHI VEX repository download failed"
  assert_output --partial "1 image scan(s) failed"
  assert_output --partial "dhi.io/redis:8-debian13"
  # dhi.io images are never scanned without their VEX statements.
  run cat "${MOCK_LOG}/trivy-vex.calls"
  assert_output "trivy vex repo download"
  assert_file_not_exists "${DISCOVERY_TMPDIR}/sarif-output/trivy-images.sarif"
  assert_file_not_exists "${DISCOVERY_TMPDIR}/sarif-output/trivy-images-dhi.sarif"
}

@test "gha_trivy_image_scan: a dhi.io image without its own VEX document still gets the repository" {
  discovery_mock_monitors
  export DOCKERHUB_USERNAME=fixture-user DOCKERHUB_TOKEN=fixture-token DISCOVERY_DHI_USER=fixture-user
  export DISCOVERY_DHI_SARIF="${DISCOVERY_FIXTURES}/scan-dhi.sarif"
  export DISCOVERY_DHI_JSON="${DISCOVERY_FIXTURES}/scan-dhi.json"
  export GITHUB_STEP_SUMMARY="${DISCOVERY_TMPDIR}/summary.md"
  mkdir -p services/dhi-fixture
  printf 'services:\n  app:\n    image: dhi.io/traefik:3-debian13\n' >services/dhi-fixture/compose.yaml
  run bash "${REPO_ROOT}/scripts/gha-trivy-image-scan.sh"
  assert_success
  assert_output --partial "No image-level DHI VEX document for dhi.io/traefik:3-debian13"
  run cat "${MOCK_LOG}/trivy-vex.calls"
  assert_output --partial "--vex repo --skip-vex-repo-update --pkg-types os --format sarif"
  assert_output --partial "--vex repo --skip-vex-repo-update --pkg-types library --detection-priority comprehensive --format sarif"
  assert_output --partial "--vex repo --skip-vex-repo-update --show-suppressed --pkg-types os --format json"
  refute_output --partial ".vex.json"
  assert_file_exists "${DISCOVERY_TMPDIR}/sarif-output/trivy-images-dhi.sarif"
}

@test "gha_image_age_check: shared mapping checks exactly one bare tag without digest or YAML tokens" {
  discovery_mock_monitors
  run bash "${REPO_ROOT}/scripts/gha-image-age-check.sh"
  assert_success
  assert_output --partial "OK: ${DISCOVERY_BARE} (1 days old)"
  assert_output --partial "All images are within the 90-day threshold"
  run get_mock_call_args crane
  assert_output "config ${DISCOVERY_BARE}"
  refute_output --partial '@sha256:'
  refute_output --partial '&app-image'
  refute_output --partial '*app-image'
  assert_mock_not_called gh.close
  discovery_assert_no_network_fallback
}

@test "gha_image_age_check: resolution finds the shared current image and closes a fresh issue as updated" {
  discovery_mock_monitors
  export DISCOVERY_OPEN_ISSUE=1
  run bash "${REPO_ROOT}/scripts/gha-image-age-check.sh"
  assert_success
  assert_output --partial "${DISCOVERY_BARE} is now 1 days old"
  refute_output --partial 'no longer in any compose file'
  run get_mock_call_args crane
  assert_output "config ${DISCOVERY_BARE}"$'\n'"config ${DISCOVERY_BARE}"
  run get_mock_call_args gh.close
  assert_output "issue close 41 --comment The image \`${DISCOVERY_BARE}\` is no longer stale (1 days old, threshold: 90 days). Closing automatically."
  discovery_assert_no_network_fallback
}

@test "gha_image_age_check: resolution recognizes a still-stale shared image instead of treating it as removed" {
  discovery_mock_monitors
  export DISCOVERY_OPEN_ISSUE=1 DISCOVERY_STALE=1
  run bash "${REPO_ROOT}/scripts/gha-image-age-check.sh"
  assert_success
  assert_output --partial "Still stale, issue already open: [${DISCOVERY_BARE}] Stale image detected"
  assert_output --partial "STILL STALE: ${DISCOVERY_BARE} (400 days old)"
  assert_output --partial 'issue #41 remains open'
  refute_output --partial 'no longer in any compose file'
  run get_mock_call_args crane
  assert_output "config ${DISCOVERY_BARE}"$'\n'"config ${DISCOVERY_BARE}"
  assert_mock_not_called gh.close
  run get_mock_call_args gh
  refute_output --partial 'issue create'
  refute_output --partial 'issue close'
  discovery_assert_no_network_fallback
}
