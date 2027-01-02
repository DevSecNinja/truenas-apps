#!/usr/bin/env bats
# Renovate policy: PostgreSQL and pgautoupgrade majors wait for Dependency
# Dashboard approval (#1955). Local JSON5 policy check, as in adguard_renovate_group.bats; it does
# not resolve the remote presets or replace renovate-config-validator.

setup() {
    load '../helpers/common'
}

_check_postgres_major_hold() {
    node -e '
        const assert = require("node:assert/strict");
        const fs = require("node:fs");
        const path = require("node:path");
        const [root, mutationJson] = process.argv.slice(1);
        const config = JSON.parse(JSON.stringify(require("node:vm").runInNewContext(
            `(${fs.readFileSync(path.join(root, "renovate.json5"), "utf8")})`, {},
            { timeout: 1000, contextCodeGeneration: { strings: false, wasm: false } }
        )));
        const rules = config.packageRules;
        rules.push(...JSON.parse(mutationJson || "[]"));
        const pkgs = ["docker.io/library/postgres", "docker.io/pgautoupgrade/pgautoupgrade"];

        // Every compose file and backup-test script names the images in full,
        // so the package-name rule covers all of them.
        const sources = [
            ...fs.readdirSync(path.join(root, "services")).flatMap(app => {
                const dir = path.join(root, "services", app);
                return fs.statSync(dir).isDirectory()
                    ? fs.readdirSync(dir).filter(f => /^compose(\..+)?\.ya?ml$/.test(f)).map(f => path.join(dir, f))
                    : [];
            }),
            ...fs.readdirSync(path.join(root, "scripts")).filter(f => f.endsWith(".sh"))
                .map(f => path.join(root, "scripts", f)),
        ];
        const names = sources.flatMap(f => [...fs.readFileSync(f, "utf8")
            .matchAll(/(?:image:\s*|IMAGE=)["\x27]?([^\s"\x27:@]+):/g)].map(m => m[1]))
            .filter(n => /^(docker\.io\/)?((library|pgautoupgrade)\/)?(postgres|pgautoupgrade)$/.test(n));
        for (const pkg of pkgs) assert.ok(names.includes(pkg), `expected ${pkg} image references`);
        for (const name of names) assert.ok(pkgs.includes(name), `use the full Docker Hub name: ${name}`);

        const index = rules.findIndex(r => r.dependencyDashboardApproval === true
            && pkgs.every(p => (r.matchPackageNames ?? []).includes(p)));
        assert.notEqual(index, -1, "expected one dashboard-approval rule for both images");
        const rule = rules[index];
        assert.deepEqual(rule.matchUpdateTypes, ["major"], "only majors wait for approval");
        assert.deepEqual(rule.matchDatasources, ["docker"]);

        // No later rule that can match a held major may switch the approval
        // off again. Fails closed: a missing selector, a glob, extglob, regex or
        // negation counts as a possible match; other selectors only narrow the
        // match. Renovate compares names case-insensitively.
        const literal = v => typeof v === "string" && v !== "" && !/[*?{}[\]()!+@|]/.test(v)
            && !v.startsWith("/");
        const mayMatch = (rule, key, wanted) => !Object.hasOwn(rule, key)
            || [rule[key]].flat().some(v => !literal(v) || wanted.includes(v.toLowerCase()));
        for (const later of rules.slice(index + 1)) {
            if (later.dependencyDashboardApproval !== false) continue;
            const overrides = mayMatch(later, "matchPackageNames", pkgs)
                && mayMatch(later, "matchUpdateTypes", ["major"])
                && mayMatch(later, "matchDatasources", ["docker"]);
            assert.ok(!overrides, `later rule drops the approval: ${later.description}`);
        }
        console.log("true");
    ' "${REPO_ROOT}" "${1:-}"
}

@test "renovate: PostgreSQL and pgautoupgrade major updates wait for Dependency Dashboard approval" {
    run _check_postgres_major_hold
    assert_success
    assert_output true
}

@test "renovate: a later rule that drops the PostgreSQL approval fails the policy" {
    run _check_postgres_major_hold '[{"description": "drop", "matchPackageNames": ["docker.io/pgautoupgrade/pgautoupgrade"], "dependencyDashboardApproval": false}]'
    assert_failure
    assert_output --partial "later rule drops the approval: drop"
}

@test "renovate: later approval opt-outs for other images or non-major updates keep the hold" {
    run _check_postgres_major_hold '[{"description": "other image", "matchPackageNames": ["docker.io/library/redis"], "dependencyDashboardApproval": false}, {"description": "patch only", "matchPackageNames": ["docker.io/library/postgres"], "matchUpdateTypes": ["patch"], "dependencyDashboardApproval": false}]'
    assert_success
    assert_output true
}

@test "renovate: a later approval opt-out without a package selector fails the policy" {
    run _check_postgres_major_hold '[{"description": "all majors", "matchUpdateTypes": ["major"], "dependencyDashboardApproval": false}]'
    assert_failure
    assert_output --partial "later rule drops the approval: all majors"
}

@test "renovate: later approval opt-outs with differently cased or extglob package names fail the policy" {
    local name
    for name in "Docker.io/Library/Postgres" "@(docker.io/library/postgres)"; do
        run _check_postgres_major_hold "[{\"description\": \"${name}\", \"matchPackageNames\": [\"${name}\"], \"dependencyDashboardApproval\": false}]"
        assert_failure
        assert_output --partial "later rule drops the approval: ${name}"
    done
}