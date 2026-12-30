#!/usr/bin/env bats
# Renovate policy for the AdGuard Home / Unbound DNS stack.
# Local JSON5 policy check, as in the AirTrail and Trek rules; it does not
# resolve the remote presets or replace renovate-config-validator.

setup() {
    load '../helpers/common'
}

_check_dns_stack_group() {
    node -e '
        const assert = require("node:assert/strict");
        const fs = require("node:fs");
        const [renovatePath, composePath] = process.argv.slice(1);
        const config = JSON.parse(JSON.stringify(require("node:vm").runInNewContext(
            `(${fs.readFileSync(renovatePath, "utf8")})`, {},
            { timeout: 1000, contextCodeGeneration: { strings: false, wasm: false } }
        )));
        const images = [...fs.readFileSync(composePath, "utf8")
            .matchAll(/^\s*image:\s*(\S+)/gm)]
            .map(m => m[1].split("@")[0].replace(/:[^/]+$/, ""));
        const stack = ["docker.io/adguard/adguardhome", "docker.io/madnuttah/unbound"];
        for (const pkg of stack) assert.ok(images.includes(pkg), `${pkg} not in the AdGuard compose file`);

        const rules = config.packageRules;
        const index = rules.findIndex(r => r.groupName === "dns stack");
        assert.notEqual(index, -1, "expected a dns stack group rule");
        assert.equal(rules.filter(r => r.groupName === "dns stack").length, 1);
        const rule = rules[index];
        assert.deepEqual([...rule.matchPackageNames].sort(), [...stack].sort());
        // Majors keep their own manually merged PR; digests stay disabled.
        assert.deepEqual([...rule.matchUpdateTypes].sort(), ["minor", "patch"]);
        // A gated registry would lose its docker-gated- branch and pr-cooldown soak.
        assert.ok(rule.matchPackageNames.every(p => p.startsWith("docker.io/")),
            "only Docker Hub images may join the group");
        assert.equal(rule.automerge, undefined, "keep the shared non-major automerge");

        // No later rule may pull these images back into another group.
        for (const later of rules.slice(index + 1)) {
            if (!Object.hasOwn(later, "groupName")) continue;
            const names = later.matchPackageNames ?? [];
            const files = later.matchFileNames ?? [];
            assert.ok(!stack.some(p => names.includes(p)) && !files.includes("services/adguard/compose.yaml"),
                `later rule overrides the group: ${later.description}`);
        }
        console.log("true");
    ' "${REPO_ROOT}/renovate.json5" "${REPO_ROOT}/services/adguard/compose.yaml"
}

@test "adguard: AdGuard Home and Unbound non-major updates share their own Renovate PR" {
    run _check_dns_stack_group
    assert_success
    assert_output true
}
