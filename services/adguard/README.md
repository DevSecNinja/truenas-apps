# AdGuard Home

AdGuard Home is a network-wide DNS filtering and ad-blocking server. This stack pairs it with an [Unbound](https://github.com/madnuttah/unbound-docker) recursive resolver for privacy-focused full recursive DNS resolution.

## Why

Running AdGuard Home locally gives LAN clients network-wide DNS filtering without
installing a blocker on each device. Unbound normally resolves public queries
through the DNS hierarchy rather than sending them all to one upstream provider,
and serves internal records from tracked local-data templates. AdGuard also has
public fallback upstreams, so recursive resolution is the normal path, not a
guarantee that queries never reach a third-party resolver. GitOps makes the
configuration reproducible and auditable.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/adguard/compose.yaml) — primary stack definition
- [compose.svlazext.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/adguard/compose.svlazext.yaml) — retained Azure DNS VM override; cloud instance currently unavailable

## Access

| URL | Description |
| - | - |
| `https://adguard.${DOMAINNAME}` | Web UI (Traefik forward-auth) |
| `https://adguard-ext.${DOMAINNAME}` | Retained cloud Web UI definition; currently unavailable |

## Architecture

- **Images**: [adguard/adguardhome](https://github.com/AdguardTeam/AdGuardHome), [madnuttah/unbound](https://github.com/madnuttah/unbound-docker) (resolver), [redis](https://hub.docker.com/_/redis) (DNS cache backend), [busybox](https://hub.docker.com/_/busybox) (template and permission init containers)
- **User/Group**: `3101:3101` (`svc-app-adguard`) — both AdGuard Home and Unbound run under this identity
- **Networks**: `adguard-frontend` (bridge, `172.30.53.0/24`) — Unbound at `.2`, AdGuard at `.3`; `adguard-backend` (internal bridge, no host exposure) — Unbound and Redis only
- **Ports**: `53/tcp` and `53/udp` published on the host for DNS resolution
- **Reverse proxy**: Traefik with `chain-auth@file` middleware; monitoring router on the internal `monitoring` entrypoint for Gatus health checks

### DNS Resolution Flow

```mermaid
flowchart LR
    Client["LAN client"] -->|":53"| AdGuard["AdGuard Home\n(filtering + blocking)"]
    AdGuard -->|":5335"| Unbound["Unbound\n(recursive resolver)"]
    Unbound -->|"recursive"| Root["Root DNS servers"]
    Unbound -.->|"local-data"| Split["Split-horizon\n(internal records)"]
    Unbound -.->|"cachedb"| Redis["Redis\n(persistent cache)"]
```

AdGuard handles DNS filtering and ad blocking. Queries that pass the filter
normally go to co-located Unbound for local-data answers or recursive resolution.
The tracked `fallback_dns` public DoH upstreams cannot supply Unbound's private
records and do not provide a second LAN DNS server.

This is the **LAN client path**, not the TrueNAS host's bootstrap path. TrueNAS
uses the gateway's public upstream plus a small manual infrastructure record set.
See the canonical [DNS architecture and background](https://github.com/DevSecNinja/truenas-apps/blob/main/docs/ARCHITECTURE.md#networking-dns-resolution)
and [operator configuration](https://github.com/DevSecNinja/truenas-apps/blob/main/docs/INFRASTRUCTURE.md#dns-configuration-and-record-maintenance).

### Config Management

The AdGuard Home configuration file (`config/conf/AdGuardHome.yaml`) is git-tracked and treated as the source of truth. On every deploy, `adguard-init` copies it into `data/conf/`, overwriting any changes made through the web UI. The UI should be considered read-only — any manual UI changes are lost on the next deployment.

### Config Template Substitution (Unbound)

The `adguard-unbound` service wraps the image startup with `/sbin/tini -- /bin/sh -ec`. The wrapper uses `sed -i` on the ephemeral `/usr/local/unbound/unbound.conf` inside the container to re-enable the `conf.d` and `zones.d` `include-toplevel` directives, then validates that both exact directives are present. Because the shell uses `-e`, a failed rewrite or validation stops startup. Finally, `exec /entrypoint` hands control to the image's original entrypoint, preserving its initialization, permission setup, and privilege drop.

Patching the image's ephemeral config instead of bind-mounting a generated or vendored base file avoids the first-deploy bind-mount race and preserves all other upstream defaults. When Renovate updates the image tag or digest, the next container starts from that image's `unbound.conf` and applies only the two required include changes, so new upstream defaults are not masked by an older persistent copy.

The included Unbound config files contain `${VAR}` placeholders for secrets and environment-specific values (domain names, IP addresses). Before the resolver starts, `adguard-unbound-init` runs `config/unbound/envsubst.sh` to substitute these placeholders with values from `secret.sops.env` and writes the processed output to `data/unbound/`. Unbound then mounts the processed files read-only.

Template files and their purpose:

| Template | Content |
| - | - |
| `config/unbound/conf.d/a-records.conf` | Local DNS A records for internal hosts (split-horizon) |
| `config/unbound/conf.d/server-overrides.conf` | Logging, access control, cache sizing, prefetch, serve-expired, private-domain, split-horizon zone |
| `config/unbound/zones.d/forward-zones.conf` | Forward zones — empty by default (full recursive resolution from root); reserved for special-case zone overrides |
| `config/unbound/conf.d/remote-control.conf` | Unbound remote-control settings (mounted directly, no substitution) |
| `config/unbound/conf.d/cachedb.conf` | `cachedb:` clause pointing to Redis; the password is substituted at deploy time |

The `envsubst.sh` script verifies that no unresolved `${VAR}` placeholders remain after substitution — missing variables in `secret.sops.env` cause the init container to fail loudly rather than starting Unbound with a broken config.

### Services

| Container | Role |
| - | - |
| `adguard-unbound-init` | One-shot init: substitutes `${VAR}` placeholders in Unbound config templates and chowns output to the service identity |
| `adguard-redis` | Ephemeral Redis cache backend for Unbound's `cachedb` module, capped at 96 MB with LRU eviction; cache survives Unbound restarts but is lost on Redis restart |
| `adguard-unbound` | Recursive DNS resolver; patches and validates the image's ephemeral include directives before executing the upstream entrypoint |
| `adguard-unbound-flush` | One-shot sidecar: flushes Unbound's cache for `${DOMAINNAME}` via `unbound-control` — clears stale internal entries without wiping the Redis external DNS cache |
| `adguard-init` | One-shot init: copies `AdGuardHome.yaml` from repo config into `data/conf/` and chowns `data/work` and `data/conf` to the service identity |
| `adguard` | AdGuard Home DNS filter — listens on port 53, forwards to Unbound on the frontend network |

### Startup Order

```text
adguard-unbound-init (completed) ─┐
adguard-redis (healthy) ──────────┴─→ adguard-unbound (healthy) → adguard-unbound-flush (completed) ──┐
adguard-init (completed) ─────────────────────────────────────────────────────────────────────────────┴─→ adguard
```

### Init Containers

**`adguard-unbound-init`** uses the BusyBox image to run the envsubst script and chown the output directory:

- Capabilities: `CHOWN` (transfer ownership) + `DAC_OVERRIDE` (overwrite existing output files)
- Output: `./data/unbound`
- Ownership: the values declared by `UNBOUND_UID` and `UNBOUND_GID` for the resolver

**`adguard-init`** uses the BusyBox image to seed the AdGuard config from the git-tracked source and set ownership on runtime directories:

- Capabilities: `CHOWN` (transfer ownership) + `DAC_OVERRIDE` (traverse previously chowned directories)
- Output: `./data/work`, `./data/conf`
- Ownership: the AdGuard service account's PUID and PGID

### Unbound Exceptions

The `adguard-unbound` container deviates from the standard hardening baseline:

- **`user:` is omitted**: the entrypoint starts as root, chowns directories to `UNBOUND_UID:UNBOUND_GID`, then drops privileges to the internal `_unbound` user
- **`read_only` is omitted**: the image writes a pidfile and auth-zone data under `/usr/local/unbound/` during startup
- **`cap_add`**: `CHOWN` (entrypoint chown), `DAC_OVERRIDE` only because `sed -i` must rewrite `unbound.conf` within the image filesystem, `SETUID` / `SETGID` (privilege drop to `_unbound`), and `KILL` (Tini signal forwarding after the privilege drop)
- **`module-config`**: overridden to `"validator cachedb iterator"` in `server-overrides.conf` (default is `"validator iterator"`) to enable the Redis-backed `cachedb` module

### Resolver Tuning

`server-overrides.conf` tunes Unbound for its role as AdGuard's only upstream. [`tests/dccd/unit/adguard_resolver_tuning.bats`](https://github.com/DevSecNinja/truenas-apps/blob/main/tests/dccd/unit/adguard_resolver_tuning.bats) checks these settings against `compose.yaml`.

- **Access control**: only AdGuard's static `adguard-frontend` address (`.3`) and `127.0.0.0/8` (the healthcheck) may query Unbound; all other IPv4 sources are refused. Traefik also joins `adguard-frontend` and could otherwise bypass filtering by querying Unbound directly. The image's `access-control: 0.0.0.0/0 allow` stays in place because Unbound ignores a duplicate netblock, but the two `/1` refuse entries override it by longest-prefix match. `unbound-control` uses its own control socket and is unaffected.
- **Cache sizes**: `msg-cache-size: 32m`, `rrset-cache-size: 64m`, `key-cache-size: 16m`, `neg-cache-size: 4m`. Unbound uses roughly 2.5 times the configured sizes, about 300 MiB when full, which stays under the 512 MiB container limit (`UNBOUND_MEM_LIMIT`). AdGuard's own cache is disabled, so every query reaches Unbound.
- **Prefetch**: `prefetch` and `prefetch-key` refresh popular records and DNSSEC keys before they expire.
- **Serve-expired (RFC 8767)**: Unbound answers from expired cache only when a fresh lookup takes longer than 1.8 s, and at most one day past the TTL (`serve-expired-ttl: 86400`). The value must stay above 0; at 0 Unbound turns off `redis-expire-records` in `cachedb.conf` and Redis keys never expire.
- **Redis cap**: because serve-expired keeps Redis keys up to a day past their TTL, `adguard-redis` runs with `--maxmemory 96mb --maxmemory-policy allkeys-lru` under its 128 MiB container limit. An evicted record only costs a fresh lookup.
- **`plex.direct`**: declared as a `private-domain` so Plex secure-connection names (`<ip>.<hash>.plex.direct`) that resolve to LAN addresses are not stripped by the image's private-address rebinding protection.
- **Blocklist refresh**: AdGuard updates its filter lists every 12 hours (`filtering.filters_update_interval` in `AdGuardHome.yaml`).

To see cache hits, prefetches, and stale answers served:

```sh
docker exec adguard-unbound unbound-control -c /usr/local/unbound/conf.d/remote-control.conf stats_noreset | grep -E 'total.num.(queries|cachehits|prefetch|expired)'
```

`dns-diag` also reports these counters and compares the live tuning with `server-overrides.conf`; see [Troubleshooting](#troubleshooting).

### Healthcheck

Unbound's healthcheck verifies three things in sequence:

1. Reads `control-enable` with `unbound-checkconf` and requires the value `yes` — proves the startup wrapper enabled the `conf.d` include and made `remote-control.conf` effective
2. Resolves `healthcheck.${DOMAINNAME}` — proves Unbound is running, the config was loaded, and envsubst substituted `${DOMAINNAME}` correctly
3. Resolves `dns.google` — proves recursive resolution from root is working

AdGuard's healthcheck is a simple HTTP check against its web UI on port 80; it does not test DNS resolution. An `unhealthy` state alone does not cause Docker Engine to restart the container.

Neither check proves client failover or every server-side integration. Use the
[DNS failure validation](https://github.com/DevSecNinja/truenas-apps/blob/main/docs/INFRASTRUCTURE.md#dns-failure-validation) before
advertising another resolver.

## Memory and Recovery

- **Default limit:** `adguard.mem_limit` is `${MEM_LIMIT:-2048m}` (2 GiB). Filter rebuilds require headroom because old and new engines coexist in memory. An explicit, non-empty `MEM_LIMIT` supplied to Compose overrides the default.
- When changing the memory limit, recreate the AdGuard container on each affected host, verify the effective limit (including any external override), and observe peak memory through a filter refresh. A restart alone does not apply a changed Compose limit.

**Restart policy:** `on-failure` with `max_attempts: 3` allows at most three automatic retries. Standalone Compose ignores `window: 120s`; long uptime does not reset the retry count. See [Compose restart-policy semantics](../ARCHITECTURE.md#compose-file-standards).

## Troubleshooting

[`scripts/dns-diagnostics.sh`](https://github.com/DevSecNinja/truenas-apps/blob/main/scripts/dns-diagnostics.sh) prints a read-only health report for this stack. Run it when clients fail to resolve names, internal names return the wrong address, or after a deploy that touched `services/adguard`, and paste the whole output into the issue or chat. It changes nothing: every check is a DNS query, a `docker inspect`, `exec` or `logs` read, or an AdGuard API `GET`.

Run it on svlnas as the deployment user, not root. It calls `sudo docker` and may prompt for the sudo password:

```sh
source /mnt/vm-pool/apps/scripts/aliases.sh
dns-diag
dns-diag plex example.com
```

Without the aliases, run `bash /mnt/vm-pool/apps/scripts/dns-diagnostics.sh`. Each extra name is looked up through AdGuard (A and AAAA), Unbound and the public resolver, together with AdGuard's filtering verdict. A name without a dot gets `.<DOMAINNAME>` appended.

| Option | Purpose |
| - | - |
| `-d DIR` | Repository checkout (default: the checkout holding the script) |
| `-i IP` | Address AdGuard listens on (default: source address of the default route, then the first global interface outside container bridges) |
| `-p IP` | Public resolver for the outside view (default: `1.1.1.1`) |
| `-S` | Show the real domain instead of `<DOMAINNAME>` |
| `-h` | Show help |

| Section | Checks |
| - | - |
| Header | Host, time, checkout and Git revision, NAS IP and how it was detected, domain source, public resolver |
| 1. Containers and images | `adguard`, `adguard-unbound` and `adguard-redis` healthy; restarts and OOM kills; running image against `compose.yaml` (WARN `deploy pending?` when they differ); one-shot init and flush containers completed |
| 2. Resolution through AdGuard | `example.com` resolves; `doubleclick.net` blocked (hint only); a `plex.direct` name keeps its private answer; `dnssec-failed.org` is SERVFAIL; Unbound on `172.30.53.2:5335` refuses clients other than AdGuard; host reaches the public resolver |
| 3. Unbound | Version and uptime; live prefetch, serve-expired and cache sizes against `server-overrides.conf`; root servers over UDP and TCP; DNSSEC (`ad` flag for `example.com`, SERVFAIL for `dnssec-failed.org`); cache hits increase; hit rate and selected stats |
| 4. Redis cache | `maxmemory` and `maxmemory-policy` against the `compose.yaml` command; used and peak memory, keys, evictions, hits and misses |
| 5. Local domain | Every `a-records.conf` record through Unbound against its `IP_*` value in `.env`; one sample per `IP_*` through AdGuard; healthcheck canary; NXDOMAIN for an unknown name; HTTPS (type 65) is NOERROR, not SERVFAIL; public view of internal names, with a WARN for a private address in public DNS |
| 6. AdGuard API | Version, protection enabled, statistics, answers per upstream (WARN when a fallback answered), last 500 query-log entries: SERVFAIL count, queries slower than 1 s, top SERVFAIL names, recently blocked names. Needs `jq` on the host (TrueNAS ships `/usr/bin/jq`) |
| 7. Container logs | Lines matching error, fail or warn from the last hour |
| 8. Lookups | Only when names are given |

Every line starts with `PASS`, `FAIL`, `WARN` or `INFO`, and the report ends with `Result: X passed, Y failed, Z warnings`. A `FAIL` is a check that did not get the expected result; start with the first one, because a stopped or unhealthy container also fails later checks that depend on it. A `WARN` needs a look but is not necessarily broken, for example a pending deploy or a fallback upstream that answered. The exit code is `0` with no `FAIL`, `1` with at least one, and `2` on a usage error.

If the header shows `NAS IP: unknown`, section 2 reports a `FAIL`; rerun with `-i <NAS IP>`, the address AdGuard listens on.

Expected values come from tracked config (`compose.yaml`, `server-overrides.conf`, `a-records.conf`), so Renovate bumps and config changes need no script edits. Client-side queries run with `drill` in a throwaway `--network host` container from the running Unbound image. Only about 20 queries go through AdGuard, well under its rate limit; the bulk internal-record check queries Unbound directly.

Review the output before sharing it. The domain is printed as `<DOMAINNAME>` unless `-S` is given, and only `DOMAINNAME` and the `IP_*` values are read from `.env`. The Redis password goes from `docker inspect` into an unexported variable and reaches `redis-cli` on stdin, never on argv, in the environment or in the output (see [Sudo Audit Logging and Secret Hygiene](https://github.com/DevSecNinja/truenas-apps/blob/main/docs/INFRASTRUCTURE.md#sudo-audit-logging-and-secret-hygiene)). Other query names, container log lines and private addresses such as the NAS IP do appear, so redact anything you consider sensitive.

## Multi-Server Deployment

The NAS-local stack is the current LAN resolver. The Azure VM became unavailable
after its credits were exhausted; `compose.svlazext.yaml` and the server mapping
remain in the repository, but are **not a working backup**. The override retains
the cloud instance's distinct Traefik routing labels.

A **second local AdGuard is desired, not deployed**. It needs a separate failure
domain and its own resolving backend, consistent internal records and filtering
policy, and validation with either server unavailable. No automatic multi-server
DNS synchronisation has been implemented. See
[second local resolver configuration](https://github.com/DevSecNinja/truenas-apps/blob/main/docs/INFRASTRUCTURE.md#second-local-resolver-configuration)
for DHCP, host DNS, shared data, and host-specific settings.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME` — base domain for all internal DNS records and Traefik routing
- `DDNS_DOMAIN` — dynamic DNS domain (resolved recursively)
- `IP_*` — host IP addresses used in Unbound A records (e.g. `IP_SVLNAS`, `IP_SVLAZEXT`, `IP_HOME`)

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/adguard` in TrueNAS
2. Create a `svc-app-adguard` group (GID 3101) and user (UID 3101) on the TrueNAS host — see [Infrastructure](../INFRASTRUCTURE.md#app-service-accounts) for the full procedure
3. Add the required variables to `secret.sops.env` — at minimum `DOMAINNAME`, `DDNS_DOMAIN`, and the `IP_*` addresses referenced in the Unbound A-record template
4. Encrypt the secrets file: `sops -e -i services/adguard/secret.sops.env`
5. Deploy: the CD script decrypts secrets and brings the stack up. Verify the template init (`docker logs adguard-unbound-init`) and resolver startup wrapper (`docker logs adguard-unbound`), then confirm AdGuard is resolving queries on port 53
6. Advertise AdGuard through DHCP on each intended client VLAN, update manual
    client overrides, and renew leases. Keep TrueNAS host DNS independent of its
    own DNS containers; follow the
    [current resolver settings](https://github.com/DevSecNinja/truenas-apps/blob/main/docs/INFRASTRUCTURE.md#current-resolver-settings),
    rather than pointing the gateway's WAN DNS at this stack.

## Upgrade Notes

AdGuard Home and Unbound handle schema and data migrations automatically on startup, so upgrades need no manual steps. A config schema change can make rollback depend on the `adguard-init` re-seed; see [v1.0: Config Schema 35 and Rollback](#v10-config-schema-35-and-rollback). Image updates are managed by Renovate via digest-pinning PRs.

### v1.0: Config Schema 35 and Rollback

AdGuard Home v1.0 uses config schema 35. While I rolled out v1.0.2 (Renovate PR #1107, v0.107.80 to v1.0.2), I kept the tracked seed `config/conf/AdGuardHome.yaml` at `schema_version: 33` so both versions could read it. The seed is now at `schema_version: 35`, so `adguard-init` seeds a file that v1.0.2 loads without migrating. The seed contains what the 33 to 35 migration writes, with the comments kept:

- `tls.allow_unencrypted_doh` moved to `http.doh.insecure_enabled`, with the default `http.doh.routes`.
- `filtering.max_http_size: 256MB` added (the default).
- Durations written as `30d` instead of `720h` (same value).
- `schema_version: 35`.

The 34 to 35 step changes no values here. It only acts on the removed `--no-etc-hosts` flag, which this stack never used. `tls.strict_sni_check` stays omitted on purpose (see the v0.107.79 note below), and v1.0.2 still writes `strict_sni_check: false` into the runtime copy in `data/conf/`, as before.

v0.107.80 refuses the schema-35 seed with `failed to parse configuration file err="unknown current schema version 35"`. Rolling back to v0.107.x now needs two changes in one revert PR, then a redeploy:

1. Revert the complete image reference in `compose.yaml`, tag and `@sha256:` digest. Reverting only the tag leaves the v1 digest pinned, and the digest wins.
2. Restore the schema-33 seed from the last commit that had it. v0.107.80 started cleanly with that seed in a disposable test on 2026-12-30.

Run this from the repository root to restore the seed:

```sh
git show 69608a6c38cafd43639be1d626ed1f02a5c93283:services/adguard/config/conf/AdGuardHome.yaml > services/adguard/config/conf/AdGuardHome.yaml
```

Reverting both the PR that moved the seed to schema 35 and PR #1107 is equivalent. `adguard-init` then copies the schema-33 seed before v0.107.80 starts. Never start an older AdGuard Home against the runtime `data/conf/AdGuardHome.yaml` that v1 wrote without that re-seed.

The work directory (`data/work`: query log, statistics, sessions, filter cache) was compatible in both directions in a disposable test on 2026-12-30. v1.0.2 read the v0.107.80 query log and statistics, and v0.107.80 read them back after v1.0.2 had written to them.

v1.0.0 removed several deprecated HTTP APIs and properties (see the upstream [OpenAPI CHANGELOG](https://github.com/AdguardTeam/AdGuardHome/blob/v1.0.3/openapi/CHANGELOG.md)). In this repo only `scripts/dns-diagnostics.sh` used a deprecated part (`/control/querylog?response_status=blocked`). It now filters with `reason=FilteredBlackList&reason=FilteredBlockedService`, which v0.107.80 and v1.0.2 both accept and which returns the same blocked entries. The script's calls to `/control/status`, `/control/stats`, `/control/querylog` and `/control/filtering/check_host`, and the fields it reads, are unchanged in v1.

The v1.0.0 release notes change the default upstreams from Quad9 to Cloudflare for new installations only (see the upstream [CHANGELOG](https://github.com/AdguardTeam/AdGuardHome/blob/v1.0.3/CHANGELOG.md)). This stack sets its own `upstream_dns` (Unbound), `bootstrap_dns` and `fallback_dns`, so nothing changes here.

Verify after deploy:

1. `docker logs adguard` shows `AdGuard Home is available at the following addresses`, with no `config_migrator` line and no `failed to parse configuration file`.
2. `docker inspect --format '{{.State.Health.Status}}' adguard` returns `healthy`.
3. A DNS query via the host resolves, e.g. `dig @<host-ip> example.com +short` returns an answer.
4. `dns-diag` (from `/mnt/vm-pool/apps/scripts/aliases.sh`) reports `AdGuard v1.0.2` in section 6 with no `FAIL` lines.

### v0.107.79: `tls.strict_sni_check` Deprecated

AdGuard Home v0.107.79 deprecated `tls.strict_sni_check` with no replacement (see the upstream [CHANGELOG](https://github.com/AdguardTeam/AdGuardHome/blob/master/CHANGELOG.md)). The key was removed from `config/conf/AdGuardHome.yaml`, and `adguard-init` applies the change on the next deploy. Behaviour is unchanged: the key defaults to `false` when absent, matching the previous explicit value, and only applies when `tls.enabled` is `true`. TLS is disabled in this stack because DoT/DoH is not configured yet. If DoT/DoH is added later, note that strict SNI checking has no supported replacement setting. v0.107.79 logs no deprecation warning for the key, and it still writes `strict_sni_check: false` back into the runtime copy in `data/conf` when it migrates the config on startup. That is expected until upstream removes the field.

Verify after deploy:

1. `docker logs adguard` shows a normal start (`AdGuard Home is available at the following addresses` and `dnsproxy: starting dns proxy server`) with no error mentioning `strict_sni_check` or `failed to parse configuration file`.
2. `docker inspect --format '{{.State.Health.Status}}' adguard` returns `healthy`.
3. A DNS query via the host resolves, e.g. `dig @<host-ip> example.com +short` returns an answer.
