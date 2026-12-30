---
name: new-docker-app
description: >
    Add a new Docker Compose app to the TrueNAS Apps repository following all
    repo conventions. Use when adding a new service, onboarding a new app,
    creating a compose stack, or migrating an app to this repository.
argument-hint: 'Paste the existing compose YAML or describe the app to add'
---

# Add a New Docker Compose App

## When to Use

- Adding a brand-new service to the repository
- Migrating an existing Docker Compose stack into this repo's conventions
- Onboarding an app that was previously managed outside this GitOps workflow

## Prerequisites

Read these references before starting — they define the patterns every compose file must follow:

- [ARCHITECTURE.md](../../../docs/ARCHITECTURE.md) — compose patterns, container security, networking, directory conventions
- [INFRASTRUCTURE.md](../../../docs/INFRASTRUCTURE.md) — UID/GID allocation, storage layout, multi-server deployment
- [BACKUP.md](../../../docs/BACKUP.md) — persistent state classification, database backup sidecar patterns, and the `*-db-backup` freshness convention
- [truenas-apps.json](../../../truenas-apps.json) — add a schema-valid `apps.<name>` entry for each supported TrueNAS-hosted app
- [truenas-apps.schema.json](../../../truenas-apps.schema.json) — required registry fields, account constraints, and validation rules
- [truenas-prep-app.sh](../../../scripts/truenas-prep-app.sh) — idempotent host provisioning driven by the registry

Use the closest existing app in `services/` as a template. When in doubt, model after a simple single-container app like `echo-server` or a multi-container app like `immich`.

### Upstream Maintenance and Adoption Gate

