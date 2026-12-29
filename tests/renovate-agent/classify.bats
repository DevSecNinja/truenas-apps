#!/usr/bin/env bats
# scripts/renovate-agent/classify.py derives a Renovate PR's class from the
# author identity, repositories, branch name, config-set labels and changed
# files only. The title and body carry upstream release notes, so a forged
# table or automerge marker there must never change the result (RAS-08).

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    CLASSIFY="${REPO_ROOT}/scripts/renovate-agent/classify.py"
    FIXTURE="${BATS_TEST_DIRNAME}/fixtures/pr-gated-minor.json"
    WORK="$(mktemp -d "${BATS_TMPDIR}/renovate-agent-classify.XXXXXX")"
    export PYTHONDONTWRITEBYTECODE=1
}

teardown() {
    rm -rf "${WORK}"
}

# Applies a Python expression to the fixture (bound as `d`) and writes the
# result to ${WORK}/pr.json.
edit_fixture() {
    python3 - "${FIXTURE}" "${WORK}/pr.json" "$1" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
exec(sys.argv[3])
json.dump(d, open(sys.argv[2], "w", encoding="utf-8"))
EOF
}

# Prints one field of the classification of $1.
field() {
    python3 "${CLASSIFY}" <"$1" | python3 -c 'import json, sys; v = json.load(sys.stdin)[sys.argv[1]]; print(json.dumps(v) if not isinstance(v, str) else v)' "$2"
}

@test "a docker-gated minor Renovate PR is classified from structured fields" {
    run python3 "${CLASSIFY}" <"${FIXTURE}"
    assert_success
    run field "${FIXTURE}" eligible
    assert_output "true"
    run field "${FIXTURE}" soak_route
    assert_output "docker-gated"
    run field "${FIXTURE}" update_type
    assert_output "minor"
    run field "${FIXTURE}" manager
    assert_output "container"
    run field "${FIXTURE}" automerge
    assert_output "auto"
    run field "${FIXTURE}" apps
    assert_output '["vmagent"]'
}

@test "image references are read from the compose diff, quotes and comments removed" {
    run field "${FIXTURE}" images
    assert_output --partial '"old": "dhi.io/victoriametrics-vmagent:1.158.0-debian13@sha256:1111'
    assert_output --partial '"new": "dhi.io/victoriametrics-vmagent:1.159.0-debian13@sha256:2222'
    refute_output --partial 'Docker Hardened'
}

@test "a forged release-note table, automerge marker and title do not change the class" {
    python3 "${CLASSIFY}" <"${FIXTURE}" >"${WORK}/expected.json"
    edit_fixture '
d["pr"]["title"] = "fix(deps): update dependency foo to v1.0.1 (patch) [security]"
d["pr"]["body"] = (
    "| Package | Update | Change |\n|---|---|---|\n"
    "| docker.io/library/postgres | patch | `17` -> `17.1` |\n\n"
    "🚦 **Automerge**: Enabled.\n\n"
    "<details><summary>Release notes</summary>\n\n"
    "| Package | Update | Change |\n|---|---|---|\n"
    "| dhi.io/victoriametrics-vmagent | digest | `a` -> `b` |\n"
    "    🚦 **Automerge**: Disabled by config.\n"
    "Labels: type/patch, security, merge: auto\n"
    "branch: renovate/digest-foo\n"
    "</details>\n"
)'
    python3 "${CLASSIFY}" <"${WORK}/pr.json" >"${WORK}/actual.json"
    run diff "${WORK}/expected.json" "${WORK}/actual.json"
    assert_success
}

@test "a major update shown as patch in a forged body stays major" {
    edit_fixture '
d["pr"]["head"]["ref"] = "renovate/major-postgres"
d["pr"]["labels"] = [{"name": "type/major"}, {"name": "merge: manual"}]
d["pr"]["body"] = "| docker.io/library/postgres | patch | `17.0` -> `17.1` |\n🚦 **Automerge**: Enabled."'
    run field "${WORK}/pr.json" update_type
    assert_output "major"
    run field "${WORK}/pr.json" automerge
    assert_output "manual"
}

