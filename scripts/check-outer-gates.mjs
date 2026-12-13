#!/usr/bin/env node
// Enforces the outer-gate policy (docs/ARCHITECTURE.md#outer-gate-policy):
// every Traefik HTTP router reachable from a client entrypoint must sit
// behind Forward Auth, a header secret, or a client certificate. Any other
// router must be listed in services/traefik/outer-gate-exceptions.yaml.
//
// Usage: node scripts/check-outer-gates.mjs [--root DIR] [--today YYYY-MM-DD] [--list]
// Requires yq on PATH (managed by mise). Development and CI only.

import { execFileSync } from "node:child_process";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { dirname, join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const OWNER = "DevSecNinja";
// The routes without an outer gate when the policy started (2026-12-13).
// Only these may stay pending until the owner reviews them; any other route
// needs the owner's approval. This list only ever shrinks.
const PENDING_BASELINE = new Set([
    "services/bitwarden/compose.yaml#bitwarden-rtr",
    "services/dawarich/compose.yaml#dawarich-ingest-rtr",
    "services/gatus/compose.yaml#gatus-rtr",
    "services/home-assistant/compose.yaml#home-assistant-rtr",
    "services/homepage/compose.yaml#homepage-rtr",
    "services/immich/compose.yaml#immich-mobile-rtr",
    "services/openclaw/compose.yaml#openclaw-mobile-rtr",
    "services/plex/compose.yaml#plex-rtr",
    "services/pocket-id/compose.yaml#pocket-id-rtr",
    "services/traefik-forward-auth/compose.svlazext.yaml#traefik-forward-auth-rtr",
    "services/traefik-forward-auth/compose.yaml#traefik-forward-auth-rtr",
    "services/trek/compose.yaml#trek-mcp-rtr",
    "services/unifi/compose.yaml#unifi-guest-rtr",
    "services/unifi/compose.yaml#unifi-rtr",
]);
const EXCEPTIONS_FILE = "services/traefik/outer-gate-exceptions.yaml";
const RULES_DIR = "services/traefik/config/rules";
const STATIC_CONFIG = "services/traefik/config/traefik.yml";
const TRAEFIK_DIR = "services/traefik";
const DATE = /^\d{4}-\d{2}-\d{2}$/;

function parseArgs(argv) {
    const options = {
        root: resolve(dirname(fileURLToPath(import.meta.url)), ".."),
        today: new Date().toISOString().slice(0, 10),
        list: false,
    };
    for (let i = 0; i < argv.length; i++) {
        if (argv[i] === "--root") options.root = resolve(argv[++i]);
        else if (argv[i] === "--today") options.today = argv[++i];
        else if (argv[i] === "--list") options.list = true;
        else throw new Error(`unknown argument: ${argv[i]}`);
    }
    if (!DATE.test(options.today)) throw new Error("--today must be YYYY-MM-DD");
    return options;
}

function readYaml(file, expression = ".") {
    const output = execFileSync("yq", ["-o=json", expression, file], {
        encoding: "utf8",
        stdio: ["ignore", "pipe", "pipe"],
    });
    return JSON.parse(output) ?? {};
}

function toLabelMap(raw) {
    const entries = Array.isArray(raw)
        ? raw.map((label) => {
            const text = String(label);
            const at = text.indexOf("=");
            return at < 0 ? [text, ""] : [text.slice(0, at), text.slice(at + 1)];
        })
        : Object.entries(raw ?? {}).map(([key, value]) => [key, String(value)]);
    return new Map(entries);
}

// Per-service labels with the YAML tag on `labels` (`!override`, `!reset`).
function serviceLabelsOf(path) {
    const services = readYaml(path).services ?? {};
    const tags = readYaml(path, "(.services // {}) | map_values(.labels | tag)");
    return new Map(Object.entries(services).map(([name, service]) => [
        name,
        { labels: toLabelMap(service?.labels), tag: tags[name] },
    ]));
}

function routersOf(labels) {
    const routers = new Map();
    for (const [key, value] of labels) {
        const match = /^traefik\.http\.routers\.([^.]+)\.(.+)$/.exec(key);
        if (!match) continue;
        if (!routers.has(match[1])) routers.set(match[1], {});
        routers.get(match[1])[match[2].toLowerCase()] = value;
    }
    return routers;
}

// Label-defined middlewares, keyed by name, with lower-cased property paths.
function labelMiddlewaresOf(labels) {
    const middlewares = new Map();
    for (const [key, value] of labels) {
        const match = /^traefik\.http\.middlewares\.([^.]+)\.(.+)$/.exec(key);
        if (!match) continue;
        if (!middlewares.has(match[1])) middlewares.set(match[1], {});
        middlewares.get(match[1])[match[2].toLowerCase()] = value;
    }
    return middlewares;
}

function loadFileProvider(root) {
    const middlewares = {};
    const tlsOptions = {};
    const directory = join(root, RULES_DIR);
    if (!existsSync(directory)) return { middlewares, tlsOptions };
    for (const name of readdirSync(directory).filter((file) => /\.ya?ml$/.test(file))) {
        const document = readYaml(join(directory, name));
        Object.assign(middlewares, document.http?.middlewares ?? {});
        Object.assign(tlsOptions, document.tls?.options ?? {});
    }
    return { middlewares, tlsOptions };
}

// The container port after the last ":" (Compose host parts may contain
// "${VAR:-80}"), without a "/tcp" or "/udp" suffix.
function containerPort(value) {
    const text = String(value).trim();
    return text.slice(text.lastIndexOf(":") + 1).replace(/\/(tcp|udp)$/i, "");
}

// Container ports any Traefik Compose file (base or server override) publishes.
function publishedTraefikPorts(root) {
    const ports = new Set();
    const directory = join(root, TRAEFIK_DIR);
    if (!existsSync(directory)) return ports;
    for (const name of readdirSync(directory).filter((file) => /^compose(\.[a-z0-9-]+)?\.ya?ml$/.test(file))) {
        for (const service of Object.values(readYaml(join(directory, name)).services ?? {})) {
            for (const port of service?.ports ?? []) {
                ports.add(typeof port === "object" ? String(port.target) : containerPort(port));
            }
        }
    }
    return ports;
}

// An entrypoint is internal only when its own middlewares include a
// file-provider IP allowlist and Traefik's Compose files do not publish its
// port. Everything else, including an unknown entrypoint, is client-facing.
function internalEntrypoints(root, file) {
    const internal = new Set();
    const path = join(root, STATIC_CONFIG);
    if (!existsSync(path)) return internal;
    const published = publishedTraefikPorts(root);
    for (const [name, entrypoint] of Object.entries(readYaml(path).entryPoints ?? {})) {
        const allowlisted = (entrypoint?.http?.middlewares ?? []).some((reference) => {
            const [middleware, provider] = String(reference).split("@");
            return provider === "file" && (file.middlewares[middleware]?.ipAllowList?.sourceRange ?? []).length > 0;
        });
        if (allowlisted && entrypoint.address && !published.has(containerPort(entrypoint.address))) internal.add(name);
    }
    return internal;
}

function isDenyAllRange(range) {
    return /^192\.0\.2\.\d{1,3}\/(2[4-9]|3[0-2])$/.test(range.trim());
}

// Returns {forwardAuth, denyAll} for a middleware reference, following chains.
function classifyMiddleware(reference, context, seen = new Set()) {
    const result = { forwardAuth: false, denyAll: false };
    if (seen.has(reference)) return result;
    seen.add(reference);
    const [name, provider] = reference.split("@");
    if (provider === "file") {
        const definition = context.file.middlewares[name];
        if (!definition) return result;
        if (definition.forwardAuth) result.forwardAuth = true;
        const ranges = definition.ipAllowList?.sourceRange ?? [];
        if (ranges.length > 0 && ranges.every(isDenyAllRange)) result.denyAll = true;
        for (const member of definition.chain?.middlewares ?? []) {
            const inner = classifyMiddleware(`${member}@file`, context, seen);
            result.forwardAuth ||= inner.forwardAuth;
            result.denyAll ||= inner.denyAll;
        }
        return result;
    }
    if (provider && provider !== "docker") return result;
    const definition = context.labelMiddlewares.get(name);
    if (!definition) return result;
    if (Object.keys(definition).some((key) => key.startsWith("forwardauth."))) result.forwardAuth = true;
    const ranges = definition["ipallowlist.sourcerange"];
    if (ranges && ranges.split(",").every(isDenyAllRange)) result.denyAll = true;
    for (const member of (definition["chain.middlewares"] ?? "").split(",").filter(Boolean)) {
        const inner = classifyMiddleware(member.trim(), context, seen);
        result.forwardAuth ||= inner.forwardAuth;
        result.denyAll ||= inner.denyAll;
    }
    return result;
}

function hasClientCertificate(router, context) {
    const reference = router["tls.options"];
    if (!reference) return false;
    const [name, provider] = reference.split("@");
    if (provider !== "file") return false;
    const clientAuth = context.file.tlsOptions[name]?.clientAuth;
    return clientAuth?.clientAuthType === "RequireAndVerifyClientCert" && (clientAuth.caFiles ?? []).length > 0;
}

// Reads a backtick or double-quoted string literal starting at `at`; Traefik
// accepts both. Returns the decoded value and the index after it.
function readLiteral(text, at) {
    const quote = text[at];
    let value = "";
    for (let index = at + 1; index < text.length; index++) {
        const character = text[index];
        if (character === quote) return { value, next: index + 1 };
        if (quote === '"' && character === "\\") {
            value += text[++index] ?? "";
            continue;
        }
        value += character;
    }
    throw new Error("unterminated string in rule");
}

// Parses a Traefik rule into {matcher, args}, {not}, {and: [...]} and
// {or: [...]} nodes; throws on anything it cannot read.
function parseRule(rule) {
    const text = rule;
    let at = 0;
    const skip = () => {
        while (at < text.length && /\s/.test(text[at])) at++;
    };
    const primary = () => {
        skip();
        if (text[at] === "!") {
            at++;
            return { not: primary() };
        }
        if (text[at] === "(") {
            at++;
            const node = disjunction();
            skip();
            if (text[at] !== ")") throw new Error("unbalanced rule");
            at++;
            return node;
        }
        const name = /^[A-Za-z]+/.exec(text.slice(at));
        if (!name) throw new Error("unreadable rule");
        at += name[0].length;
        skip();
        if (text[at] !== "(") throw new Error("unreadable rule");
        at++;
        const args = [];
        for (skip(); text[at] !== ")"; skip()) {
            if (args.length > 0) {
                if (text[at] !== ",") throw new Error("unreadable matcher arguments");
                at++;
                skip();
            }
            if (text[at] !== "`" && text[at] !== '"') throw new Error("unreadable matcher arguments");
            const literal = readLiteral(text, at);
            args.push(literal.value);
            at = literal.next;
        }
        at++;
        return { matcher: name[0], args };
    };
    const sequence = (operator, next, key) => () => {
        const items = [next()];
        for (skip(); text.startsWith(operator, at); skip()) {
            at += operator.length;
            items.push(next());
        }
        return items.length === 1 ? items[0] : { [key]: items };
    };
    const conjunction = sequence("&&", primary, "and");
    const disjunction = sequence("||", conjunction, "or");
    const tree = disjunction();
    skip();
    if (at !== text.length) throw new Error("unreadable rule");
    return tree;
}

function parseRuleOrNull(rule) {
    try {
        return parseRule(rule ?? "");
    } catch {
        return null;
    }
}

// True when every request the rule can match passes a matcher accepted by `accepts`.
function requiresMatcher(node, accepts) {
    if (node.matcher) return accepts(node);
    if (node.not) return false;
    if (node.and) return node.and.some((child) => requiresMatcher(child, accepts));
    return node.or.every((child) => requiresMatcher(child, accepts));
}

const named = (...names) => (node) => names.includes(node.matcher);

// Header secret: every alternative requires Header(`Name`, `${VAR}`), where
// VAR is a SOPS-encrypted entry of the service's secret file.
function hasHeaderSecret(rule, secrets) {
    const tree = parseRuleOrNull(rule);
    if (!tree) return false;
    return requiresMatcher(tree, (node) => {
        if (node.matcher !== "Header" || node.args.length !== 2) return false;
        const variable = /^\$\{([A-Z][A-Z0-9_]*)\}$/.exec(node.args[1]);
        return /^[A-Za-z0-9-]+$/.test(node.args[0]) && variable !== null && secrets.has(variable[1]);
    });
}

// Routers on a shared internal entrypoint must scope each request to a
// consumer address, a method and a path.
function isScopedInternalRule(rule) {
    const tree = parseRuleOrNull(rule);
    return tree !== null &&
        requiresMatcher(tree, named("ClientIP")) &&
        requiresMatcher(tree, named("Method")) &&
        requiresMatcher(tree, named("Path", "PathPrefix", "PathRegexp"));
}

// Variables with an encrypted value in the SOPS dotenv files that apply to a
// Compose file: secret.sops.env, plus secret.<server>.sops.env for an override.
function encryptedSecretsFor(path) {
    const directory = dirname(path);
    const server = /^compose\.([a-z0-9-]+)\.ya?ml$/.exec(path.split(/[\\/]/).pop())?.[1];
    const secrets = new Set();
    for (const name of ["secret.sops.env", ...(server ? [`secret.${server}.sops.env`] : [])]) {
        const file = join(directory, name);
        if (!existsSync(file)) continue;
        const lines = readFileSync(file, "utf8").split(/\r?\n/);
        if (!lines.some((line) => line.startsWith("sops_version="))) continue;
        for (const line of lines) {
            const match = /^([A-Z][A-Z0-9_]*)=ENC\[AES256_GCM,data:[^\]]+\]$/.exec(line);
            if (match) secrets.add(match[1]);
        }
    }
    return secrets;
}
function entrypointsOf(router) {
    return (router.entrypoints ?? "").split(",").map((entry) => entry.trim()).filter(Boolean);
}

