# Echo Server

Echo Server is an HTTP echo service that reflects request headers, body, and connection details back to the caller. It's used for testing and debugging Traefik routing, middleware chains, and TLS configuration.

## Why

When troubleshooting reverse proxy issues — wrong headers, broken middleware chains, or TLS misconfigurations — you need a service that simply echoes back what it received. Echo Server provides exactly that, with zero configuration. Point Traefik at it and inspect the response to verify your routing rules work as expected.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/echo-server/compose.yaml)

## Access

| URL                          | Description                          |
| ---------------------------- | ------------------------------------ |
| `https://echo.${DOMAINNAME}` | Echo endpoint (Traefik forward-auth) |

## Architecture

- **Image**: [mendhak/http-https-echo](https://github.com/mendhak/docker-http-https-echo)
- **User/Group**: `3104:3104` (`svc-app-echo`)
- **Networks**: `echo-server-frontend` (Traefik-facing)
- **Reverse proxy**: Traefik with `chain-auth@file` middleware
- **Stateless**: No persistent volumes, no init container
- **Logging**: `LOG_IGNORE_PATH=.*` stops the per-request JSON dump of all headers and the decoded JWT. [Vector](vector.md) ships container stdout to the local [VictoriaLogs](victoria.md), so without it every session cookie and bearer token sent to Echo Server would be stored there. The one-line access log per request remains.

## Decoding the Forward Auth Session Token

[Traefik Forward Auth](traefik-forward-auth.md) keeps the session in a signed JWT cookie named `_forward_auth_home_main`: the `COOKIE_NAME_PREFIX` plus `_` and the portal name `main`. The compose file sets `JWT_HEADER=Authorization`, so Echo Server decodes a token sent as `Authorization: Bearer <token>` and returns its header and claims in the `jwt` field of the response. The image only decodes the token. It does not check the signature or the expiry.

> [!WARNING]
> The token is a live session credential. Anyone who has it is signed in as you until it expires. Never paste it into jwt.io or any other website, and keep it out of chats, issues and shell history.

Copy the cookie value from the browser developer tools (cookies for `echo.${DOMAINNAME}`), set `$DOMAINNAME` to the base domain, then run in PowerShell 7:

```powershell
$t = Read-Host -MaskInput -Prompt "Session token"
curl.exe -s -b "_forward_auth_home_main=$t" -H "Authorization: Bearer $t" "https://echo.${DOMAINNAME}/" |
    ConvertFrom-Json | Select-Object -ExpandProperty jwt | ConvertTo-Json -Depth 5
Remove-Variable t
```

The cookie authenticates the request through `chain-auth`; the `Authorization` header is the copy that gets decoded. If the browser shows chunk cookies (`_forward_auth_home_main_1`, `_2`, ...), the session was split: also send each chunk cookie with `-b`, and use the base value followed by the chunks in order as the bearer token.

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME` — base domain for Traefik routing

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/echo-server` in TrueNAS
2. Create a `svc-app-echo` group (GID 3104) and user (UID 3104) on the TrueNAS host
3. Deploy — visit `https://echo.${DOMAINNAME}` to see the echoed request details

## Upgrade Notes

No special upgrade procedures. Stateless container. Image updates are managed by Renovate.
