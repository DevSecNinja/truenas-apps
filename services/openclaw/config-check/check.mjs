// Pre-start check for the OpenClaw gateway (openclaw-config-check in compose.yaml).
// Runs with the gateway's image, environment and a read-only ./data before
// Compose starts the gateway. A non-zero exit fails the deploy: an unchanged
// gateway keeps running, and a recreated one (new image or config hash) stays
// stopped instead of starting on a bad config (README "Agent and MCP
// Configuration as Code").
import { execFileSync } from "node:child_process";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { resolve } from "node:path";

// The image's app directory; tests point these at a stub.
const APP_DIR = process.env.OPENCLAW_CHECK_APP_DIR ?? "/app";
// OpenClaw reads openclaw.json as JSON5; use the parser the image ships.
const JSON5 = createRequire(`${APP_DIR}/`)("json5");

// ./data is mounted read-only here. The running gateway owns the state
// directory, and OpenClaw refuses to load it from another container, so only
// openclaw.json is copied into a private scratch HOME on the /tmp tmpfs.
const SOURCE = process.env.OPENCLAW_CHECK_SOURCE ?? "/opt/openclaw-data/openclaw.json";
const STATE_DIR = `${process.env.HOME}/.openclaw`;
const CONFIG = `${STATE_DIR}/openclaw.json`;
const ROOT = "/opt/openclaw-config";
const TRACKED_SERVERS = process.env.OPENCLAW_CHECK_TRACKED_SERVERS ?? `${ROOT}/mcp-servers.json5`;
// Where the gateway itself reads openclaw.json (compose.yaml).
const GATEWAY_CONFIG_DIR = "/home/node/.openclaw";
// Every config path the repository owns, and the tracked file it must include.
const INCLUDES = {
    "mcp.servers": "mcp-servers.json5",
    "tools.agentToAgent": "policy/agent-to-agent.json5",
    "tools.sessions": "policy/sessions.json5",
    "agents.defaults.systemAgent": "policy/system-agent.json5",
    "agents.entries.main.tools": "agents/main-tools.json5",
    "agents.entries.home-assistant": "agents/home-assistant.json5",
    "agents.entries.karakeep": "agents/karakeep.json5",
    "agents.entries.trek": "agents/trek.json5",
};
// The first migration included only the tools of these agents. That form still
// enforces the tracked tool policy, so it passes with a warning until the
// migration is rerun and the whole tracked agent replaces it.
const LEGACY_TOOLS = {
    "agents.entries.home-assistant": "agents/home-assistant-tools.json5",
    "agents.entries.karakeep": "agents/karakeep-tools.json5",
};

const problems = [];

let config;
try {
    const raw = readFileSync(SOURCE, "utf8");
    config = JSON5.parse(raw);
    mkdirSync(STATE_DIR, { recursive: true, mode: 0o700 });
    writeFileSync(CONFIG, raw, { mode: 0o600 });
} catch (error) {
    console.error(`openclaw-config-check: cannot read ${SOURCE} as JSON5: ${error.message}`);
    process.exit(1);
}