function classifyRouter(router, context) {
    const entrypoints = entrypointsOf(router);
    if (entrypoints.length > 0 && entrypoints.every((entry) => context.internal.has(entry))) return "internal";
    if (router.service === "noop@internal") return "not-proxied";
    const middlewares = (router.middlewares ?? "").split(",").map((entry) => entry.trim()).filter(Boolean);
    const classes = middlewares.map((reference) => classifyMiddleware(reference, context));
    if (classes.some((entry) => entry.denyAll)) return "deny-all";
    if (classes.some((entry) => entry.forwardAuth)) return "forward-auth";
    if (hasHeaderSecret(router.rule, context.secrets)) return "header-secret";
    if (hasClientCertificate(router, context)) return "client-certificate";
    return "ungated";
}

function composeFiles(root) {
    const services = join(root, "services");
    const files = [];
    for (const app of readdirSync(services, { withFileTypes: true })) {
        if (!app.isDirectory()) continue;
        for (const name of readdirSync(join(services, app.name))) {
            if (/^compose(\.[a-z0-9-]+)?\.ya?ml$/.test(name)) files.push(join(services, app.name, name));
        }
    }
    return files.sort();
}

// singleConsumer: internal entrypoints the registry exempts from per-router
// scoping because their allowlist admits a single consumer.
function inspectRouters(root, file, internal, singleConsumer) {
    const ungated = [];
    const unscoped = [];
    for (const path of composeFiles(root)) {
        const name = path.split(/[\\/]/).pop();
        const basePath = join(dirname(path), "compose.yaml");
        const own = serviceLabelsOf(path);
        // An override (compose.<server>.yaml) is checked on top of its base,
        // with Compose merge semantics (`labels: !override` replaces and
        // `!reset` clears), but only for the routers it declares itself.
        const effective = new Map();
        if (name !== "compose.yaml" && existsSync(basePath)) {
            for (const [service, { labels }] of serviceLabelsOf(basePath)) effective.set(service, labels);
        }
        for (const [service, { labels, tag }] of own) {
            if (tag === "!reset") effective.set(service, new Map());
            else if (tag === "!override") effective.set(service, labels);
            else effective.set(service, new Map([...(effective.get(service) ?? []), ...labels]));
        }
        const allLabels = new Map([...effective.values()].flatMap((labels) => [...labels]));
        const context = {
            file,
            internal,
            labelMiddlewares: labelMiddlewaresOf(allLabels),
            secrets: encryptedSecretsFor(path),
        };
        for (const [service, { labels }] of own) {
            const merged = routersOf(effective.get(service));
            for (const routerName of routersOf(labels).keys()) {
                const router = merged.get(routerName) ?? {};
                const location = { file: relative(root, path).split("\\").join("/"), router: routerName };
                if (classifyRouter(router, context) === "ungated") ungated.push(location);
                const shared = entrypointsOf(router).filter((entry) => internal.has(entry) && !singleConsumer.has(entry));
                if (shared.length > 0 && !isScopedInternalRule(router.rule)) unscoped.push({ ...location, entrypoints: shared });
            }
        }
    }
    return { ungated, unscoped };
}

