#!/usr/bin/env node
// Enforces the outer-gate policy (docs/ARCHITECTURE.md#outer-gate-policy):
// every Traefik HTTP router reachable from a client entrypoint must sit
// behind Forward Auth, a header secret, or a client certificate, and every
// TCP router behind a client certificate that Traefik terminates and
// requires. Any other router must be listed in
// services/traefik/outer-gate-exceptions.yaml (TCP routers as `tcp:<name>`).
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
const SERVER_COMPOSE = /^compose\.(?!ya?ml$)([a-z0-9-]+)\.ya?ml$/;
// Base Compose filenames dccd discovers and deploys.
const BASE_COMPOSE_NAMES = ["compose.yaml", "compose.yml", "docker-compose.yaml", "docker-compose.yml"];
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

const yamlCache = new Map();

function readYaml(file, expression = ".") {
    const key = `${file}\u0000${expression}`;
    if (!yamlCache.has(key)) {
        const output = execFileSync("yq", ["-o=json", expression, file], {
            encoding: "utf8",
            stdio: ["ignore", "pipe", "pipe"],
        });
        yamlCache.set(key, JSON.parse(output) ?? {});
    }
    return structuredClone(yamlCache.get(key));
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

// Per-service labels, with labels inherited through Compose `extends`
// (resolved recursively) underneath, and the YAML tags on the service and
// on `labels` (`!override`, `!reset`). An `extends` that cannot be resolved
// throws, which fails the whole check.
function serviceLabelsOf(path) {
    // Compose `include` pulls in services this check would not see.
    if (readYaml(path, "has(\"include\")") === true) {
        throw new Error(`${path}: top-level include is not supported; inline the services or extend them`);
    }
    const services = readYaml(path).services ?? {};
    const labelTags = readYaml(path, "(.services // {}) | map_values(.labels | tag)");
    const serviceTags = readYaml(path, "(.services // {}) | map_values(tag)");
    return new Map(Object.keys(services).map((name) => [
        name,
        { labels: resolvedLabels(path, name, new Set([`${path}#${name}`])), tag: labelTags[name], serviceTag: serviceTags[name] },
    ]));
}

// One service's labels with its `extends` chain resolved underneath.
function resolvedLabels(path, name, seen) {
    const service = (readYaml(path).services ?? {})[name];
    if (!service) throw new Error(`${path}: cannot resolve extends ${path}#${name}`);
    const labels = toLabelMap(service.labels);
    const parent = typeof service.extends === "string" ? { service: service.extends } : service.extends;
    if (!parent) return labels;
    // `labels: !reset` or `!override` at any step drops what it would inherit.
    const tag = readYaml(path, "(.services // {}) | map_values(.labels | tag)")[name];
    if (tag === "!reset" || tag === "!override") return labels;
    const parentPath = parent.file ? resolve(dirname(path), parent.file) : path;
    const id = `${parentPath}#${parent.service}`;
    if (seen.has(id) || !existsSync(parentPath)) throw new Error(`${path}: cannot resolve extends ${id}`);
    return new Map([...resolvedLabels(parentPath, parent.service, new Set([...seen, id])), ...labels]);
}

function routersOf(labels, protocol = "http") {
    const routers = new Map();
    const pattern = new RegExp(`^traefik\\.${protocol}\\.routers\\.([^.]+)\\.(.+)$`, "i");
    for (const [key, value] of labels) {
        const match = pattern.exec(key);
        if (!match) continue;
        if (!routers.has(match[1])) routers.set(match[1], {});
        routers.get(match[1])[match[2].toLowerCase()] = value;
    }
    return routers;
}

// TCP routers share the exception registry with HTTP routers; the prefix keeps
// Traefik's separate HTTP and TCP router namespaces apart.
const TCP_PREFIX = "tcp:";
// A symbol, so no label property can mark an HTTP router as TCP.
const TCP = Symbol("tcp");
const tcpRoutersOf = (labels) =>
    new Map([...routersOf(labels, "tcp")].map(([name, router]) => [`${TCP_PREFIX}${name}`, { ...router, [TCP]: true }]));
const allRoutersOf = (labels) => new Map([...routersOf(labels), ...tcpRoutersOf(labels)]);
// Traefik label keys that differ only in casing, first spelling of each.
function caseDuplicateLabels(labels) {
    const seen = new Map();
    const duplicates = new Set();
    for (const key of labels.keys()) {
        if (!/^traefik\./i.test(key)) continue;
        const folded = key.toLowerCase();
        if (seen.has(folded)) duplicates.add(seen.get(folded));
        else seen.set(folded, key);
    }
    return [...duplicates];
}

// An HTTP router named with the TCP prefix could collide with a TCP router's
// identity, in the Map above and in the exceptions registry, so it fails.
const isReservedHttpName = (name) => name.toLowerCase().startsWith(TCP_PREFIX);

// Label-defined middlewares, keyed by name, with lower-cased property paths.
function labelMiddlewaresOf(labels) {
    const middlewares = new Map();
    for (const [key, value] of labels) {
        const match = /^traefik\.http\.middlewares\.([^.]+)\.(.+)$/i.exec(key);
        if (!match) continue;
        if (!middlewares.has(match[1])) middlewares.set(match[1], {});
        middlewares.get(match[1])[match[2].toLowerCase()] = value;
    }
    return middlewares;
}

// Traefik synthesises a default HTTP router, with no middlewares, for an
// enabled container that declares no router of its own.
// traefik.enable as Traefik parses it (Go strconv.ParseBool): true, false,
// or null when absent. Any other value, such as an interpolation, is "invalid".
function enableValue(labels) {
    const entry = [...labels].find(([key]) => /^traefik\.enable$/i.test(key));
    return entry ? parseBool(entry[1]) : null;
}

// A label boolean as Traefik's decoder reads it (Go strconv.ParseBool).
function parseBool(raw) {
    const value = String(raw).trim();
    if (/^(1|t|T|TRUE|true|True)$/.test(value)) return true;
    if (/^(0|f|F|FALSE|false|False)$/.test(value)) return false;
    return "invalid";
}

function hasDefaultRouter(labels) {
    const keys = [...labels.keys()];
    if (enableValue(labels) !== true || keys.some((key) => /^traefik\.http\.routers\./i.test(key))) return false;
    // Only TCP/UDP routers or services suppress it, and not next to HTTP
    // services or middlewares.
    const http = keys.some((key) => /^traefik\.http\.(services|middlewares)\./i.test(key));
    return http || !keys.some((key) => /^traefik\.(tcp|udp)\.(routers|services)\./i.test(key));
}

// Traefik matches file-provider struct fields case-insensitively, but this
// check reads the documented spelling only, so `TCP:` or `Passthrough:` could
// hide a router or a setting. Such fields fail instead.
const FIELDS = {
    root: ["http", "tcp", "udp", "tls"],
    provider: ["routers", "middlewares", "services", "serversTransports"],
    router: ["entryPoints", "middlewares", "service", "rule", "ruleSyntax", "priority", "tls", "observability"],
    routerTls: ["options", "certResolver", "domains", "passthrough"],
    tls: ["options", "certificates", "stores"],
    tlsOption: [
        "minVersion", "maxVersion", "cipherSuites", "curvePreferences", "clientAuth", "sniStrict", "alpnProtocols",
        "preferServerCipherSuites", "disableSessionTickets",
    ],
    clientAuth: ["caFiles", "clientAuthType"],
};

function miscased(value, canonical) {
    if (!value || typeof value !== "object" || Array.isArray(value)) return [];
    const known = new Set(canonical.map((field) => field.toLowerCase()));
    return Object.keys(value).filter((key) => known.has(key.toLowerCase()) && !canonical.includes(key));
}

function nonCanonicalFields(document) {
    const routers = ["http", "tcp"].flatMap((provider) => Object.values(document?.[provider]?.routers ?? {}));
    return [
        ...new Set([
            ...miscased(document, FIELDS.root),
            ...miscased(document?.tls, FIELDS.tls),
            ...["http", "tcp"].flatMap((provider) => miscased(document?.[provider], FIELDS.provider)),
            ...routers.flatMap((router) => [...miscased(router, FIELDS.router), ...miscased(router?.tls, FIELDS.routerTls)]),
            ...Object.values(document?.tls?.options ?? {}).flatMap((option) => [
                ...miscased(option, FIELDS.tlsOption),
                ...miscased(option?.clientAuth, FIELDS.clientAuth),
            ]),
        ]),
    ];
}

function loadFileProvider(root) {
    const middlewares = {};
    const tlsOptions = {};
    const routers = [];
    const failures = [];
    const directory = join(root, RULES_DIR);
    if (!existsSync(directory)) return { middlewares, tlsOptions, routers, failures };
    // Traefik reads the mounted rules directory recursively, including TOML.
    const files = readdirSync(directory, { recursive: true }).map((name) => String(name).split("\\").join("/"));
    for (const name of files.filter((file) => /\.toml$/i.test(file))) {
        failures.push(`${RULES_DIR}/${name}: TOML rules are not inspected; write file-provider rules in YAML`);
    }
    // Traefik keeps the first definition of a duplicated name, so a later one
    // must not be able to approve a gate.
    const addUnique = (target, entries, kind, name) => {
        for (const [key, value] of Object.entries(entries ?? {})) {
            if (Object.hasOwn(target, key)) failures.push(`${RULES_DIR}/${name}: duplicate ${kind} ${key}`);
            else target[key] = value;
        }
    };
    const routerNames = new Set();
    const tcpRouterNames = new Set();
    for (const name of files.filter((file) => /\.ya?ml$/i.test(file)).sort()) {
        const document = readYaml(join(directory, name));
        for (const field of nonCanonicalFields(document)) {
            failures.push(`${RULES_DIR}/${name}: field ${field} must use Traefik's documented casing`);
        }
        addUnique(middlewares, document.http?.middlewares, "middleware", name);
        addUnique(tlsOptions, document.tls?.options, "TLS option", name);
        for (const router of Object.keys(document.http?.routers ?? {})) {
            if (routerNames.has(router)) failures.push(`${RULES_DIR}/${name}: duplicate router ${router}`);
            routerNames.add(router);
        }
        for (const router of Object.keys(document.http?.routers ?? {}).filter(isReservedHttpName)) {
            failures.push(`${RULES_DIR}/${name}: HTTP router ${router} uses the reserved prefix ${TCP_PREFIX}`);
        }
        for (const [router, definition] of Object.entries(document.http?.routers ?? {})) {
            // Shape it like label properties; unqualified references stay in the file provider.
            const qualify = (reference) => (String(reference).includes("@") ? reference : `${reference}@file`);
            routers.push({
                file: `${RULES_DIR}/${name}`,
                router,
                definition: {
                    rule: definition?.rule,
                    entrypoints: (definition?.entryPoints ?? []).join(","),
                    middlewares: (definition?.middlewares ?? []).map(qualify).join(","),
                    service: definition?.service ? qualify(definition.service) : undefined,
                    "tls.options": definition?.tls?.options ? qualify(definition.tls.options) : undefined,
                    tls: definition?.tls !== undefined && definition?.tls !== null ? "true" : undefined,
                },
            });
        }
        for (const router of Object.keys(document.tcp?.routers ?? {})) {
            if (tcpRouterNames.has(router)) failures.push(`${RULES_DIR}/${name}: duplicate TCP router ${router}`);
            tcpRouterNames.add(router);
        }
        for (const [router, definition] of Object.entries(document.tcp?.routers ?? {})) {
            const qualify = (reference) => (String(reference).includes("@") ? reference : `${reference}@file`);
            const tls = definition?.tls;
            routers.push({
                file: `${RULES_DIR}/${name}`,
                router: `${TCP_PREFIX}${router}`,
                definition: {
                    [TCP]: true,
                    rule: definition?.rule,
                    entrypoints: (definition?.entryPoints ?? []).join(","),
                    service: definition?.service ? qualify(definition.service) : undefined,
                    "tls.options": tls?.options ? qualify(tls.options) : undefined,
                    "tls.passthrough": tls?.passthrough === undefined ? undefined : String(tls.passthrough),
                    tls: tls !== undefined && tls !== null ? "true" : undefined,
                },
            });
        }
    }
    return { middlewares, tlsOptions, routers, failures };
}

// The container port after the last ":" (Compose host parts may contain
// "${VAR:-80}"), without a "/tcp" or "/udp" suffix.
function containerPort(value) {
    const text = String(value).trim();
    return text.slice(text.lastIndexOf(":") + 1).replace(/\/(tcp|udp)$/i, "");
}

// "8444" or a range such as "8444-8445", as individual port strings.
function expandPorts(spec) {
    const range = /^(\d+)-(\d+)$/.exec(spec);
    if (!range) return [spec];
    const ports = [];
    for (let port = Number(range[1]); port <= Number(range[2]); port++) ports.push(String(port));
    return ports;
}

// Container ports any Traefik Compose file (base or server override) publishes.
// A target that is not a literal port or range (for example an interpolated
// value) makes `unknown` true, and then no entrypoint counts as internal.
function publishedTraefikPorts(root) {
    const ports = new Set();
    ports.unknown = false;
    const directory = join(root, TRAEFIK_DIR);
    if (!existsSync(directory)) return ports;
    for (const name of readdirSync(directory).filter(isComposeFile)) {
        for (const service of Object.values(readYaml(join(directory, name)).services ?? {})) {
            for (const port of service?.ports ?? []) {
                const target = typeof port === "object" ? String(port?.target) : containerPort(port);
                if (!/^\d+(-\d+)?$/.test(target)) ports.unknown = true;
                for (const value of expandPorts(target)) ports.add(value);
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
    if (published.unknown) {
        file.failures.push(`${TRAEFIK_DIR}: a published port target is not a literal port; no entrypoint is treated as internal`);
        return internal;
    }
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
    if (clientAuth?.clientAuthType !== "RequireAndVerifyClientCert" || (clientAuth.caFiles ?? []).length === 0) return false;
    // Traefik falls back to the default TLS options when routers for the same
    // host disagree, so every router for each of this router's hosts must use
    // the same options, and every alternative must name a host.
    const tree = parseRuleOrNull(router.rule);
    if (!tree || context.hostTlsOptions.unreadable || !requiresMatcher(tree, named("Host"))) return false;
    const entrypoints = tlsEntrypointsOf(router);
    return entrypoints.length > 0 && entrypoints.every((entrypoint) =>
        hostsOf(tree).every((host) => {
            const options = new Set(
                (context.hostTlsOptions.get(entrypoint) ?? [])
                    .filter((entry) => mayBeSameHost(host, entry.host))
                    .map((entry) => entry.options),
            );
            return options.size === 1;
        })
    );
}

// Compose interpolation is not resolved here, so each variable (`${NAME}`,
// `$NAME`, `${NAME:-x}`) is a wildcard for any text. Two hosts may be the
// same when some string matches both patterns; only their literal parts can
// prove them different.
const WILDCARD = "\u0000";

function mayBeSameHost(a, b) {
    const pattern = (host) => host.replace(/\$\{[^}]*\}|\$[A-Za-z_][A-Za-z0-9_]*/g, WILDCARD);
    const left = pattern(a);
    const right = pattern(b);
    const memo = new Map();
    const intersects = (i, j) => {
        const key = `${i},${j}`;
        if (memo.has(key)) return memo.get(key);
        let result;
        if (i === left.length && j === right.length) result = true;
        else if (left[i] === WILDCARD) result = intersects(i + 1, j) || (j < right.length && intersects(i, j + 1));
        else if (right[j] === WILDCARD) result = intersects(i, j + 1) || (i < left.length && intersects(i + 1, j));
        else result = i < left.length && j < right.length && left[i] === right[j] && intersects(i + 1, j + 1);
        memo.set(key, result);
        return result;
    };
    return intersects(0, 0);
}

// Entrypoints on which a router terminates TLS: its own TLS settings, or the
// entrypoint's default `http.tls`. Without entrypoints it joins all of them.
function tlsEntrypointsOf(router) {
    const entrypoints = entrypointsOf(router);
    const routerTls = Object.entries(router).some(([key, value]) =>
        key === "tls" ? /^true$/i.test(String(value).trim()) : key.startsWith("tls.") && value !== undefined
    );
    return entrypoints.filter((entrypoint) => routerTls || staticEntrypoints[entrypoint]?.http?.tls !== undefined);
}

// Hosts a rule names, including under negation: `!!Host(...)` is still a host
// match, and counting every host only adds conflicts (fails closed).
function hostsOf(node) {
    if (node.matcher) return node.matcher === "Host" ? node.args.map((host) => host.toLowerCase()) : [];
    if (node.not) return hostsOf(node.not);
    return (node.and ?? node.or).flatMap(hostsOf);
}

// Traefik resolves matcher names case-insensitively (for example `host`).
const CANONICAL_MATCHERS = new Map(
    ["Host", "HostRegexp", "ClientIP", "Method", "Path", "PathPrefix", "PathRegexp", "Header", "HeaderRegexp"]
        .map((name) => [name.toLowerCase(), name]),
);

// Reads a backtick or double-quoted string literal starting at `at`; Traefik
// accepts both. Returns the decoded value and the index after it.
function readLiteral(text, at) {
    const quote = text[at];
    let value = "";
    for (let index = at + 1; index < text.length; index++) {
        const character = text[index];
        if (character === quote) return { value, next: index + 1 };
        if (quote === '"' && character === "\\") {
            // Only \" and \\ are decoded; other Go escapes (\u, \x, octal)
            // make the rule unreadable, which fails closed.
            const escaped = text[++index];
            if (escaped !== '"' && escaped !== "\\") throw new Error("unsupported escape in rule");
            value += escaped;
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
        return { matcher: CANONICAL_MATCHERS.get(name[0].toLowerCase()) ?? name[0], args };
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

function encryptedVariables(file) {
    if (!existsSync(file)) return null;
    const lines = readFileSync(file, "utf8").split(/\r?\n/);
    const secrets = new Set();
    if (!lines.some((line) => line.startsWith("sops_version="))) return secrets;
    for (const line of lines) {
        const match = /^([A-Z][A-Z0-9_]*)=ENC\[AES256_GCM,data:[^\]]+\]$/.exec(line);
        if (match) secrets.add(match[1]);
    }
    return secrets;
}

// Variables encrypted in every SOPS file a deployment of this Compose file can
// decrypt. dccd uses secret.<server>.sops.env instead of (not on top of)
// secret.sops.env when it exists, so an override gets exactly one file and
// the base Compose file must hold the variable in every file in the directory.
function encryptedSecretsFor(path) {
    const directory = dirname(path);
    const server = SERVER_COMPOSE.exec(path.split(/[\\/]/).pop())?.[1];
    if (server) {
        const specific = encryptedVariables(join(directory, `secret.${server}.sops.env`));
        return specific ?? encryptedVariables(join(directory, "secret.sops.env")) ?? new Set();
    }
    const files = readdirSync(directory).filter((name) => /^secret(\.[a-z0-9-]+)?\.sops\.env$/.test(name));
    const sets = files.map((name) => encryptedVariables(join(directory, name)));
    if (sets.length === 0) return new Set();
    return new Set([...sets[0]].filter((variable) => sets.every((set) => set.has(variable))));
}
// Static entrypoints from traefik.yml, set once in main().
let staticEntrypoints = {};

// The entrypoints a router actually joins: its own list, or else the
// `asDefault` entrypoints, or else all of them (Traefik's behaviour).
function entrypointsOf(router) {
    const declared = (router.entrypoints ?? "").split(",").map((entry) => entry.trim()).filter(Boolean);
    if (declared.length > 0) return declared;
    const defaults = Object.keys(staticEntrypoints).filter((name) => staticEntrypoints[name]?.asDefault === true);
    return defaults.length > 0 ? defaults : Object.keys(staticEntrypoints);
}

function classifyRouter(router, context) {
    if (router[TCP]) return classifyTcpRouter(router, context);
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

const isComposeFile = (name) => BASE_COMPOSE_NAMES.includes(name) || SERVER_COMPOSE.test(name);

// A TCP router's only accepted gate is a client certificate checked by
// Traefik itself: TLS terminated on the router (not passthrough) with file
// TLS options that require and verify a certificate from a CA. Entrypoint
// HTTP middlewares never apply to TCP, so no entrypoint makes it internal.
// Unlike HTTPS, Traefik applies each TCP router's own TLS options (it routes
// on the ClientHello before the handshake), so other routers for the same
// host cannot weaken them.
function classifyTcpRouter(router, context) {
    // Values are read as Traefik's decoder reads them, untrimmed; anything
    // else (for example an interpolation) fails closed. `tls.passthrough` is a
    // Go bool (ParseBool). The `tls` section itself is enabled by an empty
    // value or a case-insensitive "true", and any other value disables it.
    const raw = (key) => (router[key] === undefined ? undefined : String(router[key]));
    const passthrough = raw("tls.passthrough");
    if (passthrough !== undefined && (passthrough !== passthrough.trim() || parseBool(passthrough) !== false)) return "ungated";
    const tls = raw("tls");
    if (tls !== undefined && tls !== "" && tls.toLowerCase() !== "true") return "ungated";
    if (tls === undefined && !Object.keys(router).some((key) => key.startsWith("tls."))) return "ungated";
    const [name, provider] = String(router["tls.options"] ?? "").split("@");
    if (!name || provider !== "file") return "ungated";
    const clientAuth = context.file.tlsOptions[name]?.clientAuth;
    const required = clientAuth?.clientAuthType === "RequireAndVerifyClientCert" && (clientAuth.caFiles ?? []).length > 0;
    return required ? "client-certificate" : "ungated";
}

function composeFiles(root) {
    const services = join(root, "services");
    const files = [];
    for (const app of readdirSync(services, { withFileTypes: true })) {
        if (!app.isDirectory()) continue;
        for (const name of readdirSync(join(services, app.name))) {
            if (isComposeFile(name)) files.push(join(services, app.name, name));
        }
    }
    return files.sort();
}

// The base files a Compose file deploys on top of: dccd deploys every base
// file in a directory and applies a server override to each of them. A base
// file, or an override without a base, stands alone ([null]).
function basesOf(path) {
    if (!SERVER_COMPOSE.test(path.split(/[\\/]/).pop())) return [null];
    const bases = BASE_COMPOSE_NAMES.map((name) => join(dirname(path), name)).filter(existsSync);
    return bases.length > 0 ? bases : [null];
}

function isEnabled(labels) {
    return enableValue(labels) === true;
}

// Applies Compose merge semantics for an override: `labels: !override`
// replaces the base service's labels, `!reset` clears them, otherwise merge.
function effectiveLabels(base, own) {
    const effective = new Map();
    for (const [service, { labels }] of base) effective.set(service, labels);
    for (const [service, { labels, tag, serviceTag }] of own) {
        if (serviceTag === "!reset") effective.delete(service);
        else if (serviceTag === "!override" || tag === "!override") effective.set(service, labels);
        else if (tag === "!reset") effective.set(service, new Map());
        else effective.set(service, new Map([...(effective.get(service) ?? []), ...labels]));
    }
    return effective;
}

function contextFor(file, internal, effective, path) {
    // Traefik ignores disabled containers, including their middleware labels.
    const allLabels = new Map([...effective.values()].filter(isEnabled).flatMap((labels) => [...labels]));
    return {
        file,
        internal,
        labelMiddlewares: labelMiddlewaresOf(allLabels),
        secrets: encryptedSecretsFor(path),
        hostTlsOptions: file.hostTlsOptions,
    };
}

// singleConsumer: internal entrypoints the registry exempts from per-router
// scoping because their allowlist admits a single consumer.
function inspectRouters(root, file, internal, singleConsumer) {
    const ungated = [];
    const unscoped = [];
    const failures = [];
    // Request scoping (ClientIP, Method, Path) is an HTTP concept.
    const sharedOf = (router) =>
        router[TCP] ? [] : entrypointsOf(router).filter((entry) => internal.has(entry) && !singleConsumer.has(entry));
    const check = (location, router, context) => {
        if (classifyRouter(router, context) === "ungated") ungated.push(location);
        const shared = sharedOf(router);
        if (shared.length > 0 && !isScopedInternalRule(router.rule)) unscoped.push({ ...location, entrypoints: shared });
    };
    for (const [path, basePath] of composeFiles(root).flatMap((path) => basesOf(path).map((base) => [path, base]))) {
        const relativePath = relative(root, path).split("\\").join("/");
        const isOverride = basePath !== null;
        const own = serviceLabelsOf(path);
        const base = isOverride ? serviceLabelsOf(basePath) : new Map();
        const effective = effectiveLabels(base, own);
        const context = contextFor(file, internal, effective, path);
        const baseContext = isOverride ? contextFor(file, internal, effectiveLabels(new Map(), base), basePath) : null;
        for (const [service, labels] of effective) {
            const declared = own.has(service) ? allRoutersOf(own.get(service).labels) : new Map();
            if (own.has(service) && enableValue(labels) === "invalid") {
                failures.push(`${relativePath}: service ${service} sets traefik.enable to a value that is not a literal boolean`);
            }
            // Traefik merges label keys case-insensitively after sorting them,
            // so two spellings of one key would be read differently here.
            for (const key of caseDuplicateLabels(labels)) {
                failures.push(`${relativePath}: service ${service} sets ${key} more than once with different casing`);
            }
            // Traefik ignores disabled containers (exposedByDefault is false).
            if (!isEnabled(labels)) continue;
            if (own.has(service) && hasDefaultRouter(labels)) {
                failures.push(`${relativePath}: service ${service} enables Traefik without an HTTP router, so Traefik creates an ungated default router; declare its routers explicitly`);
            }
            for (const routerName of [...routersOf(labels).keys()].filter(isReservedHttpName)) {
                failures.push(`${relativePath}: service ${service} has HTTP router ${routerName}, which uses the reserved prefix ${TCP_PREFIX}`);
            }
            for (const [routerName, router] of allRoutersOf(labels)) {
                const location = { file: relativePath, router: routerName };
                // A router the base file never exposed (its service disabled
                // there) was never checked, so an override that enables it owns it.
                const baseLabels = base.get(service)?.labels;
                if (!isOverride || declared.has(routerName) || !baseLabels || !isEnabled(baseLabels)) {
                    check(location, router, context);
                    continue;
                }
                // An inherited router is the base file's responsibility unless
                // this override changes its outcome (for example by redefining
                // a middleware or secret it relies on).
                const baseRouter = allRoutersOf(base.get(service)?.labels ?? new Map()).get(routerName) ?? router;
                const before = classifyRouter(baseRouter, baseContext) === "ungated";
                if (!before && classifyRouter(router, context) === "ungated") ungated.push(location);
                const wasScoped = sharedOf(baseRouter).length === 0 || isScopedInternalRule(baseRouter.rule);
                const shared = sharedOf(router);
                if (wasScoped && shared.length > 0 && !isScopedInternalRule(router.rule)) unscoped.push({ ...location, entrypoints: shared });
            }
        }
    }
    const fileContext = { file, internal, labelMiddlewares: new Map(), secrets: new Set(), hostTlsOptions: file.hostTlsOptions };
    for (const { file: rulesFile, router, definition } of file.routers) {
        check({ file: rulesFile, router }, definition, fileContext);
    }
    const unique = (items) => [...new Map(items.map((item) => [`${item.file}#${item.router}`, item])).values()];
    return { ungated: unique(ungated), unscoped: unique(unscoped), failures: [...new Set(failures)] };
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

// Host -> set of TLS options any router (labels in any Compose file, or the
// file provider) uses for it; a router without tls.options uses "default".
// Per TLS entrypoint and host, the TLS options of every router in any
// deployment context (each Compose file merged onto its base, plus the file
// provider). Traefik falls back to the default options when they differ.
function hostTlsOptions(root, file) {
    const map = new Map();
    const add = (router) => {
        const tree = parseRuleOrNull(router.rule);
        // A rule the checker cannot read may name any host, so no mTLS gate is trusted.
        if (!tree) map.unreadable = true;
        for (const entrypoint of tlsEntrypointsOf(router)) {
            if (!map.has(entrypoint)) map.set(entrypoint, []);
            for (const host of tree ? hostsOf(tree) : []) {
                map.get(entrypoint).push({ host, options: router["tls.options"] ?? "default" });
            }
        }
    };
    for (const [path, basePath] of composeFiles(root).flatMap((path) => basesOf(path).map((base) => [path, base]))) {
        const effective = effectiveLabels(basePath ? serviceLabelsOf(basePath) : new Map(), serviceLabelsOf(path));
        for (const labels of [...effective.values()].filter(isEnabled)) {
            for (const router of routersOf(labels).values()) add(router);
        }
    }
    for (const { definition } of file.routers) if (!definition[TCP]) add(definition);
    return map;
}

function main() {
    const options = parseArgs(process.argv.slice(2));
    const registryPath = join(options.root, EXCEPTIONS_FILE);
    const registry = existsSync(registryPath) ? readYaml(registryPath) : {};
    const file = loadFileProvider(options.root);
    const staticPath = join(options.root, STATIC_CONFIG);
    const staticConfig = existsSync(staticPath) ? readYaml(staticPath) : {};
    staticEntrypoints = staticConfig.entryPoints ?? {};
    // Unlabelled containers would get ungated default routers otherwise.
    const providers = staticConfig.providers ?? {};
    if (Object.hasOwn(providers, "docker") && providers.docker?.exposedByDefault !== false) {
        file.failures.push(`${STATIC_CONFIG}: providers.docker.exposedByDefault must be false`);
    }
    file.hostTlsOptions = hostTlsOptions(options.root, file);
    const internal = internalEntrypoints(options.root, file);
    const singleConsumer = new Set((registry.single_consumer_entrypoints ?? []).map((entry) => entry.entrypoint));
    const { ungated, unscoped, failures: routerFailures } = inspectRouters(options.root, file, internal, singleConsumer);
    const { failures, entries } = validateExceptions(registry, options.today, ungated);
    failures.push(...routerFailures, ...file.failures);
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

try {
    main();
} catch (error) {
    console.error(`Outer-gate check failed: ${error.message}`);
    process.exit(1);
}
