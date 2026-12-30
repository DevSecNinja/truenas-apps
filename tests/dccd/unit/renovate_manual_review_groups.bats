#!/usr/bin/env bats
# Renovate policy: a manual-review rule keeps its packages off the weekly
# batch branch. Renovate turns automerge off for a whole group as soon as one
# of its updates sets automerge false (DevSecNinja/.github#809).
# Local JSON5 policy check, as in adguard_renovate_group.bats; it does not
# resolve the remote presets or replace renovate-config-validator.

setup() {
  load '../helpers/common'
}

# Optional $1: JSON mutation for the fixture cases:
# {"unset": {"<description>": ["key"]}, "patch": {"<description>": {...}}, "append": [rule]}
_check_manual_review_groups() {
  # shellcheck disable=SC2016 # The single-quoted argument is JavaScript for node.
  node -e '
        const assert = require("node:assert/strict");
        const fs = require("node:fs");
        const [renovatePath, mutationJson] = process.argv.slice(1);
        const config = JSON.parse(JSON.stringify(require("node:vm").runInNewContext(
            `(${fs.readFileSync(renovatePath, "utf8")})`, {},
            { timeout: 1000, contextCodeGeneration: { strings: false, wasm: false } }
        )));
        const rules = config.packageRules;
        const mutation = JSON.parse(mutationJson || "{}");
        const byDescription = d => {
            const rule = rules.find(r => r.description === d);
            assert.ok(rule, `fixture: no rule ${d}`);
            return rule;
        };
        for (const [d, keys] of Object.entries(mutation.unset ?? {})) for (const k of keys) delete byDescription(d)[k];
        for (const [d, changes] of Object.entries(mutation.patch ?? {})) Object.assign(byDescription(d), changes);
        rules.push(...(mutation.append ?? []));

        // The shared groups.json5 batch rule puts every non-major update here.
        const weekly = { groupName: "all non-major dependencies", groupSlug: "all-non-major" };
        const slugify = s => s.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");
        // Renovate names a group branch after groupSlug, else groupName, and
        // only groups an update whose groupName is set (branch-name.ts).
        const branch = s => s.groupName ? slugify(s.groupSlug ?? s.groupName) : null;
        // applyPackageRules: a rule with groupName but no groupSlug replaces
        // an inherited slug with its slugified name.
        const apply = (s, rule) => {
            const next = { ...s };
            if (Object.hasOwn(rule, "groupName")) {
                next.groupName = rule.groupName;
                if (rule.groupName && next.groupSlug && !Object.hasOwn(rule, "groupSlug")) {
                    next.groupSlug = slugify(rule.groupName);
                }
            }
            if (Object.hasOwn(rule, "groupSlug")) next.groupSlug = rule.groupSlug;
            return next;
        };

        // Matcher comparison fails closed: anything that is not a plain
        // literal list counts as a possible partial overlap.
        const selectors = r => Object.keys(r).filter(k => k.startsWith("match"));
        const values = (r, k) => [r[k]].flat();
        const literal = v => typeof v === "string" && v !== "" && !/[*?{}[\]]/.test(v)
            && !v.startsWith("!") && !v.startsWith("/");
        const literals = (r, k) => values(r, k).length > 0 && values(r, k).every(literal);
        const disjoint = (g, r) => selectors(g).some(k => Object.hasOwn(r, k)
            && literals(g, k) && literals(r, k)
            && !values(r, k).some(v => values(g, k).includes(v)));
        const covers = (g, r) => selectors(g).every(k => Object.hasOwn(r, k)
            && (JSON.stringify(values(g, k)) === JSON.stringify(values(r, k))
                || (literals(g, k) && literals(r, k) && values(r, k).every(v => values(g, k).includes(v)))));
        const groups = r => Object.hasOwn(r, "groupName") || Object.hasOwn(r, "groupSlug");

        let checked = 0;
        const failures = [];
        for (const rule of rules) {
            if (rule.automerge !== false) continue;
            checked++;
            // Every grouping the updates of this rule can end with, from the
            // worst case: a non-major update already in the weekly batch.
            let states = [weekly];
            for (const g of rules) {
                if (!groups(g)) continue;
                if (g === rule || covers(g, rule)) states = states.map(s => apply(s, g));
                else if (!disjoint(g, rule)) states = [...states, ...states.map(s => apply(s, g))];
                states = [...new Map(states.map(s => [JSON.stringify(s), s])).values()];
            }
            if (states.some(s => branch(s) === weekly.groupSlug)) {
                failures.push(`${rule.description}: can land on the weekly branch; set groupName null or its own group`);
            }
        }
        assert.deepEqual(failures, []);
        console.log(checked);
    ' "${REPO_ROOT}/renovate.json5" "${1:-}"
}

@test "renovate: every manual-review rule keeps its packages off the weekly branch" {
  run _check_manual_review_groups
  assert_success
  [[ "${output}" -ge 1 ]] || fail "expected at least one automerge false rule, got: ${output}"
}

@test "renovate: a manual-review rule without its own group fails the check" {
  run _check_manual_review_groups '{"unset": {"Require operator review for Meilisearch version upgrades": ["groupName"]}}'
  assert_failure
  assert_output --partial "Meilisearch version upgrades: can land on the weekly branch"
}

@test "renovate: a later rule that restores the weekly group after an explicit opt-out fails the check" {
  run _check_manual_review_groups '{"append": [{"matchPackageNames": ["docker.io/getmeili/meilisearch"], "groupName": "all non-major dependencies", "groupSlug": "all-non-major"}]}'
  assert_failure
  assert_output --partial "Meilisearch version upgrades: can land on the weekly branch"
}

@test "renovate: a later rule that restores the weekly slug after an inherited opt-out fails the check" {
  run _check_manual_review_groups '{"append": [{"matchPackageNames": ["ghcr.io/devsecninja/excalidraw"], "groupName": "weekly", "groupSlug": "all-non-major"}]}'
  assert_failure
  assert_output --partial "self-built Excalidraw image: can land on the weekly branch"
}

@test "renovate: a manual-review group with the weekly slug fails the check" {
  run _check_manual_review_groups '{"patch": {"Update the Immich server and machine-learning images together; merge by hand": {"groupSlug": "all-non-major"}}}'
  assert_failure
  assert_output --partial "merge by hand: can land on the weekly branch"
}
