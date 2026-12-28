// mcp-remote --header-command for OpenClaw's read-only TREK MCP server.
// Exchanges the TREK machine client (TREK_CLIENT_ID, TREK_CLIENT_SECRET) for a
// client_credentials access token over the Internal API gateway and prints the
// Authorization header as JSON on stdout. mcp-remote runs it at startup and
// again when TREK answers 401, for example after the 1-hour token expires.
// The token is never logged; errors name only the HTTP status or the reason.

const TOKEN_URL = "http://trek.internal-api:8446/oauth/token";
// Read scopes only. TREK refuses a scope the client is not allowed, and a
// token that comes back with any other scope is rejected below.
const SCOPES = ["trips:read", "reservations:read", "geo:read"];

function fail(message) {
    process.stderr.write(`trek-token: ${message}\n`);
    process.exit(1);
}

const clientId = process.env.TREK_CLIENT_ID;
const clientSecret = process.env.TREK_CLIENT_SECRET;
if (!clientId || !clientSecret) {
    fail("TREK_CLIENT_ID and TREK_CLIENT_SECRET must be set");
}

let response;
try {
    response = await fetch(TOKEN_URL, {
        method: "POST",
        headers: {
            "Content-Type": "application/x-www-form-urlencoded",
            Accept: "application/json",
        },
        body: new URLSearchParams({
            grant_type: "client_credentials",
            client_id: clientId,
            client_secret: clientSecret,
            scope: SCOPES.join(" "),
        }),
        redirect: "error",
        signal: AbortSignal.timeout(15000),
    });
} catch (error) {
    fail(`token request failed: ${error.name}`);
}
if (!response.ok) {
    fail(`token request returned HTTP ${response.status}`);
}

let body;
try {
    body = await response.json();
} catch {
    fail("token response is not JSON");
}
const token = body?.access_token;
if (typeof token !== "string" || !/^trekoa_[A-Za-z0-9_-]+$/.test(token)) {
    fail("token response has no TREK OAuth access token");
}
if (String(body.token_type ?? "").toLowerCase() !== "bearer") {
    fail("token response is not a Bearer token");
}
const granted = String(body.scope ?? "").split(" ").filter(Boolean);
if (granted.length === 0 || granted.some((scope) => !SCOPES.includes(scope))) {
    fail("token scopes are not limited to the read scopes");
}

process.stdout.write(`${JSON.stringify({ Authorization: `Bearer ${token}` })}\n`);
