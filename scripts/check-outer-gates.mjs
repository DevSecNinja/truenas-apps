#!/usr/bin/env node
// Enforces the outer-gate policy (docs/ARCHITECTURE.md#outer-gate-policy):
// every Traefik HTTP router reachable from a client entrypoint must sit
// behind Forward Auth, a header secret, or a client certificate. Any other
// router must be listed in services/traefik/outer-gate-exceptions.yaml.
//
// Usage: node scripts/check-outer-gates.mjs [--root DIR] [--today YYYY-MM-DD] [--list]
// Requires yq on PATH (managed by mise). Development and CI only.

import { execFileSync } from "node:child_process";
import { existsSync, readdirSync } from "node:fs";
import { dirname, join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const OWNER = "DevSecNinja";
// Routes without an outer gate that predate the policy may stay pending
// until the owner reviews them. Anything recorded later needs approval.
const PENDING_CUTOFF = "2026-12-13";
const INTERNAL_ENTRYPOINTS = new Set(["monitoring", "metrics"]);
const EXCEPTIONS_FILE = "services/traefik/outer-gate-exceptions.yaml";
const RULES_DIR = "services/traefik/config/rules";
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

function readYaml(file) {
    const output = execFileSync("yq", ["-o=json", ".", file], {
        encoding: "utf8",
        stdio: ["ignore", "pipe", "pipe"],
    });
    return JSON.parse(output) ?? {};
}

function labelsOf(document) {
    const labels = new Map();
    for (const service of Object.values(document.services ?? {})) {
        const raw = service?.labels ?? [];
        const entries = Array.isArray(raw)
            ? raw.map((label) => {
                const at = String(label).indexOf("=");
                return at < 0 ? [String(label), ""] : [label.slice(0, at), label.slice(at + 1)];
            })
            : Object.entries(raw).map(([key, value]) => [key, String(value)]);
        for (const [key, value] of entries) labels.set(key, value);
    }
    return labels;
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

// True when the whole remainder is one parenthesised group, so a top-level
// `||` cannot escape the preceding Header() match.
function isSingleGroup(text) {
    if (!text.startsWith("(") || !text.endsWith(")")) return false;
    let depth = 0;
    let quoted = false;
    for (let i = 0; i < text.length; i++) {
        const character = text[i];
        if (character === "`") quoted = !quoted;
        if (quoted) continue;
        if (character === "(") depth++;
        if (character === ")") depth--;
        if (depth === 0 && i < text.length - 1) return false;
    }
    return depth === 0 && !quoted;
}

// Header secret: `Host(...) && Header(`Name`, `${SECRET}`)` optionally
// followed by `&& (...)`; the secret must come from an interpolated variable.
function hasHeaderSecret(rule) {
    const match = /^Host\(`[^`]+`\) && Header\(`[A-Za-z0-9-]+`, `\$\{[A-Z][A-Z0-9_]*\}`\)(.*)$/.exec(rule ?? "");
    if (!match) return false;
    const rest = match[1];
    return rest === "" || (rest.startsWith(" && ") && isSingleGroup(rest.slice(4)));
}

function hasClientCertificate(router, context) {
    const reference = router["tls.options"];
    if (!reference) return false;
    const [name, provider] = reference.split("@");
    if (provider !== "file") return false;
    const clientAuth = context.file.tlsOptions[name]?.clientAuth;
    return clientAuth?.clientAuthType === "RequireAndVerifyClientCert" && (clientAuth.caFiles ?? []).length > 0;
}

function classifyRouter(router, context) {
    const entrypoints = (router.entrypoints ?? "").split(",").map((entry) => entry.trim()).filter(Boolean);
    if (entrypoints.length > 0 && entrypoints.every((entry) => INTERNAL_ENTRYPOINTS.has(entry))) return "internal";
    if (router.service === "noop@internal") return "not-proxied";
    const middlewares = (router.middlewares ?? "").split(",").map((entry) => entry.trim()).filter(Boolean);
    const classes = middlewares.map((reference) => classifyMiddleware(reference, context));
    if (classes.some((entry) => entry.denyAll)) return "deny-all";
    if (classes.some((entry) => entry.forwardAuth)) return "forward-auth";
    if (hasHeaderSecret(router.rule)) return "header-secret";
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

function findUngatedRouters(root) {
    const file = loadFileProvider(root);
    const ungated = [];
    for (const path of composeFiles(root)) {
        const name = path.split(/[\\/]/).pop();
        const base = join(dirname(path), "compose.yaml");
        const own = labelsOf(readYaml(path));
        // An override (compose.<server>.yaml) is checked with its base labels
        // underneath, but only for the routers it declares itself.
        const labels = name === "compose.yaml" || !existsSync(base) ? own : new Map([...labelsOf(readYaml(base)), ...own]);
        const context = { file, labelMiddlewares: labelMiddlewaresOf(labels) };
        const merged = routersOf(labels);
        for (const routerName of routersOf(own).keys()) {
            const classification = classifyRouter(merged.get(routerName), context);
            if (classification === "ungated") {
                ungated.push({ file: relative(root, path).split("\\").join("/"), router: routerName });
            }
        }
    }
    return ungated;
}

function validateExceptions(root, today, ungated) {
    const failures = [];
    const path = join(root, EXCEPTIONS_FILE);
    const entries = existsSync(path) ? readYaml(path).exceptions ?? [] : [];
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
            if (entry.recorded > PENDING_CUTOFF) {
                failures.push(`${id}: new routes without an outer gate need owner approval, not pending review`);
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
    const ungated = findUngatedRouters(options.root);
    const { failures, entries } = validateExceptions(options.root, options.today, ungated);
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
