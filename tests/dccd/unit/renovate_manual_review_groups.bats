#!/usr/bin/env bats
# Renovate policy: a manual-review rule keeps its packages out of the weekly
# group. Renovate turns automerge off for a whole group as soon as one of its
# updates sets automerge false (DevSecNinja/.github#809).
# Local JSON5 policy check, as in adguard_renovate_group.bats; it does not
# resolve the remote presets or replace renovate-config-validator.

setup() {
  load '../helpers/common'
}

_check_manual_review_groups() {
  # shellcheck disable=SC2016 # The single-quoted argument is JavaScript for node.
  node -e '
        const assert = require("node:assert/strict");
        const fs = require("node:fs");
        const [renovatePath] = process.argv.slice(1);
        const config = JSON.parse(JSON.stringify(require("node:vm").runInNewContext(
            `(${fs.readFileSync(renovatePath, "utf8")})`, {},
            { timeout: 1000, contextCodeGeneration: { strings: false, wasm: false } }
        )));
        const weekly = "all non-major dependencies";
        const rules = config.packageRules;
        const matchers = r => Object.keys(r).filter(k => k.startsWith("match"));
        let checked = 0;
        rules.forEach((rule, index) => {
            if (rule.automerge !== false) return;
            checked++;
            if (Object.hasOwn(rule, "groupName")) {
                assert.notEqual(rule.groupName, weekly, `${rule.description}: joins the weekly group`);
                return;
            }
            // Otherwise an earlier rule must already set groupName null for
            // every package by name alone, so it applies to every update.
            const names = rule.matchPackageNames ?? [];
            assert.ok(names.length > 0,
                `${rule.description}: automerge false without groupName can join the weekly group`);
            for (const name of names) {
                const covered = rules.slice(0, index).some(r =>
                    r.groupName === null
                    && matchers(r).length === 1
                    && (r.matchPackageNames ?? []).includes(name));
                assert.ok(covered,
                    `${rule.description}: ${name} can join the weekly group; set groupName null`);
            }
        });
        console.log(checked);
    ' "${REPO_ROOT}/renovate.json5"
}

@test "renovate: every manual-review rule keeps its packages out of the weekly group" {
  run _check_manual_review_groups
  assert_success
  [[ "${output}" -ge 1 ]] || fail "expected at least one automerge false rule, got: ${output}"
}
