# Victoria

Self-hosted telemetry store for svlnas:
[VictoriaMetrics](https://github.com/VictoriaMetrics/VictoriaMetrics) for
metrics and [VictoriaLogs](https://github.com/VictoriaMetrics/VictoriaLogs) for
logs, each with its own web UI. Tracked in
[#1523](https://github.com/DevSecNinja/truenas-apps/issues/1523). This is the
first change of a series; see [Roadmap](#roadmap).

## Why

- **Per-host stores.** Decision "option E, per-host stacks": each host runs its
    own store and keeps only its own telemetry. This stack holds svlnas data
    only. svlazext gets its own small stack in a later change. Nothing crosses
    between environments.
- **Privacy.** Once Alloy writes here, svlnas logs stay on the host. That
    includes the warehouse logs that Alloy's
    [off-site filter](alloy.md#off-site-filter-for-warehouse-data) keeps out of
    Grafana Cloud. MCP access is the exception: tool results go to the model
    provider behind the Copilot app (see [Data Exposure](#data-exposure)).
- **Agent access.** The owner's desktop Copilot app reads both stores through
    two read-only MCP servers; see [MCP Servers](#mcp-servers). They are a
    blocked candidate until the [Adoption Gate](#adoption-gate) clears.
- **Metrics are local on svlnas.** Since the metrics cut-over, svlnas Alloy
    writes its metrics only here. Logs still go to Grafana Cloud until a later
    change, and svlazext keeps Grafana Cloud until it has its own stack.

[vmagent](vmagent.md) writes svlnas metrics to `victoria-metrics` over the
internal `victoria-backend` network and scrapes `victoria-logs`' `/metrics`
over the same network. [Vector](vector.md) writes svlnas Docker container
logs to `victoria-logs` over the same network. VictoriaMetrics scrapes itself
every 60 seconds (`-selfScrapeInterval=60s`), so vmagent does not.

## Compose Files

- `services/victoria/compose.yaml`: init, VictoriaMetrics, VictoriaLogs and
    the two MCP servers.
- `services/victoria/secret.sops.env`: encrypted `DOMAINNAME` and, once the
    owner copies them from `services/jwt-gate`, the two MCP tokens.
- `services/jwt-gate/`: the [jwt-gate](jwt-gate.md) ForwardAuth middlewares
    and metadata routers the MCP routers rely on (separate stack and PR).
- `services/traefik/compose.yaml`: Traefik joins `victoria-frontend` and
    `victoria-mcp`.
- `services/adguard/config/unbound/conf.d/a-records.conf`: A records for
    `victoria-logs.${DOMAINNAME}` and `victoria-metrics.${DOMAINNAME}`, both
    pointing to `${IP_SVLNAS}`.
- `tests/victoria/compose.bats`: offline checks, run by the `victoria-tests`
    pre-commit hook.
- `tests/victoria/mcp.bats`: offline checks of the MCP containers, routers
    and network, run by the same hook.
- `renovate.json5`: both MCP images in the first-seen ledger rule
    (`custom.first-seen`).

## Access

| Surface                   | Configuration                                                                                                                                                                                                                                                                                |
| ------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| VictoriaMetrics UI (VMUI) | `https://victoria-metrics.${DOMAINNAME}/vmui/`; Forward Auth (`chain-auth@file`) on the `https` entrypoint                                                                                                                                                                                   |
| VictoriaLogs UI           | `https://victoria-logs.${DOMAINNAME}/select/vmui/`; Forward Auth (`chain-auth@file`) on the `https` entrypoint                                                                                                                                                                               |
| VictoriaMetrics MCP       | `https://victoria-metrics.${DOMAINNAME}/mcp`; jwt-gate (Pocket ID token, audience and scope), LAN/VPN allowlist and inner bearer on the `https` entrypoint; see [MCP Servers](#mcp-servers)                                                                                                  |
| VictoriaLogs MCP          | `https://victoria-logs.${DOMAINNAME}/mcp`; jwt-gate (Pocket ID token, audience and scope), LAN/VPN allowlist and inner bearer; same design as the VictoriaMetrics MCP                                                                                                                        |
| MCP metadata              | `/.well-known/oauth-protected-resource/mcp` on both hosts; served by jwt-gate, not by this stack (see [How the Gate Works](#how-the-gate-works))                                                                                                                                             |
| Ports                     | None published; Traefik reaches both stores over `victoria-frontend` and the MCP servers over `victoria-mcp`                                                                                                                                                                                 |
| Homepage                  | `VictoriaMetrics` (`sh-victoriametrics-light`) and `VictoriaLogs` (`sh-victorialogs`) tiles in the Infrastructure group                                                                                                                                                                      |
| Gatus                     | `/health` on each host through the monitoring entrypoint; routers `victoria-metrics-monitor` and `victoria-logs-monitor`. The `TrueNAS syslog - freshness` endpoint runs one instant query through `victoria-metrics-query-monitor`; see [Monitoring Query Router](#monitoring-query-router) |
| Gatus (MCP)               | `/health/readiness` on each MCP server through the monitoring entrypoint, same hosts; routers `victoria-metrics-mcp-monitor` and `victoria-logs-mcp-monitor`                                                                                                                                 |

### Read-Only Path Allowlist

The UI routers match read paths only. Any other path has no router, and
Traefik answers `404`.

| Router                 | Allowed paths                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `victoria-metrics-rtr` | `/`, `/vmui`, `/vmui/*`; under `/api/v1/`: `query`, `query_range`, `query_exemplars`, `series`, `labels`, `label/<name>/values`, `metadata`, `export`, `export/csv`, `status/tsdb`, `status/top_queries`, `status/active_queries`, `status/buildinfo`, `status/metric_names_stats`; VMUI helpers `/prettify-query`, `/expand-with-exprs`, `/metric-relabel-debug`, `/downsampling-filters-debug`, `/retention-filters-debug`. Every path except `/` and the two enterprise-only helpers `/downsampling-filters-debug` and `/retention-filters-debug` is also allowed under a `/prometheus` prefix, because VMUI opened at `/vmui/` uses `<origin>/prometheus` as its server URL |
| `victoria-logs-rtr`    | `/`, `/select/*`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |

The API and helper paths are exact matches (`PathRegexp` anchored with `^`
and `$`), so `/api/v1/export/native` is not routed. These are never routed,
with or without the `/prometheus` prefix: write, import and insert
endpoints, admin delete, snapshots, `/internal/*`, `/flags`, `/metrics` and
`/-/reload`. VMUI's alert explorer (`/vmalert/*`) is not routed because
`-vmalert.proxyURL` is not set; `/vmui/config.json` reports vmalert as
disabled, and VMUI hides the Alerting menu. The tenant list
(`/admin/tenants`) is not routed because single-node VictoriaMetrics returns
`400` "unsupported path" and VMUI calls it only for cluster
`/select/<tenant>/` URLs. The list was checked against every endpoint the VMUI
source calls at v1.158.0. The check was repeated at v1.159.0: VMUI calls the
same 52 endpoints. Those checks missed that VMUI sends them under its
`/prometheus` server URL, which the prefix now covers. `tests/victoria/compose.bats` evaluates both rules
against fixtures of allowed and denied paths.

#### Monitoring Query Router

`victoria-metrics-query-monitor` serves the Gatus check
`TrueNAS syslog - freshness` (see
[Vector](vector.md#truenas-syslog-pipeline)) on the `monitoring` entrypoint
with `chain-no-auth@file`. Its rule is
``Host(`victoria-metrics.${DOMAINNAME}`) && Path(`/api/v1/query`) && Method(`GET`)``:
GET on the exact instant-query path only. `/api/v1/query_range`,
`/api/v1/export`, the series paths and the admin paths are not routed on
that entrypoint. The monitoring entrypoint admits only the Gatus subnet
(`172.30.100.0/29`).

<!-- dprint-ignore -->
!!! warning "The Gatus subnet can read every metric"
    The router matches the path and the method, not the query string. The
    Gatus subnet can run any PromQL instant query over every metric: host,
    Traefik, PostgreSQL schema and table names, and the Vector and
    VictoriaLogs statistics. It cannot read log content. A VictoriaLogs
    query router was rejected because it would expose all log content,
    audit events included.

    Accepted by the owner on 2026-12-22 at 12:33, verbatim: "Freshness
    option A." Option A is this scope: any PromQL instant query over all
    metrics, no log content. Option B, a Traefik `QueryRegexp` allowlist of
    exactly the Gatus queries, was not chosen.

## Authentication

The repository prefers native OIDC sign-in, then trusted-header identity, and
uses Forward Auth alone only when an app offers neither. VictoriaMetrics and
VictoriaLogs open source are that last case. Neither has native OIDC or
trusted-header login: single-node offers only HTTP basic auth and
per-endpoint auth keys, and SSO/OIDC is an enterprise `vmauth`/`vmgateway`
feature.

- **Web UIs:** Traefik Forward Auth (`chain-auth@file`) is the only user login
    layer. The UI routers expose read paths only (see
    [Read-Only Path Allowlist](#read-only-path-allowlist)). Writes stay
    internal: Alloy writes over `victoria-backend`, which is never routed.
- **MCP servers:** the Copilot app cannot complete Forward Auth. The client
    signs in to Pocket ID and sends a Pocket ID API access token, which
    [jwt-gate](jwt-gate.md) validates at the edge together with the LAN/VPN
    allowlist (outer gate). A static bearer per server, injected by jwt-gate,
    is the inner gate; see [How the Gate Works](#how-the-gate-works). The
    owner chose this as the standard on 2026-12-21;
    [#1387](https://github.com/DevSecNinja/truenas-apps/issues/1387) records
    the evaluation.

## Architecture

```mermaid
flowchart TD
    Init["victoria-init: check DOMAINNAME, prepare ./data"] -->|completed successfully| VM["victoria-metrics :8428"]
    Init -->|completed successfully| VL["victoria-logs :9428"]
    Traefik["Traefik"] -->|"victoria-frontend: VMUI and read-only API"| VM
    Traefik -->|"victoria-frontend: web UI and /select"| VL
    Traefik -->|"victoria-mcp: /mcp"| VMMCP["victoria-metrics-mcp :8080"]
    Traefik -->|"victoria-mcp: /mcp"| VLMCP["victoria-logs-mcp :8081"]
    VMMCP -->|"victoria-mcp: GET"| VM
    VLMCP -->|"victoria-mcp: GET"| VL
```

### Services

All image references are digest-pinned in `compose.yaml`.

| Container              | Image                                                         | Role                                                                                                                                                                      |
| ---------------------- | ------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `victoria-init`        | `docker.io/library/busybox:1.38.0`                            | One-shot, `network_mode: none`, only `CHOWN`. Fails when `DOMAINNAME` is empty, `GENERATE` or `CHANGE_ME`, then creates `./data/metrics` and `./data/logs` as `3142:3142` |
| `victoria-logs`        | `docker.io/victoriametrics/victoria-logs:v1.56.0`             | VictoriaLogs on `:9428`; distroless Debian 13; runs as `3142:3142`; storage `./data/logs:/vlogs`                                                                          |
| `victoria-logs-mcp`    | `ghcr.io/victoriametrics/mcp-victorialogs:v1.12.0`            | Read-only MCP server over VictoriaLogs on `:8081`; Alpine 3.25; runs as `3142:3142`; starts only with a valid bearer token (see [Fail-Closed Guard](#fail-closed-guard))  |
| `victoria-metrics`     | `docker.io/victoriametrics/victoria-metrics:v1.159.0-scratch` | VictoriaMetrics single-node on `:8428`; scratch image with the binary only; runs as `3142:3142`; storage `./data/metrics:/storage`                                        |
| `victoria-metrics-mcp` | `ghcr.io/victoriametrics/mcp-victoriametrics:v1.23.0`         | Read-only MCP server over VictoriaMetrics on `:8080`; Alpine 3.25; runs as `3142:3142`; starts only with a valid bearer token                                             |

Every container sets `no-new-privileges`, `cap_drop: ALL`, a read-only root
filesystem, a memory limit and `pids_limit: 100`. The stores and the MCP
servers add a `/tmp` tmpfs; the MCP servers unpack their embedded
documentation index there. `victoria-init` mounts only `./data` and never
touches `./config`.

Health checks are disabled on both stores. The scratch image has no shell, and
the distroless image has no probe tool. dccd treats a running container
without a health check as healthy. Gatus probes `/health` on both instead.
The MCP containers have a health check: BusyBox `wget -q --spider` from the
Alpine image against `/health/liveness` on loopback. Gatus probes their
`/health/readiness`.

| Container              | Memory limit                |
| ---------------------- | --------------------------- |
| `victoria-init`        | `64m`                       |
| `victoria-logs`        | `${VL_MEM_LIMIT:-512m}`     |
| `victoria-logs-mcp`    | `${VL_MCP_MEM_LIMIT:-256m}` |
| `victoria-metrics`     | `${VM_MEM_LIMIT:-512m}`     |
| `victoria-metrics-mcp` | `${VM_MCP_MEM_LIMIT:-256m}` |

### Networks

| Network             | Members                                                                                   | Access                                                                                                                                                                                |
| ------------------- | ----------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `victoria-frontend` | `victoria-metrics`, `victoria-logs`, Traefik                                              | IPv4-only bridge owned by this stack; Traefik joins it as external                                                                                                                    |
| `victoria-backend`  | `victoria-metrics`, `victoria-logs`, Alloy, Vector                                        | Internal IPv4-only bridge owned by this stack; Alloy's and Vector's write path                                                                                                        |
| `victoria-mcp`      | `victoria-metrics-mcp`, `victoria-logs-mcp`, `victoria-metrics`, `victoria-logs`, Traefik | Internal IPv4-only bridge owned by this stack, no fixed subnet; Traefik joins it as external. The MCP servers' only network: they reach the stores over it and have no internet route |
| None                | `victoria-init`                                                                           | `network_mode: none`                                                                                                                                                                  |

Alloy joins `victoria-backend` as an external network. dccd retries Alloy
after this stack when the network does not exist yet. Traefik joins
`victoria-mcp` as external, so this stack deploys first (see
[MCP Servers Rollout](#mcp-servers-rollout)).

### Volumes

| Host path        | Container path                   | Owner       |
| ---------------- | -------------------------------- | ----------- |
| `./data`         | `/data` in `victoria-init`       | Root        |
| `./data/logs`    | `/vlogs` in `victoria-logs`      | `3142:3142` |
| `./data/metrics` | `/storage` in `victoria-metrics` | `3142:3142` |

## Retention

| Store           | Flag                                                      | Default   | Note                                                                    |
| --------------- | --------------------------------------------------------- | --------- | ----------------------------------------------------------------------- |
| VictoriaLogs    | `-retentionPeriod=${VL_RETENTION:-30d}`                   | 30 days   |                                                                         |
| VictoriaLogs    | `-retention.maxDiskSpaceUsageBytes=${VL_MAX_DISK:-20GiB}` | 20 GiB    | The oldest per-day partitions are dropped first once the cap is reached |
| VictoriaMetrics | `-retentionPeriod=${VM_RETENTION:-13}`                    | 13 months | A bare number is months                                                 |

## MCP Servers

Two read-only MCP servers let agents in the owner's desktop GitHub Copilot app
query this stack:
`victoria-metrics-mcp`
([mcp-victoriametrics](https://github.com/VictoriaMetrics/mcp-victoriametrics)
v1.23.0) and `victoria-logs-mcp`
([mcp-victorialogs](https://github.com/VictoriaMetrics/mcp-victorialogs)
v1.12.0). Both serve Streamable HTTP at `/mcp` (`MCP_SERVER_MODE=http`). They
are a **blocked candidate** until the [Adoption Gate](#adoption-gate) clears.
Facts below were checked against each repository's README and
`cmd/*/tools/register.go` at those tags.

<!-- dprint-ignore -->
!!! danger "Owner's desktop client only"
    The Pocket ID APIs are granted only to the owner's desktop GitHub Copilot
    app client. Never grant them to OpenClaw, Hermes, Paperclip or any other
    automated or shared agent, and never put the static bearer tokens in a
    client: every caller reads all stored metrics and logs.

| Server                 | Enabled tools                                                                                                                                                                                                                         | `MCP_DISABLED_TOOLS`                                                                                                                                                                                                                    |
| ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `victoria-logs-mcp`    | `documentation`, `facets`, `field_names`, `field_values`, `hits`, `query`, `stats_query`, `stats_query_range`, `stream_field_names`, `stream_field_values`, `stream_ids`, `streams`                                                   | `flags`; upstream disables nothing by default                                                                                                                                                                                           |
| `victoria-metrics-mcp` | `active_queries`, `alerts`, `documentation`, `explain_query`, `label_values`, `labels`, `metric_statistics`, `metrics`, `metrics_metadata`, `prettify_query`, `query`, `query_range`, `rules`, `series`, `top_queries`, `tsdb_status` | `export`, `flags`, `metric_relabel_debug`, `downsampling_filters_debug`, `retention_filters_debug`, `test_rules`: upstream's default list, set explicitly because an empty value would enable them; `test_rules` writes temporary files |

- Every backend call is a `GET`. No tool writes or deletes data.
- `tenants` is cluster-only. The cloud tools need `VMC_API_KEY`, which is not
    set.
- The documentation tool uses an embedded index; there is no runtime docs
    fetch. No telemetry was found in the application source.
- `MCP_LOG_LEVEL=info`: `debug` would log MCP request and result payloads.

### How the Gate Works

Two gates apply on each server.

**Outer gate (jwt-gate and the allowlist).** `victoria-metrics-mcp-rtr` and
`victoria-logs-mcp-rtr` (`https` entrypoint, priority 110) match only when
both of these hold:

- Host is `victoria-metrics.${DOMAINNAME}` or `victoria-logs.${DOMAINNAME}`
    and the path is exactly `/mcp`
- Method is `POST`, `GET` or `DELETE`

After a match, `chain-no-auth-mobile@file` checks encoded characters, applies
the `mobile-ipallowlist` source allowlist (LAN and VPN), strips identity
headers, rate limits and sets secure headers. The [jwt-gate](jwt-gate.md)
ForwardAuth middleware (`jwt-gate-victoria-metrics@docker` or
`jwt-gate-victoria-logs@docker`) then validates the Pocket ID access token. It
reads the token from the `Authorization` header only.

| Check               | Requirement                                                                                        |
| ------------------- | -------------------------------------------------------------------------------------------------- |
| Signature           | RS256 only, keys from Pocket ID's JWKS, `kid` required                                             |
| Token type          | RFC 9068 access token: `typ` `at+jwt`; `crit`, `jwk`, `jku`, `x5u` and `x5c` headers refused       |
| `iss`               | `https://id.${DOMAINNAME}`                                                                         |
| `aud`               | Contains `https://victoria-metrics.${DOMAINNAME}/mcp` or `https://victoria-logs.${DOMAINNAME}/mcp` |
| `exp`, `iat`, `nbf` | `exp` and `iat` required, `nbf` checked when present, 30 s leeway; `exp - iat` at most 10 minutes  |
| Identity            | `sub`, `client_id` and `jti` required                                                              |
| Scope               | `read:metrics` or `read:logs` in the `scope` claim                                                 |

A metrics token is refused on the logs route, because its audience differs.
On success jwt-gate returns `Authorization: Bearer <VICTORIA_METRICS_MCP_TOKEN>`
(or the logs token) through `authResponseHeaders`. That header replaces the
client's JWT, so the server never sees the Pocket ID token.

| Status | When                                                       | Response                                                                                                                                                                                                 |
| ------ | ---------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 401    | No token, or an invalid token                              | `WWW-Authenticate: Bearer resource_metadata="https://victoria-metrics.${DOMAINNAME}/.well-known/oauth-protected-resource/mcp", scope="read:metrics"`, plus `error="invalid_token"` when a token was sent |
| 403    | Valid token without the required scope                     | `insufficient_scope`                                                                                                                                                                                     |
| 503    | jwt-gate has no Pocket ID keys, or keys older than an hour | Fail closed with `Retry-After`; there is no fallback credential                                                                                                                                          |

On the logs route the challenge names the logs host and `read:logs`.

**Discovery.** jwt-gate serves RFC 9728 protected resource metadata at
`GET https://victoria-metrics.${DOMAINNAME}/.well-known/oauth-protected-resource/mcp`
and the logs equivalent. The routers `jwt-gate-victoria-metrics-metadata` and
`jwt-gate-victoria-logs-metadata` live in the jwt-gate stack: LAN/VPN only,
`GET` only, exact path. The document names the resource, Pocket ID as the
authorization server and the scope. These routers have no outer gate by
design; the owner approved that exception on 2026-12-21, as recorded in the
[jwt-gate README](jwt-gate.md#metadata-routes).

**Inner gate (MCP server).** Each server checks the injected
`Authorization: Bearer <token>` as `MCP_AUTH_TOKEN` with a constant-time
compare on `POST`, `GET` and `DELETE` `/mcp`, and answers a missing or wrong
bearer with a JSON 401 without `WWW-Authenticate`. `GET` opens the SSE stream
for older protocol versions and `DELETE` ends a session, which is why both are
routed.

Unlike Dozzle and AirTrail, no host-wide fallback router catches `/mcp`: the
store UI routers do not match it. A request with another path or method
matches no router and gets Traefik's 404. The MCP listener also serves `/`,
static SPA assets, `/metrics` and `/health/*` without authentication upstream.
None of them is routed; the only other route is `GET /health/readiness` on the
monitoring entrypoint for Gatus. Upstream's Host-header DNS-rebinding guard
rejects a non-loopback Host only on loopback connections, so Traefik over the
Docker network is unaffected.

```mermaid
flowchart LR
    Client["Copilot app"] --> Match{"MCP router: path and method match?"}
    Match -->|No| NotFound["404"]
    Match -->|Yes| Source{"LAN or VPN source?"}
    Source -->|No| Deny["403"]
    Source -->|Yes| Gate{"jwt-gate: token valid for this audience and scope?"}
    Gate -->|No| Challenge["401 or 403 with challenge"]
    Gate -->|"Yes, bearer injected"| Server["MCP server checks bearer"]
    Server --> Tools["Read-only tools"]
```

### Tokens

| Variable                     | Generated in                                                    | Checked by                                                      | Size             |
| ---------------------------- | --------------------------------------------------------------- | --------------------------------------------------------------- | ---------------- |
| `VICTORIA_LOGS_MCP_TOKEN`    | `services/jwt-gate/secret.sops.env` ([Step B](#step-b-secrets)) | `victoria-logs-mcp` (`MCP_AUTH_TOKEN`); injected by jwt-gate    | 32 bytes, 64 hex |
| `VICTORIA_METRICS_MCP_TOKEN` | `services/jwt-gate/secret.sops.env` ([Step B](#step-b-secrets)) | `victoria-metrics-mcp` (`MCP_AUTH_TOKEN`); injected by jwt-gate | 32 bytes, 64 hex |

- Each token holds the same value in `services/jwt-gate/secret.sops.env` and
    `services/victoria/secret.sops.env`. A mismatch makes the server answer 401.
- Clients never see these tokens; they send only their Pocket ID access token.
- No secret sits in labels or in Traefik's environment. Each token is only in
    the jwt-gate environment and in its MCP container's environment, so
    Dozzle's MCP `list_containers` cannot read it. Compose interpolates that
    one variable per MCP container, not the whole `.env`.

### Fail-Closed Guard

- **jwt-gate:** answers 503 until it has loaded Pocket ID's keys, and again
    when they are older than an hour because Pocket ID is unreachable, with no
    fallback credential. It refuses to start without valid upstream tokens.
- **Missing middleware:** if a `jwt-gate-*` middleware does not exist, for
    example because the jwt-gate stack is not deployed, Traefik drops the
    router that references it. The route is then unavailable, not open.

Without `MCP_AUTH_TOKEN`, upstream serves `/mcp` without authentication. Each
MCP container's entrypoint is therefore a `/bin/sh -ec` wrapper that exits 1
unless `MCP_AUTH_TOKEN` is exactly 64 lowercase hex characters, then `exec`s
the server binary. A missing bearer stops only that MCP container, never the
stores. The `victoria` deploy's health wait then fails, so the tokens must
exist before merge.

### Data Exposure

<!-- dprint-ignore -->
!!! warning "What the MCP servers expose"
    - **Metrics:** everything svlnas Alloy writes to VictoriaMetrics since the metrics cut-over ([#1559](https://github.com/DevSecNinja/truenas-apps/issues/1559)): node exporter host metrics (CPU, disks, filesystems, network, ZFS), Traefik metrics, Alloy's own metrics, the Postgres exporters of AirTrail, Dawarich, Immich, Outline and the warehouse, and GitHub repository stats, plus VictoriaMetrics' self-scrape. Alloy collects no per-container metrics. Label values can carry container names, mount points, host names, Traefik router and service names and database names.
    - **Logs:** [Vector](vector.md#pipeline-and-filters) ships svlnas container logs here since [#1606](https://github.com/DevSecNinja/truenas-apps/pull/1606): every Compose project except the warehouse, and except containers that log with Docker's `none` driver. Since [#1610](https://github.com/DevSecNinja/truenas-apps/pull/1610) it also ships the host journal, through the [journal pipeline](vector.md#journal-pipeline). Agents can read every stream stored: VictoriaLogs has no per-stream access control, and the MCP server reads everything the store holds.
    - Tool output is sent to the model provider behind the Copilot app, so query results leave the home network. For logs this would undo the privacy reason for keeping them local.
    - To revoke access, see [Rotate or Revoke](#rotate-or-revoke).

Vector already drops the warehouse project, and its
[journal filter](vector.md#journal-pipeline) covers the journal risks from
the Grafana Cloud plan:

- **Host journal sudo audit records** are dropped. Every sudo `runenv` and
    `submitenv` array is redacted, and a line whose array is still not a
    string is dropped, so the filter fails closed (see
    [Sudo Audit Logging and Secret Hygiene](../INFRASTRUCTURE.md#sudo-audit-logging-and-secret-hygiene)).
- **Journal lines that can quote warehouse rows** are dropped: SQL client
    invocations and every `docker`/`podman` `exec` or `run`, with the same
    regexes as the Grafana Cloud
    [off-site filter](alloy.md#off-site-filter-for-warehouse-data).
- **`dccd` lines with a secret-looking assignment** are dropped.

These streams still need care before the MCP servers roll out:

- **Traefik access logs** (already shipped). Query strings can carry API
    keys, for example from Dawarich third-party clients. Review this before
    the rollout.
- **Any container log that prints tokens.**

### Logging and Metrics

Both MCP routers enable access logs and metrics. The global access log keeps
only status codes 400 to 599. `accessLog.fields.headers` keeps only
`User-Agent` and `Content-Type` and drops `Authorization`, so neither the
Pocket ID token nor the injected bearer is logged. Denied calls that reach a
router are logged with router `victoria-metrics-mcp-rtr@docker` or
`victoria-logs-mcp-rtr@docker`, and successful calls are counted in
`traefik_router_requests_total` for those routers. jwt-gate logs one JSON
line per decision, without tokens or query strings.

### Owner Setup

The owner runs four steps: A and B before merge, C and D after the
[MCP Servers Rollout](#mcp-servers-rollout).

#### Step A: Pocket ID

In Pocket ID (v2.19.3), enable the APIs feature and create two APIs:

| Name                  | Resource URI                                 | Permission     |
| --------------------- | -------------------------------------------- | -------------- |
| `VictoriaLogs MCP`    | `https://victoria-logs.${DOMAINNAME}/mcp`    | `read:logs`    |
| `VictoriaMetrics MCP` | `https://victoria-metrics.${DOMAINNAME}/mcp` | `read:metrics` |

Each consuming app gets its own public OIDC client. Create the client for the
desktop Copilot app:

| Setting               | Value                                                                    |
| --------------------- | ------------------------------------------------------------------------ |
| Name                  | `Copilot app`                                                            |
| Client type           | Public client, PKCE                                                      |
| Callback URLs         | `http://127.0.0.1/callback` and `http://127.0.0.1/` (loopback, any port) |
| Allowed user groups   | The owner's admin group                                                  |
| Access token lifetime | 5 minutes                                                                |
| Refresh token         | 7 days                                                                   |
| API access            | `VictoriaMetrics MCP` and `VictoriaLogs MCP`                             |

Pocket ID cannot revoke an issued token. The 5-minute access token lifetime
bounds how long access lasts after a revocation (see
[Rotate or Revoke](#rotate-or-revoke)).

#### Step B: Secrets

The tokens are generated in the jwt-gate stack and copied here. Run these on
the pull request branches, from the repository root on a workstation with the
SOPS age key. Agents never decrypt: the owner runs the commands, and the agent
verifies the encryption and commits; the owner does not commit.
`Invoke-SopsOp` comes from the dotfiles `DotfilesHelpers` module:

```powershell
Invoke-SopsOp -File services/jwt-gate/secret.sops.env -Variable DOMAINNAME,JWT_GATE_COPILOT_CLIENT_ID
Invoke-SopsOp -Mode Generate -File services/jwt-gate/secret.sops.env -Variable VICTORIA_METRICS_MCP_TOKEN=32
Invoke-SopsOp -Mode Generate -File services/jwt-gate/secret.sops.env -Variable VICTORIA_LOGS_MCP_TOKEN=32
Invoke-SopsOp -File services/jwt-gate/secret.sops.env
Invoke-SopsOp -File services/victoria/secret.sops.env -Variable VICTORIA_METRICS_MCP_TOKEN,VICTORIA_LOGS_MCP_TOKEN
```

1. The first prompts for `DOMAINNAME` and for the client ID that Pocket ID
    shows for the `Copilot app` client ([Step A](#step-a-pocket-id)); jwt-gate
    accepts tokens from that client only.
2. The next two store 32 random bytes each as lowercase hex.
3. The fourth opens the decrypted jwt-gate file to copy the two token values.
4. Paste them at the fifth command's prompts, then close the jwt-gate file
    without changes.

On other platforms, follow
[Generating Random SOPS Secrets](../CONTRIBUTING.md#generating-random-sops-secrets)
with the same names and sizes, and keep the values identical in both files.

### Client Configuration

Step C. Add two MCP server entries to the Copilot app's global MCP settings,
or to `~/.copilot/mcp-config.json` for the Copilot CLI. No static headers are
needed. Replace `<domain>` with the `DOMAINNAME` value and
`<Copilot app client ID>` with the client ID Pocket ID shows for the
`Copilot app` client:

```json
{
    "mcpServers": {
        "victoria-metrics": {
            "type": "http",
            "url": "https://victoria-metrics.<domain>/mcp",
            "oauthClientId": "<Copilot app client ID>",
            "oauthScopes": ["read:metrics"],
            "tools": ["*"]
        },
        "victoria-logs": {
            "type": "http",
            "url": "https://victoria-logs.<domain>/mcp",
            "oauthClientId": "<Copilot app client ID>",
            "oauthScopes": ["read:logs"],
            "tools": ["*"]
        }
    }
}
```

<!-- dprint-ignore -->
!!! warning "Unverified in the desktop app"
    The `oauthClientId` and `oauthScopes` key names come from the Copilot CLI
    and VS Code reference and are not verified in the desktop app. This is the
    first real Copilot app sign-in against Pocket ID, and the
    [sign-in test](#verification) settles it. The client must send the RFC
    8707 `resource` parameter. Without it, Pocket ID issues a token without
    this audience, and jwt-gate answers 401.

The client must be on the LAN (`192.168.2.0/24`) or the corporate/VPN range
(`192.168.10.0/24`) allowed by `mobile-ipallowlist`. A request from any other
source gets a 403.

### Verification

Step D, the sign-in test. After the
[MCP Servers Rollout](#mcp-servers-rollout), from the LAN or VPN, set
`domain` to the `DOMAINNAME` value:

```sh
domain='<domain>'
curl -si -X POST "https://victoria-metrics.${domain}/mcp" | grep -i '^www-authenticate'
curl -s "https://victoria-metrics.${domain}/.well-known/oauth-protected-resource/mcp"
```

1. The first command shows a 401 challenge with `resource_metadata` and
    `scope="read:metrics"`.
2. The second returns JSON with `resource` set to the `/mcp` URL and
    `authorization_servers` set to `https://id.${domain}`.
3. In the Copilot app, adding the servers opens Pocket ID. After sign-in, an
    agent's `query` works on the metrics server, for example with
    `vm_app_version`, and `streams` works on the logs server.
4. The jwt-gate log (Dozzle, container `jwt-gate`) shows `allowed` lines with
    the route, `sub` and the `client_id` of the `Copilot app` client.
5. After removing an API grant from the client, a call more than 5 minutes
    later is refused. Restore the grant afterwards.
6. Gatus shows both MCP monitors healthy.

### Rotate or Revoke

**Tokens:**

1. Unset the token in `services/jwt-gate/secret.sops.env` with
    `Invoke-SopsOp -Mode Unset` and generate it again as in
    [Step B](#step-b-secrets).
2. Copy the new value to `services/victoria/secret.sops.env` as in Step B.
3. Deploy both stacks with `dccd-app jwt-gate` and `dccd-app victoria`.

Clients need no change, because they never hold these tokens.

**Client access:** in Pocket ID, remove the API grant from the client or
disable the client. Issued access tokens stay valid, so this takes effect
within 5 minutes.

Removing a token from `services/victoria/secret.sops.env` stops that MCP
container through the wrapper; the stores keep running (see
[Fail-Closed Guard](#fail-closed-guard)).

## Secrets

dccd decrypts `secret.sops.env` to the ignored `.env`. It holds `DOMAINNAME`
and, once the owner copies them from `services/jwt-gate` before merge, the two
MCP tokens (neither exists yet).

| Variable                     | Source                                         | Purpose                                                                                                                                    |
| ---------------------------- | ---------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| `DOMAINNAME`                 | User-supplied                                  | Host names in the router rules, Homepage links and Gatus `Host` headers. `victoria-init` fails when it is empty, `GENERATE` or `CHANGE_ME` |
| `VICTORIA_LOGS_MCP_TOKEN`    | Copied from `services/jwt-gate`, pending owner | Inner bearer for `victoria-logs-mcp`; see [Tokens](#tokens)                                                                                |
| `VICTORIA_METRICS_MCP_TOKEN` | Copied from `services/jwt-gate`, pending owner | Inner bearer for `victoria-metrics-mcp`; see [Tokens](#tokens)                                                                             |

The owner set `DOMAINNAME` on 2026-12-21; it is committed encrypted. To change it
later, edit it from a worktree on a Windows workstation with the PowerShell
DotfilesHelpers module, then commit the encrypted file signed:

```powershell
mise install
Invoke-SopsOp -File services/victoria/secret.sops.env -Variable DOMAINNAME
```

Never commit the value in plaintext. The MCP tokens are generated as described
in [Step B](#step-b-secrets).

## Persistent State

| Host path        | Container path                   | Classification                      | Coverage                                   |
| ---------------- | -------------------------------- | ----------------------------------- | ------------------------------------------ |
| `./data/logs`    | `/vlogs` in `victoria-logs`      | **Database** (VictoriaLogs storage) | vm-pool 3-layer; host verification pending |
| `./data/metrics` | `/storage` in `victoria-metrics` | **Database** (VictoriaMetrics TSDB) | vm-pool 3-layer; host verification pending |

Both paths hold telemetry history only. The stack has no `./config` and no
`./backups`.

## Backup

Approved exception: there is no `db-backup` or `vmbackup` sidecar. The owner
approved it on 2026-12-20: "Possibly inconsistent metrics backup is acceptable
as an exception too". The same reasoning covers the logs store. The exception
is also recorded in the
[Persistent State Inventory](../BACKUP.md#persistent-state-inventory-beyond-application-level-backups).

| Aspect      | Decision                                                                                                                                                                                                  |
| ----------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Scope       | `./data/metrics` and `./data/logs`                                                                                                                                                                        |
| Data value  | Telemetry history only. Since the metrics cut-over this is the only copy of svlnas metrics; logs still reach Grafana Cloud. Loss is acceptable but not ideal                                              |
| Consistency | Both engines are crash-safe, so an atomic ZFS snapshot is a usable recovery point                                                                                                                         |
| Coverage    | Dataset `vm-pool/apps/services/victoria` in the normal vm-pool layers: periodic ZFS snapshots, cross-pool replication and client-side encrypted Azure Cloud Sync (Task A)                                 |
| Off-site    | **Accepted gap** (owner, 2026-12-20). Task A copies live files without a snapshot, so the Azure copy may be torn and is not a consistent recovery point. It may be unusable after losing both local pools |
| Restore     | Stop the app, then roll the child dataset back to a snapshot; see [Layer 1](../BACKUP.md#layer-1-zfs-periodic-snapshots)                                                                                  |
| Alternative | A `vmbackup` one-shot, if metrics history becomes important                                                                                                                                               |

A rollback restores both stores to the same point. Storage-layer coverage of
the child dataset is not yet verified on the host.

The local layers (snapshots and the cross-pool replica) are consistent; the
off-site layer is not. Losing both local pools may therefore lose all
telemetry history. The owner accepted this risk. If telemetry history becomes
important, an application-consistent copy closes the gap: a `vmbackup`
one-shot and VictoriaLogs partition snapshots written to `./backups`, which
Task A would then upload.

## Upstream Dependency Maintenance

Reviewed **2026-12-19**, re-reviewed **2026-12-21** under
[Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance);
the MCP images were reviewed **2026-12-21**.
Each store image was scanned at its exact pinned digest for `linux/amd64` (svlnas)
and `linux/arm64` (the later svlazext stack) with Trivy 0.77.0, the
repository's mise-pinned version, using the remote image source. The first
scans ran on 2026-12-19. On 2026-12-21 the VictoriaMetrics v1.159.0 digest
was scanned and VictoriaLogs was re-scanned. The MCP images were scanned the
same way on 2026-12-21, for `linux/amd64` only (svlnas). Counts are
raw Trivy entries. The vulnerability database timestamp is not recorded in
this review.

| Image                                                         | Flag            | Confidence | HIGH/CRITICAL in the exact artifact     | Decision                                                                                                         |
| ------------------------------------------------------------- | --------------- | ---------- | --------------------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| `docker.io/library/busybox:1.38.0`                            | n/a             | n/a        | n/a                                     | Reused; shared pin, see [BusyBox init](#busybox-init)                                                            |
| `docker.io/victoriametrics/victoria-logs:v1.56.0`             | well maintained | high       | None                                    | Approved artifact; re-scanned 2026-12-21; soak waived for initial adoption                                       |
| `docker.io/victoriametrics/victoria-metrics:v1.159.0-scratch` | well maintained | high       | None                                    | Approved; soak waived for initial adoption                                                                       |
| `ghcr.io/victoriametrics/mcp-victorialogs:v1.12.0`            | partial         | medium     | 3 HIGH entries, busybox CVE-2026-124747 | Approved artifact; soak waived once; BusyBox exception approved; see [VictoriaLogs MCP](#victorialogs-mcp)       |
| `ghcr.io/victoriametrics/mcp-victoriametrics:v1.23.0`         | partial         | medium     | 3 HIGH entries, busybox CVE-2026-124747 | Approved artifact; soak waived once; BusyBox exception approved; see [VictoriaMetrics MCP](#victoriametrics-mcp) |

### DHI Catalog

Checked 2026-12-19. The
[DHI catalog](https://hub.docker.com/hardened-images/catalog) has no
single-node VictoriaMetrics and no VictoriaLogs image. It lists `vmagent`,
`vmauth`, `vmalert`, `vminsert`, `vmselect` and `vmstorage`. This stack uses
the upstream official images on Docker Hub.

### VictoriaMetrics

- **Artifact:**
    `docker.io/victoriametrics/victoria-metrics:v1.159.0-scratch@sha256:82794458c1cee439af233cf9d71f04b30a12c3cb8438df195dd87009fb742402`,
    pushed 2026-12-21
    ([tags](https://hub.docker.com/r/victoriametrics/victoria-metrics/tags)).
    No OS packages; 21 Go packages.
- **Scan:** 0 vulnerabilities on amd64 and arm64.
- **History:** the previously reviewed v1.158.0-scratch had 8 HIGH findings
    in Go stdlib 1.27.4 and `golang.org/x/net` v0.62.0, fixed by Go 1.27.5.
    It was never adopted.
- **Variant:** at v1.158.0 the default Alpine 3.25 variant also carried
    busybox CVE-2026-124747 (HIGH). The `-scratch` variant avoids it.
- **Dependency tracking:** the repository has `.github/dependabot.yml` and
    `renovate.json`.
- **Effective delivery:** the Go 1.27.5 builder update (go.mod commit on
    2026-12-09) landed in the v1.159.0
    [release](https://github.com/VictoriaMetrics/VictoriaMetrics/releases),
    published 2026-12-21. Its notes include "SECURITY: upgrade Go builder from
    Go1.27.4 to Go1.27.5".
- **Published policies:**
    [SECURITY.md](https://github.com/VictoriaMetrics/VictoriaMetrics/blob/master/SECURITY.md);
    releases about every two weeks; LTS lines with 12 months of security
    backports are published for enterprise.
- **Gaps:** LTS lines are enterprise releases, so this stack follows the
    latest community release.
- **Flag:** **well maintained**, confidence **high**. Dependency tooling is
    present, and the Go fix shipped in the next regular release.
- **Decision:** **approved**. Adopted under the owner's soak waiver; see
    [Soak Waiver](#soak-waiver).

### VictoriaLogs

- **Artifact:**
    `docker.io/victoriametrics/victoria-logs:v1.56.0@sha256:66f069eca6c23ac2480e4344df62e70875834d90659d54897ab8ab46380ab673`,
    pushed 2026-12-11
    ([tags](https://hub.docker.com/r/victoriametrics/victoria-logs/tags)).
    Distroless Debian 13.4 with 5 OS packages and 18 Go packages.
- **Scan:** 0 vulnerabilities on amd64 and arm64, on 2026-12-19 and again on
    2026-12-21.
- **Dependency tracking:** the repository has Dependabot and Renovate
    configuration.
- **Effective delivery:** go.mod commit on 2026-12-09 updates the Go builder
    to 1.27.5. See the
    [releases](https://github.com/VictoriaMetrics/VictoriaLogs/releases).
- **Published policies:** `SECURITY.md` in the repository; LTS line v1.52.x
    with 12 months of support
    ([LTS announcement](https://victoriametrics.com/blog/announcing-victorialogs-lts-release/)).
- **Flag:** **well maintained**, confidence **high**.
- **Decision:** approved artifact. It was pushed 2026-12-11; the owner
    waived the 14-day soak for this initial adoption (see
    [Soak Waiver](#soak-waiver)).

### BusyBox Init

`victoria-init` uses the same pinned `docker.io/library/busybox:1.38.0` digest
as the other busybox init containers in this repository, for example
[Warehouse](warehouse.md#image-review). No new review was done for this
change.

### VictoriaMetrics MCP

- **Artifact:**
    `ghcr.io/victoriametrics/mcp-victoriametrics:v1.23.0@sha256:b3a829204e7e3e900b8c10adff8d956598ecced54d13ceb5a109638c046348cc`
    (OCI index; `linux/amd64`
    `sha256:da455a9f3edeb7225ce3d7dca5c2ea938bebe9a1754120048a4730c8390ef032`),
    released 2026-12-18. Built from `Dockerfile.goreleaser`: `alpine:3.25`,
    user `mcp` 1000:1000, which this stack overrides to `3142:3142`. Apache-2.0.
- **Scan:** Alpine 3.25.1 with 12 OS findings (3 HIGH, 6 MEDIUM, 3 LOW raw
    entries), all in BusyBox; see [MCP BusyBox Exception](#mcp-busybox-exception).
    The Go binary `usr/local/bin/mcp-victoriametrics` (Go 1.27.5) has 0
    findings. arm64 was not scanned.
- **Previous release:** v1.22.0
    (`sha256:d304060eaf2e104e6c90e6b68c71a0cac668b7c6aa9fedaa5b35023eaabbaa99`)
    has soaked but carries fixable HIGH Go stdlib `net/http` findings
    (CVE-2026-97044, CVE-2026-97048, CVE-2026-97049, CVE-2026-97050,
    CVE-2026-97053; Go 1.27.4, fixed in 1.27.5), `golang.org/x/net` v0.62.0
    findings and more Alpine 3.24.4 HIGHs. It is not acceptable either.
- **Dependency tracking:** weekly Dependabot for Go, Docker and Actions.
- **Effective delivery:** updates are merged, for example
    [PR #273](https://github.com/VictoriaMetrics/mcp-victoriametrics/pull/273)
    on 2026-12-14. Releases: v1.23.0 2026-12-18, v1.22.0 2026-11-24, v1.21.0
    2026-11-12, v1.20.2 2026-04-15, v1.20.1 2026-03-19. Earlier image CVE
    reports were handled through issues and later rebuilds
    ([#205](https://github.com/VictoriaMetrics/mcp-victoriametrics/issues/205)).
- **Published policies:** no `SECURITY.md`; the reporting policy is unknown.
- **Gaps:** a seven-month release gap (April to November 2026), no security
    policy, and the 2026-12-18 build still carries an Alpine package fixed
    upstream.
- **Flag:** **partial**, confidence **medium**. Dependabot is active and the
    Go fix shipped, but the gaps above remain.
- **Decision:** **approved artifact** on 2026-12-21, with the owner's one-time [soak waiver](#soak-waiver) and the approved [BusyBox exception](#mcp-busybox-exception). The rollout still waits on the [Adoption Gate](#adoption-gate).

### VictoriaLogs MCP

- **Artifact:**
    `ghcr.io/victoriametrics/mcp-victorialogs:v1.12.0@sha256:ff1850217a3ce09f27a07497f1aea54306959f151c6020139368ec340d448fd8`
    (`linux/amd64`
    `sha256:00f722519d6b3ffb3397789ab269c70a5a0c852f8da3d7fcdda88edcfec0be7c`),
    released 2026-12-18. Same `Dockerfile.goreleaser` base and user as the
    metrics server. Apache-2.0.
- **Scan:** the same 12 Alpine 3.25.1 findings as the metrics server. The Go
    binary `usr/local/bin/mcp-victorialogs` (Go 1.27.5) has 0 findings. arm64
    was not scanned.
- **Previous release:** v1.11.0
    (`sha256:0b3acd058159adc196ace66b2168895d4fbe6cb2ed75bbad49799863ac4dc56e`)
    has soaked but carries the same fixable Go stdlib HIGHs and more Alpine
    3.24.4 HIGHs. It is not acceptable either.
- **Dependency tracking:** weekly Dependabot for Go, Docker and Actions.
- **Effective delivery:** updates are merged, for example
    [PR #155](https://github.com/VictoriaMetrics/mcp-victorialogs/pull/155)
    on 2026-12-18. Releases: v1.12.0 2026-12-18, v1.11.0 2026-11-24, v1.10.0
    2026-11-20, v1.9.0 2026-04-10, v1.8.0 2025-12-15. Earlier image CVE
    reports were handled through issues and later rebuilds
    ([#112](https://github.com/VictoriaMetrics/mcp-victorialogs/issues/112),
    [#126](https://github.com/VictoriaMetrics/mcp-victorialogs/issues/126)).
- **Published policies:** no `SECURITY.md`. The maintainers confirmed private
    vulnerability reporting on 2026-11-24
    ([#110](https://github.com/VictoriaMetrics/mcp-victorialogs/issues/110#issuecomment-7140274210)).
- **Gaps:** the same seven-month release gap, and the 2026-12-18 build still
    carries an Alpine package fixed upstream.
- **Flag:** **partial**, confidence **medium**.
- **Decision:** **approved artifact** on 2026-12-21, with the owner's one-time [soak waiver](#soak-waiver) and the approved [BusyBox exception](#mcp-busybox-exception). The rollout still waits on the [Adoption Gate](#adoption-gate).

### MCP BusyBox Exception

All four CVEs affect the Alpine packages `busybox`, `busybox-binsh` and
`ssl_client` 1.38.0-r9 in both MCP images (3 raw entries each).

| CVE             | Severity | Component             | Fixed in   |
| --------------- | -------- | --------------------- | ---------- |
| CVE-2026-124747 | HIGH     | wget FTP resume       | 1.38.0-r12 |
| CVE-2026-38753  | MEDIUM   | awk                   | 1.38.0-r10 |
| CVE-2026-38755  | MEDIUM   | ash `evalcommand`     | 1.38.0-r13 |
| CVE-2025-60876  | LOW      | wget header injection | 1.38.0-r11 |

Only the HIGH finding blocks adoption. The owner accepted it on 2026-12-21;
the matching entry in `.trivyignore.yaml` is scoped to the three package
URLs.

```text
Status:            APPROVED by the owner in chat, 2026-12-21 17:09 CET
Image:             ghcr.io/victoriametrics/mcp-victoriametrics:v1.23.0@sha256:b3a829204e7e3e900b8c10adff8d956598ecced54d13ceb5a109638c046348cc
                   (linux/amd64 sha256:da455a9f3edeb7225ce3d7dca5c2ea938bebe9a1754120048a4730c8390ef032)
                   ghcr.io/victoriametrics/mcp-victorialogs:v1.12.0@sha256:ff1850217a3ce09f27a07497f1aea54306959f151c6020139368ec340d448fd8
                   (linux/amd64 sha256:00f722519d6b3ffb3397789ab269c70a5a0c852f8da3d7fcdda88edcfec0be7c)
Covers:            CVE-2026-124747 in Alpine packages busybox, busybox-binsh and ssl_client 1.38.0-r9
Does not cover:    any other HIGH/CRITICAL finding; any other image digest
Impact:            heap buffer overflow in BusyBox wget when it resumes an FTP download with an offset
                   past the end of the file; memory corruption in the wget process, possibly code
                   execution as that process's user
Exposure:          private (svlnas); victoria-metrics-mcp-rtr and victoria-logs-mcp-rtr on https behind
                   the jwt-gate ForwardAuth and the LAN/VPN allowlist; network victoria-mcp internal, egress none
Reachability:      not reachable: the only wget call is the Docker healthcheck with a fixed plain-HTTP
                   loopback URL and no resume option; the server binary never runs wget; no client
                   input reaches wget arguments; the container has no internet or FTP route
Exploitation:      Not in CISA KEV (catalog 2026-12-18); EPSS 0.00357 (2026-12-21)
Likelihood:        low: private tier, not reachable, not in KEV, EPSS below the threshold
Risk:              low: memory corruption in a process that only fetches a fixed loopback URL
Compensating:      internal-only network, non-root 3142, read-only root filesystem, cap_drop ALL,
                   no-new-privileges, pids and memory limits
Expiry:            the next image update of either MCP server, or 2027-03-21, whichever comes first
Approved by:       DevSecNinja (owner), chat decision 2026-12-21: "Busybox vuln accepted for now too."
Approval date:     2026-12-21
Review date:       the next image update of either MCP server, or 2027-03-21, whichever comes first
```

### Soak Waiver

The owner waived the 14-day soak for the initial adoption of the Victoria
images on 2026-12-19: "Lets skip the soak for this Victoria one". The waiver
covers VictoriaLogs v1.56.0 and the VictoriaMetrics v1.159.0 GA release. It
does not cover release candidates, does not relax the
vulnerability gate, and does not apply to later Renovate updates, which soak
as normal.

The owner waived the soak once more on 2026-12-21, for the MCP images only:
"Waive Viktoria MCP once for now." The waiver is bound to the exact digests
`ghcr.io/victoriametrics/mcp-victoriametrics:v1.23.0@sha256:b3a829204e7e3e900b8c10adff8d956598ecced54d13ceb5a109638c046348cc`
and
`ghcr.io/victoriametrics/mcp-victorialogs:v1.12.0@sha256:ff1850217a3ce09f27a07497f1aea54306959f151c6020139368ec340d448fd8`.
Every later tag or digest soaks 14 days through the first-seen ledger.

### Adoption Gate

**Stores.** The gate cleared on 2026-12-21:

1. VictoriaMetrics v1.159.0 `-scratch` is a GA release, published
    2026-12-21. A fresh Trivy scan of its exact digest on amd64 and arm64
    shows 0 vulnerabilities. The digest pin and this review are updated.
2. VictoriaLogs v1.56.0, still the latest release, was re-scanned the same
    day with 0 vulnerabilities.
3. The VMUI endpoint check was repeated at v1.159.0. The
    [read-only path allowlist](#read-only-path-allowlist) is unchanged.

The owner approved the [backup exception](#backup) on 2026-12-20.

The owner set `DOMAINNAME` on 2026-12-21. Any other image change needs a
fresh review.

**MCP servers: blocked candidate.** The
[MCP Servers Rollout](#mcp-servers-rollout) waits until all of these hold:

1. **Soak: waived.** Both images are on ghcr.io, so later tags soak through
    the first-seen ledger
    ([DevSecNinja/image-release-ledger](https://github.com/DevSecNinja/image-release-ledger),
    seeded from GitHub release dates; see
    [Contributing](../CONTRIBUTING.md#enforcing-the-soak-without-a-trusted-timestamp)).
    The owner waived the soak once for the pinned digests on 2026-12-21 (see
    [Soak Waiver](#soak-waiver)). `renovate.json5` routes both images to
    `custom.first-seen`; the ledger also needs them in its `images.txt`
    ([DevSecNinja/image-release-ledger#50](https://github.com/DevSecNinja/image-release-ledger/pull/50),
    pending).
2. **Exceptions: approved.** The owner approved the jwt-gate metadata routes
    on 2026-12-21 and accepted
    [BusyBox CVE-2026-124747](#mcp-busybox-exception) on 2026-12-21.
3. **jwt-gate: deployed.** The `services/jwt-gate` stack is deployed with
    jwt-gate `0.1.0`, through its own pull request. The owner waived that
    release's soak once on 2026-12-21 (see the
    [jwt-gate README](jwt-gate.md#image)).
4. **Pocket ID: configured.** The APIs and the `Copilot app` client exist
    (owner [Step A](#step-a-pocket-id)).
5. **Tokens.** The owner generates the tokens on the PR branches before
    merge (owner [Step B](#step-b-secrets)).

## Rollout After Merge

On `svlnas`, the aliases must already be sourced from
`/mnt/vm-pool/apps/scripts/aliases.sh`.

1. Pull the merged changes and decrypt secrets for this app only:

    ```sh
    dccd-app victoria
    ```

    dccd reports that the TrueNAS app config directory for `victoria` is
    missing and skips the app. This is expected. Do not run `dccd-all` first:
    Traefik already references `victoria-frontend`, which the Custom App
    creates.
2. Provision the registry-declared account, group and child dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh victoria
    ```

3. In the TrueNAS UI, create a **Custom App named `victoria`** with this YAML:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/victoria/compose.yaml
    services: {}
    ```

4. Run the full deployment:

    ```sh
    dccd-all
    ```

5. First-run checks:
    - Sign in through Forward Auth at
        `https://victoria-metrics.${DOMAINNAME}/vmui/` and
        `https://victoria-logs.${DOMAINNAME}/select/vmui/`.
    - In VMUI, query `vm_app_version`. The self-scrape series is present.
    - The VictoriaLogs UI loads. It stays empty until Alloy writes logs here.
    - After the Alloy redeploy, `up{host="svlnas"}` returns Alloy's scrape
        targets.
    - Gatus shows both monitors healthy.

See the
[brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout)
and the [Victoria dataset](../INFRASTRUCTURE.md#victoria-dataset).

### MCP Servers Rollout

<!-- dprint-ignore -->
!!! warning "Only after the Adoption Gate clears"
    The MCP servers are a blocked candidate. Run these steps only after every
    MCP item of the [Adoption Gate](#adoption-gate) holds.

On `svlnas`, with the aliases sourced:

1. Confirm the jwt-gate stack is deployed and ready: the Gatus `jwt-gate`
    monitor is healthy. Without it, Traefik drops both MCP routers.
2. Deploy this app. This creates the `victoria-mcp` network and the MCP
    containers:

    ```sh
    dccd-app victoria
    ```

3. Run the full deployment, so Traefik joins the new external network:

    ```sh
    dccd-all
    ```

    Running `dccd-all` first would fail Traefik, because `victoria-mcp` does
    not exist yet.
4. Add the [Client Configuration](#client-configuration) (Step C).
5. Run the sign-in test in [Verification](#verification) (Step D).

## Roadmap

<!-- dprint-ignore -->
!!! note "Not yet implemented"
    The items below are planned follow-up changes. None of them is part of
    this stack yet.

1. **Done: metrics cut-over on svlnas.** svlnas metrics are written only
    here, over the internal `victoria-backend` network: by Alloy at first, by
    [vmagent](vmagent.md) since #1612.
2. **PR 3, svlazext stack:** a small stack of its own on svlazext.
3. **PR 4, svlazext dual-write:** Alloy on svlazext writes to that stack.
4. **In review, blocked candidate: read-only MCP servers (PR 5).** Two MCP
    servers for the owner's desktop agent, behind jwt-gate and Pocket ID
    access tokens; see [MCP Servers](#mcp-servers).
    They cover svlnas only for now, because svlazext has no stack yet.
5. **PR 6, cutover:** move off Grafana Cloud after the 7-day parity check.
6. **Later:** a svlazext heartbeat and `vmalert`.

## Upgrade Notes

- **Image updates:** every new tag or digest needs a fresh exact-artifact
    review and the normal 14-day soak before it merges. The initial-adoption
    [soak waiver](#soak-waiver) does not carry over.
- **VictoriaMetrics variant:** keep the `-scratch` variant.
    `tests/victoria/compose.bats` fails on any other variant.
- **Router paths:** a new UI or API path needs a rule change and a matching
    fixture in `tests/victoria/compose.bats`. Never add write, import, delete
    or admin paths.
- **MCP images:** updates soak through the first-seen ledger and need a fresh
    exact-artifact review. Keep `MCP_DISABLED_TOOLS` explicit on both servers.
- **MCP routes:** route only `/mcp`, through the jwt-gate middleware, and, on
    the monitoring entrypoint, `GET /health/readiness`. Never remove the
    jwt-gate middleware from the MCP routers. Never route `/`, `/metrics` or
    any other path of the MCP listener.
