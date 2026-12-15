import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { runInNewContext } from "node:vm";

// Source-policy tests for digest-only Renovate updates (#1270). The shared
// preset disables them; renovate.json5 re-enables them for publishers that
// rebuild exact version tags, and for tag-scoped exceptions (mutable channels,
// rolling tags). This evaluates the local JSON5 only: it does not resolve the
// remote presets or validate the Renovate schema.
const renovate = JSON.parse(JSON.stringify(runInNewContext(
    `(${readFileSync(new URL("../../renovate.json5", import.meta.url), "utf8")})`,
    {},
    { timeout: 1_000, contextCodeGeneration: { strings: false, wasm: false } },
)));
const rules = renovate.packageRules;

// An omitted selector matches everything, so a rule without matchUpdateTypes
// or matchDatasources also re-enables Docker digest updates.
const matchesAll = (rule, field, value) => !Object.hasOwn(rule, field) || rule[field].includes(value);
const enablesDigest = (rule) => rule.enabled === true && matchesAll(rule, "matchUpdateTypes", "digest");
const dockerDigestRules = rules.filter((rule) => enablesDigest(rule) && matchesAll(rule, "matchDatasources", "docker"));
const publisherRules = dockerDigestRules.filter((rule) => !Object.hasOwn(rule, "matchCurrentValue"));

// Enough of Renovate's glob matching for the literal and `/**` patterns used here.
function globMatches(pattern, name) {
    const escaped = pattern.replace(/[.+?^${}()|[\]\\]/g, "\\$&").replaceAll("**", ".*");
    return new RegExp(`^${escaped}$`).test(name);
}

function digestEnabledForAllTags(name) {
    return publisherRules.some((rule) => !Object.hasOwn(rule, "matchPackageNames")
        || rule.matchPackageNames.some((pattern) => globMatches(pattern, name)));
}

test("digest_policy: exactly one publisher-wide rule with the reviewed allowlist", () => {
    assert.equal(publisherRules.length, 1, "expected exactly one publisher-wide digest rule");
    const [rule] = publisherRules;
    assert.deepEqual([...rule.matchPackageNames].sort(), [
        "docker.io/library/**",
        "docker.io/linuxserver/**",
        "docker.io/pgautoupgrade/pgautoupgrade",
        "ghcr.io/linuxserver/**",
        "lscr.io/linuxserver/**",
    ]);
    assert.deepEqual(rule.matchDatasources, ["docker"]);
    assert.deepEqual(rule.matchUpdateTypes, ["digest"]);
});

test("digest_policy: publisher rule inherits soak, automerge and grouping from the shared presets", () => {
    // A groupName here would also move lscr.io/ghcr.io digests off their
    // docker-gated- branch, so they would skip the pr-cooldown soak.
    const allowed = new Set(["description", "enabled", "matchDatasources", "matchPackageNames", "matchUpdateTypes"]);
    assert.deepEqual(Object.keys(publisherRules[0]).filter((key) => !allowed.has(key)), []);
});

test("digest_policy: only allowlisted publishers get digest updates for every tag", () => {
    for (const name of [
        "docker.io/library/busybox",
        "docker.io/library/postgres",
        "docker.io/library/mongo",
        "docker.io/linuxserver/socket-proxy",
        "lscr.io/linuxserver/plex",
        "ghcr.io/linuxserver/unifi-network-application",
        "docker.io/pgautoupgrade/pgautoupgrade",
    ]) {
        assert.ok(digestEnabledForAllTags(name), `${name} should get digest updates`);
    }
    for (const name of [
        "dhi.io/redis",
        "docker.io/dhi/alloy",
        "docker.io/mauriceboe/trek",
        "docker.io/libraryx/busybox",
        "docker.io/pgautoupgrade/pgautoupgrade-extra",
        "ghcr.io/immich-app/immich-server",
        "ghcr.io/linuxserver-labs/prometheus-exporter",
        "quay.io/prometheuscommunity/postgres-exporter",
    ]) {
        assert.ok(!digestEnabledForAllTags(name), `${name} must not get digest updates`);
    }
});

test("digest_policy: every other digest re-enable stays scoped", () => {
    for (const rule of dockerDigestRules.filter((rule) => !publisherRules.includes(rule))) {
        const shape = /^\/(.*)\/$/.exec(rule.matchCurrentValue);
        assert.ok(shape, `${rule.description}: matchCurrentValue must be a regex`);
        const tag = new RegExp(shape[1]);
        for (const exact of ["1.38.0", "version-10.6.101", "2026.11.0"]) {
            assert.ok(!tag.test(exact), `${rule.description}: must not match exact tag ${exact}`);
        }
    }
    for (const rule of rules.filter((rule) => enablesDigest(rule) && !dockerDigestRules.includes(rule))) {
        assert.ok(
            Array.isArray(rule.matchDatasources) && rule.matchDatasources.length > 0,
            `${rule.description}: non-Docker digest rules must name their datasource`,
        );
    }
});

test("digest_policy: per-app review rules still override the publisher rule", () => {
    const index = rules.indexOf(publisherRules[0]);
    for (const file of ["services/pocket-id/compose.yaml", "services/trek/compose.yaml"]) {
        const review = rules.findIndex((rule) => rule.matchFileNames?.includes(file) && rule.automerge === false);
        assert.ok(review > index, `${file} review rule must come after the publisher rule`);
    }
});