function validateRegistry(registry, internal) {
    const failures = [];
    for (const entry of registry.single_consumer_entrypoints ?? []) {
        const id = `entrypoint ${entry.entrypoint}`;
        if (!internal.has(entry.entrypoint)) {
            failures.push(`${id}: not an internal entrypoint (file IP allowlist and unpublished port)`);
        }
        if (!entry.consumer || !entry.reason) failures.push(`${id}: name the single consumer and the reason`);
    }
    for (const request of registry.requests ?? []) {
        const id = `request ${request.id}`;
        for (const field of ["id", "service", "summary", "recorded"]) {
            if (!request[field]) failures.push(`${id}: missing ${field}`);
        }
        // An approved request becomes a router entry under exceptions.
        if (request.status !== "requested") failures.push(`${id}: status must be requested`);
        if (!Array.isArray(request.options) || request.options.length === 0) failures.push(`${id}: list the options`);
    }
    return failures;
}

function validateExceptions(registry, today, ungated) {
    const failures = [];
    const entries = registry.exceptions ?? [];
    const key = (entry) => `${entry.file}#${entry.router}`;
    const recorded = new Map();
    for (const entry of entries) {
        const id = key(entry);
        if (recorded.has(id)) failures.push(`${id}: duplicate exception entry`);
        recorded.set(id, entry);
        for (const field of ["file", "router", "status", "reason", "recorded"]) {
            if (!entry[field]) failures.push(`${id}: missing ${field}`);
        }
        if (!Array.isArray(entry.compensating_controls) || entry.compensating_controls.length === 0) {
            failures.push(`${id}: list at least one compensating control`);
        }
        if (entry.recorded && !DATE.test(entry.recorded)) failures.push(`${id}: recorded must be YYYY-MM-DD`);
        if (entry.status === "approved") {
            if (entry.approved_by !== OWNER) failures.push(`${id}: only ${OWNER} can approve an exception`);
            if (!DATE.test(entry.approved_on ?? "")) failures.push(`${id}: approved_on must be YYYY-MM-DD`);
            if (!DATE.test(entry.review_by ?? "")) failures.push(`${id}: review_by must be YYYY-MM-DD`);
            else if (entry.review_by <= (entry.approved_on ?? "")) failures.push(`${id}: review_by must follow approved_on`);
            else if (entry.review_by < today) failures.push(`${id}: approval expired on ${entry.review_by}; owner review required`);
        } else if (entry.status === "pending-owner-review") {
            if (entry.approved_by || entry.approved_on) failures.push(`${id}: a pending exception has no approval`);
            if (!PENDING_BASELINE.has(id)) {
                failures.push(`${id}: new routes without an outer gate need owner approval; pending review covers only the 2026-12-13 baseline`);
            }
        } else {
            failures.push(`${id}: status must be approved or pending-owner-review`);
        }
    }
    const live = new Set(ungated.map(key));
    for (const router of ungated) {
        if (!recorded.has(key(router))) {
            failures.push(`${key(router)}: no outer gate (Forward Auth, header secret or client certificate) and no exception in ${EXCEPTIONS_FILE}`);
        }
    }
    for (const id of recorded.keys()) {
        if (!live.has(id)) failures.push(`${id}: stale exception; the router has an outer gate or no longer exists`);
    }
    return { failures, entries };
}

