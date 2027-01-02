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

- **Images**: [twinproduction/gatus](https://github.com/TwiN/gatus), [postgres](https://hub.docker.com/_/postgres), [pgautoupgrade](https://github.com/pgautoupgrade/docker-pgautoupgrade), [tiredofit/db-backup](https://github.com/tiredofit/docker-db-backup), [gatus-sidecar](https://github.com/DevSecNinja/gatus-sidecar) (first-party, built from source, see [Sidecar Build](#sidecar-build)), [linuxserver/socket-proxy](https://github.com/linuxserver/docker-socket-proxy)
- **User/Group**: `3103:3103` (`svc-app-gatus`)
- **Networks**: `gatus-frontend` (Traefik-facing, fixed IPAM subnet `172.30.100.0/29`), `gatus-backend` (internal — Postgres, Redis, socket proxy, sidecar), `gatus-metrics` (internal; [vmagent](vmagent.md)'s scrape path to `/metrics` on `:8080`, stored in VictoriaMetrics as job `gatus`; only Gatus and vmagent join it)
- **Reverse proxy**: Traefik with `chain-no-auth@file` middleware — the status page is intentionally public. `gatus-rtr` passes only `GET` and `HEAD` outside `/metrics` (matched in any letter case, as Gatus routes paths), plus `POST` to `/api/v1/endpoints/<key>/external`, which Gatus checks against that external endpoint's bearer token (DCCD's CD status push). `tests/monitoring/gatus_router.bats` keeps it that way.

### How Monitoring Works

Gatus checks services through Traefik's dedicated monitoring entrypoint (port 8444), which uses `chain-no-auth@file` to bypass forward-auth. An IP allowlist restricts this entrypoint to the `gatus-frontend` subnet only. Each monitor router serves only the exact path the Gatus check requests, so a new check must use a dedicated health path and a matching `Path(...) && Method(GET)` rule. See [Architecture](../ARCHITECTURE.md#gatus-internal-monitoring-entrypoint) for the full security model.

The `gatus-sidecar` reads Docker labels (`gatus.*`) from running containers via the socket proxy and auto-generates monitoring endpoints in `data/sidecar-config/gatus-sidecar.yaml`. This means adding monitoring to a new service only requires a `-monitor` router and `gatus.*` labels, with no manual Gatus config changes. Include `gatus.alerts`, otherwise the endpoint never notifies anyone (see [Alerting](#alerting)).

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

The `traefik-ext - HTTP` and `adguard-ext - HTTP` endpoints need the real hostname for TLS SNI and the certificate-expiry condition. They set a per-endpoint `client.dns-resolver: "udp://${IP_SVLNAS}:53"`, which resolves through NAS AdGuard and Unbound. Both checks are paused with `enabled: false` while svlazext stays deallocated (Q317); delete that line to turn them back on.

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

### Sidecar Build

Upstream publishes no release tags and no container image, so `gatus-sidecar` is built from source. `dccd.sh` runs `docker compose up -d --build` on deploy.

- **Pinned to a commit**: the `build:` context is a git URL ending in `#<full commit SHA>`, not a branch. Upstream pushes never reach the host on their own.
- **Renovate bumps**: a regex custom manager in `renovate.json5` (git-refs datasource) reads the `# renovate: datasource=git-refs depName=... currentValue=main` comment directly above the `build:` line. A package rule enables digest-only updates for it, with automerge disabled and the `merge: manual` label. Each new upstream `main` commit arrives as a PR for owner review.
- **Reviewing a bump PR**: review the upstream diff between the old and new commit. The sidecar runs on the host and reads Docker metadata through the socket proxy, so treat the bump as a code review, not a routine version update. The upstream Dockerfile digest-pins its base images.
- **Rollout**: after the PR merges, `dccd.sh` rebuilds the image on the next deploy.

Keep the Renovate comment directly above `build:` when editing the compose file, otherwise bumps stop arriving.

#### Local Build Exception

A local build skips the Trivy image scan, attestation, SBOM and the 14-day soak, so it needs an exception under [Local Builds by Exception](../ARCHITECTURE.md#image-selection-local-builds-by-exception). This one is temporary: `gatus-sidecar` moves to the CI-built, scanned `ghcr.io/devsecninja/config-sidecar` image, and the PR that makes that switch removes this block.

```text
Status:            PROPOSED - NOT APPROVED
Build:             gatus-sidecar (services/gatus/compose.yaml)
Source:            https://github.com/DevSecNinja/gatus-sidecar.git#41e702147ad573b7b05153edbdd91f59b6e1637c, built by dccd.sh on svlnas as ix-gatus-gatus-sidecar
Reason:            upstream published no release or image when the sidecar was adopted; the CI-built replacement is not deployed yet
Skipped controls:  Trivy image scan, image attestation and SBOM, 14-day soak
Impact:            high; the sidecar reads the configuration of every container on svlnas, including environment variables that hold secrets, through the read-only socket proxy, and writes the monitoring config Gatus loads
Exposure:          isolated; gatus-backend only (internal network, no router, no published port), egress none
Likelihood:        low; first-party code pinned to a full commit SHA, each bump reviewed as a manual-merge PR, digest-pinned golang and distroless base images, no inbound or outbound network path
Risk:              medium; high impact with low likelihood, and a vulnerable dependency in the build would go unnoticed because nothing scans the image
Compensating:      read_only root, cap_drop ALL, no-new-privileges, internal network; the socket proxy allows GET only (POST=0)
Proposed expiry:   2027-01-31, or when the switch to ghcr.io/devsecninja/config-sidecar merges, whichever is first
Approved by:
Approval date:
Review date:
```

### Services

| Container | Role |
| - | - |
| `gatus-init` | One-shot init: copies `config/config.yaml` → `data/sidecar-config/` (config mounted `:ro`) and hands the directory and `gatus-sidecar.yaml` to `3103` |
| `gatus` | Uptime monitor and status page |
| `gatus-db-upgrade` | One-shot: pgautoupgrade for automatic Postgres major version upgrades |
| `gatus-db` | PostgreSQL database for historical uptime data |
| `gatus-db-backup` | One-shot nightly backup sidecar (restarted by `dccd.sh`) |
| `gatus-sidecar` | Auto-generates monitoring config from Docker labels via socket proxy (runs as `3103:3103`, after `gatus-init`) |
| `gatus-docker-proxy` | LinuxServer socket-proxy — read-only Docker API access |

### Config Management

The main `config/config.yaml` is git-tracked and copied into `data/sidecar-config/` by `gatus-init` (the config directory is mounted `:ro`). The sidecar writes its auto-generated config alongside it. Gatus reads both files from the same directory.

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