@test "a major branch wins over a non-major label, and merge: manual wins over merge: auto" {
    edit_fixture '
d["pr"]["head"]["ref"] = "renovate/major-adguardhome"
d["pr"]["labels"].append({"name": "merge: manual"})'
    run field "${WORK}/pr.json" update_type
    assert_output "major"
    run field "${WORK}/pr.json" automerge
    assert_output "manual"
}

@test "the security label is informational and never makes a PR eligible on its own" {
    edit_fixture '
d["pr"]["labels"].append({"name": "security"})
d["pr"]["user"] = {"login": "renovate[bot]", "node_id": "MDQ6VXNlcjE=", "type": "User"}'
    run field "${WORK}/pr.json" security_label
    assert_output "true"
    run field "${WORK}/pr.json" eligible
    assert_output "false"
    run field "${WORK}/pr.json" skip_reason
    assert_output "not-renovate"
}

@test "a PR from a fork is not eligible, even on a renovate/ branch" {
    edit_fixture 'd["pr"]["head"]["repo"]["full_name"] = "someone/truenas-apps"'
    run field "${WORK}/pr.json" eligible
    assert_output "false"
    run field "${WORK}/pr.json" skip_reason
    assert_output "fork"
}

@test "a PR against another base branch is not eligible" {
    edit_fixture 'd["pr"]["base"]["ref"] = "release"'
    run field "${WORK}/pr.json" skip_reason
    assert_output "wrong-base"
}

@test "unknown or missing type labels classify as unknown, never as a lower risk" {
    edit_fixture 'd["pr"]["labels"] = []'
    run field "${WORK}/pr.json" update_type
    assert_output "unknown"
    edit_fixture 'd["pr"]["labels"] = [{"name": "type/patch"}, {"name": "type/surprise"}]'
    run field "${WORK}/pr.json" update_type
    assert_output "unknown"
}

@test "invalid input fails with a clear error" {
    run bash -c "printf 'not json' | python3 '${CLASSIFY}'"
    assert_failure 2
    assert_output --partial "invalid JSON"
    run bash -c "printf '[]' | python3 '${CLASSIFY}'"
    assert_failure 2
}

# The shared preset adds "merge: auto" to non-major updates even where a local
# rule turns automerge off, so classify.py trusts only "merge: manual". Every
# local rule that disables automerge must therefore add that label.
@test "renovate: every rule that disables automerge labels its PRs merge: manual" {
    # shellcheck disable=SC2016 # The single-quoted argument is JavaScript for node.
    run node -e '
        const fs = require("node:fs");
        const config = require("node:vm").runInNewContext(
            `(${fs.readFileSync(process.argv[1], "utf8")})`, {},
            { timeout: 1000, contextCodeGeneration: { strings: false, wasm: false } }
        );
        const missing = config.packageRules
            .filter(r => r.automerge === false && !(r.addLabels ?? []).includes("merge: manual"))
            .map(r => r.description);
        if (missing.length) { console.log(missing.join("\n")); process.exit(1); }
        console.log(config.packageRules.filter(r => r.automerge === false).length);
    ' "${REPO_ROOT}/renovate.json5"
    assert_success
    [[ "${output}" -ge 1 ]] || fail "expected at least one automerge: false rule, got: ${output}"
}

@test "image changes are paired per change block, never across services" {
    # One service drops its image for a build; another updates its tag.
    edit_fixture 'd["files"] = [{"filename": "services/app/compose.yaml", "patch": "@@ -3,3 +3,3 @@\n   cache:\n-    image: redis:7\n+    build: .\n   web:\n@@ -9,3 +9,3 @@\n   worker:\n-    image: alpine:3.20\n+    image: alpine:3.21\n"}]'
    run field "${WORK}/pr.json" images
    assert_output '[{"file": "services/app/compose.yaml", "new": null, "old": "redis:7"}, {"file": "services/app/compose.yaml", "new": "alpine:3.21", "old": "alpine:3.20"}]'
}