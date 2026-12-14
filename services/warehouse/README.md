# Warehouse

Personal data warehouse: a single PostgreSQL 18 database, `warehouse`, with one
schema per export source. TripIt travel history is the first source and
Untappd beer check-ins the next; more sources follow later. Data is queried
read-only, from the owner's workstation through a Postgres MCP server and
through dashboards.

**Status:** pending first deployment. The stack holds the database, its
backup, its metrics, the read-only `dw_mcp` role, and the mTLS-gated
[workstation route](#workstation-access). Loaders and dashboards are follow-up
changes listed under [Roadmap](#roadmap).

## Why

- Keep personal export history (trips, check-ins) in one queryable place
    instead of scattered export files.
- Query across sources with plain SQL, for example trips joined with
    check-ins by date and location.
- Keep the data local, encrypted at rest in backups, and reachable only
    through explicitly reviewed read-only paths.

## Compose Files

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/warehouse/compose.yaml)
- [config/initdb/10-warehouse-roles.sql](https://github.com/DevSecNinja/truenas-apps/blob/main/services/warehouse/config/initdb/10-warehouse-roles.sql)
- [config/pg_hba.conf](https://github.com/DevSecNinja/truenas-apps/blob/main/services/warehouse/config/pg_hba.conf)
- [config/roles/20-dw-mcp.sql](https://github.com/DevSecNinja/truenas-apps/blob/main/services/warehouse/config/roles/20-dw-mcp.sql)
- [Traefik config/rules/warehouse.yml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/traefik/config/rules/warehouse.yml): TLS option, TCP allowlist, entrypoint HTTP deny
- [secret.sops.env](https://github.com/DevSecNinja/truenas-apps/blob/main/services/warehouse/secret.sops.env)

These source links target the repository's default branch.

## Access

| Surface       | Configuration                                                                                                                               |
| ------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| Web UI        | None; the stack has no web interface                                                                                                        |
| Database port | `warehouse-db` publishes no port; Traefik publishes `${HOST_POSTGRES_PORT:-5432}` on svlnas only                                            |
| Traefik       | TCP router `warehouse-pg-rtr`: `HostSNI(warehouse.${DOMAINNAME})` on entrypoint `postgres`; see [Workstation Access](#workstation-access)   |
| DNS           | Unbound record `warehouse.${DOMAINNAME} A ${IP_SVLNAS}` in `services/adguard/config/unbound/conf.d/a-records.conf`; no UniFi gateway record |
| Dashboards    | No Homepage tile or Gatus endpoint                                                                                                          |
| Metrics       | Alloy scrapes `warehouse-db-exporter:9187` as job `postgres_warehouse`                                                                      |

Alloy joins `warehouse-backend` to scrape the exporter. It can therefore reach
`warehouse-db:5432` at the network level, but it holds no warehouse
credentials. The workstation resolves `warehouse.${DOMAINNAME}` only through
AdGuard and Unbound, so it must use AdGuard as its resolver on the LAN or over
WireGuard.

## Architecture

```mermaid
flowchart TD
    Init["warehouse-init: validate secrets, prepare ./data/postgres"] -->|completed successfully| DB["warehouse-db: healthy as role warehouse"]
    DB -->|healthy| Backup["warehouse-db-backup: one-shot pg_dump"]
    DB -->|healthy| Roles["warehouse-db-roles: one-shot dw_mcp sync"]
    Roles -->|completed successfully| Exporter["warehouse-db-exporter: role dw_exporter"]
    DB -->|healthy| Exporter
    Alloy["Alloy: job postgres_warehouse"] -->|":9187"| Exporter
```

### Services

All image references are digest-pinned in `compose.yaml`.

| Container               | Image                                                   | Role                                                                                                                                                   |
| ----------------------- | ------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `warehouse-db`          | `docker.io/library/postgres:18.7-alpine3.25`            | PostgreSQL database `warehouse`; runs as `70:70`, read-only root, `--data-checksums --auth-host=scram-sha-256`, `hba_file=/etc/postgresql/pg_hba.conf` |
| `warehouse-db-backup`   | `docker.io/nfrastack/db-backup:4.9.2`                   | One-shot `backup01-now now`; GPG-encrypted, ZSTD-compressed `pg_dump` of `warehouse` as role `warehouse`                                               |
| `warehouse-db-exporter` | `quay.io/prometheuscommunity/postgres-exporter:v0.21.1` | `postgres_exporter` as `65534:65534` (nobody), connecting as `dw_exporter`; `--web.disable-exporter-metrics`                                           |
| `warehouse-db-roles`    | `docker.io/library/postgres:18.7-alpine3.25`            | One-shot role sync on every deploy as `70:70`, read-only root; runs `config/roles/20-dw-mcp.sql` as role `warehouse`                                   |
| `warehouse-init`        | `docker.io/library/busybox:1.38.0`                      | One-shot, `network_mode: none`; rejects empty, `GENERATE`, or `CHANGE_ME` values, then creates `./data/postgres` as `70:70`, `0700`                    |

`warehouse-init` validates `DOMAINNAME` and the five secrets before it touches
any path, so a deployment fails closed until the owner sets them. It mounts
only `./data` and never changes `./config`.

`warehouse-db-roles` waits for a healthy `warehouse-db`, joins only
`warehouse-backend`, and mounts `./config/roles` read-only at `/sql`. It logs
in as `warehouse` and creates or updates `dw_mcp` idempotently; see
[Database Roles](#database-roles). `warehouse-db-exporter` depends on it with
`service_completed_successfully`, so `docker compose up --wait` treats its exit
as completion rather than as a stopped service.

The `warehouse-db` health check logs in over TCP as `warehouse`, runs
`SELECT 1`, and requires exactly `1`. A missing role bootstrap therefore fails
the deployment rather than passing a plain `pg_isready` probe.

The exporter image is built `FROM scratch` and has no shell or probe tool. Its
Compose health check is disabled; liveness is monitored through Alloy's
`up{job="postgres_warehouse"}`, the same as Outline.

### Networks

| Network              | Members                                          | Access                                                                                              |
| -------------------- | ------------------------------------------------ | --------------------------------------------------------------------------------------------------- |
| `warehouse-backend`  | Database, backup, exporter, role sync, and Alloy | `internal: true`; created by `_bootstrap`                                                           |
| `warehouse-frontend` | Database and Traefik (fixed `172.30.100.70`)     | `internal: true`; created by `_bootstrap` with subnet `172.30.100.64/29` and dynamic range `.64/30` |
| None                 | `warehouse-init`                                 | `network_mode: none`                                                                                |

`_bootstrap` creates `warehouse-backend` as an internal network, the same as
`dawarich-backend`, and both this stack and Alloy declare it
`external: true`. Alloy can therefore join it regardless of deploy order.
Alloy's `compose.svlazext.yaml` drops the network on svlazext because the
warehouse runs on svlnas only. See the [Alloy README](alloy.md).

`_bootstrap` also owns `warehouse-frontend`, so Traefik, which deploys before
the warehouse, can always attach. Traefik's address `.70` lies outside the
dynamic range, and `config/pg_hba.conf` relies on it; see
[Host-Based Authentication](#host-based-authentication).

### Database Roles

PostgreSQL reads `config/initdb/10-warehouse-roles.sql`, mounted read-only at
`/docker-entrypoint-initdb.d/10-warehouse-roles.sql`. Native psql `\getenv`
reads the role passwords from the container environment; no shell wrapper is
used. The hook runs only when `./data/postgres` is empty, so changing the file
or a password later does not modify existing roles.

| Role          | Attributes                                                                                                          | Purpose                                                    |
| ------------- | ------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------- |
| `dw_exporter` | `LOGIN`, non-superuser, member of `pg_monitor`, connection limit 3, read-only transactions                          | Metrics for `warehouse-db-exporter`                        |
| `dw_mcp`      | `LOGIN`, `NOSUPERUSER`, `NOCREATEDB`, `NOCREATEROLE`, `NOREPLICATION`, `NOBYPASSRLS`; connection limit 5; see below | Read-only workstation queries through the MCP server       |
| `postgres`    | Superuser; password `POSTGRES_ADMIN_PASSWORD`                                                                       | Local administration only; not passed to any other service |
| `warehouse`   | `LOGIN`, non-superuser, `CREATEROLE`, `NOCREATEDB`, `NOREPLICATION`, `NOBYPASSRLS`; owns the database               | Schema owner, backup source, health check, role sync       |

`CREATEROLE` lets later migrations create the loader and reader roles without
the superuser. PostgreSQL 16 and later limit a `CREATEROLE` role to managing
the roles it created. The hook revokes database access and `CREATE` on schema
`public` from `PUBLIC`, then grants `CONNECT` only to `dw_exporter`.

`dw_mcp` does not come from the first-init hook. `warehouse-db-roles` runs
`config/roles/20-dw-mcp.sql` as `warehouse` on every deploy: it creates the
role if missing, then re-applies the password from `DW_MCP_PASSWORD`, the
connection limit, and these role settings:

| Setting                               | Value | Effect                                       |
| ------------------------------------- | ----- | -------------------------------------------- |
| `default_transaction_read_only`       | `on`  | Transactions start read-only                 |
| `idle_in_transaction_session_timeout` | `60s` | Ends sessions left idle inside a transaction |
| `statement_timeout`                   | `30s` | Cancels long-running statements              |

It then grants `CONNECT` on database `warehouse`. `dw_mcp` receives no write
grants and owns no objects, so writes fail even if a session turns read-only
mode off. Later loader layers grant it `SELECT` on curated views. Because
`warehouse` created the role, it can alter it without the superuser. A planned
migration runner may later absorb this role sync.

### Identity and Hardening

| Component               | UID:GID       | Mechanism                                                                                             |
| ----------------------- | ------------- | ----------------------------------------------------------------------------------------------------- |
| `./data/postgres`       | `70:70`       | Created and owned by `warehouse-init`; PostgreSQL image identity                                      |
| `warehouse-db`          | `70:70`       | Direct `user:`                                                                                        |
| `warehouse-db-backup`   | `3139:3139`   | Pre-init creates and checks image-local `warehousebackup`; `DBBACKUP_USER`/`DBBACKUP_GROUP` select it |
| `warehouse-db-exporter` | `65534:65534` | Direct `user:` (nobody)                                                                               |
| `warehouse-db-roles`    | `70:70`       | Direct `user:`; PostgreSQL image identity                                                             |

`3139` is the registry account `svc-app-warehouse`; see
[Warehouse Identity](../INFRASTRUCTURE.md#warehouse-identity). PostgreSQL uses
the image identity `70:70`, which needs no TrueNAS account.

Every container sets `no-new-privileges`, drops all capabilities, and has
memory and PID limits. `warehouse-init`, `warehouse-db`,
`warehouse-db-exporter`, and `warehouse-db-roles` use a read-only root.
`warehouse-init` adds only `CHOWN`, `FOWNER`, and `DAC_OVERRIDE`.

`warehouse-db-backup` uses the same approved one-shot s6 exception as
Paperless-ngx and Open Archiver: a writable root, because nfrastack `/init`
rewrites system configuration, plus `CHOWN`, `DAC_OVERRIDE`, `FOWNER`,
`SETUID`, and `SETGID` for path setup and privilege dropping. It runs once per
deployment and exits.

| Setting          | Default                                        |
| ---------------- | ---------------------------------------------- |
| Backup memory    | `${BACKUP_MEM_LIMIT:-512m}`                    |
| Database memory  | `${DB_MEM_LIMIT:-512m}`; shared memory `128mb` |
| Exporter memory  | `${DB_EXPORTER_MEM_LIMIT:-128m}`               |
| Init memory      | `64m`                                          |
| Role sync memory | `64m`                                          |

### Image Review

Every image is already adopted elsewhere in this repository; this stack
introduces no new image.

| Image                                                   | Existing use                                                                                                                                                                                        |
| ------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `docker.io/library/busybox:1.38.0`                      | Init containers across the repository, same digest as most stacks                                                                                                                                   |
| `docker.io/library/postgres:18.7-alpine3.25`            | Same pin as the pending Paperless-ngx change ([#1338](https://github.com/DevSecNinja/truenas-apps/pull/1338)); Outline and Gatus run `18.6-alpine`. Used by `warehouse-db` and `warehouse-db-roles` |
| `docker.io/nfrastack/db-backup:4.9.2`                   | Dawarich, Open Archiver, Pocket ID, TREK                                                                                                                                                            |
| `quay.io/prometheuscommunity/postgres-exporter:v0.21.1` | Dawarich, Immich, Outline                                                                                                                                                                           |

Reuse does not clear the known limits of the nfrastack `4.9.2` compatibility
image; see the [v4 compatibility constraint](../BACKUP.md#v4-compatibility-constraint).

## Workstation Access

The owner's workstation reaches the database through Traefik on `:5432`.
Traefik is the outer gate: it terminates TLS and requires a client
certificate. PostgreSQL then admits only `dw_mcp`, only from Traefik, and only
with its password.

```mermaid
flowchart LR
    MCP["Workstation: MCP server"] -->|"TLS 1.3 + client certificate, :5432"| Traefik["Traefik: warehouse-pg-rtr"]
    Traefik -->|"plaintext on warehouse-frontend"| DB["warehouse-db: pg_hba + SCRAM"]
```

| Layer                      | Enforced by                                    | Policy                                                                                                                                      |
| -------------------------- | ---------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| Name resolution            | Unbound                                        | `warehouse.${DOMAINNAME}` resolves to `${IP_SVLNAS}` through AdGuard only                                                                   |
| Port                       | Traefik `compose.yaml`                         | `${HOST_POSTGRES_PORT:-5432}:5432` on svlnas; `compose.svlazext.yaml` publishes only 80 and 443                                             |
| Router                     | TCP router `warehouse-pg-rtr`                  | `HostSNI(warehouse.${DOMAINNAME})` on entrypoint `postgres`, `tls=true`, backend port 5432 over `warehouse-frontend`                        |
| Source address             | TCP middleware `warehouse-pg-ipallowlist@file` | `192.168.2.0/24` (LAN and WireGuard); the corporate `192.168.10.0/24` is deliberately not allowed                                           |
| TLS and client certificate | TLS option `mtls-warehouse@file`               | TLS 1.3 only; curves P-521 and P-384; `sniStrict`; ALPN `postgresql`; `RequireAndVerifyClientCert` against `/certs/warehouse-client-ca.crt` |
| Host-based authentication  | `config/pg_hba.conf`                           | `dw_mcp` only, only to database `warehouse`, only from Traefik's `172.30.100.70`                                                            |
| Password                   | PostgreSQL                                     | SCRAM-SHA-256 with `DW_MCP_PASSWORD`                                                                                                        |
| Authorisation              | Role `dw_mcp`                                  | Read-only by default, no write grants, 5 connections, 30 s statement timeout                                                                |

Traefik answers the libpq STARTTLS request and also accepts direct TLS
(`sslnegotiation=direct`). libpq 17 and later offer the ALPN protocol
`postgresql`, and Go's TLS server rejects such a handshake with "no
application protocol" unless the server lists it. `mtls-warehouse` therefore
sets `alpnProtocols: [postgresql]`.

Only the CA's public certificate is in the repository, at
`services/traefik/config/certs/warehouse-client-ca.crt`; Traefik mounts
`./config/certs` read-only at `/certs`. The CA key stays in 1Password. Until
the certificate is committed, Traefik logs
`building TLS config: invalid certificate(s) content` for `warehouse-pg-rtr`
and the route fails closed, while Traefik and every other route stay healthy.

The `postgres` entrypoint also applies `postgres-entrypoint-deny-http@file`,
an HTTP `ipAllowList` that admits only `192.0.2.1/32` (TEST-NET-1, never a
real client). HTTP routers without explicit entrypoints join every
entrypoint; without this deny they would be served in plaintext HTTP on
`:5432`. See the [Traefik README](traefik.md).

### TLS Ends at Traefik

<!-- dprint-ignore -->
!!! warning "PostgreSQL does not see TLS on this path"
    Traefik terminates TLS and enforces the client certificate. The hop from
    Traefik to `warehouse-db` is plaintext on the internal, host-local
    `warehouse-frontend` network, and PostgreSQL cannot require TLS for it.

- **No re-encryption:** Traefik 3.7's TCP servers transport dials backends
    with direct TLS but without ALPN; its TLS client configuration has no ALPN
    field (checked in Traefik v3.7 `pkg/tcp/dialer.go` and
    `pkg/config/dynamic/tcp_config.go`). PostgreSQL 17 and later reject direct
    TLS without ALPN `postgresql`.
- **No passthrough:** TLS passthrough was rejected because Traefik could then
    not enforce the client certificate.
- **What PostgreSQL enforces:** [host-based authentication](#host-based-authentication)
    pinned to Traefik's fixed address, and SCRAM-SHA-256. Query traffic on the
    internal hop is unencrypted but does not leave the host.

### Host-Based Authentication

`warehouse-db` starts with `-c hba_file=/etc/postgresql/pg_hba.conf`, a
read-only mount of `config/pg_hba.conf`. The first matching line wins:

| Order | Type    | Database    | User     | Address            | Method          | Purpose                                                     |
| ----- | ------- | ----------- | -------- | ------------------ | --------------- | ----------------------------------------------------------- |
| 1     | `local` | all         | all      | Container socket   | `trust`         | Image init hooks inside the container                       |
| 2     | `host`  | all         | all      | `127.0.0.1/32`     | `scram-sha-256` | Loopback, including the health check                        |
| 3     | `host`  | all         | all      | `::1/128`          | `scram-sha-256` | IPv6 loopback                                               |
| 4     | `host`  | `warehouse` | `dw_mcp` | `172.30.100.70/32` | `scram-sha-256` | Workstation route through Traefik                           |
| 5     | `host`  | all         | all      | `172.30.100.64/29` | `reject`        | Any other role or address on `warehouse-frontend`           |
| 6     | `host`  | all         | `dw_mcp` | all                | `reject`        | `dw_mcp` from anywhere else, including `warehouse-backend`  |
| 7     | `host`  | all         | all      | all                | `scram-sha-256` | `warehouse-backend`: owner, exporter, backup, later loaders |

The owner role `warehouse` therefore cannot log in through the route, and
`dw_mcp` cannot log in from the backend network. Keep three values in step:
the `warehouse-frontend` subnet in `services/_bootstrap/compose.yaml`,
Traefik's `ipv4_address` in `services/traefik/compose.yaml`, and
`config/pg_hba.conf`. PostgreSQL reads the file only at start, so
`warehouse-db` carries `config.watch=config/pg_hba.conf`: DCCD hashes it into
`config.sha256`, and a policy change recreates the container on the next
deploy.

### Limits and Monitoring

`dw_mcp` allows 5 connections, cancels statements after 30 s, ends sessions
idle in a transaction after 60 s, and starts every transaction read-only.
PostgreSQL sees every workstation session from `172.30.100.70`, so
`client_addr` does not identify the device. List active sessions on svlnas:

```sh
sudo docker exec warehouse-db psql -U postgres -d warehouse -c "SELECT pid, backend_start, state, query_start FROM pg_stat_activity WHERE usename = 'dw_mcp'"
```

### Revoking and Rotating Access

- **Lost device:** Traefik `clientAuth` has no CRL support, so one
    certificate cannot be revoked on its own. Re-issue the CA, replace the
    committed `warehouse-client-ca.crt`, and re-issue every device
    certificate. If the device also held the `dw_mcp` password, rotate
    `DW_MCP_PASSWORD` as well; `warehouse-db-roles` applies the new value on
    the next deploy.
- **Renewal:** device certificates are valid for 1 year (`-days 365`), the CA
    for 10 years (`-days 3650`). Restore the CA key, certificate, and `.srl`
    file from the 1Password item "Warehouse client CA" into a fresh
    `umask 077` temporary directory. Create a new device key and CSR and sign
    it with the CA key, using the device commands from
    [Owner Steps](#owner-steps) step 1. Replace the device item in 1Password,
    then shred the local keys.
- **Reload:** Traefik's file provider watches `config/rules`, not
    `config/certs`, so it may not pick up a replaced CA certificate until it
    restarts. Restart Traefik on svlnas and confirm that a certificate from
    the old CA is refused.

### Disposable Test Evidence

A disposable rootless Podman test ran this repository's warehouse Compose file
and Traefik configuration with the pinned DHI Traefik `3.7.19` image and the
pinned `postgres:18.7` image. All 19 checks passed.

| Check                                       | Outcome                                                                                                                                       |
| ------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| Deployment                                  | `up --wait` completed with init, database, role sync, and exporter; a second role sync was idempotent                                         |
| Valid certificate from `192.168.2.0/24`     | Connected as `dw_mcp`, with libpq STARTTLS and with `sslnegotiation=direct`                                                                   |
| Writes as `dw_mcp`                          | `CREATE TABLE` failed as read-only; with read-only lifted it failed with permission denied for schema `public`; `statement_timeout` was `30s` |
| No client certificate                       | Refused: `tlsv13 alert certificate required`                                                                                                  |
| Certificate from another CA                 | Refused: `unknown ca`                                                                                                                         |
| Valid certificate from a non-allowed source | Refused                                                                                                                                       |
| Plaintext `sslmode=disable`                 | Refused                                                                                                                                       |
| Owner `warehouse` through the route         | Refused by `pg_hba.conf`                                                                                                                      |
| `dw_mcp` from `warehouse-backend`           | Refused by `pg_hba.conf`; the owner from the backend still connected                                                                          |
| Backend hop                                 | `pg_stat_ssl.ssl` was `false`; `inet_client_addr()` was `172.30.100.70`                                                                       |
| HTTP router without entrypoints on `:5432`  | `403`; the same router answered on `:80`                                                                                                      |
| CA file missing                             | Route failed closed; Traefik stayed healthy                                                                                                   |

Not exercised: a TrueNAS host deployment.

### MCP Client Requirements

The MCP client configuration belongs to a separate dotfiles change; this stack
only provides the endpoint. The client must meet these requirements:

| Setting                 | Requirement                                                                                                                                 |
| ----------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| Server                  | Google MCP Toolbox for Databases, pinned to an exact version and checksum; stdio transport; prebuilt `postgres` tools                       |
| `POSTGRES_HOST`         | `warehouse.<your domain>`                                                                                                                   |
| `POSTGRES_PORT`         | `5432`                                                                                                                                      |
| `POSTGRES_DATABASE`     | `warehouse`                                                                                                                                 |
| `POSTGRES_USER`         | `dw_mcp`                                                                                                                                    |
| `POSTGRES_PASSWORD`     | Injected from the 1Password item "Warehouse dw_mcp"; never in the config file                                                               |
| `POSTGRES_QUERY_PARAMS` | `sslmode=verify-full`, `sslrootcert=system`, and `sslcert` and `sslkey` paths to the device certificate and key from 1Password, mode `0600` |

- **Network:** works only from `192.168.2.0/24` (LAN or WireGuard), not from
    the corporate network.
- **TLS:** TLS 1.3 with curve P-384 or P-521; Go (pgx) and libpq both support
    it.
- **Limits:** 5 connections, 30 s statement timeout, read-only.

<!-- dprint-ignore -->
!!! warning "Privacy"
    Anything the MCP server returns is sent to the model provider. Query only
    data you are willing to share with it.

## Owner Steps

Steps 1 to 4 prepare the certificates and secrets, normally before merge.
Step 5 deploys and step 6 verifies.

1. Generate the CA and a device certificate in WSL (Debian, OpenSSL 3).
    `DEVICE` is the lower-case host name. The last command opens the
    directory in Explorer for step 2.

    ```sh
    umask 077
    d="$(mktemp -d)" && cd "${d}"
    DEVICE="$(hostname | tr '[:upper:]' '[:lower:]')"
    cat >client-ext.cnf <<'EOF'
    basicConstraints = critical, CA:FALSE
    keyUsage = critical, digitalSignature
    extendedKeyUsage = clientAuth
    EOF
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-384 -noenc -sha384 -days 3650 \
        -keyout warehouse-client-ca.key -out warehouse-client-ca.crt \
        -subj "/CN=Warehouse client CA" \
        -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
        -addext "keyUsage=critical,keyCertSign,cRLSign"
    openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-384 -noenc -sha384 \
        -keyout "${DEVICE}.key" -out "${DEVICE}.csr" -subj "/CN=${DEVICE}"
    openssl x509 -req -in "${DEVICE}.csr" -CA warehouse-client-ca.crt -CAkey warehouse-client-ca.key \
        -CAcreateserial -days 365 -sha384 -extfile client-ext.cnf -out "${DEVICE}.crt"
    openssl verify -CAfile warehouse-client-ca.crt "${DEVICE}.crt"
    explorer.exe .
    ```

    The disposable test exercised these exact commands.
2. Store the material with the 1Password desktop app (no `op` CLI needed), in
    the vault that holds the homelab SOPS Age key:
    - A Document or Secure Note item "Warehouse client CA" with
        `warehouse-client-ca.key`, `warehouse-client-ca.crt`, and
        `warehouse-client-ca.srl` attached.
    - An item named `Warehouse client certificate (<device>)` with
        `<device>.key` and `<device>.crt` attached.
    - A Password item "Warehouse dw_mcp" with a generated password of 32 or
        more letters and digits. Leave out symbols so the value is safe in
        connection strings and env files.
3. Commit only the public CA certificate. From the same WSL shell:

    ```sh
    cp warehouse-client-ca.crt /mnt/d/projects/copilot-worktrees/truenas-apps/devsecninja-turbo-disco/services/traefik/config/certs/
    ```

    Commit it with a signed commit, or ask the agent working on the branch to
    commit it. Then delete the local keys:

    ```sh
    shred -u ./*.key && cd ~ && rm -rf "${d}"
    ```

4. Add the SOPS values in PowerShell:

    ```powershell
    Set-Location D:\projects\copilot-worktrees\truenas-apps\devsecninja-turbo-disco
    Invoke-SopsOp -File services/warehouse/secret.sops.env -Variable DOMAINNAME,POSTGRES_ADMIN_PASSWORD,WAREHOUSE_DB_PASSWORD,DW_EXPORTER_PASSWORD,DW_MCP_PASSWORD,DB_ENC_PASSPHRASE
    ```

    In the editor, add `DOMAINNAME=<your domain>` (the same value as the other
    stacks) and `DW_MCP_PASSWORD=<value of the 1Password item "Warehouse dw_mcp">`,
    then save and close. The worktree path applies to this branch; after
    merge, use the main checkout.
5. After merge, and after the warehouse rollout from
    [#1342](https://github.com/DevSecNinja/truenas-apps/pull/1342), run this on
    svlnas:

    ```sh
    dccd-all
    ```

    It deploys `_bootstrap` first, which creates `warehouse-frontend`, then
    Traefik, AdGuard, and the warehouse.
6. Verify from the workstation in WSL, from the LAN or over WireGuard. Save the
    device certificate and key from the 1Password item
    `Warehouse client certificate (<device>)` to `~/.warehouse/` first; the key
    file must be mode `0600`. psql 16 or later is required for
    `sslrootcert=system`:

    ```sh
    psql "host=warehouse.<your domain> port=5432 dbname=warehouse user=dw_mcp sslmode=verify-full sslrootcert=system sslcert=$HOME/.warehouse/<device>.crt sslkey=$HOME/.warehouse/<device>.key"
    ```

## Secrets

`secret.sops.env` is decrypted to the ignored `.env` by dccd. Four values are
random and app-owned; the committed file holds the literal sentinel
`GENERATE` for each. The owner adds `DOMAINNAME` and `DW_MCP_PASSWORD` by hand
in [Owner Steps](#owner-steps) step 4. `warehouse-init` fails the deployment
until all six are populated.

| Variable                  | Purpose                                                                      | Passed to                                      |
| ------------------------- | ---------------------------------------------------------------------------- | ---------------------------------------------- |
| `DB_ENC_PASSPHRASE`       | GPG backup encryption                                                        | Init (validation), backup                      |
| `DOMAINNAME`              | Base domain; interpolated into the `HostSNI` rule of `warehouse-pg-rtr`      | Init (validation), Traefik labels              |
| `DW_EXPORTER_PASSWORD`    | `dw_exporter` role; embedded in the exporter DSN                             | Init (validation), database (hook), exporter   |
| `DW_MCP_PASSWORD`         | `dw_mcp` role; letters and digits from the 1Password item "Warehouse dw_mcp" | Init (validation), role sync                   |
| `POSTGRES_ADMIN_PASSWORD` | `postgres` superuser                                                         | Init (validation), database                    |
| `WAREHOUSE_DB_PASSWORD`   | `warehouse` owner role                                                       | Init (validation), database, backup, role sync |

Generate hexadecimal values; they are URL-safe, which matters because the
exporter DSN embeds `DW_EXPORTER_PASSWORD`. Follow the
[sops-secrets skill](https://github.com/DevSecNinja/truenas-apps/blob/main/.github/skills/sops-secrets/SKILL.md)
for the advance disclosure, identity preflight, and Windows invocation. Choose
one path and never run both against the same file.

PowerShell (native Windows):

```powershell
Import-Module .\scripts\SopsSecrets.psm1 -Force

Add-SopsGeneratedEnvSecret `
    -TargetPath 'services/warehouse/secret.sops.env' `
    -AgeKeyReference 'op://<vault>/<item>/<field>' `
    -GeneratedSecrets ([ordered] @{
        POSTGRES_ADMIN_PASSWORD = 32
        WAREHOUSE_DB_PASSWORD = 32
        DW_EXPORTER_PASSWORD = 32
        DB_ENC_PASSPHRASE = 32
    }) `
    -RequiredVariables @('POSTGRES_ADMIN_PASSWORD', 'WAREHOUSE_DB_PASSWORD', 'DW_EXPORTER_PASSWORD', 'DB_ENC_PASSPHRASE')
```

Bash:

```sh
bash scripts/generate-sops-secrets.sh services/warehouse/secret.sops.env POSTGRES_ADMIN_PASSWORD=32 WAREHOUSE_DB_PASSWORD=32 DW_EXPORTER_PASSWORD=32 DB_ENC_PASSPHRASE=32
bash scripts/validate-sops-secrets.sh services/warehouse/secret.sops.env POSTGRES_ADMIN_PASSWORD WAREHOUSE_DB_PASSWORD DW_EXPORTER_PASSWORD DB_ENC_PASSPHRASE
```

The `op://` reference is a placeholder. Both helpers fill only values that are
exactly `GENERATE` and preserve existing values; rotation is manual. Rotating
`POSTGRES_ADMIN_PASSWORD`, `WAREHOUSE_DB_PASSWORD`, or `DW_EXPORTER_PASSWORD`
also requires `ALTER ROLE` in the database, because the hook does not run
again. `DW_MCP_PASSWORD` needs no manual step: `warehouse-db-roles` re-applies
it on every deploy. Store `DB_ENC_PASSPHRASE` recovery access independently of
the NAS.

## Persistent State

| Host path                                | Container path                                | Classification and recovery                                                                                   |
| ---------------------------------------- | --------------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| `./backups/db-backup`                    | `/backup` in `warehouse-db-backup`            | GPG-encrypted dumps with SHA1 sidecars; 48-hour local retention                                               |
| `./config/initdb/10-warehouse-roles.sql` | `/docker-entrypoint-initdb.d/...` (read-only) | Git-tracked role bootstrap; never chowned                                                                     |
| `./config/pg_hba.conf`                   | `/etc/postgresql/pg_hba.conf` (read-only)     | Git-tracked client authentication policy; never chowned                                                       |
| `./config/roles`                         | `/sql` in `warehouse-db-roles` (read-only)    | Git-tracked, re-runnable role sync; never chowned                                                             |
| `./data/postgres`                        | `/var/lib/postgresql`                         | **Database**; covered by `warehouse-db-backup` and the vm-pool ZFS snapshot, replication, and off-site layers |

The database is the source of truth for history. Raw export files that later
loaders ingest are reproducible only while the owner keeps them, so the
database must be backed up regardless. Storage-layer coverage of the child
dataset is not yet verified on the host.

## Database Backup

| Property               | Configuration                                                                                                              |
| ---------------------- | -------------------------------------------------------------------------------------------------------------------------- |
| Image                  | Digest-pinned `docker.io/nfrastack/db-backup:4.9.2`                                                                        |
| Execution              | `backup01-now now`; `MODE=MANUAL`, `MANUAL_RUN_FOREVER=FALSE`; internal scheduling, monitoring, and notifications disabled |
| Cadence                | Every DCCD deployment that starts the stack; no in-container timer                                                         |
| Source                 | Database `warehouse` via `pg_dump` as role `warehouse` over `warehouse-backend`                                            |
| Compression / checksum | ZSTD / SHA1 sidecar                                                                                                        |
| Encryption             | GPG using `${DB_ENC_PASSPHRASE}`                                                                                           |
| Retention              | `DEFAULT_CLEANUP_TIME=2880` minutes (48 hours)                                                                             |
| Output                 | `./backups/db-backup`                                                                                                      |
| Dependency             | Healthy `warehouse-db`                                                                                                     |
| Acceptance             | `dccd.backup-jobs=01`; the default `dccd-all` freshness check requires exactly one successful job `01`                     |

Actual frequency follows the host dccd cron. The dump covers one database. It
does not carry cluster-wide roles, passwords, or database-level grants such as
`GRANT CONNECT ON DATABASE`. On restore, the first-init hook recreates
`warehouse`, `dw_exporter`, and the exporter's `CONNECT` grant in the empty data
directory. `warehouse-db-roles` recreates `dw_mcp` and its `CONNECT` grant;
once the dump carries grants to `dw_mcp`, run it after the fresh
`warehouse-db` is healthy and before the dump is restored. Any reader or
loader role added later must be created, and granted `CONNECT`, by re-runnable
migrations before the dump is restored.

Follow [Restore Warehouse](../BACKUP.md#restore-warehouse) to recover a dump.
See [Synthetic Restore Evidence](#synthetic-restore-evidence) for the
2026-12-13 test.

## Synthetic Restore Evidence

On **2026-12-13**, a disposable rootless Podman stack (docker-compose v5.4.0
against the Podman socket) ran this Compose file with synthetic secrets. No
production credentials or data were used.

| Check          | Verified outcome                                                                                                                                                                                                   |
| -------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Fail closed    | `warehouse-init` refused a `GENERATE` sentinel                                                                                                                                                                     |
| Role bootstrap | `warehouse-db` (`postgres:18.7-alpine3.25`, digest `160c9d77…`) initialised; `warehouse` is a non-superuser with `CREATEROLE` that owns the database, and `dw_exporter` is a `pg_monitor` member that cannot write |
| Owner workflow | As `warehouse`, without superuser, created a synthetic `tripit` schema, raw JSONB table, typed view, and reader role                                                                                               |
| Metrics        | `warehouse-db-exporter` reported `pg_up 1` as `dw_exporter`                                                                                                                                                        |
| Backup         | `warehouse-db-backup` exited `0` and wrote `pgsql_warehouse_warehouse-db_<timestamp>.sql.zst.gpg` plus `.sha1`, owned `3139:3139`, mode `0600`                                                                     |
| Artifact       | SHA1 sidecar matched; the dump decrypted with `DB_ENC_PASSPHRASE` and decompressed with ZSTD                                                                                                                       |
| Restore        | Restored as `warehouse` into a freshly initialised data directory; rows, the view, and the table and schema grants were reproduced                                                                                 |

**Finding:** a single-database dump does not carry cluster-wide roles or
database-level grants (`GRANT CONNECT ON DATABASE`). The init hook recreates
`warehouse`, `dw_exporter`, and its `CONNECT` grant. Roles added later must come
from re-runnable migrations, applied after the fresh `warehouse-db` is healthy
and before the dump is restored, followed by their `CONNECT` grants. The
[restore procedure](../BACKUP.md#restore-warehouse) includes this step.

Not exercised: a TrueNAS host deployment, DCCD `-B` backup confirmation, and
the Alloy scrape.

## Upgrade Notes

- **PostgreSQL minor versions:** Renovate bumps the digest-pinned tag; minor
    releases restart on the same data directory.
- **PostgreSQL major versions:** there is no `pgautoupgrade` one-shot, the
    same as Paperless-ngx. Data is already mounted at the parent
    `/var/lib/postgresql`, as the
    [Postgres 18+ volume layout](../DATABASE-UPGRADES.md#volume-mount-layout-postgres-18)
    requires, so the one-time flat-layout migration does not apply. The
    [routine upgrade](../DATABASE-UPGRADES.md#routine-upgrade-eg-18x-19x) assumes
    an upgrade one-shot; a major bump here needs a reviewed change that adds
    one as that section describes, or a dump and restore through
    [Restore Warehouse](../BACKUP.md#restore-warehouse). Take and verify a fresh
    backup first.
- **Backup image:** keep nfrastack on `4.x`; see the
    [v4 compatibility constraint](../BACKUP.md#v4-compatibility-constraint).
- **Role bootstrap:** editing `10-warehouse-roles.sql` affects only a fresh
    data directory. Apply role changes to an existing database through a
    reviewed, re-runnable migration so a restore can recreate them.
- **Role sync:** `config/roles/20-dw-mcp.sql` runs on every deploy, so edits
    to `dw_mcp` apply on the next deploy. Keep it idempotent.
- **Traefik TCP transport:** if a later Traefik release adds ALPN to the TCP
    servers transport, re-encrypting the Traefik to PostgreSQL hop can be
    reconsidered; see [TLS Ends at Traefik](#tls-ends-at-traefik).

## Rollout After Merge

<!-- dprint-ignore -->
!!! warning "Prepare the secrets and CA certificate before merging"
    The owner must replace the four `GENERATE` sentinels in `secret.sops.env`
    using the commands under [Secrets](#secrets), add `DOMAINNAME` and
    `DW_MCP_PASSWORD`, and commit the client CA certificate, following
    [Owner Steps](#owner-steps) steps 1 to 4. Otherwise `warehouse-init` fails
    the deployment, or the workstation route fails closed.

On `svlnas`, the aliases must already be sourced from
`/mnt/vm-pool/apps/scripts/aliases.sh`.

1. Pull the merged changes and decrypt secrets:

    ```sh
    dccd-app warehouse
    ```

    The first run reports that the TrueNAS app config directory is missing
    and skips the app. This is expected.
2. Create the `warehouse-backend` network that the warehouse and Alloy share,
    and the `warehouse-frontend` network for Traefik's route:

    ```sh
    dccd-app _bootstrap
    ```

3. Provision the registry-declared account, group, and child dataset:

    ```sh
    cd /mnt/vm-pool/apps
    sudo bash scripts/truenas-prep-app.sh warehouse
    ```

4. In the TrueNAS UI, create a **Custom App named `warehouse`** with this YAML:

    ```yaml
    include:
      - /mnt/vm-pool/apps/services/warehouse/compose.yaml
    services: {}
    ```

5. Run the full deployment:

    ```sh
    dccd-all
    ```

6. First-run checks:
    - `warehouse-db` is healthy.
    - `warehouse-db-roles` exited `0`.
    - `warehouse-db-backup` exited `0` and the `dccd-all` backup check confirms
        job `01`.
    - `up{job="postgres_warehouse"}` is `1` in Grafana Cloud.
    - The workstation connects as `dw_mcp`; see [Owner Steps](#owner-steps)
        step 6.

## Roadmap

<!-- dprint-ignore -->
!!! note "Not yet implemented"
    The items below are planned follow-up changes. None of them is part of
    this stack yet.

1. **Generic loader:** a one-shot that ingests export files dropped in an inbox
    on the NAS into raw JSONB landing tables plus typed SQL views. It runs with
    the DCCD backups through the `dccd.backup=oneshot` label. TripIt is the
    first source.
2. **Untappd and marts:** the Untappd source, plus cross-source views in a
    `mart` schema.
3. **Presentation (optional):** Grafana Cloud through a Private Data Source
    Connect agent limited to a `dw_bi` role on `mart` views, or local
    Grafana OSS.

The workstation route and the `dw_mcp` role are implemented; see
[Workstation Access](#workstation-access). The MCP client configuration lives
in a separate dotfiles change.
