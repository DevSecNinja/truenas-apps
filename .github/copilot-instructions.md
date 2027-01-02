# Copilot Instructions — truenas-apps

## Repository Overview

This is a **Docker Compose GitOps repository** for a TrueNAS home-lab server. It contains no application source code — only Docker Compose stack definitions, configuration files, shell scripts, and GitHub Actions workflows. Each app under `services/` has a `compose.yaml`, a `secret.sops.env` (SOPS-encrypted secrets), and optional `config/` directories.

## Tool Chain

All linting/formatting tools are managed by **mise** (`.mise.toml`). Always run tools via `mise exec --`:

```sh
mise exec -- dprint check          # Markdown formatting
mise exec -- yamlfmt -lint FILE    # YAML formatting
mise exec -- shellcheck FILE       # Shell linting
mise exec -- shfmt --diff FILE     # Shell formatting
mise exec -- actionlint            # GitHub Actions linting
mise exec -- checkov -d .          # Infrastructure-as-code security
mise exec -- trivy fs --scanners misconfig,secret .
```

If mise tools are not yet installed, run `mise install` first.

## Validation — Always Run Before Committing

Run the full pre-commit suite: `mise exec -- lefthook run pre-commit`

If lefthook is not installed in git hooks, run `mise exec -- lefthook install` first.

### Individual Checks (CI runs all of these on PRs)

| Check              | Command                                                                                       | Scope                     |
| ------------------ | --------------------------------------------------------------------------------------------- | ------------------------- |
| Markdown format    | `mise exec -- dprint check`                                                                   | `**/*.md`                 |
| YAML format        | `find . \( -name '*.yaml' -o -name '*.yml' \) -print0 \| xargs -0 mise exec -- yamlfmt -lint` | `**/*.yaml`, `**/*.yml`   |
| YAML lint          | `mise exec -- yamllint FILE`                                                                  | `**/*.yaml`, `**/*.yml`   |
| Compose validation | `docker compose -f services/<app>/compose.yaml config --quiet`                                | each compose file         |
| Shell lint         | `find . -name '*.sh' -print0 \| xargs -0 mise exec -- shellcheck`                             | `**/*.sh`                 |
| Shell format       | `find . -name '*.sh' -print0 \| xargs -0 mise exec -- shfmt --diff`                           | `**/*.sh`                 |
| Actions lint       | `mise exec -- actionlint`                                                                     | `.github/workflows/*.yml` |
| Actions security   | `mise exec -- zizmor .github/workflows/*.yml`                                                 | `.github/workflows/*.yml` |
| Secrets scan       | `mise exec -- gitleaks detect --redact`                                                       | entire repo               |
| Security scan      | `mise exec -- checkov --skip-download -d .`                                                   | entire repo               |

To auto-fix formatting, replace `--diff` / `check` / `-lint` with the write variant:

- `mise exec -- dprint fmt FILE` (Markdown — also auto-stages)
- `mise exec -- yamlfmt FILE` (YAML — also auto-stages)
- `mise exec -- shfmt --write FILE` (shell)

**Compose validation will emit warnings** about unset env vars (e.g. `DOMAINNAME`). This is expected — secrets are decrypted at deploy time, not in CI. Warnings are fine; errors are not.

## Repository Layout

