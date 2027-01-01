# Unifi Network Application

The Unifi Network Application is Ubiquiti's network controller for managing UniFi access points, switches, and gateways.

## Why

Ubiquiti's cloud-hosted controller requires an internet connection and sends your network data to their servers. Self-hosting the controller keeps management local, enables advanced features like guest portals and traffic analytics, and ensures your network configuration remains accessible even during internet outages. It also allows you to use automated backups with encryption.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/unifi/compose.yaml)

## Access

| URL | Description |
| - | - |
| `https://unifi.${DOMAINNAME}` | Controller UI (no forward-auth — Unifi has its own authentication) |
| `https://unifi-guest.${DOMAINNAME}` | Guest WiFi captive portal (no auth — must be accessible to guests) |

## Architecture

- **Images**: [linuxserver/unifi-network-application](https://github.com/linuxserver/docker-unifi-network-application) (s6-overlay), [mongo](https://hub.docker.com/_/mongo), [tiredofit/db-backup](https://github.com/tiredofit/docker-db-backup)
- **User/Group**: `PUID=3108` / `PGID=3108` (`svc-app-unifi`)
- **Networks**: `unifi-frontend` (Traefik-facing), `unifi-backend` (internal — MongoDB)
- **Reverse proxy**: Traefik with `chain-no-auth@file` middleware — Unifi has its own authentication. Uses `insecure-skip-verify` server transport because Unifi serves HTTPS on port 8443 with a self-signed certificate. A second router rewrites one iOS app path; see [Temporary Workaround: iOS App 2FA Loop](#temporary-workaround-ios-app-2fa-loop).
- **pids_limit**: `300` — UniFi's JVM spawns 150+ threads at runtime

### Ports

| Port | Protocol | Purpose |
| - | - | - |
| 3478 | UDP | STUN (device discovery) |
| 10001 | UDP | Device discovery |
| 8080 | TCP | Device ↔ controller communication |
| 6789 | TCP | Mobile speed test |
| 2221 → 22 | TCP | SSH access |

### Services

| Container | Role |
| - | - |
| `unifi-db` | MongoDB database |
| `unifi-db-backup` | One-shot nightly backup sidecar (restarted by `dccd.sh`) |
| `unifi` | Unifi Network Application (s6-overlay) |

### s6-overlay Exceptions

The LinuxServer Unifi image uses s6-overlay. Both `read_only` and `user:` are omitted, and `cap_drop: ALL` is also omitted because s6-overlay and the Java-based Unifi application need extensive writable paths beyond what can be covered by tmpfs mounts.

### Database Backup

`unifi-db-backup` uses `tiredofit/db-backup` in `MODE=MANUAL` with `MANUAL_RUN_FOREVER=FALSE`. Backups are ZSTD-compressed, SHA1-checksummed, AES-encrypted with `DB_ENC_PASSPHRASE`, and retained for 48 hours. Unifi also writes its own auto-backups to `./backups/autobackup/`.

### Database Logging

`unifi-db` overrides the image command to cut routine log lines:

```yaml
command: ["mongod", "--quiet", "--wiredTigerEngineConfigString=verbose=[recovery_progress:1,compact_progress:1]"]
```

The official entrypoint still appends `--auth --bind_ip_all`, both on first init and on a restart with existing data (tested with MongoDB 8.3.17 in Podman). Measured over 24 h, the change takes `unifi-db` from about 83k to about 18k lines a day.

| Flag | Drops | Lines a day |
| - | - | - |
| `--quiet` | NETWORK "Connection accepted" (id 22943), "Connection ended" (22944) and "client metadata" (51800) | About 43.9k |
| `--wiredTigerEngineConfigString` | WTCHKPT checkpoint progress, several lines per 60 s checkpoint | About 20.9k |

`logComponentVerbosity` cannot hide the WTCHKPT lines. mongod's `generateWTVerboseConfiguration` hardcodes `checkpoint_progress:1`, and WiredTiger reports checkpoint progress at Info; `checkpoint_progress:0` still logs them. The engine config string is appended after mongod's own and replaces its verbose list, so the new list keeps recovery and compaction progress and omits checkpoint progress.

What stays:

- Every warning (`"s":"W"`) and error line
- Recovery progress at startup
- ACCESS "Connection not authenticating" (id 10483900, about 14.1k a day), "Received first command on ingress connection" (about 3.3k a day) and the authentication lines; these are Info lines that `--quiet` does not cover

To debug connections, remove `--quiet` from the command temporarily and redeploy.

## Temporary Workaround: iOS App 2FA Loop

The UniFi iPhone app keeps asking for a 2FA code in a loop (about every 30 seconds) against this self-hosted Network Application. The browser UI is not affected.

- **Cause**: after logging in with `POST /api/login`, the app checks its session with `GET /api/users/self`. That is a UniFi OS console endpoint. The classic Network Application does not have it and answers `401` (`api.err.LoginRequired`) even with a valid session, so the app thinks the session is gone, logs in again and asks for a new 2FA code. The Network Application's equivalent is `/api/self` (see [oliverames/ames-unifi-mcp#13](https://github.com/oliverames/ames-unifi-mcp/issues/13)).
- **Workaround**: a dedicated router `unifi-users-self-rtr` with a higher priority (`110`) matches only ``Host(`unifi.${DOMAINNAME}`) && Path(`/api/users/self`) && Method(`GET`)``. It uses the same `chain-no-auth@file` chain and `unifi` service, and the `unifi-users-self-path` `replacepath` middleware rewrites the path to `/api/self`. Every other path stays on `unifi-rtr` unchanged.
- **Known limitation**: the response keeps the Network Application's `{"meta":...,"data":[...]}` shape, not the UniFi OS user object. If the app still loops, check next whether it needs the UniFi OS shape.
- **Removal**: remove the router, the middleware label and `tests/unifi` (with its entries in `scripts/lefthook-bats.sh` and `.lefthook.toml`) after moving to UniFi OS Server (Ubiquiti's containerised UniFi OS), which serves `/api/users/self` natively. The plan is to switch once the classic Network Application is retired and the UniFi OS Server container has a good track record.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME` — base domain for Traefik routing
- `UNIFI_MONGO_ROOT_PASS` — MongoDB root password
- `UNIFI_MONGO_PASS` — MongoDB application password
- `DB_ENC_PASSPHRASE` — encryption passphrase for database backups
- `NOTIFICATIONS_EMAIL_*` — SMTP settings for backup notifications

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/unifi` in TrueNAS
2. Create a `svc-app-unifi` group (GID 3108) and user (UID 3108) on the TrueNAS host
3. Deploy — MongoDB initializes automatically via `config/init-mongo.sh`
4. Complete the Unifi setup wizard in the web UI
5. Adopt your Unifi devices (set the inform URL to `http://<host-ip>:8080/inform`)

## Upgrade Notes

### Supported MongoDB Versions

UniFi Network supports MongoDB 3.6.0 up to, but not including, 8.1.0. Ubiquiti's own `unifi` Debian package (10.6.101 and 10.6.109) depends on `mongodb-org-server (>= 3.6.0)` and `mongodb-org-server (<< 8.1.0)`. The [linuxserver documentation](https://github.com/linuxserver/docker-unifi-network-application#setting-up-your-external-database) lists MongoDB 3.6 to 7.0, plus 8.0 from UniFi 9.0.

Production `unifi-db` runs MongoDB 8.3 (currently 8.3.11) stably, but 8.3 is outside Ubiquiti's supported range. This makes UniFi Network upgrades riskier, because a future UniFi release could rely on behaviour that Ubiquiti only tests on supported MongoDB versions, so check the UniFi release notes before upgrading UniFi.

Renovate allows only 8.3 patch releases for `services/unifi/compose.yaml` (no 8.4+ and no 9.x) until Ubiquiti's package allows a newer MongoDB, while the CI backup/restore test image stays on the supported 8.0 line. Moving back to 8.0 is optional and recommended when convenient, but not urgent. It can use MongoDB's documented [in-place standalone downgrade](https://www.mongodb.com/docs/v8.3/release-notes/8.3-downgrade-to-8.0-standalone/) or a dump-and-restore, both tracked in [#1248](https://github.com/DevSecNinja/truenas-apps/issues/1248). Never bump UniFi's MongoDB to 8.4+ or 9.x manually.

### Major-Version Upgrades

MongoDB does not support automatic major-version upgrades. Before upgrading to a new major version, set the feature compatibility version on the current release:

```sh
export MONGO_VERSION=8.3  # Set to your CURRENT MongoDB major version
docker compose exec unifi-db mongosh --eval 'db.adminCommand({ setFeatureCompatibilityVersion: "'$MONGO_VERSION'" })'
```

Then update the image tag and redeploy. Check the [MongoDB upgrade docs](https://www.mongodb.com/docs/manual/release-notes/) for breaking changes between major versions.

To go back from 8.3 to 8.0, follow MongoDB's [in-place standalone downgrade](https://www.mongodb.com/docs/v8.3/release-notes/8.3-downgrade-to-8.0-standalone/) rather than just changing the image tag: take a backup, remove the [8.3 backward-incompatible features](https://www.mongodb.com/docs/v8.3/release-notes/8.3-compatibility/), run `db.adminCommand({ setFeatureCompatibilityVersion: "8.0", confirm: true })` as a user with the root role, then switch the image to the latest 8.0 patch release and redeploy. Setting the feature compatibility version is a required step, not a guarantee: it can fail if incompatible features remain, and it doesn't detect all of them (views using 8.3-only expressions only fail when read after the downgrade), so check and remove them first. See [#1248](https://github.com/DevSecNinja/truenas-apps/issues/1248) for the full plan and the dump-and-restore alternative.