function main() {
    const options = parseArgs(process.argv.slice(2));
    const registryPath = join(options.root, EXCEPTIONS_FILE);
    const registry = existsSync(registryPath) ? readYaml(registryPath) : {};
    const file = loadFileProvider(options.root);
    const internal = internalEntrypoints(options.root, file);
    const singleConsumer = new Set((registry.single_consumer_entrypoints ?? []).map((entry) => entry.entrypoint));
    const { ungated, unscoped } = inspectRouters(options.root, file, internal, singleConsumer);
    const { failures, entries } = validateExceptions(registry, options.today, ungated);
    failures.push(...validateRegistry(registry, internal));
    for (const router of unscoped) {
        failures.push(
            `${router.file}#${router.router}: routers on internal entrypoint ${router.entrypoints.join(", ")} must match ClientIP, Method and Path in every alternative`,
        );
    }
    if (options.list) {
        for (const entry of entries) console.log(`${entry.status}\t${entry.file}#${entry.router}`);
    }
    if (failures.length > 0) {
        console.error(`Outer-gate policy violations (see docs/ARCHITECTURE.md#outer-gate-policy):`);
        for (const failure of failures) console.error(`  - ${failure}`);
        process.exit(1);
    }
    console.log(`Outer-gate policy: ${ungated.length} ungated router(s), all recorded as exceptions.`);
}

main();