```
.mise.toml              # Tool versions (dprint, yamlfmt, shellcheck, shfmt, trivy, etc.)
.lefthook.toml          # Pre-commit hooks — runs all linters/formatters
.yamlfmt.yaml           # YAML formatter config
.yamllint.yaml          # YAML linter config (comments/line-length disabled)
.markdownlint.yaml      # Markdown linter config
.shellcheckrc           # ShellCheck config (bash dialect, extra checks enabled)
.editorconfig           # Indent: 2 spaces (4 for .md and .sh), LF line endings
.sops.yaml              # SOPS encryption rule: age key for secret.sops.env files
.gitleaks.toml          # Gitleaks secret-scan allowlist
dprint.json             # dprint config (Markdown plugin only)
trivy.yaml              # Trivy config (skips age.key)
.trivyignore.yaml       # Reviewed, expiring Trivy image-scan ignores (path-scoped)
trivyignore.schema.json # Schema for .trivyignore.yaml (requires impact, likelihood, risk)
image-exposure.yaml     # Host reach and tier overrides for image exposure tiers
image-exposure.schema.json # Schema for image-exposure.yaml
renovate.json           # Renovate config (digest-pinning, grouped Postgres updates)
cog.toml                # cocogitto config (bump hooks, tag prefix)
cliff.toml              # git-cliff config (changelog template and commit groups)

services/
  <app>/
    compose.yaml        # Docker Compose stack definition
    secret.sops.env     # SOPS-encrypted secrets (decrypted to .env at deploy time)
    config/             # App config files (git-tracked, mounted as volumes)
    data/               # Persistent data (gitignored)
    backups/            # Backup data (gitignored)
  shared/
    env/
      tz.env            # Shared timezone env file referenced by all stacks
  traefik/
    outer-gate-exceptions.yaml  # Routes without an outer gate; owner approval only

scripts/
  dccd.sh               # Continuous deployment script (cron-driven on TrueNAS)
  check-outer-gates.mjs     # Dev/CI: every Traefik router needs an outer gate or a recorded exception
  gha-image-age-check.sh    # CI: flags stale container images
  gha-trivy-image-scan.sh   # CI: Trivy vulnerability scan of all images
  image-exposure.sh         # Derives each container's exposure tier per host (JSON)
  gha-image-risk-report.sh  # CI: non-blocking image risk report (KEV/EPSS likelihood)
  check-exception-statements.sh # Lint: README exception blocks state impact, likelihood, risk

docs/
  ARCHITECTURE.md        # Compose patterns, container security, networking, directory conventions
  CONTRIBUTING.md        # Development workflow: Renovate, commits, releases
  INFRASTRUCTURE.md      # Host setup: UID/GID allocation, storage, multi-server deployment
  BACKUP.md              # 3-2-1 backup strategy, DB backup sidecars, persistent state inventory
  DATABASE-UPGRADES.md   # PostgreSQL upgrade procedures (pgautoupgrade)
  DISASTER-RECOVERY.md   # Full rebuild procedures
  RETIRED-SERVICES.md    # Log of retired services with reasoning and last active commit

.github/
  workflows/
    lint.yml             # PR/push CI: dprint, yamlfmt, compose config, checkov,
                         #   actionlint, gitleaks, shellcheck, shfmt, trivy, zizmor
    image-security.yml   # Weekly: stale image detection + Trivy image scans
    labeler.yml          # Auto-labels PRs based on changed paths
    label-sync.yml       # Syncs repo labels from .github/labels.yaml
    release.yml          # Triggered on v* tag push: generates changelog and creates GitHub Release
  skills/
    code-testing/SKILL.md         # Skill for linting, formatting, and security scanning
    new-docker-app/SKILL.md       # Skill for adding a new app
    retire-docker-app/SKILL.md    # Skill for retiring an app
    commit-and-release/SKILL.md   # Skill for commits and releases
    docs-writing/SKILL.md         # Skill for writing documentation
    sops-secrets/SKILL.md         # Skill for safe SOPS secret creation and review
```

## Compose File Conventions (MUST follow)

Read `docs/ARCHITECTURE.md` (compose patterns) and `docs/INFRASTRUCTURE.md` (UID/GID, storage, multi-server) before editing any compose file. Key rules:

