# Gatus

Gatus is an automated uptime monitoring tool with alerting and a public-facing status page.

## Why

You need to know when services go down — ideally before users notice. Gatus monitors every service in this stack via HTTP health checks through Traefik's internal monitoring entrypoint, sends email alerts on failure, and serves a clean status page. Unlike SaaS monitoring tools, it runs entirely within your network and can check internal services that aren't exposed to the internet.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/gatus/compose.yaml)

## Access

| URL | Description |
| - | - |
| `https://status.${DOMAINNAME}` | Status page (no auth — public-facing) |

## Architecture

- **Images**: [twinproduction/gatus](https://github.com/TwiN/gatus), [postgres](https://hub.docker.com/_/postgres), [pgautoupgrade](https://github.com/pgautoupgrade/docker-pgautoupgrade), [tiredofit/db-backup](https://github.com/tiredofit/docker-db-backup), [config-sidecar](https://github.com/DevSecNinja/config-sidecar) (`ghcr.io/devsecninja/config-sidecar`, our fork of [home-operations/gatus-sidecar](https://github.com/home-operations/gatus-sidecar) with a Docker mode, see [Sidecar Image](#sidecar-image)), [linuxserver/socket-proxy](https://github.com/linuxserver/docker-socket-proxy)
- **User/Group**: `3103:3103` (`svc-app-gatus`)
- **Networks**: `gatus-frontend` (Traefik-facing, fixed IPAM subnet `172.30.100.0/29`), `gatus-backend` (internal — Postgres, Redis, socket proxy, sidecar), `gatus-metrics` (internal; [vmagent](vmagent.md)'s scrape path to `/metrics` on `:8080`, stored in VictoriaMetrics as job `gatus`; only Gatus and vmagent join it)
- **Reverse proxy**: Traefik with `chain-no-auth@file` middleware — the status page is intentionally public

### How Monitoring Works

Gatus checks services through Traefik's dedicated monitoring entrypoint (port 8444), which uses `chain-no-auth@file` to bypass forward-auth. An IP allowlist restricts this entrypoint to the `gatus-frontend` subnet only. Each monitor router serves only the exact path the Gatus check requests, so a new check must use a dedicated health path and a matching `Path(...) && Method(GET)` rule. See [Architecture](../ARCHITECTURE.md#gatus-internal-monitoring-entrypoint) for the full security model.

The `gatus-sidecar` reads Docker labels (`gatus.*`) from running containers via the socket proxy and auto-generates monitoring endpoints in `gatus-sidecar.yaml` on the `gatus-sidecar-output` named volume, which is mounted read-only into `gatus` at `/config/sidecar` (see [Config Management](#config-management)). This means adding monitoring to a new service only requires a `-monitor` router and `gatus.*` labels, with no manual Gatus config changes. Include `gatus.alerts`, otherwise the endpoint never notifies anyone (see [Alerting](#alerting)).

### Alerting

`config/config.yaml` defines two alert providers: `email` (SMTP, `NOTIFICATIONS_EMAIL_*`) and `custom` (a Home Assistant webhook). Both share the same `default-alert` behaviour:

| Setting | Value | Effect |
| - | - | - |
| `failure-threshold` | `5` | An alert fires after 5 consecutive failed checks |
| `success-threshold` | `5` | The alert resolves after 5 consecutive successful checks |
| `send-on-resolved` | `true` | A message is also sent on resolution |
| `minimum-reminder-interval` | Not set | No reminders: a long incident sends one alert at the start and one on resolution |

At the 1-minute interval used by the static endpoints, an outage must last about five minutes before it alerts. Shorter outages show on the status page but send nothing.

| Endpoint source | Alerts |
| - | - |
| `config.yaml` endpoints that merge `endpoint-defaults` or `tcp-udp-defaults` | Email and custom |
| `config.yaml` endpoints without either anchor (the DNS and ICMP checks) | None |
| `docker-compose-cd` external endpoint | Email only |
| `svlnas ECC - uncorrectable errors` | Email and custom, at the first failed check |
| Sidecar-discovered containers | Only with a `gatus.alerts` label, for example `gatus.alerts=[{"type": "email"}, {"type": "custom"}]` |

`svlnas ECC - uncorrectable errors` runs every 5 minutes and queries
`sum(increase(node_edac_uncorrectable_errors_total[15m]))` in VictoriaMetrics
through the `victoria-metrics-query-monitor` router (see
[Victoria](victoria.md#monitoring-query-router)). It fails on any increase
and when the counter is missing. It alerts on an increase, not the absolute
count, because the counter resets at boot and the `ie31200_edac` driver on
the svlnas board can log spurious bursts after a cold boot
([#1643](https://github.com/DevSecNinja/truenas-apps/issues/1643)). A single
error stays in the 15-minute window for three checks, so this endpoint
alerts at the first failed check instead of the default five.

A sidecar endpoint without `gatus.alerts` still appears on the status page but never notifies anyone. For routed services, the coverage check in `tests/monitoring/routers.bats` fails CI when the label is missing; see [Architecture](../ARCHITECTURE.md#gatus-internal-monitoring-entrypoint) for the exact rule and the allowlist.

#### Internal-Only Hostnames

Gatus resolves hostnames through Docker's embedded DNS (`127.0.0.11`), which forwards to the UniFi gateway. Names that exist only in the NAS Unbound records (`services/adguard/config/unbound/conf.d/a-records.conf`) fail with `no such host`. Sidecar endpoints avoid this by setting `gatus.url` to Traefik's monitoring IP with a `Host` header. Without a `gatus.url` label, the sidecar falls back to probing `https://<host>` and hits the same lookup failure.

The `traefik-ext - HTTP` and `adguard-ext - HTTP` endpoints need the real hostname for TLS SNI and the certificate-expiry condition. They set a per-endpoint `client.dns-resolver: "udp://${IP_SVLNAS}:53"`, which resolves through NAS AdGuard and Unbound.

- Both checks also fail while NAS AdGuard is down. AdGuard has its own check; when all three are red, start with AdGuard.
- There is no container-wide `dns:` override, so SMTP and webhook delivery never depend on AdGuard.

#### Checking Email Delivery

If an outage reached the threshold but no email arrived, look for alert send errors in the Gatus container logs. On the NAS:

```sh
sudo docker logs --since 72h gatus 2>&1 | grep -iE 'alert|email|smtp' | sed -E 's#/api/webhook/[^" ]+#/api/webhook/REDACTED#g'
```

The `sed` step masks the Home Assistant webhook token, which can appear in custom-alert errors. Don't run `docker inspect gatus`, print `.env`, or share unfiltered logs: they can expose the SMTP credentials and the webhook token.

Vector ships these logs to the local VictoriaLogs. In the VictoriaLogs UI, run the query below. It shows the lines unmasked, so apply the same care before sharing results.

```text
{host="svlnas", container="gatus"} ~"(?i)alert|email|smtp"
```

At `GATUS_LOG_LEVEL=WARN` (see [Logging](#logging)) the log still shows each "Sending initial/reminder ... alert ... has been TRIGGERED" attempt and every send failure, but not resolved notifications. With `INFO` set, no alert lines during an outage usually means the endpoint never reached 5 consecutive failures, or it has no alerts configured.

### Logging

The `gatus` service sets `GATUS_LOG_LEVEL=WARN`. Upstream accepts `DEBUG`, `INFO`, `WARN`, `ERROR` and `FATAL`, with `INFO` as the default. At `INFO` Gatus writes one `[watchdog.executeEndpoint] Monitored ... success=...` line per check run, about 76k lines a day.

- **Dropped**: Gatus's leveled `INFO` output. That covers the per-check lines, including failed checks (`success=false`, about 1,040 in 7 days), the leveled "Sending ... alert because alert for endpoint with key=... has been TRIGGERED" line and the "... has been RESOLVED" line.
- **Kept**: `WARN` and `ERROR` lines, such as "Canceling current execution" on config reloads, "Not sending alert ... because the provider wasn't configured properly", "Failed to send an alert" and storage errors. Also kept is the "Sending initial/reminder ... alert because alert for endpoint=... has been TRIGGERED" line: v5.38.0 writes it with the standard library `log.Printf`, which `GATUS_LOG_LEVEL` does not filter.

Check results remain in the Gatus UI, the PostgreSQL storage and the `/metrics` endpoint (`metrics: true` in `config/config.yaml`), and alerts are still delivered. A vmagent scrape job for `/metrics` is planned separately. To debug, set `GATUS_LOG_LEVEL=INFO` or `DEBUG` temporarily and redeploy.

### Sidecar Image

`gatus-sidecar` runs `ghcr.io/devsecninja/config-sidecar`, pinned in `compose.yaml` as `<X.Y.Z>@sha256:<digest>`. The image comes from [DevSecNinja/config-sidecar](https://github.com/DevSecNinja/config-sidecar) (renamed from `gatus-sidecar`), our fork of [home-operations/gatus-sidecar](https://github.com/home-operations/gatus-sidecar) that adds a Docker mode.

- **Build**: the fork's `.github/workflows/build.yml` runs the unit tests, then a Trivy gate that fails on any fixable HIGH or CRITICAL finding. It attaches an SBOM and an SLSA build provenance attestation and pushes by digest with crane
- **Tags**: a semver release tag `X.Y.Z` for each Release Please release (never moved), a 12-character commit SHA tag and `latest`, which only moves forward to the highest release. Compose pins the release tag with its digest
- **Base**: Docker Hardened Image `dhi.io/static` (Alpine 3.23), with no shell and no package manager
- **License**: AGPL-3.0 for the fork, plus the licenses of the base image and Go modules

To verify the attestation of a digest, set `DIGEST` to the `sha256:` value pinned in `compose.yaml`:

```sh
gh attestation verify "oci://ghcr.io/devsecninja/config-sidecar@${DIGEST}" --owner DevSecNinja
```

Runtime:

- **Non-root only**: runs as the image user `65532:65532` with `cap_drop: ALL`, `no-new-privileges` and a read-only root filesystem
- **Output volume**: writes `/config/gatus-sidecar.yaml` to the top-level named volume `gatus-sidecar-output`, mounted at `/config`. The image ships an empty `/config` owned by `65532:65532`, and Docker copies that ownership into the empty volume on first mount, so no root init container or `chown` is needed. See [Architecture](../ARCHITECTURE.md#volume-permissions-init-container-pattern) for the pattern and its caveats. The files are mode `0644`, so `gatus` (UID 3103) reads them through its read-only mount at `/config/sidecar`
- **Volume lifecycle**: the output is regenerated from Docker labels on every sidecar start, so the volume is a cache and is not backed up. A `docker volume prune` while the stack is down is harmless. If the image UID ever changes, remove the volume with `docker volume rm` so the next start re-initialises it; Compose prefixes the volume name with the project name, so find it with `docker volume ls`
- **Docker access**: only `DOCKER_HOST=tcp://gatus-docker-proxy:2375` on the internal `gatus-backend` network, with no socket mount and no `docker` group. `gatus-docker-proxy` is the only container with the socket: it runs as root, mounts the socket `:ro` and sets `CONTAINERS=1`, `EVENTS=1` and `POST=0`
- **Health check**: `["CMD", "/config-sidecar", "healthcheck"]` every 30s (timeout 5s, 3 retries, 30s start period). The sidecar is healthy while it watches Docker events and its last output write succeeded. The health file lives in the `/tmp` tmpfs, which the read-only root filesystem requires

`gatus-init` is unchanged and still copies `config/config.yaml` into `data/sidecar-config/` as root; retiring it is tracked in [#1594](https://github.com/DevSecNinja/truenas-apps/issues/1594).

Updates: the fork publishes an `X.Y.Z` release tag for each Release Please release, and [DevSecNinja/image-release-ledger](https://github.com/DevSecNinja/image-release-ledger) records when each tag was first seen. Through the ledger rule in `renovate.json5` (see [Contributing](../CONTRIBUTING.md#enforcing-the-soak-without-a-trusted-timestamp)), Renovate proposes the newest tag that is at least 14 days old, pinned to the digest the ledger first saw, so rebuilds never restart the soak. A second, name-only rule disables automerge and adds the `merge: manual` label: the sidecar reads Docker metadata through the socket proxy and writes config that Gatus loads, so the owner reviews every new tag after its soak. A tag merges before it is 14 days old only on the owner's explicit waiver in chat for that specific digest; the waiver is recorded verbatim with its date in the PR. Agents never expedite.

#### Upstream Dependency Maintenance

Reviewed 2026-12-22 under [Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance), for `ghcr.io/devsecninja/config-sidecar:1.0.0@sha256:63c34f877b1ae7020038bc4179a673d5472d620503079542394d10cca6064c04` on `linux/amd64`.

- **Source**: [DevSecNinja/config-sidecar](https://github.com/DevSecNinja/config-sidecar), a fork of [home-operations/gatus-sidecar](https://github.com/home-operations/gatus-sidecar). Upstream is active and not archived. Renovate commits land daily (latest 2026-12-21, [home-operations/gatus-sidecar#330](https://github.com/home-operations/gatus-sidecar/pull/330)), and its latest release is 0.6.2 (2026-12-03). The fork takes upstream changes by manual merge
- **Dependency tracking**: the fork's `renovate.json5` covers Go modules, the `docker.io/library/golang:1.26-alpine` builder by digest and the `dhi.io/static` base (one weekly "build inputs" PR, added 2026-12-21 in [#76](https://github.com/DevSecNinja/config-sidecar/pull/76)), GitHub Actions and mise tools. **Gap:** Renovate has opened no PR in the fork since 2026-07-24 ([#57](https://github.com/DevSecNinja/config-sidecar/pull/57)) and there is no Dependency Dashboard issue, so that path is not effective today. Restoring it is a follow-up
- **Effective delivery**: Go modules arrive through Dependabot security updates ([#66](https://github.com/DevSecNinja/config-sidecar/pull/66) merged 2026-12-03, [#67](https://github.com/DevSecNinja/config-sidecar/pull/67) merged 2026-12-04; [#74](https://github.com/DevSecNinja/config-sidecar/pull/74), go-openapi/swag/yamlutils 0.26.0 → 0.27.1, open since 2026-12-13) and manual updates ([#71](https://github.com/DevSecNinja/config-sidecar/pull/71) 2026-12-04, moby/moby client migration and OpenTelemetry SDK 1.47.0; [#76](https://github.com/DevSecNinja/config-sidecar/pull/76) 2026-12-21, Go 1.26.12, golang.org/x/net 0.65.0 and golang.org/x/text 0.45.0). These versions are in the published 1.0.0 artifact
- **Exact artifact**: Trivy 0.77.0 with `--list-all-pkgs`, vulnerability DB 2026-12-21 19:15 UTC, scanned 2026-12-22. The image is Alpine 3.23 with 3 OS packages (alpine-baselayout-data 3.7.2-r0, ca-certificates-bundle 20261020-r0, tzdata 2026f-r0) and the `config-sidecar` Go binary with 50 modules, including Go stdlib 1.26.12, golang.org/x/net 0.65.0, golang.org/x/text 0.45.0, github.com/moby/moby/client 0.6.3 and github.com/moby/moby/api 1.57.0. Trivy reports no findings of any severity: 0 raw entries and 0 unique CVEs. The build attaches an SBOM and SLSA provenance, and `gh attestation verify` passes for this digest (workflow `.github/workflows/build.yml` at `refs/tags/v1.0.0`)
- **Policies**: the fork has no SECURITY.md, but GitHub private vulnerability reporting is enabled. Upstream has no SECURITY.md and private vulnerability reporting is not enabled (**gap**). Go supports each major release until two newer ones exist. Current releases are 1.27.5 and 1.26.12 ([endoflife.date](https://endoflife.date/go)), so Go 1.26 support ends when Go 1.28 ships, expected February 2027. The builder's `golang:1.26-alpine` tag never moves to 1.27 by itself, so the builder needs a deliberate move to 1.27 before then (**gap**). Alpine 3.23 is supported until 2027-11-01 ([endoflife.date](https://endoflife.date/alpine)). `dhi.io/static` is a Docker Hardened Image maintained by Docker
- **Flag**: **partial**, confidence **high**. Go module fixes and a current Go patch release reached the published artifact. The fork's Renovate path for the builder and base image is configured but not running, so base-image delivery depends on manual updates
- **Decision**: adopt this digest. The exact artifact has no findings and is attested. Every later tag soaks 14 days and needs owner review (`merge: manual`). Follow-ups: restore Renovate in DevSecNinja/config-sidecar, and move the builder to Go 1.27 before Go 1.26 reaches end of life

### Soak Waiver for the First Image

The owner waived the 14-day soak once, for the first image of this switch. Recorded verbatim (2026-12-21 16:53): "One time waiver approved for this one".

- **Covers**: only `ghcr.io/devsecninja/config-sidecar:1.0.0@sha256:63c34f877b1ae7020038bc4179a673d5472d620503079542394d10cca6064c04`, the first release published after the health check and `/config` ownership changes (config-sidecar 1.0.0, 2026-12-22)
- **Still applies**: the Trivy gate and CVE review. On 2026-12-22 Trivy found no fixable HIGH or CRITICAL vulnerability in this digest, and its build provenance attestation verified
- **Later tags**: every later tag soaks 14 days through the ledger and keeps `merge: manual`

### Services

| Container | Role |
| - | - |
| `gatus-init` | One-shot init: copies `config/config.yaml` → `data/sidecar-config/` (config mounted `:ro`) |
| `gatus` | Uptime monitor and status page |
| `gatus-db-upgrade` | One-shot: pgautoupgrade for automatic Postgres major version upgrades |
| `gatus-db` | PostgreSQL database for historical uptime data |
| `gatus-db-backup` | One-shot nightly backup sidecar (restarted by `dccd.sh`) |
| `gatus-sidecar` | Generates endpoints from Docker labels via the socket proxy into `gatus-sidecar-output` |
| `gatus-docker-proxy` | LinuxServer socket-proxy — read-only Docker API access |

### Config Management

The main `config/config.yaml` is git-tracked and copied into `data/sidecar-config/` by `gatus-init` (the config directory is mounted `:ro`). The sidecar writes its auto-generated config to the `gatus-sidecar-output` named volume, which `gatus` mounts read-only at `/config/sidecar`. Gatus loads every `.yaml` and `.yml` file under `GATUS_CONFIG_PATH=/config`, subdirectories included, so both files merge into one configuration.

### Database Backup

`gatus-db-backup` uses `tiredofit/db-backup` in `MODE=MANUAL` with `MANUAL_RUN_FOREVER=FALSE` — it runs one backup and exits. Backups are ZSTD-compressed, SHA1-checksummed, AES-encrypted with `DB_ENC_PASSPHRASE`, and retained for 48 hours.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME` — base domain for Traefik routing
- `GATUS_DB_PASSWORD` — PostgreSQL password
- `DB_ENC_PASSPHRASE` — encryption passphrase for database backups
- `NOTIFICATIONS_EMAIL_*` — SMTP settings for alert emails

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/gatus` in TrueNAS
2. Create a `svc-app-gatus` group (GID 3103) and user (UID 3103) on the TrueNAS host
3. Add secrets to `secret.sops.env` (at minimum `GATUS_DB_PASSWORD` and email notification settings)
4. Deploy — Gatus auto-discovers monitored services from Docker labels

## Upgrade Notes

PostgreSQL major version upgrades are handled automatically by the `gatus-db-upgrade` (pgautoupgrade) container that runs before the database starts. See [Database Upgrades](../DATABASE-UPGRADES.md) for general guidance.

`gatus-sidecar` image updates follow the 14-day ledger soak and owner review described in [Sidecar Image](#sidecar-image).
