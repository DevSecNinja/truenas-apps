#!/usr/bin/env bats
# Renovate policy: dhi.io update candidates are frozen while they soak.
# Local JSON5 policy check, as in adguard_renovate_group.bats; it does not
# resolve the remote presets or replace renovate-config-validator.

setup() {
  load '../helpers/common'
}

_check_dhi_freeze() {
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
        // A candidate that kept restarting its soak (#1035). The other one,
        // dhi.io/alloy (#1030), left with the Alloy app.
        for (const pkg of ["dhi.io/playwright"]) {
            assert.ok(images.has(pkg), `${pkg} not in any compose file`);
        }

        const rules = config.packageRules;
        const frozen = rules.filter(r => r.rebaseWhen === "never");
        assert.equal(frozen.length, 1, "expected one rebaseWhen never rule");
        const rule = frozen[0];
        assert.deepEqual(rule.matchPackageNames, ["dhi.io/**"]);
        assert.deepEqual(rule.matchDatasources, ["docker"]);
        // Every DHI image falls under the glob.
        for (const pkg of images) assert.ok(pkg.startsWith("dhi.io/"), pkg);

        // No later rule may set rebaseWhen for a dhi.io image again.
        const index = rules.indexOf(rule);
        for (const later of rules.slice(index + 1)) {
            if (!Object.hasOwn(later, "rebaseWhen")) continue;
            const names = later.matchPackageNames ?? [];
            assert.ok(names.length > 0, `later rebaseWhen rule without package names: ${later.description}`);
            for (const name of names) {
                assert.ok(!name.startsWith("dhi.io") && !/[*/]/.test(name[0]) && !name.includes("*"),
                    `later rule may reset the freeze for dhi.io: ${later.description}`);
            }
        }
        console.log(images.size);
    ' "${REPO_ROOT}/renovate.json5" "${REPO_ROOT}/services"
}

@test "renovate: one rule freezes every dhi.io update candidate while it soaks" {
  run _check_dhi_freeze
  assert_success
  [[ "${output}" -ge 2 ]] || fail "expected at least two dhi.io images, got: ${output}"
}
