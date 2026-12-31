#!/usr/bin/env bats
# Renovate policy: dhi.io images take their release dates from the first-seen
# ledger, which soaks every rebuilt digest on its own.
# Local JSON5 policy check, as in adguard_renovate_group.bats; it does not
# resolve the remote presets or replace renovate-config-validator.

setup() {
  load '../helpers/common'
}

_check_dhi_ledger() {
  # shellcheck disable=SC2016 # The single-quoted argument is JavaScript for node.
  node -e '
        const assert = require("node:assert/strict");
        const fs = require("node:fs");
        const path = require("node:path");
        const [renovatePath, servicesDir, extraJson] = process.argv.slice(1);
        const config = JSON.parse(JSON.stringify(require("node:vm").runInNewContext(
            `(${fs.readFileSync(renovatePath, "utf8")})`, {},
            { timeout: 1000, contextCodeGeneration: { strings: false, wasm: false } }
        )));
        const images = new Set();
        for (const app of fs.readdirSync(servicesDir)) {
            const dir = path.join(servicesDir, app);
            if (!fs.statSync(dir).isDirectory()) continue;
            for (const file of fs.readdirSync(dir).filter(f => /^compose(\..+)?\.ya?ml$/.test(f))) {
                for (const m of fs.readFileSync(path.join(dir, file), "utf8").matchAll(/^\s*image:\s*(dhi\.io\/\S+)/gm)) {
                    images.add(m[1].split("@")[0].replace(/:[^/]+$/, ""));
                }
            }
        }
        // A candidate whose rebuilds kept restarting the PR-age cooldown (#1035).
        assert.ok(images.has("dhi.io/playwright"), "dhi.io/playwright not in any compose file");

        const rules = config.packageRules;
        const ledgerRules = rules.filter(r => r.overrideDatasource === "custom.first-seen");
        assert.equal(ledgerRules.length, 1, "expected one first-seen ledger rule");
        const rule = ledgerRules[0];
        // Name only: a matchDatasources docker rule stops matching after the override.
        // Every dhi.io image in a compose file is listed by name (no glob, so
        // the fail-closed grouping tests can still reason about the rule).
        for (const pkg of images) {
            assert.ok(rule.matchPackageNames.includes(pkg), `${pkg} is not routed through the ledger`);
        }
        assert.equal(rule.matchDatasources, undefined);
        assert.equal(rule.minimumReleaseAgeBehaviour, "timestamp-required");
        assert.equal(rule.additionalBranchPrefix, "");
        assert.equal(rule.groupName, null);

        // The ledger soak is the only soak for these images: no rule may freeze
        // them again or loosen the release-age check after the override.
        assert.ok(!rules.some(r => r.rebaseWhen === "never"), "a rebaseWhen never rule is back");
        // A later rule counts as matching dhi.io unless a literal selector
        // proves otherwise (fails closed on globs, regexes and negations).
        // After the override the datasource is custom.first-seen, and compose
        // images come from the docker-compose manager.
        rules.push(...JSON.parse(extraJson || "[]"));
        const literal = v => typeof v === "string" && v !== "" && !/[*?{}[\]]/.test(v)
            && !v.startsWith("!") && !v.startsWith("/");
        const excludes = (r, key, ok) => Array.isArray(r[key]) && r[key].length > 0
            && r[key].every(v => literal(v) && !ok(v));
        const disjoint = r => excludes(r, "matchPackageNames", v => v.startsWith("dhi.io/"))
            || excludes(r, "matchDatasources", v => v === "custom.first-seen")
            || excludes(r, "matchManagers", v => v === "docker-compose");
        const relaxing = ["minimumReleaseAge", "minimumReleaseAgeBehaviour", "overrideDatasource", "internalChecksFilter"];
        for (const later of rules.slice(rules.indexOf(rule) + 1)) {
            if (disjoint(later)) continue;
            for (const key of relaxing) {
                assert.ok(!Object.hasOwn(later, key), `${later.description ?? "rule"} sets ${key} for dhi.io`);
            }
        }
        console.log(images.size);
    ' "${REPO_ROOT}/renovate.json5" "${REPO_ROOT}/services" "${1:-}"
}

