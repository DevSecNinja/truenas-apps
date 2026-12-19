# Signal

A shared [Signal](https://signal.org/) notification bridge for the homelab. It
runs [signal-cli-rest-api](https://github.com/bbernhard/signal-cli-rest-api) in
`json-rpc` mode with one dedicated alerts identity, so homelab services can send
a Signal message to the owner. Consumers never reach the stack directly: they
send through the [Internal API gateway](../ARCHITECTURE.md#internal-api-gateway),
and every consumer router allows `POST /v2/send` and nothing else.

<!-- dprint-ignore -->
!!! warning "Not mergeable until the owner approves the image exception"
    The pinned image contains fixable HIGH-severity findings. The exception in
    [Image Exception Record](#image-exception-record) is **Proposed (awaiting
    owner approval)**, and no approval is recorded. Do not merge this stack,
    run the [first-deploy rollout](#first-deploy-rollout), or create the Custom
    App before the owner approves it. The runtime behaviour in
    [Unverified](#unverified) has not been proven yet.

## Why

- One bridge for all notification senders, instead of one embedded Signal
    sidecar per app.
- The Signal identity keys live in one place, with one backup and restore
    procedure ([Persistent State](#persistent-state-and-backup)).
- Consumers get send-only access through a fixed gateway route. Receiving,
    registration, linking and account endpoints are reachable by nobody through
    the gateway.
- Supersedes the OpenClaw-embedded Signal sidecar proposal
    ([#1163](https://github.com/DevSecNinja/truenas-apps/pull/1163)). OpenClaw's
    own chat identity is **not** part of this stack; see
    [Messaging Channels](../ARCHITECTURE.md#messaging-channels).

## Compose Files

- `services/signal/compose.yaml`: `signal-init`, `signal` and `signal-egress`.
- `services/signal/config/signal-squid.conf`: allowlist for the egress proxy, mounted read-only.
- `services/traefik/compose.yaml`: Traefik joins `signal-frontend`.
- `services/traefik/config/rules/middlewares-chains.yml`: `chain-internal-api-signal`.
- `services/traefik/config/rules/middlewares.yml`: `middlewares-signal-body-limit`.

There is **no `secret.sops.env`**: the image needs no secrets. The Signal
account is registered or linked by the owner (see
[Registration and Linking](#registration-and-linking)) and lives in `./data`.

## Access

There is no web UI, DNS record, Homepage entry, published port or Host router.
The only way to reach the REST API is through the Internal API gateway at
`signal.internal-api:8446`, from a consumer network that has its own router.
This change adds **no consumers**: each one arrives in its own later pull
request ([Adding a Consumer](#adding-a-consumer)).

## Architecture

```mermaid
flowchart LR
    C["consumer: api-consumer network"] -->|"POST /v2/send"| GW["Traefik :8446 internal-api"]
    GW -->|"signal-frontend"| S["signal: signal-cli REST API"]
    S -->|"signal-egress-control"| P["signal-egress: Squid"]
    P -->|"signal-egress: CONNECT :443"| SIG[".signal.org"]
```

```mermaid
flowchart TD
    INIT["signal-init: chown ./data"] -->|completed successfully| S["signal"]
    P["signal-egress"] -->|healthy| S
```

### Containers

| Container       | Image                                           | Runs as         | Networks                                   |
| --------------- | ----------------------------------------------- | --------------- | ------------------------------------------ |
| `signal-init`   | `docker.io/library/busybox:1.38.0`              | root (one-shot) | `network_mode: none`                       |
| `signal`        | `docker.io/bbernhard/signal-cli-rest-api:0.102` | `3141:3141`     | `signal-frontend`, `signal-egress-control` |
| `signal-egress` | `docker.io/ubuntu/squid:7.2-26.04_edge`         | `65534:65534`   | `signal-egress-control`, `signal-egress`   |

All three images are digest-pinned in `compose.yaml`.

- **`signal-init`:** chowns `./data` to `3141:3141` and sets mode `0700`; never
    touches `./config`. Read-only root, `cap_drop: ALL`, retains only `CHOWN`,
    `DAC_OVERRIDE` and `FOWNER`; 64 MB, 50 PIDs.
- **`signal`:** `MODE=json-rpc`, listening on port `8080` inside the container
    only, as `svc-app-signal`. Read-only root, `cap_drop: ALL`,
    `no-new-privileges`, `/tmp` and `/run` tmpfs, `${SIGNAL_MEM_LIMIT:-1024m}`, 100 PIDs.
- **`signal-egress`:** allowlisting `CONNECT` proxy, stateless. Read-only root,
    `cap_drop: ALL`, `no-new-privileges`, `/tmp` tmpfs, 256 MB, 100 PIDs.

`signal` waits for `signal-init` to complete and for `signal-egress` to be
healthy. Its healthcheck calls `/v1/accounts` on loopback, which goes through
the signal-cli daemon; `/v1/health` only answers from the REST wrapper.
`signal-egress` is the same Canonical Squid image and digest that the
[browser and Immich proxies](../INFRASTRUCTURE.md#stateless-browser-proxies)
use. The `/tmp` tmpfs allows `exec` because the JVM loads libsignal's native
library from it. The `/run` tmpfs is required because the image's s6-overlay
init writes to `/run` before starting any service and exits when it cannot, so a
read-only root fails without it.

The signal-cli daemon starts with `JSON_RPC_IGNORE_ATTACHMENTS`,
`JSON_RPC_IGNORE_STORIES`, `JSON_RPC_IGNORE_AVATARS` and
`JSON_RPC_IGNORE_STICKERS` set to `true`, so untrusted inbound content is not
fetched.

### Networks

| Network                 | Type             | Members                   |
| ----------------------- | ---------------- | ------------------------- |
| `signal-frontend`       | `internal: true` | Traefik, `signal`         |
| `signal-egress-control` | `internal: true` | `signal`, `signal-egress` |
| `signal-egress`         | routed bridge    | `signal-egress` only      |

- **`signal-frontend`:** the provider side of the gateway. Consumers do not
    join it, and no other service may.
- **`signal-egress-control`:** `signal` reaches the proxy here
    (`signal-egress:3128`); no route to the internet.
- **`signal-egress`:** the outbound side of the proxy.

All three set `enable_ipv6: false`. Traefik's labels on `signal` set
`traefik.enable=false` and only prepare the service `signal-svc` on port `8080`
and `traefik.docker.network=signal-frontend`. The first consumer PR sets
`traefik.enable=true` together with its explicit router: an enabled service
without an HTTP router would get an implicit router on every entrypoint,
including the unauthenticated monitoring one
(`tests/monitoring/routers.bats` rejects that).

## Gateway Contract

- **Network:** one `internal: true` `api-<consumer>` bridge per consumer, with
    its own `/29` from the reserved `172.30.100.64/26` block ([Subnets](#subnets)).
- **Entrypoint:** `internal-api` on `:8446`, not published;
    `internal-api-ipallowlist@file` admits the union of the consumer subnets.
- **Router:** ``Host(`signal.internal-api`)``, ``ClientIP(`<consumer /29>`)``,
    ``Method(`POST`)`` and ``Path(`/v2/send`)``, on the `internal-api`
    entrypoint only, named `signal-api-<consumer>`.
- **Chain:** `chain-internal-api-signal@file` runs encoded-characters,
    strip-identity-headers, `rate-limit-strict` (average 10, burst 20),
    `signal-body-limit` (64 KiB) and secure-headers.
- **App authentication: none.** signal-cli-rest-api has no authentication of its
    own. The `ClientIP`, `Method` and `Path` pins are the access control.

Only notification senders get `POST /v2/send`. No consumer gets any other
method or path. A request that is larger than 64 KiB is rejected by Traefik
with `413` before it reaches signal-cli. A looping sender hits the strict rate
limit instead of flooding the owner's phone.

A header secret on top of the pins is a **provisional "no"**; the owner decides
([Provisional Decisions](#provisional-decisions)).

### Subnets

Eight `/29` blocks are reserved in `172.30.100.64/26`. The earlier
`172.30.100.32/27` consumer block is full (see the
[subnet table](../ARCHITECTURE.md#internal-api-subnet-ranges)).

| Block               | Traefik address (base + 6) | Status                  |
| ------------------- | -------------------------- | ----------------------- |
| `172.30.100.64/29`  | `172.30.100.70`            | Reserved, not allocated |
| `172.30.100.72/29`  | `172.30.100.78`            | Reserved, not allocated |
| `172.30.100.80/29`  | `172.30.100.86`            | Reserved, not allocated |
| `172.30.100.88/29`  | `172.30.100.94`            | Reserved, not allocated |
| `172.30.100.96/29`  | `172.30.100.102`           | Reserved, not allocated |
| `172.30.100.104/29` | `172.30.100.110`           | Reserved, not allocated |
| `172.30.100.112/29` | `172.30.100.118`           | Reserved, not allocated |
| `172.30.100.120/29` | `172.30.100.126`           | Reserved, not allocated |

### Adding a Consumer

Each consumer gets its own pull request. Follow
[Adding an internal API consumer](../ARCHITECTURE.md#adding-an-internal-api-consumer)
with these Signal-specific values:

1. Allocate the next free `/29` from the table above and record it in the
    [subnet table](../ARCHITECTURE.md#internal-api-subnet-ranges) and
    [Internal API current pairs](../ARCHITECTURE.md#internal-api-current-pairs).
2. In `services/_bootstrap/compose.yaml`, add `api-<consumer>` as an
    `internal: true` bridge with `enable_ipv6: false`, `ipam.config` `subnet`
    and `ip_range` (the first `/30`), and attach it to `arr-egress-init`.
3. In `services/traefik/compose.yaml`, join Traefik to `api-<consumer>` with the
    static address base + 6 and the alias `signal.internal-api`, and declare the
    network `external: true`.
4. Add the `/29` to `internal-api-ipallowlist` in
    `services/traefik/config/rules/middlewares.yml`.
5. Attach the consumer to `api-<consumer>` and declare the network external in
    its compose file.
6. In `services/signal/compose.yaml`, set `traefik.enable=true` on `signal` (the
    first consumer only) and add the router labels, with router name
    `signal-api-<consumer>`:

    ```yaml
    - >-
      traefik.http.routers.signal-api-<consumer>.rule=Host(`signal.internal-api`) &&
      ClientIP(`<consumer /29>`) &&
      Method(`POST`) &&
      Path(`/v2/send`)
    - "traefik.http.routers.signal-api-<consumer>.entrypoints=internal-api"
    - "traefik.http.routers.signal-api-<consumer>.middlewares=chain-internal-api-signal@file"
    - "traefik.http.routers.signal-api-<consumer>.service=signal-svc"
    - "traefik.http.routers.signal-api-<consumer>.observability.accesslogs=true"
    - "traefik.http.routers.signal-api-<consumer>.observability.metrics=true"
    ```

7. Add BATS assertions for the pair, and prove the allowed request and the
    denied ones (other method, other path, other consumer) with a disposable
    Traefik test.
8. Roll out with `dccd-app _bootstrap` before Traefik redeploys, then
    `dccd-all`.

The consumer sends `POST http://signal.internal-api:8446/v2/send`. The request
body fields are described in the upstream API documentation. The sender number
and the recipients are supplied by the owner out of band; do not commit them.

## Account Model

The stack holds **one dedicated alerts identity** in `./data`, shared by all
notification consumers. It is separate from any chat identity: OpenClaw, or
any other chat agent, gets its own identity and its own stack
([Messaging Channels](../ARCHITECTURE.md#messaging-channels)). This model is
provisional; the owner confirms it ([Provisional Decisions](#provisional-decisions)).

The data directory is owned by `svc-app-signal` (UID and GID `3141`) with mode
`0700`. See [Signal dataset](../INFRASTRUCTURE.md#signal-dataset).

## Registration and Linking

The owner registers or links the alerts identity once, by hand. Nothing in the
repository does it, and no gateway route reaches the registration, linking or
account endpoints.

1. Deploy the stack ([First-Deploy Rollout](#first-deploy-rollout)).
2. Run the signal-cli registration or linking flow inside the `signal`
    container with `docker exec`, following the upstream documentation
    ([signal-cli](https://github.com/AsamK/signal-cli),
    [signal-cli-rest-api](https://github.com/bbernhard/signal-cli-rest-api)).
    The owner supplies the phone number out of band; it is never committed.
3. Confirm the account is listed by `/v1/accounts` (the endpoint the
    healthcheck uses) and send one test message from the host.

<!-- dprint-ignore -->
!!! warning "Registration commands are unverified"
    The exact `signal-cli` invocation under the read-only root and
    `MODE=json-rpc` has not been tested, so this README does not give one.
    Verify it against the pinned image before relying on it
    ([Unverified](#unverified)).

## Persistent State and Backup

- **`./data`:** **critical mutable file state** with secret key material and an
    embedded SQLite database. Owned by `3141:3141`, mode `0700`. Coverage is
    vm-pool 3-layer and crash-consistent; there is no synthetic restore
    evidence yet.
- **`./config`:** git-tracked `signal-squid.conf`, mounted read-only; never
    chowned.

There is no `db-backup` sidecar. The reviewed exception to the sidecar
convention is **proposed**, pending owner approval: see
[Signal State Exception](../BACKUP.md#signal-state-exception). `./data` holds
identity keys, so treat every snapshot, replica and off-site copy of it as
secret.

### Restore

Restore from the vm-pool snapshot, replica or off-site layer that matches the
required recovery point (see [Selective File Restore](../BACKUP.md#selective-file-restore)
and [Restore from Replica](../BACKUP.md#restore-from-replica)):

1. Stop the container: `docker stop signal`.
2. Restore `services/signal/data` from the chosen layer, as a whole tree.
3. Redeploy with `dccd-app signal`. `signal-init` resets ownership of `./data`
    to `3141:3141` and mode `0700`.
4. Check `/v1/accounts` lists the account and send a test message.

An old snapshot may hold stale session state. If the account no longer works
after a restore, the owner re-registers or re-links it. This has not been
exercised.

## Egress Proxy

`signal-cli` reaches the Signal servers only through `signal-egress`
(`JAVA_OPTS` sets the HTTP and HTTPS proxy to `signal-egress:3128`). The
allowlist is `services/signal/config/signal-squid.conf`:

- **Allowed:** `CONNECT` to `.signal.org` on port `443`, and nothing else.
- **Denied:** everything else, including plain HTTP and other ports. Private,
    loopback, link-local, reserved and special-use IPv4 and IPv6 destinations
    are denied before the allow rule.
- **State:** no cache and no access log; diagnostics go to stderr.

The comment in the config names the hosts signal-cli uses under
`.signal.org` (chat, storage, cdn, cdn2, cdn3, cdsi and svr2). Whether that list
is complete has not been verified ([Unverified](#unverified)). This is the
[per-service Squid allowlist variant](../ARCHITECTURE.md#per-service-squid-allowlist-variant-messaging-bridges).

The proxy readiness probe sends a loopback-destination request and requires a
`403`. It tests one denial path, not the allowlist or Signal connectivity.

## Security Notes

- **Inbound content is untrusted.** The daemon ignores attachments, stories,
    avatars and stickers, and notification consumers do not use receiving at
    all.
- **No authentication on the API.** The gateway pins are the whole control.
    Only Traefik and the egress proxy share a network with `signal`, so a
    compromised consumer reaches only its own router.
- **No egress except `.signal.org:443`.** `signal` has no route to the
    internet; only the proxy has one.
- **Hardening:** non-root `3141:3141`, read-only root, `cap_drop: ALL`,
    `no-new-privileges`, no published ports, no Docker socket, no secrets.
- **Observability:** Traefik access-logs only `400` to `599` responses, so a
    denied or failed call is logged and a successful send is counted in the
    router metrics ([observability](../ARCHITECTURE.md#internal-api-observability)).

## Image Adoption Review

Per [Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance).

- **`docker.io/bbernhard/signal-cli-rest-api:0.102`** (digest-pinned): flag
    **partial**, confidence **medium**. Version `0.102` is the latest upstream
    release; a newer signal-cli exists unreleased on the default branch only.
    Renovate is present upstream. Sources:
    [signal-cli-rest-api](https://github.com/bbernhard/signal-cli-rest-api) and
    [signal-cli](https://github.com/AsamK/signal-cli). Decision: blocked until
    the owner approves the exception below.
- **`docker.io/ubuntu/squid:7.2-26.04_edge`** and
    **`docker.io/library/busybox:1.38.0`**: the same pinned digests as the other
    proxies and init containers. Reused, and not covered by this exception.

**Verdict: partial. Confidence: medium. Review date: 2026-12-18.** The project
releases and is tracked by Renovate, but a recent scan of the pinned digest
still reports fixable HIGH-severity findings in bundled third-party components
(and no CRITICAL findings). The evidence is the upstream release cadence and
the presence of Renovate; this review does not link individual releases or
pull requests.

Remediation belongs upstream: a rebuilt or newer release of the image is
required. Nothing is patched downstream, and no fork or local dependency lock
is introduced ([adoption gate](../ARCHITECTURE.md#adoption-gate-and-remediation-ownership)).
Unreleased newer signal-cli code on the upstream default branch is not an
artifact this stack can adopt.

### Image Exception Record

<!-- dprint-ignore -->
!!! warning "Proposed, not approved"
    No approval is recorded below. The stack is not mergeable until the owner
    approves this exception, and the owner must not be assumed to have done so.

```text
Status:            PROPOSED (awaiting owner approval)
Image:             docker.io/bbernhard/signal-cli-rest-api:0.102@sha256:6b35b3527459aec9c459398de33f4f229239b3f17b0989d4bceb5191ad71fca9
                   (platform to be confirmed by the owner at approval)
Covers:            the fixable HIGH-severity findings in bundled third-party components reported at
                   a recent scan of this digest; no CRITICAL findings. Individual findings and
                   counts are not recorded here and must be attached at approval
Scope:             the shared Signal notification bridge in services/signal only; no
                   .trivyignore.yaml entry (Trivy cannot scope an ignore to one stack)
Compensating:      internal-only networks and no published ports; egress allowlisted to
                   .signal.org:443 through signal-egress; non-root 3141, read-only root,
                   cap_drop ALL, no-new-privileges; the gateway pins send-only POST /v2/send
                   per consumer; no attachments, stories, avatars or stickers fetched; inbound
                   receive not used by notification consumers
Remediation:       upstream only: a rebuilt or newer release, verified in the exact replacement
                   artifact. Nothing is patched downstream
Expiry:            2027-01-05 (proposed; same date as the previous record, owner to confirm),
                   or the next upstream release, whichever is first
Approved by:
Approval date:
Review date:
```

The exception expires on the date above. A new image digest changes the
findings and needs a fresh scan and a new record. Without an approved
exception the integration stays a **blocked candidate**.

### Owner Decisions Needed

- Approve, amend or reject the image exception, including its expiry (proposed
    `2027-01-05`) and the platform and findings to attach.
- Confirm the dedicated alerts identity and how it is created: a new number or a
    linked device ([Account Model](#account-model)).
- Confirm or reverse the header secret decision, and the other
    [provisional decisions](#provisional-decisions).
- Name the first notification consumers, which then get their own pull requests.
- Approve the [first-deploy rollout](#first-deploy-rollout) once the exception
    is approved.

## Provisional Decisions

All of these are provisional, owner to confirm.

| Decision               | Provisional choice                        |
| ---------------------- | ----------------------------------------- |
| Identity               | One dedicated alerts identity             |
| Gateway access         | `POST /v2/send` only, pinned per consumer |
| Header secret          | No; the pins are the control              |
| Request size           | 64 KiB body limit                         |
| Rate limit             | Strict (average 10, burst 20)             |
| Receiving              | Unused by notification consumers          |
| Consumer subnets       | One `/29` each from `172.30.100.64/26`    |
| Backup                 | No sidecar; vm-pool 3-layer only          |
| Image exception expiry | `2027-01-05`                              |

Receiving ignores attachments, stories, avatars and stickers. The backup
choice is the [proposed exception](../BACKUP.md#signal-state-exception).

## First-Deploy Rollout

<!-- dprint-ignore -->
!!! danger "Gated on the exception approval"
    Do not run any step below before the owner approves the
    [image exception](#image-exception-record). After merge, a scheduled Traefik
    redeploy can reference the external `signal-frontend` network before it
    exists; coordinate scheduled redeploys so Traefik does not start until the
    Custom App has created the network.

Use the [brand-new Custom App rollout](../INFRASTRUCTURE.md#brand-new-custom-app-rollout)
with the aliases from `/mnt/vm-pool/apps/scripts/aliases.sh` sourced. No secrets
need to be set.

1. Pull and decrypt, limited to the new app. dccd reports that the TrueNAS app
    config directory is missing and skips deployment; this is expected:

    ```sh
    dccd-app signal
    ```

2. Provision the `svc-app-signal` account and the `vm-pool/apps/services/signal`
    dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh signal
    ```

3. In the TrueNAS UI, create a Custom App named **`signal`** with:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/signal/compose.yaml
    services: {}
    ```

4. Deploy all apps:

    ```sh
    dccd-all
    ```

5. Register or link the alerts identity ([Registration and Linking](#registration-and-linking)),
    then verify `signal` and `signal-egress` are healthy and `/v1/accounts`
    lists the account.

## Unverified

### Proven by the disposable Podman end-to-end

A disposable, prefixed copy of the stack on Podman 5 (not Docker, not TrueNAS)
showed:

- The stack starts and `signal` becomes healthy as `3141:3141` with a read-only
    root, writable `/tmp`, `/run` and `./data` only, and `exec` working on `/tmp`.
- `/v1/accounts` answers `200` with `[]` while no account is registered, so the
    health check passes before registration.
- `signal-cli` `0.14.10` is present for registration. No registration was run.
- The proxy tunnels `CONNECT` to `chat`, `storage`, `cdn`, `cdn2`, `cdsi`, `svr2`
    and `updates` on `.signal.org:443`, and denies other domains, look-alike
    suffixes, IP literals, other ports, plain HTTP, loopback and link-local.
- The `signal` container cannot reach the internet directly.
- Data under `./data` survives a container restart.

Podman-only deviation: Podman rejects the `uid=` and `gid=` tmpfs options that
Docker accepts, so the test copy replaced them with `mode=1777`. That
difference is not covered by the e2e.

### Still unverified

These are **unverified**. Do not rely on them in production before the owner has
checked them on the host.

- **Daemon proxy use and WebSocket:** that signal-cli honours the `JAVA_OPTS`
    proxy properties and that its authenticated chat WebSocket works through
    `signal-egress` after registration. The e2e only probed `CONNECT` with
    `curl` and did not register an account.
- **tmpfs `uid`/`gid` on Docker:** that `/tmp` and `/run` mount as `3141` on
    TrueNAS Docker.
- **Registration through `docker exec`:** the exact command, and that it works
    under the read-only root in `json-rpc` mode.
- **Allowlist host coverage for sending:** that `.signal.org` on port `443`
    covers every host signal-cli needs for a real send.

## Upgrade Notes

- **Image:** Renovate updates the digest of `signal-cli-rest-api`. Every new
    digest needs a fresh scan and, while the findings remain, a new exception
    record. Remediation stays upstream.
- **Squid:** the proxy shares its digest with the browser and Immich proxies.
    `config.sha256` recreates it when `signal-squid.conf` changes.
- **Gateway routes:** a new consumer needs the changes in
    [Adding a Consumer](#adding-a-consumer); never widen an existing router.