Before approving any imported image, follow
[Upstream Dependency Maintenance](../../../docs/ARCHITECTURE.md#image-selection-upstream-dependency-maintenance).
Review every app, sidecar, init, and build-stage/base image, not only the
main application:

- [ ] Check language/framework/runtime and base-image/OS dependency coverage
      through Renovate, Dependabot, or an equivalent documented effective process.
- [ ] Trace recent merged dependency updates through tests, releases, and
      rebuilt images. Bot configuration alone, repo pinning, or a fresh tag
      does not prove fixes reached the artifact.
- [ ] Inspect published maintenance, security reporting/disclosure, supported
      version, and EOL policies; record gaps.
- [ ] Inspect a current scan and SBOM/package inventory for the exact candidate
      digest and platform. Verify affected/fixed versions and investigate
      applicability, reachability, and exploit prerequisites.
- [ ] Record dated evidence links, **well maintained / partial / unknown /
      unmaintained**, confidence, and the adoption decision in the service
      README or linked review. Absence of a bot alone is not evidence of neglect.
- [ ] Block known fixable relevant HIGH/CRITICAL findings unless an explicit
      reviewed exception meets the policy's narrow scope, evidence, approval,
      and expiry requirements. Do not substitute a global zero-CVE demand or
      runtime-test success for this assessment.
- [ ] Write any proposed exception with the template in
      [Exception Risk Statements](../../../docs/ARCHITECTURE.md#exception-risk-statements),
      including Impact, Exposure, Reachability, Exploitation, Likelihood and
      Risk. Fill in the approval fields only from the owner's explicit chat
      decision, quoted verbatim with its date; otherwise leave them empty.
- [ ] Keep remediation upstream; do not maintain patched dependency locks or
      forks. Retain a blocked candidate pending upstream fixes rather than
      presenting a deploy-now handoff.

## Procedure

Work through each step in order. Skip any that don't apply.

### Step 1 — Create the compose stack

Create `services/<app>/compose.yaml` following all compose conventions:

- **Image**: Explicit registry prefix (`docker.io/library/...`, `ghcr.io/...`), digest-pinned (`@sha256:...`). No bare image names.
  - **Adoption gate**: Complete the upstream-maintenance prerequisite above. Registry, variant, and tag-only bootstrap conventions do not waive exact-artifact security review.
  - **Prefer Docker Hardened Images (DHI)** when available at `dhi.io/<image>` — check the catalog at <https://hub.docker.com/hardened-images/catalog>. DHI provides hardened base images with signed SBOMs and SLSA Level 3 provenance; still review the exact artifact's vulnerabilities. Confirm the DHI tag declares `LINUX/AMD64` **and** `LINUX/ARM64` on the catalog page before adopting it (svlnas is x86_64; svlazext is arm64). Use the upstream image instead only under the rule in [Docker Hardened Images](../../../docs/ARCHITECTURE.md#image-selection-docker-hardened-images).
  - **Initial commit: tag only, no digest.** Add the image with just the version tag (e.g. `dhi.io/redis:8.6.2-debian13`) and let Renovate add the `@sha256:...` pin in the next run. Renovate's HEAD request to dhi.io receives the multi-arch manifest-list digest only after the image has been republished as multi-arch; if you pin manually from a snapshot that was still single-platform, you'll lock the repo to amd64 and break arm64 hosts. Letting Renovate pin avoids this race.
- **Security**: `read_only: true`, `security_opt: [no-new-privileges:true]`, `cap_drop: [ALL]`, `mem_limit`, `pids_limit: 100`. Add `cap_add` only when provably required — include a comment explaining why.
- **Health check**: Mandatory on every service (required for `--wait` deploys).
- **Init container**: Required when a service uses `user: "UID:GID"` with writable volumes. Use the busybox init pattern from ARCHITECTURE.md. Must only `chown ./data` paths — never `./config` directories.
- **Config volumes**: `./config` directories mounted `:ro`. If runtime writes are needed, copy to `./data` in an init container.
- **Networks**: Create an `<app>-frontend` network. Define it as `external: true` in the compose file. Every network the stack defines sets `enable_ipv6: false` (IPv4-only; `tests/traefik/networks.bats`). A pinned IPAM subnet must come from a block no other compose file or open PR claims ([Fixed Subnets](../../../docs/ARCHITECTURE.md#fixed-subnets); the same test fails on overlaps).
- **Volumes**: Mount `:ro` wherever the container only reads.
- **Shared env**: Reference `../shared/env/tz.env` for timezone.
- **Traefik labels**: Use the appropriate middleware chain (`chain-auth@file`, `chain-no-auth@file`, etc.). Every router on a client entrypoint needs an outer gate: Forward Auth for browsers, with native Pocket ID OIDC inside it where the app supports it. For native clients that cannot pass Forward Auth, prefer a header-secret router (secret from SOPS) or mTLS. Otherwise the owner must approve an exception in `services/traefik/outer-gate-exceptions.yaml` before merge; ask the owner rather than adding one, and never set `approved` or the approval fields yourself (see `docs/ARCHITECTURE.md#outer-gate-policy`). Do **not** add Gatus bypass routers — Gatus uses its own monitoring configuration.
- **Homepage labels**: `homepage.icon` must use the project's official logo: `sh-<name>` (selfh.st) first, then dashboard-icons (`<name>.svg`/`<name>.png`), then the project's own file via an absolute URL pinned to a full commit SHA with a source comment above the label. The logo must stand out on the dark slate theme: use the light/white variant when the default logo is dark or a thin dark glyph (e.g. `sh-changedetection-light`, `sh-mosquitto-light`), and avoid opaque light-coloured square tiles. Check the actual file because `-light`/`-dark` meanings differ between catalogues, and confirm the URL returns HTTP 200. Use `mdi-`/`si-` only when the project has no logo, or when every official mark is unusable on the dark theme (then use a coloured glyph such as `mdi-gauge-#38bdf8` and name the rejected marks in the reason), always with a same-line `# generic-icon: <reason>` comment; `tests/homepage/icons.bats` enforces this. See [Homepage Dashboard Icons](../../../docs/ARCHITECTURE.md#homepage-dashboard-icons).
- **Persistent paths**: Identify every writable volume this service needs. Step 3 requires classifying each one (database, critical mutable file state, regeneratable cache, or external data) and adding backup coverage for any embedded database.

Determine the correct PUID/PGID model for this app (media consumer, media producer, photos, or general — see INFRASTRUCTURE.md). If a new shared PGID group is needed, create the corresponding env file in `services/shared/env/`.

#### Anti-pattern: Hidden image scalars

Keep the complete image reference on a literal `image:` source line. Valid Compose alone is not enough: Renovate 44.149.1's Compose `LineMapper` matches `^\s*image:` and needs the resolved image literal on that same line.

**Rejected:** a top-level scalar anchor hides the literal from Renovate, even though Compose resolves the aliases:

```yaml
---
x-app-image: &app-image docker.io/library/busybox:1.38.0@sha256:fd8d9aa63ba2f0982b5304e1ee8d3b90a210bc1ffb5314d980eb6962f1a9715d

services:
    web:
        image: *app-image
    worker:
        image: *app-image
```

**Supported:** anchor an extension mapping containing `image:` and merge it into each consumer. This preserves one source of truth and a discoverable literal. Renovate supports `x-*` image mappings; its [44.149.1 extraction tests](https://github.com/renovatebot/renovate/blob/44.149.1/lib/modules/manager/docker-compose/extract.spec.ts) include “extract images from fragments”.

```yaml
---
x-app: &app-image
    image: docker.io/library/busybox:1.38.0@sha256:fd8d9aa63ba2f0982b5304e1ee8d3b90a210bc1ffb5314d980eb6962f1a9715d

services:
    web:
        <<: *app-image
    worker:
        <<: *app-image
```

These excerpts demonstrate syntax, not image adoption or a runnable stack.

- Name the extension `x-app`, not `x-app-image`: the current repository scanners match any `image:` substring, so a key ending in `image` feeds the anchor declaration into their image inputs.
- Do not substitute an inline scalar anchor (`image: &app-image ...`). Renovate can discover its literal, but the repository scanners retain anchor and alias tokens. Multiline scalars that move the literal off the `image:` line are unsafe too.
- Prefer an unquoted image reference without an inline comment. [Trivy scanning](../../../scripts/gha-trivy-image-scan.sh) and [image-age checking](../../../scripts/gha-image-age-check.sh) use grep/sed extraction and strip only single quotes; verify quoting or comments with every consumer rather than relying on YAML validity.

Shared environment mapping anchors remain valid; this is not a blanket ban on anchors. Discovery alone does not make commit-SHA tags ordered versions, guarantee derivative-image rebuilds or pin refreshes, or clear the [adoption gate](#upstream-maintenance-and-adoption-gate).

### Step 2 — Create and populate the secrets template

Follow the dedicated [SOPS secrets skill](../sops-secrets/SKILL.md) for key preflight, safe editing, generation, and validation.

Before **every** operation that may access 1Password, follow its
[advance-disclosure requirements](../sops-secrets/SKILL.md#before-every-1password-operation):
show the exact commands (with the key reference redacted), purpose, read-only
1Password scope, local encrypted files created or changed, and privacy
handling. Explain that the prompt grants CLI access broadly, not a
technically restricted per-command grant. This applies to all paths below,
including indirect SOPS key reads and backup-passphrase preflight. A batch
notice must enumerate every possible access and conditional phase before
the helper starts; a changed plan needs a new notice. After a timeout or
failure, show the new exact retry plan, ask whether the user is ready, and
wait before retrying.

Classify every secret before creating the files:

- **Random values**: App-owned passwords, passphrases, and tokens that can be generated locally.
- **User-supplied values**: OAuth credentials, API keys, SMTP credentials, and other values issued or chosen outside this repository.
- **Shared values**: Existing values provided by `services/shared/`; reference the shared secret file instead of generating a duplicate.

Create `services/<app>/secret.sops.env` with every required variable. Set each random variable's initial value to the literal `GENERATE`, then encrypt the file in-place:

```sh
sops -e -i services/<app>/secret.sops.env
```

The encrypted dotenv file must exist before random values are generated. Prefer SOPS-native `SOPS_AGE_KEY_CMD` with 1Password CLI, configured as `export SOPS_AGE_KEY_CMD='op read "op://<vault>/<item>/<field>"'`. Require 1Password Desktop CLI integration to be enabled and the user to be signed in with the app unlocked; never run or print the `op read` result directly. `SOPS_AGE_KEY_FILE` and the standard SOPS key-file locations are optional fallbacks only. Stop and provide actionable setup guidance if SOPS cannot access a usable key or decrypt the template.

Run the bootstrap helper once as part of app creation, passing each random variable and its byte count directly. Do not include user-supplied or shared values:

```sh
bash scripts/generate-sops-secrets.sh services/<app>/secret.sops.env VARIABLE=BYTE_COUNT [VARIABLE=BYTE_COUNT ...]
```

The helper generates a cryptographically secure hexadecimal value only when a requested variable already exists and its decrypted value is exactly `GENERATE`. It preserves every existing non-sentinel value, along with comments, order, and unrelated values. If no sentinel values need generation, it exits successfully without rewriting the file.

This helper is only for generate-once bootstrap. Rotate existing values manually with `sops edit`; never use the helper for rotation or run it concurrently against the same file. Never commit `CHANGE_ME` placeholders for generated secrets. Populate user-supplied values separately through SOPS, and output a summary table that identifies each variable as random, user-supplied, or shared without revealing values.

#### Native Windows PowerShell alternative

From a fresh PowerShell terminal, import the module and call its canonical exported function. This path creates and encrypts the target in one operation, so do not create the target file first:

```powershell
Import-Module .\scripts\SopsSecrets.psm1 -Force

New-SopsEncryptedEnvFile `
    -TargetPath 'services/<app>/secret.sops.env' `
    -AgeKeyReference 'op://<vault>/<item>/<field>' `
    -TemplateValues ([ordered] @{
        DOMAINNAME = 'example.com'
        APP_SECRET = 'GENERATE'
        OPTIONAL_API_KEY = ''
    }) `
    -GeneratedSecrets ([ordered] @{
        APP_SECRET = 36
    }) `
    -RequiredVariables @('DOMAINNAME', 'APP_SECRET')
```

`New-SopsEncryptedEnvFile` is self-contained for a fresh terminal. It resolves SOPS directly or through `mise`, runs idempotent `op signin`, and verifies the authenticated account with `op whoami`. It emits phase logs, but these do not replace the agent's user-visible notice before invocation. Announce the exact helper call and underlying commands: sign-in, account verification, template encryption, the generation count and each variable's SOPS-triggered key read and set, metadata checks, and final validation decrypt/key read. It never prints the `op://` reference, Age identity, or decrypted or generated values.

The function provides these plaintext and failure-safety guarantees:

- Non-secret/static values and literal `GENERATE` sentinels are written only to a temporary template that is always cleaned up.
- Generated random values are passed to `sops set --value-stdin`; they are never written to a plaintext file or placed in process arguments.
- The function refuses to overwrite an existing target, removes a partially created target on failure, and restores prior SOPS environment variables.
- It validates encryption metadata, decrypts only through an in-memory validation pipeline, checks required variables, and rejects unresolved `GENERATE` or `CHANGE_ME` sentinels.

Use the inputs as follows:

- `TemplateValues` must contain only non-secret configuration, empty placeholders for user-supplied values, and literal `GENERATE` sentinels. Populate issued or user-supplied credentials separately with `sops edit`; never place them in the PowerShell command or terminal history.
- `GeneratedSecrets` maps variable names to random byte counts from 16 through 1024. Each name must exist in `TemplateValues` with the value `GENERATE`.

The PowerShell function and Bash helper are alternative bootstrap paths. Choose one and never run both against the same target. Both are generate-once workflows and must not rotate existing secrets. The 1Password parameter set shown above is recommended; the `-AgeKeyFile` parameter set exists only for tests or a controlled fallback.

#### Edit an existing encrypted file

Use `Open-SopsEncryptedFile` from a fresh PowerShell terminal to edit an existing SOPS-encrypted file safely:

```powershell
Import-Module .\scripts\SopsSecrets.psm1 -Force

Open-SopsEncryptedFile `
    -TargetPath 'services/<app>/secret.sops.env' `
    -AgeKeyReference 'op://<vault>/<item>/<field>'
```

The function resolves SOPS, runs idempotent `op signin`, verifies the authenticated account with `op whoami`, and emits phase logs. Before invoking it, announce those commands, the `sops edit` command and its SOPS-triggered key read, the local encrypted target to be changed, and the metadata checks. Runtime logs do not replace this advance notice. It never prints the key reference or decrypted values.

By default, it sets `SOPS_EDITOR='code --wait'`. SOPS opens a temporary plaintext editor file outside the repository in VS Code, waits for it to be saved and closed, and then re-encrypts the target. Disclose this temporary file; editing is not entirely in-memory. Save and close the temporary VS Code tab or window to let SOPS finish; do not edit the ciphertext file directly. Plaintext is not written to the repository.

The function verifies encryption metadata before and after editing, restores the previous SOPS and editor environment variables, and supports `-WhatIf`. Use `-EditorCommand` to override VS Code when necessary. The `-AgeKeyFile` parameter set is available only for tests or a controlled fallback; 1Password and VS Code are recommended.

#### Add generated values to an existing encrypted file

Use `Add-SopsGeneratedEnvSecret` when an already-encrypted app secret file needs one or more missing generated values added later, such as `DB_ENC_PASSPHRASE` after adding a backup sidecar:

```powershell
Import-Module .\scripts\SopsSecrets.psm1 -Force

Add-SopsGeneratedEnvSecret `
    -TargetPath 'services/<app>/secret.sops.env' `
    -AgeKeyReference 'op://<vault>/<item>/<field>' `
    -GeneratedSecrets ([ordered] @{
        DB_ENC_PASSPHRASE = 36
    }) `
    -RequiredVariables @('DOMAINNAME', 'DB_ENC_PASSPHRASE')
```

Despite the singular cmdlet noun, `GeneratedSecrets` is an ordered map and can contain multiple variables. Its values are random byte counts from 16 through 1024. The target must already be SOPS-encrypted. Use the recommended `AgeKeyReference` parameter set; use `-AgeKeyFile` only for tests or a controlled fallback.

Before invoking it, show the exact helper call and enumerate metadata checks,
`op signin`, `op whoami`, the initial SOPS decrypt/key read, each variable's
conditional sentinel-add and generated-value set/key reads, and final
validation decrypt/key read before encrypted-file replacement. State the
maximum generation count and the branch that preserves existing values
without rewriting ciphertext. Include the temporary encrypted working file;
the module's logs alone are not advance disclosure.

The function:

- Performs the 1Password fresh-terminal preflight and logs why each key access occurs.
- Decrypts only in memory, copies the ciphertext to a temporary encrypted working file, adds an encrypted `GENERATE` sentinel for each missing key, fills it through `sops set --value-stdin`, validates the result, and atomically replaces the original.
- Preserves existing non-sentinel values and refuses rotation: requested existing values are not changed. An idempotent rerun does not rewrite ciphertext.
- Restores prior SOPS environment variables and deletes temporary ciphertext, including on failure.
- Never prints key references or decrypted or generated values.

### Step 3 — Classify persistent state and add a database backup sidecar

For every persistent volume declared in Step 1, classify each path as one of:

- **Database** — an embedded or external data store with its own consistency semantics (WAL, transactions). A raw filesystem snapshot mid-write carries non-zero corruption risk without engine cooperation.
- **Critical mutable file state** — hand-authored or generated files that are expensive or impossible to reconstruct (device pairings, credentials, UI-authored configuration) but are not a formal database engine.
- **Regeneratable cache** — safe to lose; rebuilt automatically or holds low-value history/log data.
- **External/media data** — large media/library content stored outside `./data` (typically on `archive-pool`), already covered by the archive-pool Cloud Sync tasks.

Record the classification for every persistent path in the service's README (Step 7) and, for any embedded database, in `docs/BACKUP.md`'s Persistent State Inventory (Step 6).

**Every stateful database needs an application-consistent backup sidecar** (existing v4 patterns use `tiredofit/db-backup` or `nfrastack/db-backup` 4.9.2) unless a reviewed exception explains why ZFS snapshots alone are sufficient. The nfrastack upstream project is actively maintained, but its 4.9.2 v4 compatibility artifact is unsupported; compatibility is not adoption clearance, and Pocket ID's backup-only exception does not cover other stacks. An exception must be written down — in the service's README and in `docs/BACKUP.md`'s Persistent State Inventory — never left implicit or silently skipped.

When a sidecar is required:

- Follow an existing sidecar pattern (e.g. `services/memos/compose.yaml`, `services/gatus/compose.yaml`) — `MODE=MANUAL`, `MANUAL_RUN_FOREVER=FALSE`, `DEFAULT_COMPRESSION=ZSTD`, `DEFAULT_CHECKSUM=SHA1`, `DEFAULT_ENCRYPT=TRUE`, `DEFAULT_ENCRYPT_PASSPHRASE=${DB_ENC_PASSPHRASE}`, `DEFAULT_CLEANUP_TIME=2880` (48-hour retention).
- Output encrypted dumps to `./backups/db-backup` — never `./data` or `./config` — so they are picked up by the dccd freshness check and the existing Cloud Sync layers.
- Name the container `<app>-db-backup`. `dccd.sh -B` (enabled by default via `dccd-all`) discovers sidecars by this `*-db-backup` naming convention and fails the deploy if one exits non-zero or its last successful run is stale (> 48 hours).
- Add `DB_ENC_PASSPHRASE` to `services/<app>/secret.sops.env` as a random, app-owned secret — never share a passphrase across apps.
- Add the new sidecar to the `Covered Databases` table in `docs/BACKUP.md` (Step 6). Write the app-specific restore runbook in the service's README "Database Backup" section (Step 7), and link from it to the engine-generic steps in `docs/BACKUP.md`'s Restore a Database Dump section (e.g. SQLite, PostgreSQL, MongoDB). Only edit that section when the engine-generic procedure itself changes.
- Exercise the backup and restore path with a representative synthetic test before merging: seed a throwaway record, run the sidecar once, decrypt/decompress the dump, and restore it into a scratch instance of the same engine. The weekly `backup-restore-test` CI job only proves the generic `tiredofit`/`nfrastack` workflow — it does not substitute for validating this app's specific schema/data on first adoption.
- End the final response for this app with an honest status report, not a claim of production deployment. Cover, in order: (1) the backup behavior actually implemented in the compose file (sidecar image, cadence, compression/checksum/encryption, retention, output path); (2) the synthetic backup/restore evidence actually obtained during this change — the seed/backup/decrypt/restore result from the bullet above, or an explicit statement that it has not yet been run; (3) the exact post-merge operator deployment/run steps required (e.g. `dccd-app <app>`, then `dccd-all`) so the sidecar executes at least once on the target host; and (4) a link to the documented restore path. Only describe the sidecar as "deployed" or "running successfully in production" when there is actual host evidence for that specific run (e.g. a real `docker compose`/`dccd.sh -B` log, exit code, or operator confirmation from the target host) obtained during this session — before that evidence exists, describe it as implemented and validated in a synthetic test, pending the operator's post-merge deployment.

#### SOPS/1Password prerequisite for the backup passphrase

`DB_ENC_PASSPHRASE` (and any other generated backup-encryption secret) must go through the same preflight as every other generated secret — never plaintext, never a placeholder:

Apply the Step 2 advance-disclosure and retry requirements before every
1Password-capable operation below, including a decryption smoke test against
another app's file; name that file in the plan before accessing it.

1. Confirm the 1Password CLI integration is enabled and the vault is unlocked (e.g. `op whoami` succeeds), or confirm the equivalent for whatever identity is configured.
2. Configure `SOPS_AGE_KEY_CMD` (preferred) — e.g. `export SOPS_AGE_KEY_CMD='op read "op://<vault>/<item>/<field>"'` — or another valid SOPS identity (`SOPS_AGE_KEY_FILE` or a standard key-file location) if 1Password is not used.
3. Prove decryption works before editing anything, e.g. `sops -d services/<app>/secret.sops.env >/dev/null` (or decrypt an existing app's file as a smoke test) must succeed.
4. Generate `DB_ENC_PASSPHRASE` through an encrypted `GENERATE` sentinel. On Bash, set `DB_ENC_PASSPHRASE=GENERATE` in the encrypted file, then run `bash scripts/generate-sops-secrets.sh services/<app>/secret.sops.env DB_ENC_PASSPHRASE=<byte_count>`. On native Windows, use `Add-SopsGeneratedEnvSecret` from a fresh PowerShell terminal against the already-encrypted target; it adds the encrypted sentinel when the key is missing and fills it through `sops set --value-stdin`. Both paths require the same identity preflight and successful decryption check, and neither may expose plaintext. Never hand-type a passphrase or commit a `CHANGE_ME`/plaintext value.
5. **Stop and report the blocker** if SOPS cannot access a usable key or decrypt the template — do not fall back to an unencrypted secret, a hardcoded value, or skip encryption "temporarily."

### Step 4 — Register the network in Traefik

Add the app's `<app>-frontend` network to `services/traefik/compose.yaml`:

- Add it to the `traefik` service's `networks:` list
- Add the external network definition at the bottom of the file

### Step 5 — Add DNS records

Add the app's subdomain(s) to `services/adguard/config/unbound/conf.d/a-records.conf`, pointing to the correct `${IP_*}` variable for the server it runs on (e.g. `${IP_SVLNAS}` for NAS-hosted apps). Keep entries alphabetically sorted within the Internal or External section.

If unsure what host the app should run on, ask the user.

### Step 6 — Update documentation

Update these files (keep tables alphabetically sorted by app name):

| File | What to update |
| - | - |
| `README.md` | Apps table row, dataset list entry |
| `docs/index.md` | Keep in sync with README.md (plain Markdown only, no HTML) |
| `docs/ARCHITECTURE.md` | Init container table and shared env table rows only (the access model goes in the service README, Step 7) |
| `docs/INFRASTRUCTURE.md` | UID/GID table and shared purpose group table rows only (the storage layout goes in the service README, Step 7) |
| `docs/BACKUP.md` | Covered Databases table row (if a backup sidecar was added in Step 3), or a Persistent State Inventory row (if a documented exception applies instead). The restore runbook goes in the service README, Step 7 |

Do not add per-service sections to the central docs, and do not list or count services in prose. See [Where service documentation goes](../docs-writing/SKILL.md#where-service-documentation-goes).

### Step 7 — Create per-service documentation

Create `services/<app>/README.md` with standard sections:

- Title, description, why this app
- Compose file links
- Access information (URL, auth method)
- Architecture (services, networks, volumes), including the app's access model and storage layout
- Secrets table
- First-run setup
- Upgrade notes (if applicable)
- A "Database Backup" section for any embedded database from Step 3 (cadence, compression, checksum, encryption, retention, output path, app-specific restore runbook) — see `services/memos/README.md` or `services/gatus/README.md` for the expected shape

For a TrueNAS-hosted app declared in `truenas-apps.json`, the first-run setup must document the complete post-merge rollout in Step 11. Use the helper command instead of manual group, user, or dataset instructions:

```sh
sudo bash scripts/truenas-prep-app.sh <app>
```

Then generate the docs symlink and register the page:

```sh
bash scripts/generate-docs-symlinks.sh
```

Add the entry to the `Services:` section in `mkdocs.yml` in alphabetical order by display name.

### Step 8 — Multi-server setup (if applicable)

If the app will run on a non-TrueNAS server:

1. Add it to the appropriate server in `servers.yaml`
2. If the server also has Traefik, add the frontend network to `services/traefik/compose.<server>.yaml`
3. Re-run `scripts/generate-sops-rules.sh` to update `.sops.yaml` creation rules

### Step 9 — Configure TrueNAS host provisioning

For a TrueNAS-hosted app, add a schema-valid `apps.<app>` entry to
`truenas-apps.json`. Each entry must set:

- `account_name`: the dedicated `svc-app-<app>` user and group
- `account_id`: the unique shared UID/GID in the `3100–3199` per-app range
- `admin_group_member`: whether the TrueNAS administrator needs auxiliary
  membership in the app group

Set `admin_group_member: true` only when the TrueNAS administrator needs access
to app-owned runtime paths. Use `false` for simple apps without that
requirement. The helper reads the entry dynamically, and its supported-app
usage output is generated from the registry keys; do not maintain a separate
supported-app list.

Do not add registry entries for apps deployed to non-TrueNAS hosts. If a
TrueNAS-hosted app cannot safely use the helper, document the justified
exception and specify the precise manual account, dataset, ownership,
permission, and other host steps required.

The JSON schema, CI, and Lefthook validate the registry and its service
directory references. Add or update relevant registry and provisioning coverage
under `tests/truenas-prep-app/`, then run the repository's normal test workflow:

```sh
mise exec -- check-jsonschema --schemafile truenas-apps.schema.json truenas-apps.json
task test
```

The host preparation helper requires `jq` on `PATH` to read the JSON
provisioning registry and construct TrueNAS API payloads.

Minimize dependencies in any host-side provisioning logic added for the app.
Before using another external command or library, verify it against the actual
TrueNAS baseline or a documented provisioning path.
Prefer shell built-ins and existing dependencies; reuse `jq` rather than adding
`yq` for this JSON registry. Python may be used when appropriate after
verifying its interpreter and required libraries against the host baseline,
but its standard library does not parse YAML. JSON plus the existing `jq`
dependency avoids adding PyYAML or another package for this helper. Do not
assume that `mise`-managed development or CI tools exist at TrueNAS runtime. An
unavoidable dependency needs an explicit availability check, a documented
installation or provisioning path, and host-level validation; otherwise,
redesign the implementation. Add coverage for the missing-command path when
the dependency is optional or not guaranteed. For this registry, retain the
test proving that it loads when `yq` is absent.

If the helper itself changes, also validate its shell syntax and lint:

```sh
bash -n scripts/truenas-prep-app.sh
mise exec -- shellcheck scripts/truenas-prep-app.sh
```

### Step 10 — Validate

Refresh the [adoption review](#upstream-maintenance-and-adoption-gate) against
the final image digest/platform, including current vulnerability evidence and
any explicit exception. Compose validation and runtime/restore tests do not
replace this gate. If it remains blocked, label the implementation a candidate
and do not proceed to deployment.

Run this static check on an existing approved Docker environment or Docker CI;
it is not a reason to install Docker on macOS:

```sh
docker compose -f services/<app>/compose.yaml config --quiet
```

Warnings about unset env vars (e.g. `DOMAINNAME`) are expected — secrets are decrypted at deploy time. Warnings are fine; errors are not.

For execution evidence, follow the platform-aware
[runtime smoke-testing procedure](../code-testing/SKILL.md#container-runtime-smoke-testing):
prefer Apple `container` on supported Apple-silicon macOS, without installing
Docker/Podman by default. Native tests are not Compose execution or proof of
the target `linux/amd64` image. Separately verify Docker/TrueNAS semantics on
Docker CI or a disposable Linux Docker host. For stateful databases, require
the representative synthetic backup **and restore** from Step 3 before merge;
static validation, successful startup, and generic backup CI are not substitutes.
Use synthetic secrets only, with no production SOPS or key access in testing.

### Step 11 — Document post-merge host steps

This rollout and its final-response contract apply only after the adoption
gate is cleared. For a blocked candidate, report the blocker and upstream
remediation requirement instead of a deploy-now command sequence. Any retained
future rollout instructions must prominently say **do not execute** until
the gate is cleared.

For an app declared in `truenas-apps.json`, document this complete rollout for
the operator on `svlnas`. The aliases must already be sourced from
`/mnt/vm-pool/apps/scripts/aliases.sh`.

1. Pull the merged changes and decrypt SOPS files while limiting the first pass
   to the new app:

   ```sh
   dccd-app <app>
   ```

   Because the TrueNAS Custom App does not exist yet, dccd will report that its
   TrueNAS app config directory is missing and skip deployment. This is expected
   during onboarding. Do not run `dccd-all` first: Traefik may already reference
   the new frontend network before its Custom App and network exist.
2. From the updated TrueNAS checkout, provision the registry-declared account,
   group, and child dataset:

   ```sh
   cd /mnt/vm-pool/apps
   sudo bash scripts/truenas-prep-app.sh <app>
   ```

   The helper preserves the checked-out files while creating the child dataset.
3. In the TrueNAS UI, create a Custom App named `<app>` with:

   ```yaml
   include:
     - /mnt/vm-pool/apps/services/<app>/compose.yaml
   services: {}
   ```

4. Run the canonical final deployment:

   ```sh
   dccd-all
   ```

   This force-deploys all TrueNAS apps in the normal order, includes the new app
   and dependent integrations such as AdGuard and Traefik, decrypts secrets, and
   runs the default backup freshness check.
5. Complete the application-specific first-run setup and verify health and
   access.

#### Final-response contract

After completing a new TrueNAS app implementation, always end the final user
response with this rollout as a concise, command-oriented operator handoff.
The `<app>` tokens in this skill are drafting placeholders only. Resolve every
one to the app's actual registry key in the delivered response, including in
headings, commands, the Custom App name, paths, and YAML. Do not leave `<app>`
or any other placeholder for the operator to edit.

The final handoff must contain, in order:

1. A standalone `sh` block containing `dccd-app <app>`.
2. A standalone `sh` block containing:

   ```sh
   cd /mnt/vm-pool/apps
   sudo bash scripts/truenas-prep-app.sh <app>
   ```

3. A separately labeled **TrueNAS Custom App name** set to `<app>`.
4. A standalone, copy-paste-ready `yaml` block containing:

   ```yaml
   include:
     - /mnt/vm-pool/apps/services/<app>/compose.yaml
   services: {}
   ```

   This block is the TrueNAS Custom App definition that includes the tracked
   Compose file. Do not output the service's full `compose.yaml`.
5. A standalone `sh` block containing `dccd-all`.
6. The concrete application-specific first-run actions, then health and access
   verification. Do not use a generic first-run placeholder. For Memos, for
   example, instruct the operator to create the first account and configure
   the access and registration policy.

The delivered blocks must already contain the actual app name and be safe to
paste without editing. Do not add raw `git pull` or raw `dccd.sh` commands
unless troubleshooting or explicitly requested.

Do not replace this sequence with raw `git pull`, raw `dccd.sh` invocations, or
an improvised series of targeted deployments unless troubleshooting or
explicitly requested. Do not attempt to run the helper from the development
worktree or duplicate its group, user, dataset, or directory setup as manual
instructions.

Only for a justified TrueNAS exception that cannot safely use the helper, output
the reason and precise manual host steps. Do not claim that an undeclared app is
supported. Non-TrueNAS apps must not be added to the registry or given this
TrueNAS rollout.

## Checklist

Use this as a final review before committing:

- [ ] `compose.yaml` follows all security conventions (read_only, no-new-privileges, cap_drop, mem_limit, pids_limit)
- [ ] Every container has a health check
- [ ] Init container uses busybox pattern and only chowns `./data`
- [ ] `./config` volumes are mounted `:ro`
- [ ] Image is digest-pinned with explicit registry prefix
- [ ] [Image discoverability](#anti-pattern-hidden-image-scalars) is verified: Renovate extraction **and update application**, clean repository scanner inputs, and equality between the source literal and every resolved image alias before and after updates; an anchor-only refactor leaves resolved service images unchanged
- [ ] `secret.sops.env` is encrypted
- [ ] Random variables used encrypted literal `GENERATE` sentinels as part of the selected Bash or PowerShell workflow
- [ ] Random secrets were generated once; no generated value uses a `CHANGE_ME` placeholder
- [ ] User-supplied and shared values were excluded from helper arguments
- [ ] Existing secrets were not rotated by the helper
- [ ] Every persistent path is classified (database, critical mutable file state, regeneratable cache, or external data)
- [ ] Every embedded database has an application-consistent backup sidecar, or a documented, reviewed exception in the service README and `docs/BACKUP.md`
- [ ] Backup sidecar writes encrypted, ZSTD-compressed, SHA1-checksummed dumps to `./backups/db-backup` (never `./data`/`./config`) with 48-hour retention
- [ ] Backup sidecar container is named `<app>-db-backup` for the `dccd.sh -B` freshness check
- [ ] `DB_ENC_PASSPHRASE` (or equivalent) was generated via the SOPS/1Password preflight — 1Password CLI authenticated/unlocked, a valid SOPS identity confirmed, decryption proven before editing, and the encrypted `GENERATE` workflow completed with `scripts/generate-sops-secrets.sh` or `Add-SopsGeneratedEnvSecret`, never plaintext or a placeholder
- [ ] `docs/BACKUP.md` Covered Databases table row is added (or a Persistent State Inventory row records the reviewed exception), and the app-specific restore runbook is in the service README
- [ ] A representative synthetic backup/restore test was performed and confirmed before merge
- [ ] Final response reports the backup sidecar's implemented behavior, synthetic restore evidence, required post-merge deployment/run steps, and restore-doc link — without claiming production deployment or a successful run unless actual host evidence exists
- [ ] Traefik network and labels are configured
- [ ] Homepage icon uses the project logo (light variant on the dark theme) or a `# generic-icon:` reason
- [ ] DNS A-record is added
- [ ] README.md, docs/index.md, ARCHITECTURE.md, INFRASTRUCTURE.md, BACKUP.md are updated
- [ ] Per-service README.md is created with docs symlink, including a Database Backup section for any embedded database
- [ ] mkdocs.yml nav is updated
- [ ] TrueNAS-hosted app has a schema-valid `truenas-apps.json` entry, or an unsupported exception is explicitly justified with precise manual host steps
- [ ] Post-merge rollout starts with `dccd-app <app>` and documents the expected missing TrueNAS config skip
- [ ] Post-merge rollout runs `truenas-prep-app.sh <app>` from the updated TrueNAS checkout
- [ ] Post-merge rollout creates the named TrueNAS Custom App with the absolute compose include
- [ ] Post-merge rollout finishes with `dccd-all` before application-specific setup
- [ ] Final response ends with the complete, command-oriented TrueNAS operator handoff
- [ ] Final handoff resolves every placeholder to the actual app name in commands, paths, the separately identified Custom App name, and YAML
- [ ] Final handoff provides standalone, copy-paste-ready Custom App YAML rather than the full service Compose file
- [ ] Final handoff states concrete app-specific first-run actions after `dccd-all`
- [ ] Registry key, generated helper usage, first-run documentation, and the reported post-merge sequence agree
- [ ] Registry schema and service directory validation pass
- [ ] TrueNAS host-side dependencies are guaranteed or explicitly checked, provisioned, documented, and host-validated
- [ ] Tests cover absent optional or non-guaranteed host commands where relevant
- [ ] Relevant registry and provisioning tests are updated and pass
- [ ] Helper syntax and shell lint pass when the helper changes
- [ ] `docker compose config --quiet` passes