// Baseline paths hold the isolation policy and must be wired in once any
// pointer is. A tracked agent that exists must be its pointer (or, for the
// agents in LEGACY_TOOLS, the older tools pointer). Only a tracked agent that
// does not exist yet may wait for the next migration run.
const BASELINE = new Set([
    "mcp.servers",
    "tools.agentToAgent",
    "tools.sessions",
    "agents.defaults.systemAgent",
    "agents.entries.main.tools",
]);
const get = (path) => path.split(".").reduce((value, key) => value?.[key], config);
const isPointer = (node, file) => node?.$include === `${ROOT}/${file}` && Object.keys(node).length === 1;
const wired = [];
const legacy = [];
const pending = [];
const missing = [];
for (const [path, file] of Object.entries(INCLUDES)) {
    const node = get(path);
    const want = `${ROOT}/${file}`;
    if (isPointer(node, file)) {
        wired.push(path);
        continue;
    }
    if (LEGACY_TOOLS[path] && isPointer(node?.tools, LEGACY_TOOLS[path])) {
        legacy.push(path);
        continue;
    }
    if (node === undefined && !BASELINE.has(path)) {
        pending.push(path);
    } else if (node === undefined) {
        missing.push(`${path} must be { "$include": "${want}" }`);
    } else {
        problems.push(`${path} must be exactly { "$include": "${want}" }`);
    }
}
// Before the one-time migration openclaw.json has none of the pointers, so the
// tracked deny lists are not in force. That state fails closed as soon as the
// environment holds any secret of a tracked MCP server; it only passes with a
// warning on a host without MCP secrets. Afterwards a managed path without its
// pointer fails, except a tracked agent that does not exist yet. Any $include
// into the tracked directory counts as migrated, whatever its form, so a
// non-canonical pointer cannot claim the pre-migration exemption.
const includesTracked = (value) => {
    if (Array.isArray(value)) {
        return value.some(includesTracked);
    }
    if (!value || typeof value !== "object") {
        return false;
    }
    const target = value.$include;
    const targets = Array.isArray(target) ? target : [target];
    // Relative targets resolve against the gateway's config directory, as in OpenClaw.
    if (targets.some((entry) => typeof entry === "string" && resolve(GATEWAY_CONFIG_DIR, entry).startsWith(`${ROOT}/`))) {
        return true;
    }
    return Object.values(value).some(includesTracked);
};
problems.push(...missing);
const migrated = wired.length > 0 || includesTracked(config);
// The ${VAR} names in string values of the tracked MCP servers (not comments).
const trackedSecretNames = () => {
    const names = new Set();
    const walk = (value) => {
        if (typeof value === "string") {
            for (const match of value.matchAll(/\$\{([A-Z_][A-Z0-9_]*)\}/g)) {
                names.add(match[1]);
            }
        } else if (value && typeof value === "object") {
            Object.values(value).forEach(walk);
        }
    };
    walk(JSON5.parse(readFileSync(TRACKED_SERVERS, "utf8")));
    return [...names].sort();
};
if (!migrated) {
    problems.length = 0;
    let setSecrets;
    try {
        setSecrets = trackedSecretNames().filter((name) => (process.env[name] ?? "") !== "");
    } catch (error) {
        problems.push(`cannot read the tracked MCP servers ${TRACKED_SERVERS}: ${error.message}`);
    }
    if (setSecrets?.length > 0) {
        problems.push(
            `openclaw.json does not include the tracked agent and MCP config yet, but MCP secrets are set (${setSecrets.join(", ")}); the gateway stays stopped until the one-time migration (README)`,
        );
    } else if (setSecrets) {
        console.warn(
            "openclaw-config-check: WARNING: openclaw.json does not include the tracked agent and MCP config yet and no MCP secret is set; run the one-time migration (README) before adding MCP secrets",
        );
    }
} else {
    if (pending.length > 0) {
        console.warn(
            `openclaw-config-check: WARNING: not wired in yet, rerun the migration (README): ${pending.join(", ")}`,
        );
    }
    if (legacy.length > 0) {
        console.warn(
            `openclaw-config-check: WARNING: only the tools are included, rerun the migration (README) to apply the tracked agent profile: ${legacy.join(", ")}`,
        );
    }
    if (config.agents?.ownership !== "explicit") {
        problems.push('agents.ownership must be "explicit"');
    }
}

let result;
try {
    const out = execFileSync("node", ["dist/index.js", "config", "validate", "--json"], {
        cwd: APP_DIR,
        encoding: "utf8",
        stdio: ["ignore", "pipe", "pipe"],
    });
    result = JSON.parse(out.slice(out.indexOf("{")));
} catch (error) {
    const out = String(error.stdout ?? "");
    try {
        result = JSON.parse(out.slice(out.indexOf("{")));
    } catch {
        problems.push(`openclaw config validate failed: ${out.trim().split("\n")[0] || error.message}`);
    }
}
if (result && result.valid !== true) {
    for (const issue of result.issues ?? result.errors ?? [{ path: "<root>", message: "invalid" }]) {
        problems.push(`invalid: ${issue.path ?? "<root>"}: ${issue.message ?? JSON.stringify(issue)}`);
    }
}
// OpenClaw only warns about a missing or empty ${VAR}; for a managed MCP server
// that would silently drop the integration, so it fails the check instead.
for (const warning of result?.warnings ?? []) {
    if (/^mcp\.servers\./.test(warning.path ?? "") && /env var/i.test(warning.message ?? "")) {
        problems.push(`${warning.path}: ${warning.message}`);
    }
}

if (problems.length > 0) {
    console.error("openclaw-config-check: FAILED, Compose will not start the gateway");
    for (const problem of problems) {
        console.error(`  - ${problem}`);
    }
    process.exit(1);
}
console.log(`openclaw-config-check: OK (${wired.length} of ${Object.keys(INCLUDES).length} managed includes, config valid)`);
