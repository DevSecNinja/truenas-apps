# jwt-gate

[jwt-gate](https://github.com/DevSecNinja/jwt-gate) is the edge gate for
APIs that machine clients reach with Pocket ID API access tokens. It is a
Traefik ForwardAuth server: per route it validates the bearer JWT and the
route's scope, swaps in the upstream's static token, and serves the RFC 9728
Protected Resource Metadata that MCP clients use to find Pocket ID.

## Why

- **Edge-validated tokens.** Machine clients such as the GitHub Copilot app
    cannot pass Forward Auth. With Pocket ID API tokens they sign in once
    through Pocket ID and get short-lived tokens bound to one API (`aud`) and
    its permissions (`scope`). The gate checks every request before it
    reaches the service. This replaces static header secrets for these
    routes (#1280, #1387).
- **Out of process.** Traefik OSS has no JWT middleware, and the plugin
    alternative runs inside Traefik. The gate is a separate first-party
    container (owner decision, 2026-12-21): a bug or crash affects only the
    gated routes, and they fail closed.
- **Upstream credentials stay here.** Services that accept only a static
    bearer, such as the VictoriaMetrics MCP servers, get it from the gate
    through `authResponseHeaders`. The static token lives in this stack's
    environment, never in Traefik's environment or in labels.

## How It Works

```mermaid
sequenceDiagram
    participant C as Copilot app
    participant T as Traefik
    participant G as jwt-gate
    participant P as Pocket ID
    participant S as Service
    C->>T: POST /mcp (no token)
    T->>G: ForwardAuth /verify/route
    G-->>C: 401, WWW-Authenticate resource_metadata
    C->>T: GET /.well-known/oauth-protected-resource/mcp
    T->>G: metadata router
    G-->>C: resource, Pocket ID, scope
    C->>P: authorization code + PKCE, resource, scope
    P-->>C: access token (aud = resource, scope)
    C->>T: POST /mcp, Bearer token
    T->>G: ForwardAuth /verify/route
    G-->>T: 200, Authorization: Bearer static token
    T->>S: POST /mcp with the static token
```

The gate checks the signature against Pocket ID's JWKS and accepts only RFC
9068 access tokens (`typ: at+jwt`, with `kid`, `sub`, `client_id` and `jti`).
It checks `iss`, `aud`, `exp`, `nbf` and `iat` with a 30 s leeway, caps the
token lifetime at 10 minutes, and requires the route's scope in the `scope`
claim. It accepts `RS256` only and reads the token from the `Authorization`
header only. Every route needs an upstream token, so the client's token never
reaches the service. Until the keys load, or when they are older than an hour
because Pocket ID is unreachable, it answers 503. See the [jwt-gate README](https://github.com/DevSecNinja/jwt-gate#how-it-works)
for the full rules.

## Routes

| Route              | Resource (`aud`)                             | Scope          | Upstream token               | Consumer                    |
| ------------------ | -------------------------------------------- | -------------- | ---------------------------- | --------------------------- |
| `victoria-metrics` | `https://victoria-metrics.${DOMAINNAME}/mcp` | `read:metrics` | `VICTORIA_METRICS_MCP_TOKEN` | [Victoria](victoria.md) MCP |
| `victoria-logs`    | `https://victoria-logs.${DOMAINNAME}/mcp`    | `read:logs`    | `VICTORIA_LOGS_MCP_TOKEN`    | [Victoria](victoria.md) MCP |

Each route has a ForwardAuth middleware on this stack,
`jwt-gate-<route>@docker`, and a metadata router for its host. The consuming
service's router adds the middleware.

### Adding a Route

1. In Pocket ID, add an API with the resource URL and one permission, and
    grant it to the consuming app's client (see [Pocket ID](#pocket-id)).
2. Add the route to `config/jwt-gate.json`.
3. Add the `jwt-gate-<route>` ForwardAuth middleware and the
    `jwt-gate-<route>-metadata` router to `compose.yaml`.
4. Add the service's static token to `secret.sops.env` with a `GENERATE`
    sentinel and name it in `upstream_token_env`. Every route needs one.
5. On the service's router, use `jwt-gate-<route>@docker` together with
    `chain-no-auth-mobile@file`.

## Metadata Routes

`GET /.well-known/oauth-protected-resource/mcp` on each protected host goes
to the gate without a JWT check, because clients read it before they have a
token. It is LAN/VPN only (`chain-no-auth-mobile@file`), exact path and `GET`
only, and returns only the resource URL, the Pocket ID URL and the scope,
which the gate's 401 already advertises. Under the outer-gate rule this is a
route without an outer gate. The owner approved it in chat on 2026-12-21
at 22:15, verbatim: "metadata also approved, can we do it with a dhi image I
guess?" (the second half is about the jwt-gate base image, which is
`dhi.io/static`).

```text
Status:            APPROVED by the owner in chat, 2026-12-21 22:15 CET (quoted above)
Routes:            jwt-gate-victoria-metrics-metadata, jwt-gate-victoria-logs-metadata
Scope:             GET, exact path /.well-known/oauth-protected-resource/mcp, LAN/VPN source only
Does not cover:    any other path, method or host, or a metadata route for a future jwt-gate route
Reason:            RFC 9728 metadata must be readable before the client holds a token
Data:              resource URL, authorization server URL, scope name; no user data or secrets
Impact:            low; reveals only what the 401 challenge already advertises
Exposure:          private; svlnas only, Traefik https entrypoint, LAN and WireGuard VPN
Likelihood:        low; a static document behind the mobile IP allowlist, no upstream service
Risk:              low
Compensating:      mobile-ipallowlist, rate limit, static response, no upstream service behind it
Expiry:            when the routes change, or 2027-03-21, whichever comes first
Approved by:       DevSecNinja (owner), chat decision "metadata also approved"
Approval date:     2026-12-21
Review date:       2027-03-21
```

## Networks

| Network             | Members           | Access                                                                                                                                                                         |
| ------------------- | ----------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `jwt-gate-frontend` | jwt-gate, Traefik | Internal, IPv4-only, `172.30.100.152/29`. Traefik (static `.158`) calls the gate here, and carries the `id.${DOMAINNAME}` alias the gate uses for Pocket ID discovery and JWKS |

The gate has no internet route. Pocket ID's certificate is the wildcard
certificate Traefik serves, which the gate verifies with its CA bundle.

Only Traefik may reach the gate: it trades a valid route token for that
route's upstream token, so nothing else may join `jwt-gate-frontend`, and the
gate publishes no port. `tests/jwt-gate/compose.bats` enforces both across
every compose file. The gate also enforces it itself: `trusted_proxies` in
`config/jwt-gate.json` lists only Traefik's static `172.30.100.158`, and the
gate refuses any other peer with 403. The subnet is pinned for that address;
`ip_range` keeps Docker's dynamic addresses in `.152/30`, and the whole subnet
is not trusted because its gateway is the Docker host.

## Secrets

dccd decrypts `secret.sops.env` to the ignored `.env`, which the gate reads.

| Variable                     | Source              | Purpose                                                                           |
| ---------------------------- | ------------------- | --------------------------------------------------------------------------------- |
| `DOMAINNAME`                 | User-supplied       | Issuer and resource URLs in `config/jwt-gate.json`                                |
| `JWT_GATE_COPILOT_CLIENT_ID` | User-supplied       | Client ID of the Pocket ID `Copilot app` client: `allowed_clients` on every route |
| `VICTORIA_METRICS_MCP_TOKEN` | Generated, 32 bytes | Static bearer for `victoria-metrics-mcp`; the same value is its `MCP_AUTH_TOKEN`  |
| `VICTORIA_LOGS_MCP_TOKEN`    | Generated, 32 bytes | Static bearer for `victoria-logs-mcp`; the same value is its `MCP_AUTH_TOKEN`     |

The gate refuses to start when a named upstream token is missing, shorter
than 32 characters or still a sentinel.

## Pocket ID

Pocket ID v2.19.3 with the **APIs** feature (Administration → Configuration →
Features). One public OIDC client per consuming app, starting with
**Copilot app**: PKCE on, loopback redirects, restricted to the owner's
group, access token lifetime 5 minutes, refresh token lifetime 7 days. Each
API is granted to the clients that may use it; a token is always bound to
one API's audience, so a metrics token is refused on the logs route. The
gate also checks the token's `client_id`: every route lists only the
`Copilot app` client (`JWT_GATE_COPILOT_CLIENT_ID`), so a token that another
Pocket ID client obtains for the same API is refused. A new consuming app
adds its client ID to `allowed_clients` of the routes it may use.

## Health

The image's `HEALTHCHECK` probes `/healthz` (liveness). Gatus probes
`/readyz` through the monitoring entrypoint (router `jwt-gate-monitor`), which
is 200 once the signing keys are loaded.

## Logging

One JSON line per decision on stdout: route, forwarded method, host, path
(without query string), client IP, status and reason, and for verified tokens
`sub`, `client_id` and `jti`. Tokens are never logged.

## Image

`ghcr.io/devsecninja/jwt-gate` is built by DevSecNinja/jwt-gate on a Docker
Hardened static base, runs as `65532:65532`, and needs no writable path.
Releases are semver: release-please cuts `vX.Y.Z`, and the build gates on
Trivy and publishes the attested image tag `X.Y.Z`, which never moves.
Renovate updates the pin by digest through the first-seen ledger, so every
new release soaks 14 days; updates merge by hand.

The first pin is release `0.1.0`, the first semver release cut by
DevSecNinja/jwt-gate's release-please (published 2026-12-22). The owner
waived its soak in two chat decisions: in advance on 2026-12-21 at 22:16,
verbatim: "jwt-gate waive the one time soak.", and for the published digest
on 2026-12-22 at 23:21, after merging the release PR (jwt-gate#18), verbatim:
"18 merged. You are allowed to use this one without soak."

```text
Status:            APPROVED by the owner in chat, 2026-12-22 23:21 CET (quoted above)
Covers:            ghcr.io/devsecninja/jwt-gate:0.1.0@sha256:1a159bfd6ff4026ec8a51a2167c157e4cda76f554505240f2fb691325bdb3c73 only
Does not cover:    any other tag or digest; every later release soaks 14 days through the ledger
Condition:         published with verified provenance and no Trivy findings (checked below)
Approved by:       DevSecNinja (owner), chat decision "18 merged. You are allowed to use this one without soak."
Approval date:     2026-12-22
```

Checks of the pinned digest on 2026-12-22:

- **Digest:** the `0.1.0` tag resolves to `sha256:1a159bfd6ff4026ec8a51a2167c157e4cda76f554505240f2fb691325bdb3c73`
    (an OCI index with `linux/amd64` and its attestation manifest), pulled
    anonymously from GHCR. The image runs as `65532:65532` and carries
    `org.opencontainers.image.version=0.1.0`.
- **Provenance:** `gh attestation verify oci://ghcr.io/devsecninja/jwt-gate@sha256:1a159bfd6ff4026ec8a51a2167c157e4cda76f554505240f2fb691325bdb3c73 --owner DevSecNinja`
    passes: SLSA provenance v1, signed by
    `DevSecNinja/jwt-gate/.github/workflows/build.yml@refs/tags/v0.1.0`.
- **Trivy** 0.77.0 (`linux/amd64`): 0 vulnerabilities of any severity in the
    Alpine 3.23 base packages of the Docker Hardened static image and in the
    `jwt-gate` Go binary.
- **Ledger:** DevSecNinja/image-release-ledger tracks
    `ghcr.io/devsecninja/jwt-gate` with the semver tag pattern
    `^\d{1,3}\.\d+\.\d+$`, so later releases soak from their first-seen time.

## Upstream Dependency Maintenance

Reviewed **2026-12-23** under
[Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance)
for `ghcr.io/devsecninja/jwt-gate:0.1.0@sha256:1a159bfd6ff4026ec8a51a2167c157e4cda76f554505240f2fb691325bdb3c73`.
jwt-gate is first-party: DevSecNinja/jwt-gate, created 2026-12-21.

| Image                                | Flag    | Confidence | HIGH/CRITICAL in the exact artifact | Decision                                                                       |
| ------------------------------------ | ------- | ---------- | ----------------------------------- | ------------------------------------------------------------------------------ |
| `ghcr.io/devsecninja/jwt-gate:0.1.0` | partial | low        | None (0 findings of any severity)   | Approved artifact under the owner's one-time soak waiver (see [Image](#image)) |

Evidence, checked 2026-12-23:

- **Update process, configured but not yet proven.** The repository's
    [`renovate.json5`](https://github.com/DevSecNinja/jwt-gate/blob/main/renovate.json5)
    extends the shared DevSecNinja presets, takes the digest-pinned build
    inputs (`golang:1.27-alpine` builder, `dhi.io/static` runtime) in one
    weekly PR without a soak, and follows Go patch releases. Dependabot
    security updates and vulnerability alerts are enabled. No Renovate PR
    or Dependency Dashboard exists yet, so no update has been delivered
    through this process: that is why the flag is **partial** and the
    confidence **low**.
- **Release and rebuild gate.** Every release is built by
    `build.yml`, gated on Trivy (any fixable HIGH or CRITICAL finding fails
    the build), attested with SLSA provenance and an SBOM, and published as
    an immutable semver tag (`0.1.0` published 2026-12-22).
- **Security policy.** Neither the repository nor the DevSecNinja
    organization publishes a `SECURITY.md`. As a first-party project, the
    owner is the security contact.
- **Package inventory of the exact artifact** (Trivy 0.77.0,
    `--list-all-pkgs`, `linux/amd64`): Alpine 3.23 `alpine-baselayout-data`
    3.7.2-r0, `ca-certificates-bundle` 20261020-r0 and `tzdata` 2026f-r0 from
    the Docker Hardened `dhi.io/static:20261020-alpine3.23` base, and the Go
    binary with `stdlib` 1.27.5, `github.com/golang-jwt/jwt/v5` v5.4.0,
    `github.com/MicahParks/keyfunc/v3` v3.9.2,
    `github.com/MicahParks/jwkset` v0.13.0 and `golang.org/x/time` v0.16.0.
    No package has a known vulnerability.

Re-review when the first Renovate update has been released and pinned. Until
then the flag stays **partial**.

## Rollout After Merge

jwt-gate is a brand-new Custom App, but it is not in the
`truenas-apps.json` registry: it runs as the image's `65532:65532` and has no
data, so it needs no host account or dataset (apps without one are deferred
to [issue #772](https://github.com/DevSecNinja/truenas-apps/issues/772)).
Skip `truenas-prep-app.sh`. Deploy it before the
[Victoria MCP servers](victoria.md#mcp-servers-rollout).

On `svlnas`, the aliases must already be sourced from
`/mnt/vm-pool/apps/scripts/aliases.sh`.

1. Pull the merged changes and decrypt secrets for this app only:

    ```sh
    dccd-app jwt-gate
    ```

    dccd reports that the TrueNAS app config directory for `jwt-gate` is
    missing and skips the app. This is expected. Do not run `dccd-all` first:
    Traefik already references `jwt-gate-frontend`, which the Custom App
    creates.
2. In the TrueNAS UI, create a **Custom App named `jwt-gate`** with this YAML:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/jwt-gate/compose.yaml
    services: {}
    ```

3. Run the full deployment, so Traefik joins `jwt-gate-frontend`:

    ```sh
    dccd-all
    ```

4. First-run checks, from the LAN or VPN:
    - Gatus shows the `jwt-gate` monitor healthy (`/readyz` is 200 once the
        Pocket ID signing keys are loaded).
    - The `jwt-gate` log (Dozzle) shows the keys loaded and no config
        errors.
    - `https://victoria-metrics.${DOMAINNAME}/.well-known/oauth-protected-resource/mcp`
        returns JSON with `resource` set to that host's `/mcp` URL and
        `authorization_servers` set to `https://id.${DOMAINNAME}`.
