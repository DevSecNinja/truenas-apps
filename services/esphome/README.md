# ESPHome

ESPHome is a system for managing ESP8266/ESP32 microcontrollers through configuration files and building firmware over-the-air.

## Why

ESPHome provides a web-based dashboard for managing, compiling, and flashing firmware to ESP-based IoT devices (sensors, relays, displays). It integrates natively with Home Assistant via its API, allowing zero-config device discovery. Self-hosting keeps the build pipeline local and firmware updates instant.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/esphome/compose.yaml)

## Access

| URL                             | Description                                              |
| ------------------------------- | -------------------------------------------------------- |
| `https://esphome.${DOMAINNAME}` | Web UI (Traefik forward-auth, then Device Builder login) |

## Architecture

- **Image**: [esphome/esphome](https://github.com/esphome/esphome). Since ESPHome 2026.6.0 the default `dashboard /config` command runs the bundled ESPHome Device Builder.
- **Networks**: `esphome-frontend` (Traefik-facing), `iot-backend` (internal IoT communication)
- **Reverse proxy**: Traefik with `chain-auth-esphome@file` middleware (`chain-auth` with `middlewares-esphome-secure-headers`, whose Permissions-Policy allows `usb=(self)` for the Raspberry Pi Pico installer's WebUSB flashing, see [Permissions-Policy](../ARCHITECTURE.md#permissions-policy)). Web Serial and Web Bluetooth are separate features and not restricted.

### Authentication

The Device Builder sits behind two gates:

- **Outer gate**: Traefik `chain-auth-esphome@file` (Forward Auth) protects browser access.
- **Inner gate**: the Device Builder login, enforced only when both `ESPHOME_USERNAME` and `ESPHOME_PASSWORD` are set. It also covers direct access from other containers on the shared `iot-backend` network.

With the login enabled, `/`, `/version`, `/ws` and static assets stay public so the login page loads (WebSocket authentication happens in-band). All other REST endpoints return `401` without a token or Basic credentials. This includes the MCP endpoint (`POST /api/mcp`) that ships with the esphome-device-builder 1.28.1 package bundled in the pinned image. The healthcheck (`curl -sf http://127.0.0.1:6052/`) and the Gatus monitor (expects `200` on `/`) keep working.

Traefik forwards the `Host` header, so no `ESPHOME_TRUSTED_DOMAINS` setting is needed. Home Assistant talks to ESPHome devices over their native API, not the Device Builder, and is unaffected. The MCP endpoint stays out of OpenClaw scope until [#1217](https://github.com/DevSecNinja/truenas-apps/issues/1217) is decided.

### Root Container Exception

ESPHome runs as root because it compiles C++ firmware using platformio at runtime, downloads platform packages from the internet, and manages build artifacts across `/config/.esphome/`. This requires extensive filesystem writes. `read_only` and `user:` are therefore omitted. `cap_drop: ALL` and `no-new-privileges` are still applied.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME` — base domain for Traefik routing
- `ESPHOME_USERNAME`: Device Builder login username. Required together with `ESPHOME_PASSWORD`.
- `ESPHOME_PASSWORD`: Device Builder login password. Required together with `ESPHOME_USERNAME`.

The compose file already loads the decrypted `.env` through `env_file`, so no compose change is needed.

<!-- dprint-ignore -->
!!! warning "Set both or neither"
    Setting only one of `ESPHOME_USERNAME` or `ESPHOME_PASSWORD` makes the Device Builder fail at startup. Until both are set, the Device Builder runs without its own login (Forward Auth is the only gate), as before.

### Device Builder Credentials

On Windows, set both values with PowerShell from the repository root:

```powershell
Invoke-SopsOp -File services/esphome/secret.sops.env -Variable ESPHOME_USERNAME,ESPHOME_PASSWORD
```

The command prompts for each value and writes it SOPS-encrypted to `secret.sops.env`. Use a strong generated password and store the credentials in the password manager. Then deploy as usual.

### Verify the Device Builder Login

After deploying with the credentials set:

1. `docker logs esphome` shows no credential error and no `WARNING: Dashboard is running WITHOUT AUTHENTICATION.` banner.
2. `https://esphome.${DOMAINNAME}` shows the Device Builder login after Forward Auth.
3. The MCP endpoint rejects unauthenticated requests. This command prints `401`:

    ```sh
    docker exec esphome curl -s -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:6052/api/mcp
    ```

4. `docker inspect --format '{{.State.Health.Status}}' esphome` returns `healthy`.
5. The Gatus ESPHome check stays green.

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/esphome` in TrueNAS
2. Set the Device Builder credentials (see [Device Builder Credentials](#device-builder-credentials))
3. Deploy the stack — no TrueNAS service account needed (runs as root)
4. Verify the login (see [Verify the Device Builder Login](#verify-the-device-builder-login))
5. Access the web UI and add your ESP device configurations
6. ESPHome device configs from the previous HA OS install can be copied into `./data/config/`

## Upgrade Notes

ESPHome releases monthly. Review the [changelog](https://esphome.io/changelog/) before upgrading — new versions may change component syntax.

- **2026.6.0**: the default `dashboard /config` command runs the bundled ESPHome Device Builder (the legacy dashboard was removed in 2026.7.0). The Device Builder reads `ESPHOME_USERNAME` and `ESPHOME_PASSWORD` for its login; the legacy bare `USERNAME`/`PASSWORD` variables do not apply. See [Device Builder Credentials](#device-builder-credentials).
