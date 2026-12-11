#!/usr/bin/env bats
# Contract tests for the documentation preview workflows: an unprivileged build
# (docs-preview-build.yml), a thin trusted publisher (docs-preview.yml) and a
# metadata-only cleanup (docs-preview-cleanup.yml), with production deployment
# staying in docs.yml. They pin what must never drift: which workflow runs
# pull request code, which one holds credentials, and what links them.
# Needs yq (installed by mise).

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    WORKFLOWS="${REPO_ROOT}/.github/workflows"
    BUILD="${WORKFLOWS}/docs-preview-build.yml"
    PUBLISH="${WORKFLOWS}/docs-preview.yml"
    CLEANUP="${WORKFLOWS}/docs-preview-cleanup.yml"
    PRODUCTION="${WORKFLOWS}/docs.yml"

    if ! command -v yq >/dev/null 2>&1; then
        if [[ -n "${CI:-}" ]]; then
            echo "yq must be installed in CI" >&2
            return 1
        fi
        skip "yq is not installed"
    fi
}

# Compact JSON of a yq expression, for comparing objects and lists exactly.
json() {
    yq -o=json -I=0 "$2" "$1"
}

# Raw scalar of a yq expression.
val() {
    yq "$2" "$1"
}

@test "every action and reusable workflow is pinned to a full commit SHA" {
    run bash -c 'grep -hE "^[[:space:]]*(- )?uses:" "$@" | grep -vE "@[0-9a-f]{40}( |$)"' _ "${BUILD}" "${PUBLISH}" "${CLEANUP}"
    [ -z "${output}" ]
}

@test "build runs only on pull requests with a read-only token" {
    [ "$(json "${BUILD}" '.on | keys')" = '["pull_request"]' ]
    [ "$(json "${BUILD}" '.permissions')" = '{}' ]
    [ "$(json "${BUILD}" '.jobs.build.permissions')" = '{"contents":"read"}' ]
}

@test "build has no secrets, environments or privileged permissions" {
    run grep -Eq 'secrets\.|environment:|pull_request_target|workflow_run|id-token|pages: write|pull-requests: write|contents: write' "${BUILD}"
    [ "${status}" -ne 0 ]
}

@test "build checks out the exact pull request head without persisted credentials" {
    checkout='.jobs.build.steps[] | select((.uses // "") | test("^actions/checkout@"))'
    [ "$(val "${BUILD}" "${checkout} | .with.ref")" = '${{ github.event.pull_request.head.sha }}' ]
    [ "$(val "${BUILD}" "${checkout} | .with.\"persist-credentials\"")" = 'false' ]
}

@test "build installs only pinned documentation tooling without a cache" {
    mise='.jobs.build.steps[] | select((.uses // "") | test("^jdx/mise-action@"))'
    [ "$(val "${BUILD}" "${mise} | .with.cache")" = 'false' ]
    [ "$(val "${BUILD}" "${mise} | .with.install_args")" = 'pipx pipx:mkdocs-material' ]
    run grep -q 'pip install' "${BUILD}"
    [ "${status}" -ne 0 ]
}

@test "build runs a strict MkDocs build with the preview overlay and bounds the result" {
    grep -q 'mkdocs build --strict --config-file mkdocs.preview.yml' "${BUILD}"
    grep -q 'scripts/gha-docs-preview-check-site.sh' "${BUILD}"
}

@test "build uploads the site for seven days and only for same-repository pull requests" {
    upload='.jobs.build.steps[] | select((.uses // "") | test("^actions/upload-artifact@"))'
    [ "$(val "${BUILD}" "${upload} | .with.\"retention-days\"")" = '7' ]
    [ "$(val "${BUILD}" "${upload} | .with.\"if-no-files-found\"")" = 'error' ]
    [[ "$(val "${BUILD}" "${upload} | .if")" == *'github.event.pull_request.head.repo.full_name == github.repository'* ]]
}