_check_dhi_digest() {
  # shellcheck disable=SC2016 # The single-quoted argument is JavaScript for node.
  node -e '
        const assert = require("node:assert/strict");
        const fs = require("node:fs");
        const path = require("node:path");
        const [renovatePath, servicesDir, extraJson] = process.argv.slice(1);
        const config = JSON.parse(JSON.stringify(require("node:vm").runInNewContext(
            `(${fs.readFileSync(renovatePath, "utf8")})`, {},
            { timeout: 1000, contextCodeGeneration: { strings: false, wasm: false } }
        )));
        // The exact dhi.io tags pinned today, for matchCurrentValue scoping.
        const tags = new Set(["1.63.0-debian13"]);
        for (const app of fs.readdirSync(servicesDir)) {
            const dir = path.join(servicesDir, app);
            if (!fs.statSync(dir).isDirectory()) continue;
            for (const file of fs.readdirSync(dir).filter(f => /^compose(\..+)?\.ya?ml$/.test(f))) {
                for (const m of fs.readFileSync(path.join(dir, file), "utf8").matchAll(/^\s*image:\s*dhi\.io\/[^:\s]+:([^@\s]+)/gm)) {
                    tags.add(m[1]);
                }
            }
        }
        const rules = config.packageRules;
        rules.push(...JSON.parse(extraJson || "[]"));
        const ledger = rules.findIndex(r => r.overrideDatasource === "custom.first-seen");
        const digestRules = rules.filter(r => r.description === "Re-enable soaked digest updates for dhi.io images on the first-seen ledger");
        assert.equal(digestRules.length, 1, "expected the dhi.io ledger digest rule");
        const [rule] = digestRules;
        // Only after the override, on the ledger datasource: never registry digests.
        assert.ok(rules.indexOf(rule) > ledger, "the digest rule must come after the ledger rule");
        assert.deepEqual(rule.matchDatasources, ["custom.first-seen"]);
        assert.deepEqual(rule.matchPackageNames, ["dhi.io/**"]);
        assert.deepEqual(rule.matchUpdateTypes, ["digest"]);
        // The ledger soak is the gate: nothing else may be loosened here.
        const allowed = new Set(["description", "enabled", "matchDatasources", "matchPackageNames", "matchUpdateTypes"]);
        assert.deepEqual(Object.keys(rule).filter(k => !allowed.has(k)), []);

        // Every other rule counts as reaching dhi.io digest updates on exact
        // version tags unless a literal selector or its matchCurrentValue
        // proves otherwise (fails closed on globs, regexes and negations).
        const literal = v => typeof v === "string" && v !== "" && !/[*?{}[\]]/.test(v)
            && !v.startsWith("!") && !v.startsWith("/");
        const excludes = (r, key, ok) => Array.isArray(r[key]) && r[key].length > 0
            && r[key].every(v => literal(v) && !ok(v));
        const scopedAway = r => {
            if (!Object.hasOwn(r, "matchCurrentValue")) return false;
            const shape = /^\/(.*)\/$/.exec(r.matchCurrentValue);
            if (!shape) return !tags.has(r.matchCurrentValue);
            return ![...tags].some(tag => new RegExp(shape[1]).test(tag));
        };
        const disjoint = r => excludes(r, "matchPackageNames", v => v.startsWith("dhi.io/"))
            || excludes(r, "matchDatasources", v => v === "docker" || v === "custom.first-seen")
            || excludes(r, "matchManagers", v => v === "docker-compose")
            || excludes(r, "matchUpdateTypes", v => v === "digest")
            || scopedAway(r);
        for (const other of rules) {
            if (other === rule || !Object.hasOwn(other, "enabled") || disjoint(other)) continue;
            const what = other.description ?? "rule";
            // An extra opt-in could reach off-ledger digests; a later disable
            // switches the ledger-backed ones off again.
            if (other.enabled === true) assert.fail(`${what} also enables dhi.io digest updates`);
            else if (rules.indexOf(other) > rules.indexOf(rule)) assert.fail(`${what} disables dhi.io digest updates`);
        }
        console.log("true");
    ' "${REPO_ROOT}/renovate.json5" "${REPO_ROOT}/services" "${1:-}"
}
@test "renovate: dhi.io images soak through the first-seen ledger" {
  run _check_dhi_ledger
  assert_success
  [[ "${output}" -ge 2 ]] || fail "expected at least two dhi.io images, got: ${output}"
}

@test "renovate: a later rule with a broad matcher may not loosen the dhi.io soak" {
  local rule
  for rule in \
    '{"matchDatasources":["custom.first-seen"],"minimumReleaseAge":"0"}' \
    '{"matchPackageNames":["**"],"minimumReleaseAge":"0"}' \
    '{"matchPackageNames":["/^dhi\\\\./"],"internalChecksFilter":"none"}' \
    '{"matchPackageNames":["!ghcr.io/**"],"overrideDatasource":"docker"}' \
    '{"minimumReleaseAgeBehaviour":"timestamp-optional"}'; do
    run _check_dhi_ledger "[${rule}]"
    assert_failure
    assert_output --partial "for dhi.io"
  done
}

@test "renovate: a later rule that provably excludes dhi.io may set its own release age" {
  local rule
  for rule in \
    '{"matchDatasources":["docker"],"minimumReleaseAge":"0"}' \
    '{"matchPackageNames":["ghcr.io/example/app"],"minimumReleaseAge":"0"}' \
    '{"matchManagers":["npm"],"minimumReleaseAge":"0"}'; do
    run _check_dhi_ledger "[${rule}]"
    assert_success
  done
}
@test "renovate: dhi.io digest updates come only from the ledger's soaked digests" {
  run _check_dhi_digest
  assert_success
  assert_output true
}

@test "renovate: another rule may not enable or later disable dhi.io digest updates" {
  local rule
  for rule in \
    '{"matchDatasources":["docker"],"matchUpdateTypes":["digest"],"enabled":true}' \
    '{"matchPackageNames":["/^dhi\\\\./"],"enabled":true}' \
    '{"matchDatasources":["custom.first-seen"],"enabled":false}' \
    '{"matchPackageNames":["dhi.io/redis"],"matchUpdateTypes":["digest"],"enabled":false}'; do
    run _check_dhi_digest "[${rule}]"
    assert_failure
    assert_output --partial "dhi.io digest updates"
  done
}

@test "renovate: tag-scoped and disjoint digest rules leave dhi.io alone" {
  local rule
  for rule in \
    '{"matchDatasources":["docker"],"matchUpdateTypes":["digest"],"matchCurrentValue":"/^(?:latest|beta)$/","enabled":true}' \
    '{"matchPackageNames":["ghcr.io/example/app"],"enabled":false}' \
    '{"matchUpdateTypes":["major"],"enabled":false}'; do
    run _check_dhi_digest "[${rule}]"
    assert_success
  done
}