# Mosquitto

Eclipse Mosquitto is a lightweight open-source MQTT broker, widely used for IoT messaging.

## Why

MQTT is the standard messaging protocol for IoT devices. Mosquitto provides a reliable, low-overhead broker that connects Home Assistant, ESPHome devices, Frigate, wmbusmeters, and other IoT services on the internal `iot-backend` Docker network. Self-hosting keeps all IoT traffic local with no cloud dependency.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/mosquitto/compose.yaml)

## Access

| Port | Protocol | Bound to                         | Description                                                                                       |
| ---- | -------- | -------------------------------- | ------------------------------------------------------------------------------------------------- |
| 1883 | MQTT     | All container interfaces         | Published to the LAN and reachable on `iot-backend`. Username and password required               |
| 1884 | MQTT     | `127.0.0.1` inside the container | Not published. Anonymous clients may only read `$SYS/broker/uptime`; used by the healthcheck only |

Mosquitto has no web UI. Containers on `iot-backend` connect to `mosquitto:1883`; LAN clients connect to port 1883 on the TrueNAS host. Every client on port 1883 must log in with its own user; see [Authentication and ACL](#authentication-and-acl).

## Architecture

- **Image**: `dhi.io/eclipse-mosquitto` (Docker Hardened Image, no shell)
- **Networks**: `mosquitto-frontend` (non-internal bridge, needed to publish port 1883) and `iot-backend` (internal bridge shared with the IoT stack)
- **Reverse proxy**: None. MQTT is not an HTTP service
- **Startup order**: `mosquitto-init`, then `mosquitto-passwd`, then `mosquitto`. Each step waits for the previous one to exit successfully (`service_completed_successfully`)

### Services

| Container          | Image                              | Runs as                                | Role                                                                                                                   |
| ------------------ | ---------------------------------- | -------------------------------------- | ---------------------------------------------------------------------------------------------------------------------- |
| `mosquitto-init`   | `docker.io/library/busybox:1.38.0` | root with only `CHOWN`, `DAC_OVERRIDE` | One-shot: validates the passwords, copies config and ACL to `./data/config`, writes the password file, chowns `./data` |
| `mosquitto-passwd` | `dhi.io/eclipse-mosquitto`         | `3122:3122`                            | One-shot: hashes `./data/config/passwd` in place                                                                       |
| `mosquitto`        | `dhi.io/eclipse-mosquitto`         | `3122:3122`                            | MQTT broker                                                                                                            |

### Init Containers

`mosquitto-init` runs once per deploy with no network and a read-only root filesystem:

1. Checks `MOSQUITTO_HOMEASSISTANT_PASSWORD` and `MOSQUITTO_ZIGBEE2MQTT_PASSWORD`. An empty value, `GENERATE`, `CHANGE_ME` or any character other than a letter or digit makes it exit 1, and the broker does not start.
2. With `umask 077`, copies `config/mosquitto.conf` and `config/acl.conf` into `./data/config`.
3. Writes `./data/config/passwd` as plaintext `user:password` lines, mode `0600`.
4. Chowns `./data` to `3122:3122`. `./config` is mounted read-only and never changed.

`mosquitto-passwd` uses the broker image as `3122:3122` with `network_mode: none`, `read_only: true` and all capabilities dropped. Its entrypoint is `/usr/bin/mosquitto_passwd -U /mosquitto/config/passwd`, which hashes the plaintext file in place. It uses exec form because the image has no shell, and no password appears on a command line. It mounts only `./data/config`, read-write.

The broker mounts `./data/config` at `/mosquitto/config` read-only and reads `mosquitto.conf`, `acl.conf` and the hashed `passwd` from there.

### Security

- All three containers set `no-new-privileges`, `cap_drop: ALL` and `read_only: true`; the broker and `mosquitto-passwd` run as `3122:3122`
- `allow_anonymous false`, `password_file` and `acl_file` are global and apply to every listener. Only the loopback listener on port 1884 sets `listener_allow_anonymous true`
- The healthcheck runs `mosquitto_sub -h 127.0.0.1 -p 1884 -t $SYS/broker/uptime`, so it needs no credentials. Port 1884 is not published
- Port 1883 carries plain MQTT without TLS. Passwords cross the LAN and `iot-backend` unencrypted

## Authentication and ACL

`config/acl.conf` grants each user its topics. Everything not listed is denied.

| User                                | Read and write  | Read only              | Write only             |
| ----------------------------------- | --------------- | ---------------------- | ---------------------- |
| anonymous (loopback port 1884 only) | None            | `$SYS/broker/uptime`   | None                   |
| `homeassistant`                     | `zigbee2mqtt/#` | `homeassistant/#`      | `homeassistant/status` |
| `zigbee2mqtt`                       | `zigbee2mqtt/#` | `homeassistant/status` | `homeassistant/#`      |

Zigbee2MQTT owns its base topic and publishes Home Assistant discovery under `homeassistant/#`. Home Assistant drives Zigbee2MQTT, reads discovery and publishes its online status. The `zigbee2mqtt` user is prepared for Zigbee2MQTT, which is planned in [#199](https://github.com/DevSecNinja/truenas-apps/issues/199) and not deployed yet.

### Clients Without a User

wmbusmeters publishes with `mosquitto_pub` without credentials, and Frigate has no MQTT user. The broker refuses both until they get their own user and ACL block, tracked in [#1565](https://github.com/DevSecNinja/truenas-apps/issues/1565). Neither is active today.

### Adding a User

1. Add a password variable to `secret.sops.env`, for example `MOSQUITTO_<NAME>_PASSWORD`, generated with `Invoke-SopsOp -Mode Generate` as in [First-Run Setup](#first-run-setup). Letters and digits only.
2. In `compose.yaml`, under `mosquitto-init`, add the variable to `environment:`, a `check <NAME> "$${<NAME>-}"` line, and a `<name>:%s\n` entry with its argument in the `printf` that writes the password file.
3. Add a `user <name>` block with its `topic` lines to `config/acl.conf`. Grant only the topics the client needs.
4. Deploy, then configure the client with the new user and password.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

| Variable                           | Purpose                                                                                    |
| ---------------------------------- | ------------------------------------------------------------------------------------------ |
| `DOMAINNAME`                       | Base domain (kept for consistency; Mosquitto does not use it)                              |
| `MOSQUITTO_HOMEASSISTANT_PASSWORD` | Password of the `homeassistant` MQTT user. Letters and digits only, 32 random bytes in hex |
| `MOSQUITTO_ZIGBEE2MQTT_PASSWORD`   | Password of the `zigbee2mqtt` MQTT user. Letters and digits only, 32 random bytes in hex   |

`mosquitto-init` rebuilds the password file from these values on every deploy, so `./data/config/passwd` needs no backup. To rotate a password, change the SOPS value, deploy with `dccd-app mosquitto` and update the client. The client is refused until it uses the new value.

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/mosquitto` in TrueNAS
2. Create TrueNAS service account `svc-app-mosquitto` (UID/GID 3122)
3. Generate both passwords on the workstation with the SOPS age key, from the repository root:

    ```powershell
    Set-Location <worktree or checkout>
    mise install
    Invoke-SopsOp -Mode Generate -File services/mosquitto/secret.sops.env -Variable MOSQUITTO_HOMEASSISTANT_PASSWORD=32,MOSQUITTO_ZIGBEE2MQTT_PASSWORD=32
    ```

    Each value is stored as 32 random bytes in 64 lowercase hex characters, which passes the `mosquitto-init` check. Verify that the values are encrypted, then commit the re-encrypted file.
4. Deploy the stack. If `mosquitto-init` exits with `ERROR: mosquitto requires a populated, alphanumeric ...`, fix the named secret and deploy again
5. Read the Home Assistant password: `Invoke-SopsOp -File services/mosquitto/secret.sops.env` opens the decrypted file in VS Code. Copy `MOSQUITTO_HOMEASSISTANT_PASSWORD` and close the file without changes
6. Configure Home Assistant's MQTT integration with broker `mosquitto`, port `1883`, username `homeassistant` and that password

## Upgrade Notes

Mosquitto follows semantic versioning. Review the [changelog](https://mosquitto.org/ChangeLog.txt) before major version upgrades.

Since [#1564](https://github.com/DevSecNinja/truenas-apps/issues/1564) the broker refuses anonymous clients on port 1883. On an existing deployment, generate both passwords before deploying, then reconfigure the Home Assistant MQTT integration with the `homeassistant` user. Clients that still connect anonymously are refused.