@test "build is triggered by every file that shapes the preview" {
    for path in 'docs/**' 'docs-preview/**' 'mkdocs.yml' 'mkdocs.preview.yml' 'services/*/README.md' '.github/workflows/docs-preview-build.yml'; do
        [ "$(val "${BUILD}" ".on.pull_request.paths[] | select(. == \"${path}\")")" = "${path}" ]
    done
}

@test "publisher is a thin workflow_run caller of the build workflow" {
    [ "$(json "${PUBLISH}" '.on | keys')" = '["workflow_run"]' ]
    [ "$(json "${PUBLISH}" '.on.workflow_run.workflows')" = "[\"$(val "${BUILD}" '.name')\"]" ]
    [ "$(json "${PUBLISH}" '.on.workflow_run.types')" = '["completed"]' ]
    [ "$(json "${PUBLISH}" '.permissions')" = '{}' ]
    [ "$(val "${PUBLISH}" '.jobs.preview | has("steps")')" = 'false' ]
    [[ "$(val "${PUBLISH}" '.jobs.preview.if')" == *"github.event.workflow_run.event == 'pull_request'"* ]]
}

@test "publisher and cleanup never check out, build or run anything themselves" {
    run grep -Eq 'actions/checkout|^[[:space:]]*(- )?(run|secrets):' "${PUBLISH}" "${CLEANUP}"
    [ "${status}" -ne 0 ]
}

@test "publisher holds exactly the token permissions of the central contract" {
    [ "$(json "${PUBLISH}" '.jobs.preview.permissions')" = '{"actions":"read","contents":"read","pull-requests":"write"}' ]
    run grep -Eq 'pages: write|id-token|deployments: write|contents: write' "${PUBLISH}" "${CLEANUP}"
    [ "${status}" -ne 0 ]
}

@test "publisher calls the central publish workflow at a full commit" {
    [[ "$(val "${PUBLISH}" '.jobs.preview.uses')" =~ ^DevSecNinja/\.github/\.github/workflows/pages-preview-publish\.yml@[0-9a-f]{40}$ ]]
}

@test "publisher pins the build workflow, artifact, environment, project and Wrangler version" {
    with='.jobs.preview.with'
    build_path="$(val "${PUBLISH}" "${with}.\"build-workflow-path\"")"
    [ -f "${REPO_ROOT}/${build_path}" ]
    [ "${REPO_ROOT}/${build_path}" = "${BUILD}" ]
    [ "$(val "${PUBLISH}" "${with}.\"artifact-name\"")" = \
        "$(val "${BUILD}" '.jobs.build.steps[] | select((.uses // "") | test("^actions/upload-artifact@")) | .with.name')" ]
    [ "$(val "${PUBLISH}" "${with}.\"deployment-environment\"")" = 'docs-preview' ]
    [[ "$(val "${PUBLISH}" "${with}.\"cloudflare-project-name\"")" =~ ^[a-z0-9][a-z0-9-]*$ ]]
    [[ "$(val "${PUBLISH}" "${with}.\"wrangler-version\"")" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

@test "the default verify spec only uses keys the central verifier accepts" {
    spec="$(val "${PUBLISH}" '.jobs.preview.with."verify-spec"')"
    spec="${spec#*|| \'}"
    spec="${spec%\' \}\}}"
    printf '%s' "${spec}" >"${BATS_TEST_TMPDIR}/spec.json"
    [ "$(yq -p=json -o=json '.pages | length > 0' "${BATS_TEST_TMPDIR}/spec.json")" = 'true' ]
    run yq -p=json -o=json '[.. | select(tag == "!!map") | keys | .[] | select(. != "pages" and . != "path" and . != "status" and . != "content_type" and . != "contains" and . != "not_contains" and . != "matches" and . != "links" and . != "check_assets" and . != "json" and . != "retries" and . != "retry_delay" and . != "timeout" and . != "max_body_bytes" and . != "max_assets")] | length' "${BATS_TEST_TMPDIR}/spec.json"
    [ "${output}" = '0' ]
    [ "$(yq -p=json -o=json '[.pages[] | select(has("path") | not)] | length' "${BATS_TEST_TMPDIR}/spec.json")" = '0' ]
}

@test "the default verify spec only lists anchor targets as links and checks the search index as a page" {
    spec="$(val "${PUBLISH}" '.jobs.preview.with."verify-spec"')"
    spec="${spec#*|| \'}"
    spec="${spec%\' \}\}}"
    printf '%s' "${spec}" >"${BATS_TEST_TMPDIR}/spec.json"
    # The verifier only counts <a href> targets as links, and MkDocs loads the search index from script.
    [ "$(yq -p=json -o=json '[.pages[].links[]? | select(test("/$") | not)] | length' "${BATS_TEST_TMPDIR}/spec.json")" = '0' ]
    [ "$(yq -p=json -o=json '[.pages[] | select(.path == "/search/search_index.json" and .content_type == "application/json")] | length' "${BATS_TEST_TMPDIR}/spec.json")" = '1' ]
}

@test "cleanup is a metadata-only pull_request_target caller with minimal permissions" {
    [ "$(json "${CLEANUP}" '.on | keys')" = '["pull_request_target"]' ]
    [ "$(json "${CLEANUP}" '.on.pull_request_target.types')" = '["closed","reopened"]' ]
    [ "$(json "${CLEANUP}" '.permissions')" = '{}' ]
    [ "$(json "${CLEANUP}" '.jobs.cleanup.permissions')" = '{"contents":"read","pull-requests":"write"}' ]
    [ "$(val "${CLEANUP}" '.jobs.cleanup | has("steps")')" = 'false' ]
    [[ "$(val "${CLEANUP}" '.jobs.cleanup.uses')" =~ ^DevSecNinja/\.github/\.github/workflows/pages-preview-cleanup\.yml@[0-9a-f]{40}$ ]]
}

@test "cleanup skips fork and bot-authored pull requests like the publisher" {
    condition="$(val "${CLEANUP}" '.jobs.cleanup.if')"
    [[ "${condition}" == *'github.event.pull_request.head.repo.full_name == github.repository'* ]]
    [[ "${condition}" == *"user.login != 'renovate[bot]'"* ]]
    [[ "${condition}" == *"user.login != 'dependabot[bot]'"* ]]
}

@test "publisher and cleanup share the central pin, project and environment" {
    publish_sha="$(val "${PUBLISH}" '.jobs.preview.uses' | sed 's/.*@//')"
    cleanup_sha="$(val "${CLEANUP}" '.jobs.cleanup.uses' | sed 's/.*@//')"
    [ "${publish_sha}" = "${cleanup_sha}" ]
    for key in cloudflare-project-name deployment-environment comment-title; do
        [ "$(val "${PUBLISH}" ".jobs.preview.with.\"${key}\"")" = "$(val "${CLEANUP}" ".jobs.cleanup.with.\"${key}\"")" ]
    done
}

@test "production deployment stays in docs.yml, on GitHub Pages, from pushes only" {
    [ "$(json "${PRODUCTION}" '.on | keys | sort')" = '["pull_request","push"]' ]
    [ "$(val "${PRODUCTION}" '.jobs.deploy.if')" = "github.event_name == 'push'" ]
    [ "$(val "${PRODUCTION}" '.jobs.deploy.environment.name')" = 'github-pages' ]
    [ "$(json "${PRODUCTION}" '.jobs.deploy.permissions')" = '{"pages":"write","id-token":"write"}' ]
    run grep -Eqi 'preview|cloudflare|workflow_run|pull_request_target' "${PRODUCTION}"
    [ "${status}" -ne 0 ]
}
