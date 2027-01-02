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

- **Images**: [twinproduction/gatus](https://github.com/TwiN/gatus), [postgres](https://hub.docker.com/_/postgres), [pgautoupgrade](https://github.com/pgautoupgrade/docker-pgautoupgrade), [nfrastack/db-backup](https://github.com/nfrastack/db-backup), [gatus-sidecar](https://github.com/DevSecNinja/gatus-sidecar) (first-party, built from source, see [Sidecar Build](#sidecar-build)), [linuxserver/socket-proxy](https://github.com/linuxserver/docker-socket-proxy)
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

### Services

| Container | Role |
| - | - |
| `gatus-init` | One-shot init: copies `config/config.yaml` → `data/sidecar-config/` (config mounted `:ro`) and hands the directory and `gatus-sidecar.yaml` to `3103` |
| `gatus` | Uptime monitor and status page |
| `gatus-db-upgrade` | One-shot: pgautoupgrade for automatic Postgres major version upgrades |
| `gatus-db` | PostgreSQL database for historical uptime data |
| `gatus-db-backup` | One-shot nfrastack/db-backup v5 sidecar (pilot), started by each full `dccd.sh` deployment; see [Database Backup](#database-backup) |
| `gatus-sidecar` | Auto-generates monitoring config from Docker labels via socket proxy (runs as `3103:3103`, after `gatus-init`) |
| `gatus-docker-proxy` | LinuxServer socket-proxy — read-only Docker API access |

### Config Management

The main `config/config.yaml` is git-tracked and copied into `data/sidecar-config/` by `gatus-init` (the config directory is mounted `:ro`). The sidecar writes its auto-generated config alongside it. Gatus reads both files from the same directory.

### Database Backup

`gatus-db-backup` is the nfrastack/db-backup v5 pilot for [#80](https://github.com/DevSecNinja/truenas-apps/issues/80). It runs in `MODE=MANUAL` with `MANUAL_RUN_FOREVER=FALSE`: each full `dccd.sh` deployment starts one backup run and the container exits. It has no `backup-now` command, because that would start a second run. Backup cadence follows the dccd cron; see [How They Run](../BACKUP.md#how-they-run).

**Status:** configured. Evidence is synthetic only; host verification is pending (see [Host Verification](#host-verification)).

| Setting | Value |
| - | - |
| Image | `docker.io/nfrastack/db-backup:5.2.2`, digest-pinned |
| Config | `config/db-backup.yml`, mounted read-only (`SETUP_TYPE=MANUAL`, `LOG_TYPE=console`) |
| Job | `db01`: one PostgreSQL connection to `gatus-db`, database `gatus`, dumped in a single snapshot transaction; the `dccd.backup-jobs=01` label matches it |
| Compression | zstd |
| Encryption | AGE to `DB_BACKUP_AGE_RECIPIENT`, the shared post-quantum public recipient in `services/shared/env/db-backup.env` |
| Checksum | SHA1, recorded in a `.json` sidecar with `compressed_sha1`, `uncompressed_sha1`, `status` and `encryption.recipients` |
| Retention | 2880 minutes (48 hours) |
| Output | `backups/db-backup/postgres-gatus-gatus_db-full-YYYYMMDD-HHMMSS.sql.zst.age` plus its `.json` sidecar |
| State | `backups/db-backup/.dbb/` (mode `700`): the execution journal `dbb.db` and `stats.json` |
| Identity | `gatusbackup` (`3103:3103`), created by `CONTAINER_INIT_PRE_COMMAND` |
| Network | `gatus-backend` only (internal, no egress) |
| Version check | Disabled (`check_new_version.enabled: false`) |
| Hardening | `cap_drop: ALL` plus `CHOWN`, `FOWNER`, `DAC_OVERRIDE`, `SETUID` and `SETGID`; `no-new-privileges`; the root filesystem stays writable because the init step writes `/etc` |
| Health check | `/app/dbb version` with `start_period: 60s` and `start_interval: 1s` |
| Minimum runtime | A wrapper entrypoint keeps a successful run up until `MIN_RUNTIME_SECONDS` (30) have passed. `up --wait` checks this service only after every service has started and fails one that has already exited, even with code `0` ([#1513](https://github.com/DevSecNinja/truenas-apps/issues/1513)). A failed run exits at once, so the deployment fails. `dccd.sh -B` waits for the exit |

- **No email notifications.** The sidecar joins only the internal `gatus-backend` network, so the SMTP settings of the old v4 sidecar could never reach a mail server. A failed run surfaces through `dccd.sh -B`, which fails the deployment and reports it to the Gatus `docker-compose-cd` endpoint.
- **Key custody.** The matching private identity (`AGE-SECRET-KEY-PQ-1...`) is held in 1Password only, and there is no break-glass key. Losing that entry makes every v5 artifact unrecoverable. The owner accepted this risk on 2027-01-01. Never copy the identity to svlnas.
- **Historical v4 artifacts.** Dumps written before the pilot are tiredofit v4 `pgsql_gatus_*.sql.zst.gpg` files (with `.sha1` files) encrypted with `DB_ENC_PASSPHRASE`. v5 retention never removes them: its [filename parser](https://github.com/nfrastack/db-backup/blob/5.2.2/src/internal/database/common/filename.go#L28-L32) only matches names with a `full`, `incr` or `diff` strategy, so it skips the v4 names. After the host verification passes, list them with `sudo find services/gatus/backups/db-backup -maxdepth 1 -type f -name 'pgsql_gatus_*'` and delete them explicitly. Keep `DB_ENC_PASSPHRASE` until those files and every retained copy in snapshots, replication and off-site storage are gone. Decrypt them with the GPG steps in [Restore a Database Dump](../BACKUP.md#restore-a-database-dump).
- **Rollback.** Revert the pilot's `gatus-db-backup` change to the v4 service definition (`tiredofit/db-backup:4.1.100` with `DB_ENC_PASSPHRASE`).
- **Updates.** Renovate offers this sidecar v5 updates only, grouped as `db-backup v5` with the `merge: manual` label.
- **Image review.** Upstream maintenance is **Partial (medium confidence)**, reviewed 2027-01-01. See [db-backup v5 Image Review](../BACKUP.md#db-backup-v5-image-review) for the scan, the digest soak and the decision.

#### Synthetic Evidence

Recorded 2027-01-01 with local rootless Podman 5.8.6 on Windows, Docker Compose v5.4.0 and a throwaway post-quantum key. This is not host evidence.

- The actual compose file (`gatus-db-upgrade`, `gatus-db`, `gatus-db-backup`) and `config/db-backup.yml`: `up -d --wait` returned `0` with the sidecar still running and healthy. It exited `0` about 30 seconds later, with one `status=started` and one `status=complete` for `job=db01`, no error or execution-journal lines, and the version check logged as disabled.
- Permissions: the artifact was `600 3103:3103`; the backup directory and `.dbb` were `700 3103:3103`. No plaintext file was written.
- The `dccd.sh` `verify_v5_artifacts` helper, run verbatim in the sidecar's image with `--volumes-from ...:ro --network none`, returned OK. The 1959-character recipient matched the env file.
- age 1.4.0 decrypted the artifact with the throwaway identity and both SHA1s matched. The dump restored into a fresh PostgreSQL 18.7 with its sentinel row, bigint extremes, 5000 rows and foreign key intact.
- A second run against the existing output directory succeeded and left two artifacts.
- Capabilities, each dropped in turn: without `CHOWN`, `DAC_OVERRIDE`, `SETUID` or `SETGID` the run fails; without `FOWNER` it succeeds but leaves `.dbb` at `755` instead of `700`.
- A wrong database password exited `1` with `status=failed` about 5 seconds after start, without waiting for the minimum runtime.
- Caveat: Podman probes health immediately, while Docker waits for the first probe. The minimum runtime covers both, but it is not yet verified on the TrueNAS host's Docker and Compose.

#### Host Verification

Host evidence: none. Nothing has run on svlnas. The owner completes these steps after merge:

1. After the next `dccd-all`, which runs `dccd.sh -B` by default: one fresh `.sql.zst.age` artifact in `services/gatus/backups/db-backup/` whose JSON sidecar lists exactly the recipient in `services/shared/env/db-backup.env`, and a green `dccd.sh -B` backup check.
2. A restore test with the owner's 1Password identity, following [Restore](#restore).

#### Restore

Decrypt only on a trusted machine, never on the host, and never copy the identity to svlnas. For the generic steps, see [Restore a Database Dump](../BACKUP.md#restore-a-database-dump).

1. Copy the artifact and its `.json` sidecar from `services/gatus/backups/db-backup/` to the trusted machine.
2. Save the identity from 1Password to a temporary file and decrypt with age 1.3 or later:

    ```sh
    mise exec age@1.4.0 -- age -d -i <identity file> -o gatus.sql.zst <artifact>.sql.zst.age
    ```

3. Verify the checksums from the `.json` sidecar and decompress:

    ```sh
    sha1sum gatus.sql.zst   # must match checksums.compressed_sha1
    zstd -d gatus.sql.zst
    sha1sum gatus.sql       # must match checksums.uncompressed_sha1
    ```

4. Load `gatus.sql` with `psql` into a scratch PostgreSQL 18 instance, never the live `gatus-db`, and check the row counts.
5. Delete `gatus.sql.zst`, `gatus.sql` and the identity file.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME` — base domain for Traefik routing
- `GATUS_DB_PASSWORD` — PostgreSQL password
- `DB_ENC_PASSPHRASE` — decrypts only the pre-pilot tiredofit v4 `.sql.zst.gpg` backups; keep it until those files and their retained copies are deleted (see [Database Backup](#database-backup))
- `NOTIFICATIONS_EMAIL_*` — SMTP settings for alert emails

The backup's public AGE recipient, `DB_BACKUP_AGE_RECIPIENT`, lives in `services/shared/env/db-backup.env`. It can only encrypt, so it is not a secret: the file is plain text and not in SOPS.

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/gatus` in TrueNAS
2. Create a `svc-app-gatus` group (GID 3103) and user (UID 3103) on the TrueNAS host
3. Add secrets to `secret.sops.env` (at minimum `GATUS_DB_PASSWORD` and email notification settings)
4. Deploy — Gatus auto-discovers monitored services from Docker labels

## Upgrade Notes

PostgreSQL major version upgrades are handled automatically by the `gatus-db-upgrade` (pgautoupgrade) container that runs before the database starts. See [Database Upgrades](../DATABASE-UPGRADES.md) for general guidance.
