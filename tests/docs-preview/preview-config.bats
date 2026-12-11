#!/usr/bin/env bats
# Builds the documentation with mkdocs.preview.yml, the preview-only overlay used
# by .github/workflows/docs-preview-build.yml, and checks what a reviewer relies
# on: every page is marked as a no-index preview of one pull request and commit,
# nothing points at production, and the production mkdocs.yml is unchanged.
# The build needs mkdocs (installed by mise) and Linux symlinks for docs/services.

setup_file() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    PREVIEW_TEST_SHA="0123456789abcdef0123456789abcdef01234567"
    export REPO_ROOT PREVIEW_TEST_SHA

    if ! command -v mkdocs >/dev/null 2>&1; then
        if [[ -n "${CI:-}" ]]; then
            echo "mkdocs must be installed in CI" >&2
            return 1
        fi
        return 0
    fi

    PREVIEW_SITE="$(mktemp -d "${BATS_FILE_TMPDIR}/preview-site.XXXXXX")"
    export PREVIEW_SITE
    cd "${REPO_ROOT}"
    PREVIEW_PR_NUMBER=4242 PREVIEW_SHA="${PREVIEW_TEST_SHA}" \
        mkdocs build --strict --config-file mkdocs.preview.yml --site-dir "${PREVIEW_SITE}" >&3 2>&1
}

require_site() {
    [[ -n "${PREVIEW_SITE:-}" ]] || skip "mkdocs is not installed"
}

@test "preview build succeeds in strict mode with index.html at the site root" {
    require_site
    [ -f "${PREVIEW_SITE}/index.html" ]
}

@test "every page tells search engines not to index it" {
    require_site
    run grep -rL --include='*.html' 'name="robots" content="noindex, nofollow"' "${PREVIEW_SITE}"
    [ -z "${output}" ]
}

@test "every page names the pull request and the full commit" {
    require_site
    run grep -rL --include='*.html' "<code>${PREVIEW_TEST_SHA}</code>" "${PREVIEW_SITE}"
    [ -z "${output}" ]
    grep -q 'pull request #4242' "${PREVIEW_SITE}/index.html"
}

@test "no canonical links and no production URLs in the sitemap" {
    require_site
    run grep -rl --include='*.html' 'rel="canonical"' "${PREVIEW_SITE}"
    [ -z "${output}" ]
    run grep -c 'homelab.devsecninja.com' "${PREVIEW_SITE}/sitemap.xml"
    [ "${output}" = "0" ]
}

@test "assets, navigation and search stay relative to the preview origin" {
    require_site
    # MkDocs makes only the 404 page root-relative, which is correct at the preview origin root.
    run grep -rlE --include='*.html' --exclude=404.html '(href|src)="/[^/]' "${PREVIEW_SITE}"
    [ -z "${output}" ]
    grep -q 'src="assets/javascripts/bundle' "${PREVIEW_SITE}/index.html"
    [ -s "${PREVIEW_SITE}/search/search_index.json" ]
}

@test "the production custom domain file is not carried into the preview" {
    require_site
    [ ! -e "${PREVIEW_SITE}/CNAME" ]
}

@test "the production mkdocs.yml keeps its site_url and is not a preview overlay" {
    run grep -c '^site_url: https://homelab.devsecninja.com/$' "${REPO_ROOT}/mkdocs.yml"
    [ "${output}" = "1" ]
    run grep -ciE 'INHERIT|preview' "${REPO_ROOT}/mkdocs.yml"
    [ "${output}" = "0" ]
}
