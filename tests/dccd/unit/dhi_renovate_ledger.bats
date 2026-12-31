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
        const [renovatePath, servicesDir] = process.argv.slice(1);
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
        const relaxing = ["minimumReleaseAge", "minimumReleaseAgeBehaviour", "overrideDatasource", "internalChecksFilter"];
        for (const later of rules.slice(rules.indexOf(rule) + 1)) {
            const names = later.matchPackageNames ?? [];
            if (!names.some(n => n.startsWith("dhi.io"))) continue;
            for (const key of relaxing) {
                assert.ok(!Object.hasOwn(later, key), `${later.description} sets ${key} for dhi.io`);
            }
        }
        console.log(images.size);
    ' "${REPO_ROOT}/renovate.json5" "${REPO_ROOT}/services"
}

_check_dhi_digest() {
  # shellcheck disable=SC2016 # The single-quoted argument is JavaScript for node.
  node -e '
        const assert = require("node:assert/strict");
        const fs = require("node:fs");
        const config = JSON.parse(JSON.stringify(require("node:vm").runInNewContext(
            `(${fs.readFileSync(process.argv[1], "utf8")})`, {},
            { timeout: 1000, contextCodeGeneration: { strings: false, wasm: false } }
        )));
        const rules = config.packageRules;
        const ledger = rules.findIndex(r => r.overrideDatasource === "custom.first-seen");
        const covers = (r, field, value) => !Object.hasOwn(r, field) || r[field].includes(value);
        const dhi = r => (r.matchPackageNames ?? []).some(n => n.startsWith("dhi.io"));
        const enabling = rules.filter(r => r.enabled === true && covers(r, "matchUpdateTypes", "digest") && dhi(r));
        assert.equal(enabling.length, 1, "expected one rule that enables dhi.io digest updates");
        const [rule] = enabling;
        // Only after the override, on the ledger datasource: never registry digests.
        assert.ok(rules.indexOf(rule) > ledger, "the digest rule must come after the ledger rule");
        assert.deepEqual(rule.matchDatasources, ["custom.first-seen"]);
        assert.deepEqual(rule.matchPackageNames, ["dhi.io/**"]);
        assert.deepEqual(rule.matchUpdateTypes, ["digest"]);
        // The ledger soak is the gate: nothing else may be loosened here.
        const allowed = new Set(["description", "enabled", "matchDatasources", "matchPackageNames", "matchUpdateTypes"]);
        assert.deepEqual(Object.keys(rule).filter(k => !allowed.has(k)), []);
        console.log("true");
    ' "${REPO_ROOT}/renovate.json5"
}

@test "renovate: dhi.io images soak through the first-seen ledger" {
  run _check_dhi_ledger
  assert_success
  [[ "${output}" -ge 2 ]] || fail "expected at least two dhi.io images, got: ${output}"
}

@test "renovate: dhi.io digest updates come only from the ledger's soaked digests" {
  run _check_dhi_digest
  assert_success
  assert_output true
}