- **Images**: Always include explicit registry prefix (`docker.io/library/...`, `ghcr.io/...`). Always digest-pinned (`@sha256:...`). Bare names like `busybox` are forbidden.
- **Image adoption**: Apply [Upstream Dependency Maintenance](../docs/ARCHITECTURE.md#image-selection-upstream-dependency-maintenance) to every imported app, sidecar, init, and build-stage/base image; digest pinning and hardening are not dependency-security approval.
- **Security**: Every container must have `read_only: true`, `no-new-privileges`, `cap_drop: ALL`, `mem_limit`, `pids_limit: 100`. Add `cap_add` only when provably required with a comment explaining why.
- **Health checks**: Mandatory on every service (required for `--wait` deploys).
- **Init containers**: Required when a service uses `user: "UID:GID"` with writable volumes. Use the busybox init pattern from ARCHITECTURE.md. Must only chown `./data` (runtime) paths — **never** chown `./config` (git-tracked) directories.
- **Config volumes**: `./config` directories must always be mounted `:ro`. No container may write to git-tracked config at runtime. If runtime writes are needed, copy to `./data` in an init container.
- **Networks**: Each app gets its own `<app>-frontend` network. Must be added to `services/traefik/compose.yaml`. Every network a compose file defines sets `enable_ipv6: false`: IPv4 `ClientIP` and allowlist rules do not match IPv6 clients (`tests/traefik/networks.bats`). A pinned IPAM subnet must not overlap any other compose network or one claimed in an open PR; the same test fails on overlaps (see [Fixed Subnets](../docs/ARCHITECTURE.md#fixed-subnets)).
- **Trusted proxies**: Pin a fixed `/29` and a static Traefik `ipv4_address` (base + 6, outside an `ip_range` of the lower `/30`) only for apps that use the client IP for security decisions (login rate limits, IP bans, trusted networks, audit logs). Trust exactly that one address in the app, never `true`, a hop count, `172.16.0.0/12` or the whole subnet, and add a test that keeps the setting, Traefik's address and the IPAM in step. Leave other apps on Docker's defaults. Examples: jwt-gate (`172.30.100.158`), changedetection (#1924). See [Trusted Proxies and Static Addresses](../docs/ARCHITECTURE.md#trusted-proxies-and-static-addresses).
- **Changing an existing network**: A PR that changes `enable_ipv6`, IPAM/subnet, `internal` or the driver of a network that already exists must state in its description that the owner pauses scheduled DCCD before merging, and link [Recreating Networks After a Configuration Change](../docs/ARCHITECTURE.md#recreating-networks-after-a-configuration-change). New networks need no such step. See [Changing an Existing Docker Network](../docs/CONTRIBUTING.md#changing-an-existing-docker-network).
- **Router entrypoints and Gatus monitors**: Every Traefik router sets `entrypoints` (without it, a router also attaches to the unauthenticated `monitoring` entrypoint). An `<app>-monitor` router matches only ``Host(...) && Path(`<gatus.url path>`) && Method(`GET`)``; prefer a dedicated health endpoint over `/`. Enforced by `tests/monitoring/routers.bats`. See [Gatus Internal Monitoring Entrypoint](../docs/ARCHITECTURE.md#gatus-internal-monitoring-entrypoint).
- **Outer gate**: Every Traefik router on a client entrypoint needs an outer gate in front of the app's own login: Forward Auth (`chain-auth@file` or a `chain-auth-*` variant), a header secret from the service's SOPS `secret.sops.env`, or a client certificate (mTLS). A route without one requires @DevSecNinja's personal approval recorded in `services/traefik/outer-gate-exceptions.yaml` before merge. Agents never set `status: approved` or fill in the approval fields; ask the owner instead. Enforced by `scripts/check-outer-gates.mjs`; see [Outer-Gate Policy](../docs/ARCHITECTURE.md#outer-gate-policy).
- **Volumes**: Mount `:ro` wherever the container only reads.
- **Shared env**: All stacks reference `../shared/env/tz.env` for timezone.
- **Homepage icons**: Service tiles (`homepage.icon` labels, `services.yaml`) and bookmarks (`bookmarks.yaml`) use the target's official logo: `sh-<name>` (selfh.st) first, then dashboard-icons (`<name>.svg`/`<name>.png`), then the project's own file via an absolute URL pinned to a full commit SHA; a bookmark to a hosted site with no source repository may use the site's own icon URL. The logo must stand out on the dark slate theme: use the light/white variant for dark or thin glyphs (e.g. `sh-mosquitto-light`), avoid opaque light-coloured square tiles, check the actual file because `-light`/`-dark` meanings differ between catalogues, confirm the URL returns HTTP 200, and render the dashboard to look at it. `mdi-`/`si-` icons need a same-line `# generic-icon: <reason>` comment and are allowed only when the project has no logo, when every official mark is unusable on the dark theme (coloured glyph, reason names the rejected marks), or for `settings.yaml` `layout:` group headings (`mdi-<name>-#<tailwind-400-hex>`). `tests/homepage/icons.bats` enforces this. See [Homepage Dashboard Icons](../docs/ARCHITECTURE.md#homepage-dashboard-icons).

### Upstream Dependency Maintenance

- Evaluate language/runtime and base-image/OS dependencies: Renovate,
  Dependabot, or an equivalent documented effective process must be evidenced
  by recent merged updates, tests, releases, and rebuilt images, not merely
  bot configuration.
- Inspect published maintenance/security-reporting/EOL policies and the exact
  digest/platform's scan and SBOM/package inventory. Verify fixed versions
  reached that artifact; a repo pin or fresh tag is not proof.
- Record dated evidence links, confidence, and **well maintained / partial /
  unknown / unmaintained** in the service README or linked review. Do not
  infer neglect solely from the absence of a bot.
- Known fixable relevant HIGH/CRITICAL findings block adoption/rollout unless
  explicitly reviewed and narrowly excepted under the Architecture policy.
  Investigate reachability/applicability; do not impose blind global zero-CVE
  requirements or treat successful runtime tests as security approval.
- Every exception and risk statement states Impact, Likelihood (exposure tier
  from `scripts/image-exposure.sh`, reachability, CISA KEV/EPSS with date) and
  Risk; see
  [Exception Risk Statements](../docs/ARCHITECTURE.md#exception-risk-statements).
  Agents never approve exceptions on their own: they fill in the approval
  fields only from the owner's explicit chat decision, quoted verbatim with
  its date.
- Keep remediation upstream, not in downstream patched dependency locks or
  forks. A blocked implementation remains a candidate; do not provide a
  deploy-now handoff before its adoption gate is cleared.

## TrueNAS Host Script Dependencies

Minimize runtime dependencies in scripts executed directly on TrueNAS:

- Before using a new external command or library, verify it against the actual
  TrueNAS baseline or a documented provisioning path.
- Prefer shell built-ins and existing script dependencies. Reuse `jq` for the
  JSON provisioning registry instead of adding `yq`.
- Python may be used when appropriate after verifying its interpreter and
  required libraries against the TrueNAS baseline. Its standard library does
  not parse YAML; using JSON and the existing `jq` dependency for this helper
  avoids adding PyYAML or another package.
- Never assume that a tool managed by `mise` for development or CI exists on
  the TrueNAS host.
- If an external dependency is unavoidable, add an explicit availability
  check, document how it is installed or provisioned, and validate the script
  on the host. Otherwise, redesign the implementation.
- Test the missing-command path when a dependency is optional or is not
  guaranteed by the host.

The documented `yq` dependency for `dccd.sh -S <server>` is separate: it
applies to non-TrueNAS server mode and is explicitly installed by that server's
provisioning.

**Secrets and sudo audit logging:** TrueNAS 24.10 to 25.10 sudo logs the argv
and environment of every child process of a cron job. Host scripts must never
export secrets or put them on argv: read keys with `read_dotenv_value` into
unexported variables and pass secrets on stdin. See
[Sudo Audit Logging and Secret Hygiene](../docs/INFRASTRUCTURE.md#sudo-audit-logging-and-secret-hygiene).

## Adding a New App

Use the skill at `.github/skills/new-docker-app/SKILL.md` as a checklist. Key steps:

1. Create `services/<app>/compose.yaml` following ARCHITECTURE.md patterns
2. Create `services/<app>/secret.sops.env` listing required secret variables
3. Classify every persistent path (database, critical mutable file state, regeneratable cache, or external data) and add a database backup sidecar for any embedded database — see [Backup and Persistent State Requirements](#backup-and-persistent-state-requirements-mandatory) below
4. Add the app's frontend network to `services/traefik/compose.yaml`
5. Add DNS records to `services/adguard/config/unbound/a-records.conf`
6. Update `README.md` (apps table + dataset list)
7. Update `docs/INFRASTRUCTURE.md` (UID/GID table), `docs/ARCHITECTURE.md` (init container table), and `docs/BACKUP.md` (Covered Databases table or Persistent State Inventory). App-specific sections (access model, storage, restore runbook) go in `services/<app>/README.md`, not the central docs, and prose must not list or count services.
8. Create `services/<app>/README.md` with per-service documentation, including a Database Backup section for any embedded database, then run `bash scripts/generate-docs-symlinks.sh` and add the entry to the `Services:` section in `mkdocs.yml`
9. Validate: `docker compose -f services/<app>/compose.yaml config --quiet`
10. If the app will run on a non-TrueNAS server, add it to the appropriate server in `servers.yaml`
11. If the app runs on a server that also has Traefik, add its frontend network to the Traefik compose override for that server (e.g. `services/traefik/compose.svlazext.yaml`)

### Post-Merge TrueNAS App Rollout (Mandatory)

The rollout and final-response contract below require a cleared image-adoption
gate. For a blocked candidate, report the blocker and upstream remediation
requirement instead; clearly gate any retained future deployment instructions.

For a brand-new TrueNAS Custom App, operator handoffs must use the aliases from `/mnt/vm-pool/apps/scripts/aliases.sh`, which must already be sourced:

1. Run `dccd-app <app>` on `svlnas`. It pulls the merged changes and decrypts SOPS files while limiting deployment to the new app. The first run will report that the TrueNAS app config directory is missing and skip deployment because the Custom App does not exist yet; this is expected.
2. From `/mnt/vm-pool/apps`, run
   `sudo bash scripts/truenas-prep-app.sh <app>` to provision the account,
   group, and child dataset declared in `truenas-apps.json` while preserving
   checked-out files.
3. In the TrueNAS UI, create a Custom App named `<app>` with:

   ```yaml
   include:
     - /mnt/vm-pool/apps/services/<app>/compose.yaml
   services: {}
   ```

4. Run `dccd-all`. This force-deploys all TrueNAS apps in the normal order, applies dependent AdGuard and Traefik changes, decrypts secrets, and runs the default backup freshness check.
5. Complete the app-specific first-run setup and verify health and access.

Do not use `dccd-all` for the first sync: Traefik may already reference the new frontend network before its Custom App and network exist. Do not replace this handoff with raw `git pull`, raw `dccd.sh` commands, or improvised targeted deployments unless troubleshooting or explicitly requested.

#### Final-response contract

After completing any new TrueNAS app implementation, the final response must
end with a concise, command-oriented operator handoff that follows the rollout
above. It must:

- Substitute the app's actual `truenas-apps.json` app key in every command,
  name, path, and YAML value. Never leave `<app>` or another placeholder in
  the delivered response.
- Provide `dccd-app` with the actual app name as the first command.
- Provide `cd /mnt/vm-pool/apps` followed by
  `sudo bash scripts/truenas-prep-app.sh` with the actual app name.
- Identify the **TrueNAS Custom App name** separately as the actual app name.
- Provide a standalone, copy-paste-ready YAML block containing only `include`
  with the absolute tracked Compose path and `services: {}`. This is the
  TrueNAS Custom App YAML, not the contents of the service's `compose.yaml`.
- Provide `dccd-all` as the final deployment command.
- State the concrete app-specific first-run actions after `dccd-all`, followed
  by health and access verification. Do not leave a generic first-run
  placeholder; for example, Memos requires creating the first account and
  configuring its access and registration policy.

Keep this handoff safe to paste. Do not add raw `git pull` or raw `dccd.sh`
commands unless the response is explicitly troubleshooting.

## Backup and Persistent State Requirements (Mandatory)

Full procedure and rationale: `.github/skills/new-docker-app/SKILL.md` (Step 3) and [docs/BACKUP.md](../docs/BACKUP.md).

- **Classify every persistent path** on a new or changed service as one of: database, critical mutable file state, regeneratable cache, or external/media data.
- **Every stateful database needs an application-consistent backup sidecar** (`tiredofit/db-backup` v4, or the maintained `nfrastack/db-backup` 4.9.2 compatibility release) unless a reviewed exception documents why ZFS snapshots alone are sufficient — written down in the service README and `docs/BACKUP.md`, never left implicit.
- Backup sidecars must produce **encrypted** (`DEFAULT_ENCRYPT=TRUE` / GPG), ZSTD-compressed, SHA1-checksummed dumps written to `./backups/db-backup` — never `./data` or `./config` — with 48-hour (`DEFAULT_CLEANUP_TIME=2880`) retention.
- Name the sidecar container `<app>-db-backup`. `dccd.sh -B` (default via `dccd-all`) discovers backups by this `*-db-backup` naming convention and fails the deploy if one exits non-zero or is stale.
- Document app-specific restore steps in the service README and link to the engine-generic steps in `docs/BACKUP.md`.
- Exercise a representative synthetic backup/restore test (seed data → back up → decrypt/decompress → restore into a scratch instance) before merging a new sidecar — the weekly CI job only proves the generic workflow, not this app's schema.
- End the delivered response with an honest status report, not a claim of production deployment: state the backup behavior actually implemented (cadence, compression/checksum/encryption, retention, output path), the synthetic restore evidence actually obtained (or that it has not yet been run), the exact post-merge operator deployment/run steps required (`dccd-app <app>` then `dccd-all`), and a link to the documented restore path. Only say the sidecar "deployed" or "ran successfully" when real host evidence exists for that run; otherwise describe it as implemented and synthetically validated, pending the operator's post-merge deployment.

**SOPS/1Password prerequisite for generated backup secrets** (e.g. `DB_ENC_PASSPHRASE`): confirm the 1Password CLI is authenticated and unlocked (or the equivalent for whatever identity is configured); configure `SOPS_AGE_KEY_CMD` (preferred) or another valid SOPS identity; prove decryption succeeds before editing anything; set the sentinel to `GENERATE` and fill it in with `scripts/generate-sops-secrets.sh`; never commit a plaintext value or a `CHANGE_ME` placeholder; stop and report the blocker if no usable key is available. This matches the general SOPS secret-generation preflight in [Managing SOPS Secrets](#managing-sops-secrets) below.

## Managing SOPS Secrets

Use the skill at `.github/skills/sops-secrets/SKILL.md` when creating, editing, generating, validating, or troubleshooting encrypted dotenv secrets.

## Retiring an App

Use the skill at `.github/skills/retire-docker-app/SKILL.md` as a checklist. Key mechanisms:

- `dccd.sh -R <app>` tears down a single app (server-aware, applies compose overrides)
- Auto-cleanup in `dccd.sh` detects removed service directories after `git pull` and tears down orphaned projects automatically
- Add an entry to `docs/RETIRED-SERVICES.md` with reason and last active commit
- Before the retirement PR is merged, run `destroy-app --dry-run --purge <app>` then `destroy-app --purge --accept-data-loss <app>` on the TrueNAS host (per-item confirmations). Manual dataset and service-account cleanup is the fallback only when the PR is already merged. Record the app's UID/GID in a retained-reservations table in `docs/INFRASTRUCTURE.md` and never reuse them

## Multi-Server Deployment

- **`servers.yaml`**: Maps servers to their apps. Validated by `servers.schema.json`. TrueNAS (svlnas) is listed for SOPS key scoping but deployed via `-t` mode.
- **`-S <server>` flag**: Deploys only apps assigned to a server. Mutually exclusive with `-a` and `-t`. Requires `yq` on PATH.
- **Compose overrides**: `services/<app>/compose.<server>.yaml` files are auto-detected and applied as Docker Compose overrides. Use these for server-specific network lists, labels, or ports.
- **Per-server Age keys**: `.sops.yaml` creation_rules scope decryption access per server. Run `scripts/generate-sops-rules.sh` after changing server-app mappings.
- **`image-exposure.yaml`**: A new server in `servers.yaml` also needs a host entry (`reach` and `reason`) here. `scripts/image-exposure.sh` fails without it.

## Key Gotchas

- **Commit messages**: Follow [Conventional Commits](https://www.conventionalcommits.org) — `type(scope): description` (e.g. `feat(immich): add hardware transcoding`, `fix(traefik): correct TLS options`). Enforced by a `commit-msg` lefthook via `cog verify`.
- **Releases**: Run `cog bump --minor` (or `--patch`) to create a release. It regenerates `CHANGELOG.md` via git-cliff, commits, tags, and pushes. The tag push triggers `release.yml` which auto-creates the GitHub Release. Preview with `cog bump --minor --dry-run`.
- **YAML document start**: All YAML files must begin with `---` (enforced by yamlfmt).
- **Indent**: 2 spaces for YAML; 4 spaces for Markdown and shell scripts (`.editorconfig`).
- **Line endings**: LF only, always end files with a newline.
- **Shell scripts**: Must pass `shellcheck` with the extra checks in `.shellcheckrc` (variable braces, avoid-nullary-conditions, etc.). Format with `shfmt` (4-space indent).
- **GitHub Actions**: All action refs must be pinned to full commit SHAs with a version comment. Must pass `actionlint` and `zizmor`. Pin `DevSecNinja/.github` refs to a release tag SHA with a `# vX.Y.Z` comment, never `# main`: zizmor's online `ref-version-mismatch` audit flags branch comments once the branch moves. Never add `file.yml:NN` ignores to a zizmor config; they drift when a workflow is edited. `tests/workflows/action_pins.bats` enforces both.
- **checkov skips**: Use inline `# checkov:skip=CKV_xxx: reason` comments when a skip is justified.
- **Secrets**: Never commit plaintext secrets. The `.env` files are gitignored. Only `secret.sops.env` (encrypted) is committed.
- **`data/` and `backups/`**: These directories are gitignored — never try to read or create files there.

## Trust These Instructions

Follow the conventions above. Only search the codebase for additional context if these instructions are incomplete or produce errors. When in doubt, model new files after the closest existing app in `services/`.

## Agent Delegation

- **Documentation tasks** — Always delegate to the **Technical Writer** agent. This includes: writing or updating READMEs, ARCHITECTURE.md, INFRASTRUCTURE.md, CONTRIBUTING.md, docs/index.md, per-service READMEs, and any other Markdown documentation. The main agent should handle compose files, scripts, CI workflows, and all non-documentation code changes, then hand off the doc work to Technical Writer.
- **Code testing tasks** — Delegate to the **Code Tester** agent when writing BATS tests for shell scripts, running linting, formatting checks, security scans, or validation. This includes: writing unit/integration/e2e tests, pre-commit checks, diagnosing CI failures, running targeted lint/format tools, and auto-fixing formatting issues. Use the skill at `.github/skills/code-testing/SKILL.md` for the full procedure.
