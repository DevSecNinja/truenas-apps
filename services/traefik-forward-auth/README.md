# Traefik Forward Auth

Traefik Forward Auth provides single sign-on (SSO) authentication for Traefik-proxied services. On svlnas it offers two identity providers, Microsoft Entra ID (Azure AD) and [Pocket ID](https://github.com/DevSecNinja/truenas-apps/blob/main/services/pocket-id/README.md). On svlazext it offers Entra ID only.

## Why

Traefik Forward Auth adds a centralized authentication layer for self-hosted services at the reverse proxy level. Services using the `chain-auth@file` middleware (or a `chain-auth-*` variant) get SSO through the `main` portal. This remains in use after the [arr stack retirement](https://github.com/DevSecNinja/truenas-apps/blob/main/docs/RETIRED-SERVICES.md#arr-stack-retirement); retiring those apps does not retire the shared authentication service.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/traefik-forward-auth/compose.yaml)
- [compose.svlazext.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/traefik-forward-auth/compose.svlazext.yaml): Azure external VM override (auth subdomain, cookie prefix, Entra-only config template)

## Access

| URL                          | Description                                                                    |
| ---------------------------- | ------------------------------------------------------------------------------ |
| `https://auth.${DOMAINNAME}` | Auth callback endpoint (no forward-auth on itself — uses `chain-no-auth@file`) |

## Architecture

- **Image**: [italypaleale/traefik-forward-auth](https://github.com/ItalyPaleAle/traefik-forward-auth)
- **User/Group**: `3105:3105` (`svc-app-tfa`)
- **Networks**: `traefik-forward-auth-frontend` (Traefik-facing)
- **Reverse proxy**: Traefik with `chain-no-auth@file` middleware (the auth service itself must not require auth)

### Identity Providers

The `main` portal lists its providers in the config template. A portal with more than one provider shows a provider chooser page before login, so every app behind `chain-auth@file` or a `chain-auth-*` variant offers a choice between Entra ID and Pocket ID on svlnas.

| Template                      | Used on  | Providers                                                                     |
| ----------------------------- | -------- | ----------------------------------------------------------------------------- |
| `config/config.yaml`          | svlnas   | `microsoftEntraID`, `pocketID` (endpoint `https://id.${DOMAINNAME}`, PKCE on) |
| `config/config.svlazext.yaml` | svlazext | `microsoftEntraID` only, so no chooser is shown                               |

```mermaid
flowchart LR
    User["Browser"] --> Traefik["Traefik: chain-auth"]
    Traefik --> TFA["Traefik Forward Auth"]
    TFA --> Chooser["Provider chooser"]
    Chooser --> Entra["Entra ID"]
    Chooser --> Pocket["Pocket ID"]
```

Access restriction for Pocket ID users is done only in Pocket ID. The OIDC client is limited to one allowed user group, so other Pocket ID users cannot sign in. No Traefik Forward Auth `?if=` condition is used. Entra ID access is unchanged.

### Portal Display Name

The sign-in and profile pages show the portal's `displayName` as their title and heading. Without it, Traefik Forward Auth falls back to the portal `name`, which is why the pages used to read "main". Each template sets its own value so the two instances are easy to tell apart:

| Template                      | Used on  | `displayName`      |
| ----------------------------- | -------- | ------------------ |
| `config/config.yaml`          | svlnas   | `Home Lab`         |
| `config/config.svlazext.yaml` | svlazext | `Home Lab (Azure)` |

The svlazext portal has one provider, so it skips the chooser and redirects to Entra ID, but its profile page still shows the display name. Change only `displayName` to rename what users see. The portal `name` stays `main`: it is part of the `/portals/main/...` URLs and `defaultPortal`, so renaming it breaks those links and existing sessions. Changing `displayName` keeps sessions, because the cookie prefix, portal name and signing key stay the same.

<!-- dprint-ignore -->
!!! warning "Pocket ID is a pilot"
    Pocket ID is not approved for production reliance (see the
    [Pocket ID](https://github.com/DevSecNinja/truenas-apps/blob/main/services/pocket-id/README.md) page). It is now a login option for every
    `chain-auth` app. The Pocket ID credentials are required to deploy, even
    for Entra-only users, because the init container fails without them. Once
    running, Entra sign-in does not depend on Pocket ID being reachable (startup
    with Pocket ID down is unverified, see the checks below). Passkeys and
    recovery for Pocket ID stay independent of Traefik Forward Auth because
    `id.${DOMAINNAME}` uses `chain-no-auth@file`.

### Forwarded Identity Headers

The `main` portal sets `headers` explicitly, which replaces the built-in defaults, so all three are listed in `config/config.yaml` (svlnas only; `config.svlazext.yaml` keeps the defaults):

| Header                    | Claim   | Forwarded by Traefik (`authResponseHeaders`) |
| ------------------------- | ------- | -------------------------------------------- |
| `X-Forwarded-User`        | `email` | Yes                                          |
| `X-Forwarded-Displayname` | `name`  | Yes                                          |
| `X-Authenticated-User`    | `sub`   | No, by design                                |

`X-Authenticated-User` is emitted but not forwarded because no app reads it. Every shared chain strips the client copy, so it never reaches a backend. If an app needs it, add it to `authResponseHeaders` in both `middlewares-forward-auth` (`services/traefik/config/rules/middlewares.yml`) and Open Archiver's label-defined `open-archiver-access` middleware.

`X-Forwarded-User` carries the email because Entra ID and Pocket ID return the same value for the same person, so an app that trusts it sees one identity whichever provider was used. Previously this header held a provider-specific user ID. Apps that trust the header (currently [OpenClaw](https://github.com/DevSecNinja/truenas-apps/blob/main/services/openclaw/README.md#trusted-proxy-authentication)) must pair it with an allowlist. Every shared chain runs `middlewares-strip-identity-headers@file` before forward-auth, so a backend only sees identity headers that the forward-auth response set. An app that trusts a header outside the strip list needs it added there, and to `authResponseHeaders` if forward-auth should set it. Traefik deletes request headers with aliasing names on every entry point (`global.aliasHeadersStrategy: delete` in `services/traefik/config/traefik.yml`, see the [Traefik README](https://github.com/DevSecNinja/truenas-apps/blob/main/services/traefik/README.md#key-features)), so only the dash form can reach an app. If a claim is missing from an ID token, the header may be empty, so only use claims present in both providers.

### Served Domains

Both config templates set `server.domains` with one entry for `${DOMAINNAME}`. For DNS hostnames, Traefik Forward Auth only issues and accepts session cookies when the request host equals this domain or is a subdomain of it. Requests for any other hostname get no session and are refused. Without a configured domain it would trust any request hostname. IP-literal hosts are handled separately: Traefik Forward Auth accepts them with a host-only cookie before it checks `server.domains`. For those, the boundary is Traefik routing. Every Traefik router in this repository matches an explicit `Host` under `${DOMAINNAME}`, so a request addressed to an IP literal reaches no app.

`authHost` is the OAuth redirect host and must be the domain or a subdomain of it. It is built from `AUTH_SUBDOMAIN`, so each server has its own:

| Server   | `authHost`               |
| -------- | ------------------------ |
| svlnas   | `auth.${DOMAINNAME}`     |
| svlazext | `auth-ext.${DOMAINNAME}` |

`server.domains` (added in v4.11.0) replaces the deprecated `server.hostname` and `cookies.domain` pair, which cannot be combined with it. The cookie `namePrefix` stays per server. See the upstream [sample config](https://github.com/ItalyPaleAle/traefik-forward-auth/blob/v4.16.0/config.sample.yaml) for all options.

### Config Template Substitution

The config templates (`config/config.yaml` and `config/config.svlazext.yaml`) contain `${VAR}` placeholders for secrets. The `traefik-forward-auth-init` container runs `config/envsubst.sh` at deploy time to substitute values from the per-server SOPS file and writes the processed output to `data/config.yaml`. The main container mounts the processed file read-only.

The init service selects the template with the `TFA_CONFIG_TEMPLATE` environment variable. It defaults to `config.yaml`; `compose.svlazext.yaml` sets it to `config.svlazext.yaml`. An unknown template name fails the init container. Any placeholder left unresolved after substitution also fails the init container, so a missing secret stops the deploy before the main container starts with a broken config.

Per-server overrides set different `AUTH_SUBDOMAIN` and `COOKIE_NAME_PREFIX` values so each deployment has its own cookie scope.

### Services

| Container                   | Role                                                                                                   |
| --------------------------- | ------------------------------------------------------------------------------------------------------ |
| `traefik-forward-auth-init` | One-shot init: chowns `./data` to `3105:3105`, runs envsubst on the selected config template           |
| `traefik-forward-auth`      | SSO authentication service: validates tokens and redirects to the Entra ID or Pocket ID login (svlnas) |

### Multi-Server Deployment

Runs on all servers where Traefik is deployed. Each server uses a compose override to set a unique auth subdomain and cookie name prefix, preventing cookie collisions between instances. svlazext also selects the Entra-only template, because Pocket ID is only offered on svlnas.

## Secrets

Managed via `secret.sops.env` (svlnas) and `secret.svlazext.sops.env` (svlazext). Both are SOPS-encrypted and decrypted to `.env` at deploy time:

| Variable                                                    | svlnas | svlazext | Purpose                                                                  |
| ----------------------------------------------------------- | ------ | -------- | ------------------------------------------------------------------------ |
| `DOMAINNAME`                                                | Yes    | Yes      | Base domain for cookie scoping, redirect URLs and the Pocket ID endpoint |
| `TRAEFIK_FORWARD_AUTH_SECRET`                               | Yes    | Yes      | Session token signing key                                                |
| `AZURE_TENANT_ID`, `AZURE_CLIENT_ID`, `AZURE_CLIENT_SECRET` | Yes    | Yes      | Microsoft Entra ID app registration (one per server)                     |
| `POCKET_ID_CLIENT_ID`, `POCKET_ID_CLIENT_SECRET`            | Yes    | No       | Pocket ID OIDC client "Traefik Forward Auth"                             |

The Pocket ID variables belong only in `secret.sops.env`. Do not add them to `secret.svlazext.sops.env`. If they are missing on svlnas, `traefik-forward-auth-init` fails with an unresolved placeholder error, so add them before the change is deployed.

## First-Run Setup

1. Create the dataset `vm-pool/apps/services/traefik-forward-auth` in TrueNAS
2. Create a `svc-app-tfa` group (GID 3105) and user (UID 3105) on the TrueNAS host
3. Register an Azure AD application and configure redirect URIs
4. Populate the Entra ID credentials in `secret.sops.env`
5. On svlnas, complete the [Pocket ID setup](#pocket-id-manual-setup) and populate the Pocket ID credentials in `secret.sops.env`
6. Deploy and test by visiting any service that uses the `chain-auth@file` middleware

## Pocket ID Manual Setup

These steps are manual and have not been run on a host. Complete them before the change is merged and deployed. Replace `<DOMAINNAME>` with the real base domain. Pocket ID itself must already be running and bootstrapped as described in the [Pocket ID runbook](https://github.com/DevSecNinja/truenas-apps/blob/main/services/pocket-id/README.md#controlled-post-merge-operator-handoff).

**Prerequisite:** the UniFi **DNS Records** UI must have an `id.<DOMAINNAME>` record pointing to `${IP_SVLNAS}` before the first deploy. Containers on Docker's default DNS resolve through the gateway, not Unbound. See [Manual Infrastructure Records](https://github.com/DevSecNinja/truenas-apps/blob/main/docs/INFRASTRUCTURE.md#manual-infrastructure-records).

1. In Pocket ID, create a user group for allowed users, for example `forward-auth-users`, and add only the users who may sign in through Forward Auth.
2. In Pocket ID, create an OIDC client named `Traefik Forward Auth` with these settings:

    | Setting             | Value                                       |
    | ------------------- | ------------------------------------------- |
    | Callback URL        | `https://auth.<DOMAINNAME>/oauth2/callback` |
    | Client type         | Confidential (not public)                   |
    | PKCE                | Enabled                                     |
    | Allowed User Groups | Only the group from step 1                  |

    Use the exact callback URL. Keep the client's access on **Selected user groups** with only that group ticked. **All Users** lets every Pocket ID user sign in. **Selected user groups** with no group ticked denies everyone; new clients start in that mode, so tick the group before the first login ([`IsUserGroupAllowedToAuthorize`](https://github.com/pocket-id/pocket-id/blob/v2.19.3/backend/internal/oidc/authorization_service.go#L938-L952), v2.19.3).
3. Copy the client ID and client secret from the new client.
4. Add both values to the svlnas secret file before merging. Do not use `secret.svlazext.sops.env`:

    ```sh
    sops edit services/traefik-forward-auth/secret.sops.env
    ```

    | Variable                  | Value                     |
    | ------------------------- | ------------------------- |
    | `POCKET_ID_CLIENT_ID`     | Client ID from step 3     |
    | `POCKET_ID_CLIENT_SECRET` | Client secret from step 3 |

5. Merge the change. On svlnas, redeploy the app (the aliases must already be sourced from `/mnt/vm-pool/apps/scripts/aliases.sh`):

    ```sh
    dccd-app traefik-forward-auth
    ```

    Use `dccd-all` to redeploy everything instead.

### Verify

- Open an app URL that uses `chain-auth@file` in a private browser window. The provider chooser appears with Entra ID and Pocket ID.
- Sign in with Entra ID. Access works as before.
- Sign in with Pocket ID as a user in the allowed group. Access works.
- Sign in with Pocket ID as a user outside the allowed group. Access is denied.
- Open `https://auth.<DOMAINNAME>/portals/main/profile` after signing in to see the active session.
- Existing Entra sessions still work without a new login.
- The Gatus entry for Traefik Forward Auth stays green.
- The `traefik-forward-auth` container can reach `https://id.${DOMAINNAME}`. This needs the `id.${DOMAINNAME}` record in the UniFi gateway, because the container uses Docker's default DNS and does not query Unbound. If the Pocket ID callback fails, see [Troubleshooting](#troubleshooting). Also confirm the container still starts when Pocket ID is unavailable, which has not been tested.

### Troubleshooting

#### Callback shows "An internal error occurred"

**Symptom:** after signing in at Pocket ID, the browser lands on `https://auth.<DOMAINNAME>/oauth2/callback?code=...` and shows "Error: An internal error occurred".

**Confirm:**

- The `traefik-forward-auth` container log has a `failed to ...` line that mentions `id.<DOMAINNAME>` and a lookup failure such as `no such host`. Examples are `failed to exchange code for access token` and `failed to retrieve user profile: failed to fetch JWKS`.
- `ping id.<DOMAINNAME>` on the TrueNAS host fails with "Name or service not known".

**Cause:** Traefik Forward Auth calls Pocket ID server-side (OIDC token, JWKS and userinfo) at `https://id.<DOMAINNAME>`. The container has no `dns:` setting, so it resolves through the host resolver, which is the UniFi gateway. The gateway has no record for `id.<DOMAINNAME>` and forwards the query to the public resolver, which returns an empty answer. Unbound already has the record, but Docker's default DNS does not query Unbound.

**Fix:** add `id.<DOMAINNAME>` pointing to `${IP_SVLNAS}` in the UniFi **DNS Records** UI, as described in [Manual Infrastructure Records](https://github.com/DevSecNinja/truenas-apps/blob/main/docs/INFRASTRUCTURE.md#manual-infrastructure-records). Then retry the sign-in. No redeploy is needed unless the old answer is still cached.

**Other causes:**

- Token exchange rejected (`invalid response status code`): check the client secret in `secret.sops.env` and the callback URL registered in the Pocket ID client.
- ID token issuer mismatch: the issuer must be exactly `https://id.<DOMAINNAME>`.

### Rollback

Remove the `pocketID` provider from `config/config.yaml`, or revert the change, and redeploy with `dccd-app traefik-forward-auth`. The portal then has one provider again and the chooser disappears.

## Upgrade Notes

No special upgrade procedures. Image updates are managed by Renovate.
