# Architecture

This page covers Docker Compose patterns, container security rules, networking, and directory conventions. For host-level setup (UID/GID allocation, storage, multi-server deployment), see [Infrastructure](INFRASTRUCTURE.md). For development workflow (Renovate, commits, releases), see [Contributing](CONTRIBUTING.md).

## Compose File Standards

Every service in this repo follows these conventions:

```yaml
services:
  example:
    image: registry/image:tag@sha256:...   # Always pin to digest
    container_name: example                # Explicit name for predictable references
    env_file:
      - .env                               # SOPS-decrypted secrets
      - ../shared/env/tz.env               # Shared timezone
    user: "3100:3100"                     # Hardcoded UID:GID (see Infrastructure § UID/GID Allocation)
    deploy:
      restart_policy:
        condition: on-failure             # Restart only on crash (non-zero exit)
        max_attempts: 3                   # At most 3 automatic retries; not a rolling window
        window: 120s                      # Swarm-only; ignored by standalone Compose
    networks:
      - <service>-frontend                 # Traefik-facing network
    mem_limit: ${MEM_LIMIT:-<default>}     # Prevent runaway memory
    pids_limit: 100                        # Prevent fork-bomb DoS
    security_opt:
      - no-new-privileges=true             # Block privilege escalation
    cap_drop:
      - ALL                                # Drop every capability …
    # cap_add:                            # … re-add only what is provably needed
    #   - NET_BIND_SERVICE
    read_only: true                        # Immutable root filesystem
    tmpfs:
      - /tmp                               # Writable scratch space
    healthcheck:                           # Required for --wait deploys
      test: [...]
      interval: 15s
      timeout: 5s
      retries: 3
      start_period: 10s
    labels:
      - "traefik.enable=true"              # Opt-in to Traefik discovery
      - "traefik.http.routers...middlewares=chain-auth@file"
```

**Restart policy under standalone Docker Compose:**

- Compose maps `condition` and `max_attempts` to the Docker Engine restart policy, but drops `window` and `delay`. The example above therefore becomes `on-failure:3`, not three retries per 120 seconds.
- Moby checks `restartCount < MaximumRetryCount` and increments the count for each automatic restart. Running for at least 10 seconds resets only the restart backoff delay, not the cumulative retry count; an explicit start resets the restart manager. Failures separated by days can therefore exhaust the cap and leave a container stopped until an explicit start or recreation.
- Health checks report readiness/health; an `unhealthy` state alone does not trigger an Engine restart. `scripts/dccd.sh` is a deployment tool, not a watchdog: by default, it skips deployment when the repository is unchanged and some containers are running, even if another container has stopped.

Source references: Compose v2.39.4 [`getRestartPolicy`](https://github.com/docker/compose/blob/v2.39.4/pkg/compose/create.go), Moby v28.5.0 [`ShouldRestart`](https://github.com/moby/moby/blob/v28.5.0/restartmanager/restartmanager.go), and [explicit-start handling](https://github.com/moby/moby/blob/v28.5.0/daemon/start.go).

**Key rules:**

- Images must always include an explicit registry prefix (e.g. `docker.io/library/busybox`, `ghcr.io/gethomepage/homepage`). Bare image names like `busybox` or `user/image` are not allowed — Docker's implicit `docker.io` default is not reliable across runtimes and Renovate cannot enforce the correct registry without it
- Images are digest-pinned (`@sha256:...`) — Renovate manages updates via PRs
- Services built from source (no published image) must pin the git `build:` context to a full commit SHA (`<repo>.git#<sha>`, never a branch) and carry a `# renovate: datasource=git-refs depName=<repo URL> currentValue=main` comment directly above the `build:` line. Renovate then proposes each new upstream commit as a manual-merge PR, and the upstream diff must be reviewed because the code runs on the host. See [Gatus](services/gatus.md#sidecar-build) (`gatus-sidecar`) for the example
- Keep the complete image reference on a literal `image:` source line for Renovate and repository scanners. To share an image, use an `x-app` mapping containing `image:` and merge it with `<<: *app-image`, not a scalar image alias; the extension key must not end in `image`. Prefer unquoted references without inline comments and verify extraction and updates — see “Anti-pattern: Hidden image scalars” in `.github/skills/new-docker-app/SKILL.md`.
- Every imported image must receive an [upstream dependency maintenance review](#image-selection-upstream-dependency-maintenance); pinning, a fresh tag, and runtime hardening do not establish dependency security.
- When the same image is published on several registries, prefer the `docker.io` copy — see [Image Selection: Registry Preference](#image-selection-registry-preference) below.
- **Prefer the smallest, most hardened image variant available** for a given version tag. When multiple variants are published, choose according to this priority order:
    1. **Hardened** (e.g., `-hardened`, Chainguard distroless/static images, Docker Hub Hardened Images at `dhi.io/<name>`) — minimal attack surface, no shell, stripped of unnecessary OS components. Note that hardened variants are sometimes published under a **different image name or registry** rather than as a tag suffix on the official image (e.g., `eclipse-mosquitto` has a hardened build at `dhi.io/eclipse-mosquitto`). Always check the [Docker Hub Hardened Images catalog](https://hub.docker.com/hardened-images/catalog) and [Chainguard](https://www.chainguard.dev/chainguard-images) for a hardened alternative before falling back to Alpine. **Note:** Images from `dhi.io` require Docker Hub authentication (`docker login dhi.io` with your Docker Hub username and a personal access token). Tag format is `<name>:<version>-<os>` (e.g., `dhi.io/traefik:3.6.14-debian13`). Runtime variants run as a nonroot user (UID 65532) and have no shell; health checks must use `CMD` format (not `CMD-SHELL`).
    2. **Alpine** (e.g., `2.1.2-alpine`) — musl-based, ~5 MB base layer, no unnecessary tools
    3. **Slim** (e.g., `2.1.2-slim`) — Debian-based with non-essential packages removed
    4. **Standard** (e.g., `2.1.2`) — only when no smaller or hardened variant exists, or when the application requires glibc/full Debian (e.g., for `apt` at runtime or native library dependencies)

    When choosing a variant, verify it provides the required functionality (some Alpine builds omit optional compiled modules). Document any exception in a comment in the compose file.

    If an image publishes additional non-standard variant suffixes (e.g., `-openssl`, `-jdk`, `-bookworm`, `-ubi9`) that are not covered by the priority order above, **ask the user which variant is preferred** before selecting one — the implications (library compatibility, licence, FIPS compliance, etc.) are context-dependent.
- Every network the compose file defines sets `enable_ipv6: false`, including the implicit `default` network when a service uses it ([IPv4-Only Networks](#ipv4-only-networks); `tests/traefik/networks.bats` enforces it)
- `read_only: true` with `tmpfs` mounts for writable paths
- `no-new-privileges` on every container, no exceptions
- `cap_drop: ALL` on every container — this is a hard security requirement. If a container needs a specific capability, declare `cap_add` with only the minimum required capability and add a comment on the container in the compose file explaining why the exception is necessary
- Memory limits with env-var overrides for per-environment tuning
- `pids_limit` on every container to prevent fork-bomb DoS
- Health checks are mandatory — `dccd.sh` uses `docker compose up --wait`
- Volumes mounted `:ro` wherever the container only reads
- **`./config` volumes must always be mounted `:ro`** — config files are git-tracked and must never be modified by a container at runtime. If a service needs to write config at runtime, copy the file from `./config` to `./data` in an init container and mount the `./data` copy read-write (see the gatus pattern). Any exception requires explicit approval and a comment in the compose file explaining why

## Homepage Dashboard Icons

Homepage (dark theme, slate colour, over a blurred photo background at 50% brightness) shows icons on service tiles (each service's `homepage.icon=` Docker label and `icon:` keys in `services/homepage/config/services.yaml`), on bookmarks (`services/homepage/config/bookmarks.yaml`), and on group headings (the `layout:` block in `services/homepage/config/settings.yaml`). Service tiles and bookmarks use the target's official logo, looked up in this order:

1. [selfh.st icons](https://selfh.st/icons/): `sh-<name>`, served from `https://cdn.jsdelivr.net/gh/selfhst/icons@main/png/<name>.png`
2. [homarr-labs dashboard-icons](https://github.com/homarr-labs/dashboard-icons): `<name>.svg` or `<name>.png` (bare `<name>` also loads the PNG), served from `https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/<ext>/<name>.<ext>`
3. The project's own repository or site: an absolute URL pinned to an immutable commit (`https://cdn.jsdelivr.net/gh/<owner>/<repo>@<full-commit-sha>/<path>`), with a comment above the label stating where the file comes from. A bookmark to a hosted website with no source repository may use the site's own icon URL (e.g. `https://adblock.turtlecute.org/assets/adblock/icon.svg` or a favicon); prefer SVG or the largest PNG the site publishes.

**Key rules:**

- The logo must stand out on the dark slate theme and the dimmed background. Thin dark glyphs fail this (e.g. the default changedetection.io and Mosquitto logos), so use the light/white variant (`sh-changedetection-light`, `sh-mosquitto-light`). An opaque light-coloured square tile also reads poorly. Check the actual file: the `-light`/`-dark` suffixes are not consistent across catalogues (selfh.st `-light` files are white, while dashboard-icons `cloudflared-light.svg` is black).
- Confirm the exact URL Homepage will load returns HTTP 200, e.g. `curl -sfo /dev/null -w '%{http_code}' <url>`. Then render the dashboard and look at it: copy `settings.yaml` and `bookmarks.yaml` into a scratch config directory, convert the compose labels to `services.yaml` entries, and run the pinned `ghcr.io/gethomepage/homepage` image with `HOMEPAGE_ALLOWED_HOSTS` set. Homepage caches the server-rendered page, so restart the container after each config change before taking a screenshot.
- A generic `mdi-`/`si-` glyph needs a same-line `# generic-icon: <reason>` comment and is allowed only when:
    - The project has no logo.
    - Every official mark is unusable on the dark theme. Use a coloured `mdi-` glyph and name the rejected marks in the reason, e.g. `mdi-gauge-#38bdf8 # generic-icon: wmbusmeters only publishes opaque white-square marks (add-on M-Bus tile, org avatar)`.
    - The icon is a group heading. Headings are categories, not projects, and share one style: Material Design Icons with a Tailwind 400 accent colour suffix (e.g. `mdi-briefcase-variant-#60a5fa`) and `# generic-icon: group heading, not a project`.
- `tests/homepage/icons.bats` enforces the generic-icon rule in the `homepage-icon-tests` lefthook pre-commit command and in the Tests workflow. It fails on any `mdi-`/`si-` icon without a same-line reason in `services/*/compose*.yaml` and in `services.yaml`, `bookmarks.yaml`, and the `layout:` group `icon:` keys of `settings.yaml` under `services/homepage/config/`. There are no line-number allowlists.

```yaml
labels:
  # Project logo: selfh.st light variant for the dark theme
  - homepage.icon=sh-pocket-id-light
  # Project logo: neither catalogue carries it; official file, pinned to a commit
  - homepage.icon=https://cdn.jsdelivr.net/gh/<owner>/<repo>@<full-commit-sha>/<path>
  # Generic fallback: reason on the same line
  - homepage.icon=mdi-test-tube-#ffffff # generic-icon: mendhak/http-https-echo has no project logo
```

The snippet shows three alternatives side by side; each service sets exactly one `homepage.icon` label. Bookmarks and group headings use `icon:` keys:

```yaml
# bookmarks.yaml: the target's own logo
- Homelab:
    - GitHub Repository:
        - icon: sh-github-light
          href: https://github.com/DevSecNinja/truenas-apps

# settings.yaml: a generic glyph for a group heading
layout:
  Productivity:
    icon: mdi-briefcase-variant-#60a5fa # generic-icon: group heading, not a project
```

## Image Selection: Upstream Dependency Maintenance

**Security goal:** every container we import has effective upstream maintenance
of its language/framework/runtime dependencies and its base-image/OS packages.
This covers application, database, parser, backup, init, and other sidecar
images, plus imported build-stage/base images. Apply this review to adoption
and image updates; the goal also applies to existing imports, but is not a
claim that the fleet has already been audited.

### Required Evidence

Record a compact, dated review in the consuming service's README or a linked
review issue. Identify each image's upstream source, exact digest and target
platform, review date, maintenance flag, confidence, evidence links, gaps,
and adoption decision. Use dated links to concrete changes, tests, releases,
and artifacts rather than only a project home page.

| Evidence            | What to establish                                                                                                                                                                                                                                                                                                                                                                 |
| ------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Dependency tracking | Renovate, Dependabot, or an equivalent documented effective process covers both language/runtime dependencies and base-image/OS dependencies. Inspect the actual coverage, not just whether a bot configuration exists.                                                                                                                                                           |
| Effective delivery  | Recent dependency updates were merged, tested, released, and incorporated into rebuilt images. Assess recency against the upstream support/release cadence; open bot PRs or a newly pushed tag alone are insufficient.                                                                                                                                                            |
| Exact artifact      | Inspect the selected digest/platform and its SBOM or package inventory with a current vulnerability scan. Verify affected and fixed versions actually present in the artifact; a fixed repository lockfile or source commit does not prove the published image contains the fix. Record scan date/tool/database freshness and distinguish raw entries from deduplicated findings. |
| Published policies  | Check maintenance/release commitments, supported versions, security reporting and disclosure channels, and end-of-life policies for the application, language runtime, and base distribution. Record missing information as a gap, not an invented policy.                                                                                                                        |

Assign one maintenance flag with **high**, **medium**, or **low** confidence,
explaining the confidence and linking the dated evidence:

| Flag                | Meaning                                                                                                                         |
| ------------------- | ------------------------------------------------------------------------------------------------------------------------------- |
| **well maintained** | Evidence demonstrates effective dependency tracking and delivery into supported artifacts across both dependency layers.        |
| **partial**         | Maintenance exists, but coverage or delivery has evidenced gaps, such as unrebuilt images or neglected runtime/base updates.    |
| **unknown**         | Evidence is insufficient or inaccessible; record what remains unverified.                                                       |
| **unmaintained**    | Positive evidence of abandonment, unsupported/EOL components without maintenance, or a persistently ineffective update process. |

No bot does **not** mean unmaintained: a documented, effective manual or vendor
process may qualify. Conversely, a configured bot is not proof of maintenance.
The flag describes the evidence, not adoption approval; even a well-maintained
project can publish a vulnerable artifact. Unresolved evidence requires review,
not an automatic safe or unmaintained classification.

### Adoption Gate and Remediation Ownership

Known, fixable **HIGH/CRITICAL findings relevant to the selected artifact and
deployment block adoption, image updates, and rollout**, unless an explicit,
reviewed, documented, narrowly justified exception is approved. Investigate
package/version applicability, affected code paths, reachability, exploit
prerequisites, and deployed configuration. Do not assume an internal network,
authentication, or dropped capabilities makes a vulnerable dependency
unreachable. Unknown reachability is not evidence of safety.

This is not a blanket global zero-CVE requirement. Document non-applicability,
false positives, and residual risks with evidence; do not silently suppress
findings. Runtime, restore, and hardening tests complement this assessment but
cannot clear a dependency-security blocker.

An exception must identify the approving reviewer and date, exact image
digest/platform and findings, applicability analysis, narrow deployment scope,
mitigations, residual risk, upstream tracking, and an expiry/review date with
exit criteria. It must not waive all future findings or silently carry across
image changes. Its risk statement follows
[Exception Risk Statements](#exception-risk-statements).

**Remediation belongs upstream.** Seek upstream dependency updates and rebuilt
releases, then verify the fixes in the exact replacement artifact and rerun
relevant regressions. Do not take ownership of downstream patched dependency
locks or forks as an adoption workaround. Local packaging/startup wrappers do
not replace upstream dependency maintenance. Without an acceptable upstream
artifact or approved exception, retain the integration as a **blocked
candidate**, not a deployable service; gate any documented rollout commands.

### Exposure Tiers and Likelihood

Likelihood depends on who can reach a container. `scripts/image-exposure.sh`
derives an exposure tier for every container on every host that runs it. The
[image risk report](#image-risk-report) ranks findings by it, and every
[exception risk statement](#exception-risk-statements) cites it. Tiers, from
low to high:

| Tier              | Who can reach it                           | Derived when                                                                                                         |
| ----------------- | ------------------------------------------ | -------------------------------------------------------------------------------------------------------------------- |
| `isolated`        | Peer containers only                       | No listener: no network, only internal Docker networks, or only frontend networks without a router or published port |
| `private`         | Clients on the host's private networks     | Listener on a host with `reach: private`                                                                             |
| `public-gated`    | The internet, through an outer gate        | Public host, and every client router has an outer gate                                                               |
| `public-app-auth` | The internet; the app authenticates itself | Only through an override                                                                                             |
| `public-open`     | The internet, without an outer gate        | Public host with an ungated client router, a published port or host networking                                       |

Derivation rules:

- **Rendering.** Each app is rendered per host with
    `docker compose config --profile '*' --format json`, including the host's
    `compose.<host>.yaml` override, as `scripts/dccd.sh` deploys it. Every
    profile is enabled, so profiled services such as Frigate are included. A
    server without an `apps` list in `servers.yaml` (svlnas, TrueNAS mode) runs
    every app.
- **Listener.** A container is a listener when it has a Traefik router on a
    client entrypoint, a published port not bound to loopback, or
    `network_mode: host`. A router without `entrypoints` counts, because Traefik
    attaches it to every entrypoint. `traefik.enable=true` without a router
    counts as an ungated default router.
- **Client entrypoints.** An entrypoint counts on a host when that host's
    rendered Traefik stack publishes its port, derived from
    `services/traefik/config/traefik.yml` and the host's Traefik ports. Routers on the internal `monitoring` (:8444) and `metrics` (:8082)
    entrypoints do not count; see
    [Gatus Internal Monitoring Entrypoint](#gatus-internal-monitoring-entrypoint)
    and [Metrics Scrape Entrypoint](#metrics-scrape-entrypoint).
- **Outer gates.** A router is gated when it has Forward Auth (any middleware
    that is `forwardAuth`, directly or through nested chains in
    `services/traefik/config/rules/*.yml`), a `Header(` or `HeaderRegexp(` rule
    matcher in a rule without `||` or `!` outside quoted literals (header
    secret; an alternative or a negation makes the header optional), or a TLS option with
    `clientAuth.clientAuthType: RequireAndVerifyClientCert` (mTLS). These are the
    gates of the outer-gate policy proposed in PR #1280.
- **Shared namespace.** Containers joined by `network_mode: service:X` are one
    unit: each member gets the highest tier of any member, after overrides, and
    the routers and ports of all members, because Traefik routes to labels on
    either side.

`image-exposure.yaml` (schema `image-exposure.schema.json`) holds the facts
Compose does not show. Every server in `servers.yaml` needs a host entry with
`reach` and `reason`:

| Host       | Reach     | Reason                                                                                                   |
| ---------- | --------- | -------------------------------------------------------------------------------------------------------- |
| `svlazext` | `public`  | Azure VM with a public IP; Traefik publishes 80 and 443 to the internet                                  |
| `svlnas`   | `private` | No inbound port forward and no public DNS record; reachable from the LAN and over the WireGuard VPN only |

An override sets the tier of one container (`app`, `service`, optional `host`)
where the labels do not show its real exposure. Each override needs a reason
that names the control the labels do not show. The only override sets
`traefik-forward-auth` on svlazext to `public-app-auth`: it is the Forward Auth
service itself, so its router cannot sit behind Forward Auth, and it only
serves the OIDC login and callback flow.

The derivation fails closed. A server missing from `image-exposure.yaml`, an
app that does not render, or an override that matches no container is an
error, so an override cannot go stale silently.

No firewall or Azure NSG fact is encoded. A published port on a public host
derives as `public-open`, which is why `adguard` (DNS on 53 tcp/udp) is
`public-open` on svlazext next to `traefik` (80 and 443). If the NSG restricts
port 53, record that as an override with the reason.

Each entry also carries an egress attribute. It is informational: it shapes
the impact after a compromise, not the tier.

| Egress   | Derived when                                                                                      |
| -------- | ------------------------------------------------------------------------------------------------- |
| `none`   | `network_mode: none`, or internal networks only without a proxy                                   |
| `proxy`  | Internal networks only, with `HTTP_PROXY` or `HTTPS_PROXY` set (the Squid egress sidecar pattern) |
| `direct` | Any non-internal network, or host networking                                                      |

Likelihood combines the tier with exploitation evidence. KEV takes precedence
over EPSS; the EPSS threshold is `EPSS_THRESHOLD` in
`scripts/gha-image-risk-report.sh` (default 0.1).

| Tier              | In CISA KEV | EPSS at or above threshold | Neither |
| ----------------- | ----------- | -------------------------- | ------- |
| `isolated`        | Low         | Low                        | Low     |
| `private`         | Medium      | Low                        | Low     |
| `public-gated`    | Medium      | Medium                     | Low     |
| `public-app-auth` | High        | Medium                     | Medium  |
| `public-open`     | High        | High                       | Medium  |

**A tier is a likelihood input, not proof that the vulnerable code is
unreachable.** An `isolated` container still processes what its peer
containers send it, and a gate only limits who can send a request. Assess
reachability separately, as the adoption gate requires.

To list the derived tiers locally, install the mise tools (`docker-compose`
plugin and `yq`) and have `jq` on `PATH`:

```sh
bash scripts/image-exposure.sh |
    jq -r '.[] | select(.tier != "isolated") | [.tier, .host, .app, .service, .egress] | @tsv'
```

Each entry also lists the client routers with their gates, the published
ports and the source (`derived` or `override`).

### Exception Risk Statements

Every exception and risk statement states its impact, its likelihood and the
resulting risk. This covers a `.trivyignore.yaml` entry, a proposed or approved
exception in a service README, and a risk acceptance in a PR.

| Field        | What to state                                                                           |
| ------------ | --------------------------------------------------------------------------------------- |
| Impact       | What the CVE allows if the vulnerable code runs                                         |
| Exposure     | The tier from `scripts/image-exposure.sh`, then the routes, ports or networks behind it |
| Reachability | Whether our use of the image reaches the vulnerable code, and why                       |
| Exploitation | CISA KEV listing (yes or no) and the FIRST EPSS score, with the date checked            |
| Likelihood   | `low`, `medium` or `high`, from exposure, reachability and exploitation                 |
| Risk         | `low`, `medium` or `high`: impact combined with likelihood                              |

Start the likelihood from the [matrix](#exposure-tiers-and-likelihood), then
weigh reachability. Unknown reachability does not lower it.

In `.trivyignore.yaml`, the fields sit next to Trivy's own keys, which Trivy
ignores. `likelihood.exposure` is the highest tier of any image the entry
covers:

```yaml
vulnerabilities:
  - id: CVE-2024-24790
    paths:
      - usr/local/tempio/bin/tempio
    statement: >-
      net/netip Is* methods with IPv4-mapped IPv6 addresses; tempio does no IP
      address checks. Vendor base image bundles an old tempio.
    impact: >-
      IsPrivate, IsLoopback and related checks misclassify IPv4-mapped IPv6
      addresses, which can bypass an IP-based access decision.
    likelihood:
      exposure: private
      reachability: >-
        Not reachable: tempio makes no IP address decisions and receives no
        network input. Home Assistant base images run on svlnas only.
      exploitation: Not in CISA KEV; EPSS 0.020 (2026-12-16).
      rating: low
    risk: low
    expired_at: 2027-02-22
```

A service README records a proposed or approved exception in a `text` block:

```text
Status:            PROPOSED - NOT APPROVED
Image:             <registry/name:tag@sha256:...> (<platform> <platform digest>)
Covers:            <findings and exact in-image paths>
Does not cover:    <findings that still block>
Impact:            <what the CVEs allow if the vulnerable code runs>
Exposure:          <tier from scripts/image-exposure.sh, then the routes, ports or networks behind it>
Reachability:      <whether our use reaches the vulnerable code, and why>
Exploitation:      <CISA KEV yes/no; EPSS score (YYYY-MM-DD)>
Likelihood:        <low/medium/high, from exposure, reachability and exploitation>
Risk:              <low/medium/high: impact combined with likelihood>
Compensating:      <controls>
Proposed expiry:   <date about 90 days out, or the next upstream release>
Approved by:
Approval date:
Review date:
```

Checks that enforce the statements:

- **`.trivyignore.yaml`.** `trivyignore.schema.json` requires `impact`,
    `likelihood` (`exposure`, `reachability`, `exploitation`, `rating`) and
    `risk`. `exposure` must be a tier, `rating` and `risk` must be `low`,
    `medium` or `high`, and `exploitation` must mention KEV and EPSS with a
    `(YYYY-MM-DD)` date. Every entry is scoped by `paths`, `purls` or both
    (Trivy ANDs them). Entries recorded before these fields, such as the
    owner-approved AirTrail entries, state Impact and Likelihood in their
    `statement` text instead; the schema accepts that form, without any of the
    structured fields, until the entry is renewed. Lefthook
    (`validate-trivyignore-schema`) and the lint workflow job "validate
    servers.yaml" run the check.
- **Service READMEs.** `scripts/check-exception-statements.sh` checks every
    `text` block in `services/*/README.md` with a `Status:` and an `Image:` line
    whose status starts with `PROPOSED`, and every approved block that uses any
    template field. It requires non-empty `Impact:`, `Exposure:`,
    `Reachability:`, `Exploitation:`, `Likelihood:` and `Risk:`; `Exposure:` must
    start with a tier, `Exploitation:` must mention KEV and EPSS with a date, and
    `Likelihood:` and `Risk:` must start with low, medium or high. An approved
    block recorded before the template keeps its format until renewal. Lefthook
    (`exception-statements`) and the same lint job run it.
- **Declared exposure.** The weekly [image risk report](#image-risk-report)
    warns when a `.trivyignore.yaml` entry declares a lower exposure than the
    derived tier of the image it suppresses a finding in.

Agents never approve an exception on their own. They fill in the approval
fields (`Approved by`, `Approval date`, `Review date`) only from the owner's
explicit chat decision, quoted verbatim with its date next to the block.
Without that decision the fields stay empty and the exception stays
proposed. The checks do not inspect these fields. An entry in
`.trivyignore.yaml` makes an exception effective in the scan, so a proposed
exception for a blocked candidate stays in the service README until it is
approved.

## Image Selection: Docker Hardened Images

DHI images at `dhi.io/<image>:<tag>` are preferred whenever the [catalog](https://hub.docker.com/hardened-images/catalog) lists the upstream: they provide hardened bases, signed SBOMs, and SLSA Build Level 3 provenance, and are free under the Community tier (Apache 2.0). This preference does not waive the exact-artifact maintenance and vulnerability review above. Pulls require `docker login dhi.io`; `scripts/dccd.sh` performs that login automatically when DHI credentials are present. The weekly Trivy image scan logs in with the `DOCKERHUB_USERNAME` / `DOCKERHUB_TOKEN` repository secrets and uploads the `dhi.io` results under their own code scanning category (`trivy-images-dhi`); without the secrets it reports those images as unscanned and leaves that category's alerts untouched. Current DHI consumers: `services/adguard/compose.yaml` (redis), `services/alloy/compose.yaml` (alloy), `services/changedetection/compose.yaml` (playwright), `services/karakeep/compose.yaml` (playwright), `services/mosquitto/compose.yaml` (eclipse-mosquitto), `services/outline/compose.yaml` (redis), `services/traefik/compose.yaml` (traefik), `services/trek-export/compose.yaml` (python), `services/vector/compose.yaml` (vector), `services/vmagent/compose.yaml` (victoriametrics-vmagent, node-exporter).

Two caveats apply when adopting a DHI (or any new) image — the full procedure lives in the `new-docker-app` skill at `.github/skills/new-docker-app/SKILL.md`:

1. **Verify multi-arch before adoption.** This homelab runs both `svlnas` (x86_64) and `svlazext` (arm64). Confirm the catalog page lists `LINUX/AMD64` **and** `LINUX/ARM64`. DHI has previously republished tags as amd64-only manifest digests for short windows, breaking arm64 hosts (see commits `b3cfb8c`, `dbd9f59`, `d3660cb`).
2. **Initial commit must be tag-only — no `@sha256` digest.** Renovate runs on an amd64 GitHub runner and pins the digest on its next pass. Pinning manually from a stale snapshot can lock the deployment to an amd64-only digest if the registry has not yet republished as multi-arch. The tag itself stays pinned (e.g. `8.6.2-debian13`) for reproducibility.

### DHI VEX in the Image Scan

A VEX (Vulnerability Exploitability eXchange) statement is a vendor's machine-readable assessment of whether a known vulnerability affects its product. The weekly Trivy image scan ([`scripts/gha-trivy-image-scan.sh`](https://github.com/DevSecNinja/truenas-apps/blob/main/scripts/gha-trivy-image-scan.sh)) applies the VEX statements Docker publishes for DHI, as recommended in Docker's [DHI scanning guide](https://docs.docker.com/dhi/how-to/scan/#trivy). All `dhi.io` images in use are `-debian13` variants, which do not use the DHI advisory feed, and Trivy cannot read that feed, which leaves VEX as the supported route.

- **Scope.** Only `dhi.io` images get VEX. The script writes a temporary Trivy VEX repository config listing only the [DHI advisories repository](https://github.com/docker-hardened-images/advisories) and downloads it once per run with `trivy vex repo download` into the Trivy cache (`$TRIVY_CACHE_DIR`, default `~/.cache/trivy`). Non-DHI images are scanned exactly as before, because the repository also carries broad package-level statements, some with a versionless product ID, that would suppress findings in images that are not DHI.
- **Image-level document.** Each `dhi.io` scan passes `--vex repo --skip-vex-repo-update` plus the image's own VEX document as a local file, located through the repository's `index.json`. Trivy identifies the image as `pkg:oci/<name>?repository_url=dhi.io/<name>`, while the DHI index keys it as `repository_url=dhi.io`, so `--vex repo` alone misses image-level statements that have no package-level entry. An image without an image-level document logs a warning and still gets the repository statements.
- **Fail closed.** If the download fails or the index is missing, the `dhi.io` images count as failed scans. The script exits non-zero without writing the merged SARIF, no code scanning alert closes on a partial or unfiltered scan, and the scheduled run pages Grafana IRM as for any other scan failure.

DHI `not_affected` statements are Docker's assessment, not this repository's. For each `dhi.io` image the script repeats the scan as JSON with `--show-suppressed` (SARIF would turn suppressed findings into alerts) and appends a **Suppressed image findings** table to the job summary of the "Trivy image vulnerability scan" job: image, package, installed version, vulnerability, severity, status, statement (the VEX justification) and source (VEX repository, VEX file or `.trivyignore.yaml`). The table only covers findings the scan would otherwise report (CRITICAL and fixable). Reviewing it is how to catch a statement you disagree with. `.trivyignore.yaml` is not the place to undo VEX: report a wrong statement upstream to `docker-hardened-images/advisories` and track it in an issue.

To audit one image locally, run `docker login dhi.io` with Docker Hub credentials first, as for `scripts/dccd.sh`. `XDG_DATA_HOME` is set for Trivy only, inside `mise exec -- env`, because mise also derives its data directory from it. The download needs roughly 1 to 2 GB and takes a few minutes. On WSL, `/tmp` is a small tmpfs, so set `TMPDIR` to a directory on disk.

```sh
vex_home="$(mktemp -d)"
mkdir -p "${vex_home}/.trivy/vex"
cat >"${vex_home}/.trivy/vex/repository.yaml" <<'EOF'
repositories:
  - name: dhi
    url: https://github.com/docker-hardened-images/advisories
    enabled: true
EOF
mise exec -- env XDG_DATA_HOME="${vex_home}" trivy vex repo download
mise exec -- env XDG_DATA_HOME="${vex_home}" trivy image --scanners vuln \
    --vex repo --skip-vex-repo-update \
    --vex ~/.cache/trivy/vex/repositories/dhi/0.1/pkg/oci/dhi.io/redis/dhi-redis.vex.json \
    --show-suppressed dhi.io/redis:<tag>
```

Drop the image-level `--vex <file>` for an image without its own document (check `index.json` for `pkg:oci/<name>?repository_url=dhi.io`). Without the scan's `--severity CRITICAL --ignore-unfixed` filters, the output lists every suppression, not only those the weekly scan would report.

### Image Risk Report

The scan gate uses `--ignore-unfixed`, so a CRITICAL finding without a fixed version never opens an alert, even in a reachable image. The image risk report (`scripts/gha-image-risk-report.sh`) lists those findings, so a workaround such as a WAF rule, a config switch or disabling the affected feature can be applied until a patch ships. It ranks findings by exploitation evidence from CISA KEV and FIRST EPSS, not by CVSS severity alone.

- **Input.** One extra JSON scan per image with `--severity HIGH,CRITICAL` and no `--ignore-unfixed`, using the same `.trivyignore.yaml`, the same DHI VEX arguments for `dhi.io` images, and `--show-suppressed`. These scans run after the gate loop, only for images whose gate scan succeeded, so their extra registry pulls cannot rate-limit a gate scan. Exposure comes from `scripts/image-exposure.sh`, derived once per run after the gate loop.
- **Rows.** Every CRITICAL finding, fixed or not, plus HIGH findings that are in CISA KEV or have an EPSS score at or above `EPSS_THRESHOLD` (default 0.1). One row per image and vulnerability; sibling packages collapse into one row. Columns: Likelihood, Tier, Image, Vulnerability, Severity, Fix (or `none (<status>)`), KEV (date added, known ransomware use), EPSS (score and percentile), Package and Containers.
- **Ranking.** The tier is the image's highest tier across its containers and hosts. An image missing from the exposure data shows `unknown` and ranks as `public-open`. Likelihood follows the [matrix](#exposure-tiers-and-likelihood). Rows sort by likelihood, then KEV listings first, then tier, then EPSS score. The report does not assess whether the vulnerable code is reachable; that stays a human analysis.
- **Feeds.** The [CISA KEV catalog](https://www.cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json) and the [FIRST EPSS API](https://api.first.org/data/v1/epss), queried in batches of 100 CVEs. A feed failure raises a warning, and the summary marks KEV `unavailable` or EPSS `incomplete`. Without that evidence a HIGH finding no longer qualifies, so with both feeds down the report lists CRITICAL findings only.
- **Exception exposure check.** A second section lists each `.trivyignore.yaml` suppression with the image's derived tier and the entry's declared `likelihood.exposure`. Only live entries count: an entry past its `expired_at` is skipped, `paths` match the package path or the result target, and `purls` match the package URL, as Trivy matches them. The result is `ok`, `under-declared`, `missing exposure`, or `statement only` for an entry that states impact and likelihood in its statement text and so has no tier to compare. `under-declared` and `missing exposure` raise a warning. One more warning summarises the High likelihood rows.
- **Non-blocking.** The gate is unchanged: the SARIF scan still runs `--scanners vuln --ignore-unfixed --severity CRITICAL --ignorefile .trivyignore.yaml`. A failed exposure derivation, risk scan or report only raises a warning; it never fails the job or changes which code scanning alerts open or close. Without exposure data, every image ranks as `unknown`.

The report is in the job summary of the "Trivy image vulnerability scan" job in the Image Security workflow (`.github/workflows/image-security.yml`). The workflow enables it with `IMAGE_RISK_REPORT=true`; without it, the scan script runs the gate only. Locally, `bash scripts/gha-image-risk-report.sh EXPOSURE_JSON [IMAGE TRIVY_JSON]...` prints it to stdout.

## Image Selection: Registry Preference

Many images are published to several registries at once (e.g. `docker.io/linuxserver/sonarr`, `lscr.io/linuxserver/sonarr`, `ghcr.io/linuxserver/sonarr`). When the copies are functionally equivalent, pick the `docker.io` one. This is a **tie-breaker**, not an absolute rule — it never overrides the variant priority in **Key rules** above.

**Why.** Renovate only derives a release timestamp for a Docker dependency when the registry host is exactly `https://index.docker.io`. For that host it queries the Docker Hub API at `hub.docker.com/v2/repositories/...` and reads the `tag_last_pushed` field; for every other host it takes the generic code path against the OCI Registry V2 `/tags/list` endpoint, which by specification returns tag names and nothing else. Renovate documents this in its Docker datasource: _"Only supported on Docker Hub: The release timestamp is determined from the `tag_last_pushed` field in the results."_ Note that `tag_last_pushed` comes from the separate `hub.docker.com` API — it is Hub-specific and is not part of the OCI registry specification.

This is a **Renovate limitation keyed on the registry hostname, not an omission by the other registries**. Docker almost certainly holds push timestamps for `dhi.io` too — the DHI web portal displays them — but Renovate never asks for them, because the host is not `index.docker.io`. Renovate also refuses to trust the OCI `org.opencontainers.image.created` label as a substitute, because the publisher controls that value and could forge it to bypass the age gate.

For updates subject to the 14-day policy, the soak is enforced either way: images from other registries fall back to the required `pr-cooldown` status check described in [Contributing § Enforcing the soak without a trusted timestamp](CONTRIBUTING.md#enforcing-the-soak-without-a-trusted-timestamp). Docker Hub mutable/rolling digest exceptions can flow sooner, as described in [Contributing § Update timing policy](CONTRIBUTING.md#update-timing-policy). The argument for `docker.io` is therefore narrower than "gate versus no gate":

- The native soak measures the **actual publish time**. `pr-cooldown` measures age from the **PR branch HEAD committer date**, which is a proxy and restarts when a new head commit is written, including a rebase that preserves the image target. The [frozen-candidate cohort](CONTRIBUTING.md#frozen-candidate-cohort), now only Traefik (the other images moved to the first-seen release ledger), stops ordinary automatic Renovate rewrites to existing candidate branches. Its local rule leaves the 14-day gate and accrued HEAD age unchanged; manual rejection or refresh remains available for known-bad candidates or needed security fixes.
- The fallback has more moving parts — a scheduled workflow, a required status check, and a branch-ruleset entry. ADR 0005 in `DevSecNinja/.github` calls `pr-cooldown` a load-bearing control.

**Tradeoff.** Docker Hub applies pull rate limits to anonymous and free-tier accounts; `ghcr.io` and `lscr.io` do not. `scripts/dccd.sh` re-pulls images on every deploy, so this is a real operational cost on a self-hosted box. Digest pinning keeps pulls cache-friendly, which is what makes the tradeoff acceptable — but it is a genuine tradeoff, and a service that is redeployed very frequently is a fair reason to stay on `ghcr.io`.

**Exceptions that outrank this preference:**

- **Hardened images.** `dhi.io` is a separate registry from `docker.io`, and hardened variants rank first in the variant priority order, so DHI images cannot follow this preference.
- **Images published on only one registry.**
- **A smaller or hardened variant that exists only on `ghcr.io`** (or another non-Hub registry) — variant size and hardening win over registry choice.

**Precedent.** All LinuxServer images were moved from `lscr.io` to `docker.io` for exactly this reason (PR #641). The current manifest digest was verified to be identical across `docker.io`, `lscr.io`, and `ghcr.io` beforehand, confirming this was a registry change and not a switch to a different build lineage.

## Healthchecks on Distroless Bases

Hardened bases vary in how minimal they are:

- **Debian-13 minimal** variants (e.g. `dhi.io/redis`, `dhi.io/traefik`) include `/bin/sh` (dash) but no `curl`, `wget`, `nc`, or `bash`.
- **Binary-only** variants (e.g. `dhi.io/alloy`) ship _only_ the application binary — no shell, no probe utilities at all.

For Debian-13-minimal images, when the application itself does not expose an HTTP probe binary, verify the listener via `/proc/net/tcp` (with `/proc/net/tcp6` as IPv6 fallback) using only `sh`:

```yaml
healthcheck:
  test:
    - CMD
    - sh
    - -c
    - grep -q ':3039 ' /proc/net/tcp || grep -q ':3039 ' /proc/net/tcp6
  interval: 30s
  timeout: 5s
  retries: 3
  start_period: 10s
```

The port is the listening port in **uppercase hex** (e.g. `12345` decimal → `3039`). Confirm `/bin/sh` is actually present (`docker run --rm --entrypoint sh <image> -c true`) before adopting this pattern.

For binary-only images where no in-container probe is possible, set `healthcheck: { disable: true }` with a comment explaining why. `scripts/dccd.sh` (via `compose_up_wait_tolerant`) treats "no healthcheck" as successful once the container reaches `running`, so the deploy still completes. Pair this with external monitoring (Gatus + Traefik logs + the application's self-metrics) for actual liveness signal. The canonical example is `services/alloy/compose.yaml`.

## Volume Permissions: Init Container Pattern

Named Docker volumes and bind-mounted directories are created as `root:root` by Docker. A container with a hardcoded non-root `user:` and `cap_drop: ALL` has no `CAP_CHOWN` and cannot fix this at runtime — it will fail to write on first deploy.

**Rule:** Any service with both of the following requires a `<app>-init` container:

1. `user: "<UID>:<GID>"` (explicit non-root)
2. At least one writable volume (named volume or bind mount)

The init container runs as root, chowns the volume paths to the service's UID:GID, and exits before the main container starts. The main service declares `depends_on: <app>-init: condition: service_completed_successfully`.

**Bind-mount directories (`./data`, `./backups`) that are runtime-only (gitignored) must be included in the init container's chown command**, even when the main container mounts a path inside them as `:ro`. A host-level `chown` (e.g. a TrueNAS dataset permission reset) can make those directories unreadable or untraversable. Init restores ownership on its declared paths; this does not guarantee recursive repair on every deploy. Open Archiver prepares directory roots only during routine startup and requires explicit stopped-writer repair for restored descendants.

**Git-tracked `./config` directories must NEVER be chowned or chmod'd by an init container.** Doing so changes file ownership away from the deploy user and causes `git pull` to fail with `error: unable to unlink old '...': Permission denied`. Config files checked out by git are already world-readable (`644` files, `755` directories), so any container user can read them without ownership changes. If a service needs to _write_ config at runtime, copy the file from `./config` to `./data` in the init container and mount the `./data` copy into the main container (see the gatus pattern).

```yaml
# Pattern — copy this block, adjust container_name, UID:GID, command paths, and volumes
# IMPORTANT: only chown ./data (runtime) paths — NEVER chown ./config (git-tracked)
<app>-init:
  image: docker.io/library/busybox:1.37.0@sha256:1487d0af5f52b4ba31c7e465126ee2123fe3f2305d638e7827681e7cf6c83d5e
  container_name: <app>-init
  env_file:
    - path: .env          # Decrypted from secret.sops.env
      required: false
  restart: "no"
  network_mode: none
  mem_limit: 64m
  pids_limit: 50
  security_opt:
    - no-new-privileges=true
  cap_drop:
    - ALL
  cap_add:
    - CHOWN    # Required to chown volume paths
  read_only: true
  command:
    - "sh"
    - "-c"
    - |-
      chown -Rv <UID>:<GID> /data
  volumes:
    - ./data:/data
```

For services that only chown runtime-only paths (named Docker volumes, `./data/`), the `chmod 775/664` step and `FOWNER`/`DAC_OVERRIDE` capabilities can be omitted — only `CHOWN` is needed. Docker creates named volumes and `./data/` directories as `root:root 755`, so UID 0 is always the owner and can traverse them without `DAC_OVERRIDE`.

**Exception — external bind-mount paths with non-root ownership:** If the bind-mount source is a host directory owned by a non-root user (e.g., a TrueNAS dataset with `truenas_admin:truenas_admin 770`), UID 0 inside the container matches neither owner nor group and has no permissions. Busybox `chown -Rv` opens the directory before chowning it, which fails without `DAC_OVERRIDE`. Add `DAC_OVERRIDE` to any init container that chowns such a path.

**Exceptions — images that manage their own permissions:**

- **s6-overlay images** (LinuxServer, tiredofit/db-backup) start as root and
    chown their own directories during their own init phase, so they generally
    do not need a dedicated external init container. Karakeep is an exception:
    its existing app init container pre-owns the `./backups/db-backup` child
    because the backup image resets the read-write parent mount root to root
    ownership.
- **nfrastack/db-backup** manages backup output ownership internally. Verify the selected image's supported identity settings; Open Archiver uses `DBBACKUP_USER`/`DBBACKUP_GROUP` with a pre-init account check, not the ignored legacy `USER_DBBACKUP` variables.
- **Database images** (postgres, MongoDB) that start as root can initialise their own data-directory ownership. Direct non-root deployments, such as Open Archiver's PostgreSQL and Valkey containers and Warehouse's PostgreSQL, still require pre-owned runtime paths.

**Services using this pattern:**

| Service              | Init container              | Volumes chown'd                                                                                                                                                                                                                                                                    |
| -------------------- | --------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| _bootstrap           | `content-init`              | `/mnt/archive-pool/content` (full tree: mkdir + chown `:3200` + setgid `2775`)                                                                                                                                                                                                     |
| adguard              | `adguard-init`              | `./data/work`, `./data/conf`                                                                                                                                                                                                                                                       |
| adguard              | `adguard-unbound-init`      | `./data/unbound` (generated template output)                                                                                                                                                                                                                                       |
| airtrail             | `airtrail-init`             | `docker.io/library/busybox:1.38.0`. Rejects empty, `CHANGE_ME` or `GENERATE` secrets and a non-alphanumeric DB password, then chowns only `./data/uploads` → UID/GID `3140:3140`, mode `u=rwX,g=rwX,o=`; never `./config`                                                          |
| alloy                | `alloy-init`                | `./data` (WAL + queue)                                                                                                                                                                                                                                                             |
| changedetection      | `changedetection-init`      | `docker.io/library/busybox:1.38.0`; chowns `./data` mounted at `/datastore` → PUID/PGID `3131:3131`, then applies `u=rwX,g=,o=`                                                                                                                                                    |
| dawarich             | `dawarich-init`             | Validates required decrypted values; chowns `./data/public`, `./data/storage`, `./data/watched`, `./data/app-tmp`, `./data/sidekiq-tmp` → `3128:3128`; `./data/redis` → `999:999`                                                                                                  |
| dozzle               | `dozzle-init`               | With `DOZZLE_AUTH_PROVIDER=oidc`, validates the OIDC and MCP secrets; chowns `./data`                                                                                                                                                                                              |
| frigate              | `frigate-init`              | Seeds `./config/config.yml` → `./data/config/` on first deploy (`cp -n`)                                                                                                                                                                                                           |
| gatus                | `gatus-init`                | Copies `./config/config.yaml` → `./data/sidecar-config/` (config mounted `:ro`)                                                                                                                                                                                                    |
| home-assistant       | `home-assistant-init`       | Seeds `./config/configuration.yaml` → `./data/config/` on first deploy (`cp -n`)                                                                                                                                                                                                   |
| homepage             | _(removed)_                 | None — config is git-tracked and read-only; no init needed                                                                                                                                                                                                                         |
| immich               | `immich-init`               | `/mnt/archive-pool/private/photos/immich` (+ `DAC_OVERRIDE`), `./data/model-cache`                                                                                                                                                                                                 |
| karakeep             | `karakeep-init`             | `docker.io/library/busybox:1.38.0`; creates and chowns `./backups/db-backup`, then chowns `./data/karakeep` and `./data/meilisearch` → `3130:3130`                                                                                                                                 |
| matter-server        | `matter-server-init`        | `./data`                                                                                                                                                                                                                                                                           |
| memos                | `memos-init`                | `./data` → PUID/PGID `3129:3129`                                                                                                                                                                                                                                                   |
| metube               | `metube-init`               | `./data/state`                                                                                                                                                                                                                                                                     |
| mosquitto            | `mosquitto-init`            | `./data/data`, `./data/log`                                                                                                                                                                                                                                                        |
| open-archiver        | `open-archiver-init`        | `docker.io/library/busybox:1.38.0`; chowns directory roots `./data/archive`, `./data/scratch`, `./data/meilisearch` → UID/GID `3132:3132`; `./data/postgres` → `70:70`; `./data/valkey` → `999:1000`; applies `u=rwX,g=,o=` non-recursively by default and mode `0700` to `./data` |
| openclaw             | `openclaw-init`             | `./data` (chown to `3127:3127`, + `DAC_OVERRIDE` because OpenClaw creates it mode 0700); top-level `./mcp` directory only (non-recursive chown to `3127:3127`) for `openclaw-mcp-install`                                                                                          |
| outline              | `outline-init`              | `./data/data` (chown to UID 1000 — image-internal `node` user)                                                                                                                                                                                                                     |
| plex                 | `plex-init`                 | `docker.io/library/busybox:1.38.0`; chowns `./data/config` (not tracked `./config`) and `./backups` → Plex PUID/PGID `911:3200`                                                                                                                                                    |
| pocket-id            | `pocket-id-init`            | `docker.io/library/busybox:1.38.0@sha256:a46257e06c82ad85242d0d38077d0a52d9896389ca60a1a59d3463db586e5fa4`; validates required inputs, chowns only `./data` → PUID/PGID `3133:3133`, mode `0700`; never `./config`                                                                 |
| traefik              | `traefik-init`              | `./data/acme`                                                                                                                                                                                                                                                                      |
| traefik-forward-auth | `traefik-forward-auth-init` | `./data`                                                                                                                                                                                                                                                                           |
| trek                 | `trek-init`                 | `docker.io/library/busybox:1.38.0`; validates required inputs, recursively chowns `./data/app` and `./data/uploads` under `/data` → PUID/PGID `3134:3134`; applies `u=rwX,g=,o=` and mode `0700` to `/data`; never modifies `./config`                                             |
| trek-export          | `trek-export-init`          | `docker.io/library/busybox:1.38.0`; validates `TREK_API_KEY` (not empty, `GENERATE` or `CHANGE_ME`; must start with `trek_`), creates `./data/export` and `./data/state` → UID/GID `3137:3137`, mode `0700`; never modifies `./config`                                             |
| vector               | `vector-init`               | `docker.io/library/busybox:1.38.0`; `network_mode: none`, only `CHOWN`; rejects an empty, `GENERATE` or `CHANGE_ME` `DOMAINNAME`, then creates `./data/vector`, `./data/vector-journal` and `./data/vector-syslog` and chowns them → UID/GID `3146:3146`; never `./config`         |
| victoria             | `victoria-init`             | `docker.io/library/busybox:1.38.0`; `network_mode: none`, only `CHOWN`; rejects an empty, `GENERATE` or `CHANGE_ME` `DOMAINNAME`, then creates `./data/metrics` and `./data/logs` and chowns them → UID/GID `3142:3142`; never `./config`                                          |
| vmagent              | `vmagent-init`              | `docker.io/library/busybox:1.38.0`; `network_mode: none`, only `CHOWN`; rejects an empty, `GENERATE` or `CHANGE_ME` `DOMAINNAME`, then creates `./data/vmagent` (remote-write queue) and chowns it → UID/GID `3149:3149`; never `./config`                                         |
| warehouse            | `warehouse-init`            | `docker.io/library/busybox:1.38.0`; validates the five required secrets, creates `./data/postgres` and chowns it → PostgreSQL image identity `70:70`; mode `0700` on `./data` and `./data/postgres`; never `./config`                                                              |
| wmbusmeters          | `wmbusmeters-init`          | `./data/logs`, `./data/state`                                                                                                                                                                                                                                                      |

`trek-init` rejects empty or sentinel-valued required secrets, including both
OIDC credentials, before changing permissions. It validates
the encryption key's 32-byte hex encoding. The app uses a direct `user:`
identity, not PUID/PGID environment variables. See the
[TREK access model](#trek-network-and-access-model).

`changedetection-init` validates that `DOMAINNAME` is populated and is neither
`CHANGE_ME` nor `GENERATE` before touching permissions. It runs without a
network and retains only `CHOWN`, `FOWNER`, and `DAC_OVERRIDE` for ownership,
permission tightening, and traversal of private paths on repeat deployments.
It only changes `./data`, never `./config`. The app uses a direct `user:`
identity rather than PUID/PGID environment variables.

`dawarich-init` uses `docker.io/library/busybox:1.38.0`. Its container mount
targets are `/public`, `/storage`, `/watched`, `/app-tmp`, `/sidekiq-tmp`, and
`/redis`; it never changes ownership under `./config`. Before changing
permissions, it rejects any required decrypted value that is empty or equals
`CHANGE_ME`. It retains only `CHOWN`, `FOWNER`, and `DAC_OVERRIDE`;
`DAC_OVERRIDE` is required to traverse mode `770` runtime paths on repeat
deployments. PostGIS and Redis depend on successful init completion, preventing
a placeholder database password from initializing PostGIS; the application and
worker start only after their backends are healthy.

`karakeep-init` uses `docker.io/library/busybox:1.38.0` to validate the required
domain, NextAuth secret, Meilisearch master key, mobile proxy token, and backup
passphrase before assigning `./data/karakeep`, `./data/meilisearch`, and the
newly created `./backups/db-backup` child to `3130:3130`. It mounts
`./backups` at `/backups` so it can prepare the child without changing the
parent mount root. It never changes ownership under `./config`.

`open-archiver-init` validates `DOMAINNAME` and the eight generated secret
variables before changing permissions, rejecting empty values, `GENERATE`,
and `CHANGE_ME`. Both encryption keys must encode exactly 32 bytes as
64 hexadecimal characters. The init runs without networking and retains only
`CHOWN`, `FOWNER`, and `DAC_OVERRIDE` for private runtime paths. It mounts
only `./data`; tracked `./config` is never chowned or written. Runtime
identities use direct `user:` settings, not PUID/PGID environment variables.
Routine init explicitly sets `OPEN_ARCHIVER_REPAIR_PERMISSIONS=false` and
uses `umask 077`: it creates and sets ownership/modes on the five directory
roots, plus mode `0700` on `/data`, without walking the archive or database
contents. Restored trees require an operator-only run with
`OPEN_ARCHIVER_REPAIR_PERMISSIONS=true`, after stopping all writers and
preserving the existing state. Only the five named runtime trees are repaired
recursively; see the [recovery procedure](BACKUP.md#recovery-procedure).
The separate `open-archiver-migrate` one-shot waits for healthy PostgreSQL
and must exit successfully before the app starts.

`warehouse-init` rejects an empty, `GENERATE`, or `CHANGE_ME` value for
`POSTGRES_ADMIN_PASSWORD`, `WAREHOUSE_DB_PASSWORD`, `DW_EXPORTER_PASSWORD`,
`DW_LOADER_PASSWORD`, and `DB_ENC_PASSPHRASE` before changing permissions, so
a deployment fails closed until the owner generates them. It runs without a
network and retains only `CHOWN`, `FOWNER`, and `DAC_OVERRIDE`. It assigns
`./data/postgres` to the PostgreSQL image identity `70:70`, not to
`svc-app-warehouse`; the dedicated account is used by the backup process and
`warehouse-load`. See the
[Warehouse access model](#warehouse-network-and-access-model).

---

**Exception — hardened direct-non-root override:**

The upstream Dawarich image normally starts as root and uses its PUID/PGID
entrypoint to prepare data before dropping privileges. This stack instead
prepares every writable path with `dawarich-init`, then runs both the Rails
application and Sidekiq worker directly as `3128:3128`. The web container
explicitly uses `web-entrypoint.sh` with
`bin/rails server -p 3000 -b ::`; the worker explicitly uses
`sidekiq-entrypoint.sh`. Both containers use a read-only root filesystem, drop
all capabilities, and set `no-new-privileges=true`. This bypasses the upstream
root-start permission model while preserving its role-specific startup
scripts and required writable paths.

The Rails health check sends `X-Forwarded-Proto: https` with its internal HTTP
request. Because `APPLICATION_PROTOCOL=https` enables Rails `force_ssl`,
omitting the header redirects the probe instead of returning the expected
health response. The Sidekiq health check invokes the image's Ruby interpreter
to inspect `/proc/1/cmdline` and verify that PID 1 contains `sidekiq`. The image
does not include `pgrep`/procps, so the check does not depend on those
utilities.

Karakeep follows a similar direct-process pattern. The published all-in-one
image normally starts its web and worker processes as root under s6-overlay.
This deployment sets `USING_LEGACY_SEPARATE_CONTAINERS=true` and launches the
split web and worker processes directly as `3130:3130`; the web command applies
database migrations before serving traffic. Meilisearch also runs as
`3130:3130`. The web, worker, and Meilisearch containers use read-only root
filesystems, drop all capabilities, and enforce resource limits. The
root-start s6 backup sidecar omits a read-only root filesystem and uses the
restricted capability set documented in
[Karakeep Network and Access Model](#karakeep-network-and-access-model).

Karakeep enables browser crawling with `CRAWLER_HEADLESS_BROWSER=true` and
`BROWSER_WEB_URL=http://karakeep-chrome:9222`. changedetection.io defaults to
`html_webdriver` with `PLAYWRIGHT_DRIVER_URL=http://172.30.100.22:9222`.
Both applications wait for healthy Chrome; Chrome waits for its healthy proxy.

Both browser definitions use `dhi.io/playwright:1.63.0-debian13` and are active
by default, without profiles, with a mandatory Chromium `153.0.8010.52` minimum
and no active version exception.
The browser runs as
`65532:65532` with a read-only root, `init: true`, dropped capabilities,
`no-new-privileges`, tmpfs scratch, a fixed 512-task cap
(processes and threads), and
`${CHROME_MEM_LIMIT:-2048m}`. Its Squid proxy adds
`${BROWSER_PROXY_MEM_LIMIT:-256m}` and a separate 100-PID limit.
The browser cap provides initial headroom, not a production capacity guarantee.
Changes require a reviewed Compose edit; no environment override is supported.
The shared Node launcher checks Chromium's version before launch and provides an
IPv4 TCP CDP relay on port `9222` to loopback port `9223`. See
[Browser Egress Policy](#browser-egress-policy-public-websites-only).

**Exceptions — s6-overlay and root-start containers:**

Some images cannot use `read_only: true` or `user:` because their init system (s6-overlay) requires a writable root filesystem and starts as root before dropping privileges internally. `cap_drop: ALL` is **still required** for these images — only the specific capabilities that s6-overlay needs are re-added via `cap_add`. Each such container must include a comment block in the compose file explaining the deviation. This applies to:

- **LinuxServer images** (e.g., `unifi-network-application`, `plex`) — use `PUID`/`PGID` environment variables for internal privilege dropping; omit `user:` and `read_only`. Add back `CHOWN`, `SETUID`, `SETGID`, and `SETPCAP` via `cap_add`.
- **LinuxServer socket-proxy** — runs as root by design to proxy the Docker socket. Does not support custom users, mods, or scripts. Omit `cap_drop: ALL`; `no-new-privileges` and `read_only` are still applied.
- **tiredofit/db-backup** — uses `USER_DBBACKUP`/`GROUP_DBBACKUP` for internal privilege dropping; omit `user:` and `read_only`.
- **nfrastack/db-backup** — starts as root with a writable root filesystem, then selects an internal backup identity. Verify the image-supported variables rather than assuming legacy settings work; Open Archiver uses `DBBACKUP_USER`/`DBBACKUP_GROUP` and a pre-init account check.
- **mvance/unbound** — starts as root and drops privileges to the `_unbound` user internally; its startup script generates `unbound.conf` and creates subdirectories at runtime, so omit `user:` and `read_only`.
- **meeb/tubesync** — uses s6-overlay: `tubesync-config-init` sets the `app` user's `PUID:PGID` and prepares app-owned `/config` directories (mode 0755) and `/run/app` (mode 0700); service startup scripts finish root-level setup before dropping privileges to `app`. Omit `user:` and `read_only:`. Retain `cap_drop: ALL` and `no-new-privileges`; add back `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETUID`, `SETGID`, and `SETPCAP` via `cap_add`. `FOWNER` permits chmod after chown; `DAC_OVERRIDE` lets root create `/config/state/hat` and access `/run/app` despite their app ownership and restrictive modes.
- **ghcr.io/home-assistant/home-assistant** — uses s6-overlay (confirmed by `s6-rc` log lines). Omit `user:` and `read_only:`. Add back `CHOWN`, `SETUID`, `SETGID`, `SETPCAP` via `cap_add` (standard s6-overlay set). Also add `NET_RAW` — required by HA's built-in DHCP watcher integration, which opens raw `AF_PACKET` sockets to track devices; without it HA logs `[Errno 1] Operation not permitted` at startup and the DHCP integration stops working. No TrueNAS service account or init container is required — s6-overlay manages `/config` ownership internally.
- **ghcr.io/esphome/esphome** — compiles C++ firmware at runtime using platformio, downloading platform packages and managing build artifacts across `/config/.esphome/`. Requires extensive filesystem writes; omit `user:` and `read_only:`. `cap_drop: ALL` is applied; no additional capabilities are needed.
- **ghcr.io/blakeblackshear/frigate** — runs as root; manages its own internal processes (nginx, go2rtc, detector workers) and requires access to hardware devices (GPU, optional Coral TPU). Omit `user:` and `read_only:`. `cap_drop: ALL` is applied; no additional capabilities are needed.
- **ghcr.io/bitwarden/lite** — bundles nginx + multiple .NET services (admin, api, identity, icons, notifications, sso, scim, events) under `supervisord`. The entrypoint runs as root to generate the IdentityServer PFX certificate, create the in-container `bitwarden` user from `PUID`/`PGID`, chown `/etc/bitwarden` and the nginx/supervisor paths, then `exec su-exec` into supervisord as the runtime user. Omit `user:` and `read_only:`. Add `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETGID`, `SETUID`, and `SETPCAP` via `cap_add` (chown chain + privilege drop).

Each exception is documented with a comment block in the compose file explaining why the deviation is necessary.

**Minimum `cap_add` for LinuxServer/s6-overlay images:**

| Capability | Why it is needed                                                                     |
| ---------- | ------------------------------------------------------------------------------------ |
| `CHOWN`    | s6-overlay chowns mounted volumes (e.g., `/config`) to `PUID:PGID` at startup        |
| `SETUID`   | s6-overlay calls `setuid()` to drop from root to `PUID`                              |
| `SETGID`   | s6-overlay calls `setgid()` to drop from root to `PGID`                              |
| `SETPCAP`  | s6-overlay clears the bounding capability set before exec-ing the application daemon |

All other default Docker capabilities (`NET_RAW`, `NET_BIND_SERVICE`, `MKNOD`, `AUDIT_WRITE`, `SYS_CHROOT`, `FSETID`, `FOWNER`, `DAC_OVERRIDE`, `KILL`) remain dropped unless an explicitly documented app-specific requirement justifies adding them back.

**Pitfalls specific to s6-overlay images:**

- **`read_only: true` silently breaks `PUID`/`PGID`.** s6-overlay writes the UID/GID entries to `/etc/passwd` and `/etc/group` during startup before dropping privileges. With `read_only: true` those writes fail silently and the container continues running as the image default (UID 911 for LinuxServer Plex), ignoring `PUID`/`PGID` entirely. Always omit `read_only` for s6-overlay images when working with subprcesses in the container such as Plex that need access to volumes.

- **`group_add` does not grant supplementary groups to the application process.** `group_add` adds GIDs to the credentials of PID 1 (s6-overlay, which runs as root). When s6-overlay drops privileges to run the application it re-initialises the process's supplementary groups from `/etc/group` inside the container — where the host-only GID does not exist. The result is that the application process has no membership in the added group. To grant an s6-overlay image membership in a host GID, set that GID as `PGID` (primary group) or ensure the image's own group-setup mechanism adds it. The correct approach for LinuxServer images is to set the desired GID via the `PGID` env var; s6-overlay will then create the `/etc/group` entry and the application process will run with that GID.

## Config Template Substitution: Envsubst Init Containers

Some services need secrets or environment-specific values (domain names, API keys) injected into their configuration files at deploy time. Since these config files are committed to Git as templates with `${VAR}` placeholders, a separate init container processes them before the main service starts.

**Pattern:** An `<app>-init` container mounts `./config` as `/templates:ro`, runs `envsubst.sh` to replace `${VAR}` placeholders with values from `secret.sops.env`, and writes the processed output to `./data/`. The main container then mounts the processed file from `data/` as `:ro`.

This keeps secrets out of Git (the template only contains placeholder names) while the processed config with real values lives in `data/` which is gitignored.

`envsubst.sh` fails the init container when the template is missing or when a `${VAR}` placeholder is still unresolved after substitution, so a missing secret stops the deploy before the main container starts.

**Per-server template selection:** the init script reads the template named by the `TFA_CONFIG_TEMPLATE` environment variable (default `config.yaml`) and always writes `data/config.yaml`. A server compose override can set the variable to use a different template. `traefik-forward-auth` uses this on svlazext, where `compose.svlazext.yaml` sets `TFA_CONFIG_TEMPLATE=config.svlazext.yaml` (Entra ID only) while svlnas uses the default template (Entra ID and Pocket ID). Each server's secrets file must supply every placeholder of its template.

**Services using this pattern:**

| Service              | Init container              | Template → Output                                                                                      |
| -------------------- | --------------------------- | ------------------------------------------------------------------------------------------------------ |
| adguard (unbound)    | `adguard-unbound-init`      | `config/unbound/*.conf` → `data/unbound/*.conf`                                                        |
| traefik-forward-auth | `traefik-forward-auth-init` | `config/config.yaml` (or `config/config.svlazext.yaml` via `TFA_CONFIG_TEMPLATE`) → `data/config.yaml` |

### AdGuard Unbound Startup Wrapper

The `adguard-unbound` resolver overrides its entrypoint with `/sbin/tini -- /bin/sh -ec`. At each container start, the wrapper uses `sed -i` on the ephemeral `/usr/local/unbound/unbound.conf` to re-enable the `conf.d` and `zones.d` `include-toplevel` directives, validates that both exact directives are present, then runs `exec /entrypoint` to preserve the image's upstream initialization and privilege drop. `DAC_OVERRIDE` is added only because `sed` must rewrite this config within the image filesystem.

No generated base config is bind-mounted. This avoids the first-deploy bind-mount race and ensures each Renovate image update starts with that image's current defaults; the wrapper changes only the two required include directives instead of masking new defaults with an older persistent copy. The healthcheck requires `unbound-checkconf -o control-enable` to return `yes`, proving that the `conf.d` include made the mounted remote-control config effective.

## Networking: DNS Resolution

The chosen architecture separates **host bootstrap DNS** from **everyday LAN
client DNS**. Public resolution for TrueNAS boot, recovery, and image pulls must
not depend on a DNS container hosted on that same NAS.

```mermaid
flowchart LR
    Host["TrueNAS host"] --> Gateway["UniFi gateway"]
    Gateway -->|"public queries"| Public["Public upstream resolver"]
    Gateway -->|"known infrastructure names"| Records["Small manual record set"]
    Client["LAN clients via VLAN DHCP"] --> AdGuard["NAS-local AdGuard"]
    AdGuard --> Unbound["Co-located Unbound<br/>local records + recursion"]
    Unbound -->|"public queries"| Hierarchy["Public DNS hierarchy"]
```

The gateway independently serves a small infrastructure record set alongside
public forwarding. This covers known host/container dependencies, **not the full
client DNS namespace or filtering policy**; it is not complete client DNS
redundancy. There is no automatic record synchronisation with Unbound. See
[DNS configuration and record maintenance](INFRASTRUCTURE.md#dns-configuration-and-record-maintenance)
for the chosen settings and record owners.

### Why the Paths Are Separate

The Azure DNS VM became unavailable after its credits were exhausted, leaving an
unreachable remote secondary that contributed to long DNS delays. Separately,
uncached NAS queries through the gateway received immediate `REFUSED` responses
with `EDE23 Network Error` when the gateway used NAS-local AdGuard as its upstream,
even though router-originated, cached, and direct AdGuard queries worked.
Switching the gateway upstream to a public resolver worked; the exact forwarding
fault was never proven, and this split avoids both that path and NAS bootstrap
coupling.

DNS server lists are not guaranteed ordered primary/backup failover. The inspected
gateway runtime used dnsmasq's `all-servers` setting to query all eligible
upstreams; this is an observation of that configuration, not every UniFi firmware
version. DHCP clients select resolvers according to their own OS behaviour, not
that gateway flag. An unreachable resolver can delay or fail queries; mixing
public and private resolvers in a client list can bypass filtering and return
`NXDOMAIN` or `NODATA` for private names.

### Docker DNS Is Not Independent Split DNS

The tracked Compose files have no `dns`, `dns_search`, or `dns_opt` overrides.
On custom networks, Docker's embedded resolver handles Docker service names;
other lookups default to the host's upstream resolvers unless an out-of-repository
daemon/runtime override changes this. Verify each affected running container's
effective resolver after host DNS changes rather than assuming immediate adoption.

Docker database/cache names and Traefik's Docker backend/forward-auth names do
not require private-domain DNS. IP-addressed Gatus checks with a `Host` header
also avoid hostname resolution for their target, but this does not prove that
HTTP integrations or alerts work. Homepage server-side monitors, Gatus alert
webhooks, and deployment status reporting still need the
[infrastructure records](INFRASTRUCTURE.md#manual-infrastructure-records).
Browser links resolve on the client, not in the Homepage container.

### Desired State: Two Independent Local Resolvers

**The second local resolver is not deployed.** It should run AdGuard with its own
resolving backend on separate always-on hardware or a suitable router-capable
host, with independent storage and power where practical. Another VM/container
on this TrueNAS, or a resolver forwarding back to its AdGuard/Unbound stack,
would not provide the required failure-domain independence.

Either local resolver must provide public resolution and identical internal
answers while the other is unavailable. Client VLANs should then advertise both
local resolver addresses, with matching filtering/client policies and internal
records. Host bootstrap must remain independent of NAS-local DNS. See
[future configuration](INFRASTRUCTURE.md#second-local-resolver-configuration)
and the [validation gate](INFRASTRUCTURE.md#dns-failure-validation) before
advertising a second resolver.

## Networking: Per-Service Isolation

Each service gets its own frontend network (e.g., `echo-server-frontend`, `homepage-frontend`). Traefik joins approved, activated services' frontend networks individually. A blocked candidate such as Open Archiver does not add its network dependency to shared Traefik before a separately reviewed activation change.

**Why not a single shared `traefik-public` network?**

Network-level isolation. With per-service networks, containers cannot communicate with each other — only with Traefik. A shared network would let any compromised container reach every other service. The trade-off is that adding a new service requires adding its network to Traefik's compose file.

Services that need Docker API access get a dedicated **internal** backend network with a socket proxy (e.g., `homepage-backend`). The same pattern applies to databases and other backing services — they sit on an internal backend network with `internal: true`, preventing external routing and ensuring only the application container can reach them.

### IPv4-Only Networks

Every network a compose file defines sets `enable_ipv6: false`, including
`_bootstrap`'s shared networks and a stack's implicit `default` network
(`tests/traefik/networks.bats` enforces it). The TrueNAS Docker daemon
otherwise gives new networks an IPv6 subnet from its default pool
(`fdd0::/..`). A client that prefers the AAAA answer then connects over IPv6,
and every IPv4 rule stops matching: `ClientIP` routers, `ipAllowList`
middlewares, static `ipv4_address` assumptions and trusted-proxy lists. On
2026-12-16 Dawarich's Ruby client reached TREK's gateway from
`fdd0:0:0:3d::2`, and every call returned `404`.

#### Fixed Subnets

Most networks take a subnet from the Docker daemon. A network pins an IPAM
subnet when something depends on its addresses (an `ipAllowList`, a `ClientIP`
matcher, a trusted-proxy list or a static `ipv4_address`) or when its
addressing should stay stable. Pinned blocks come from `172.30.100.0/24`, and
no two networks may overlap.
`tests/traefik/networks.bats` fails when two networks in any
`services/*/compose*.yaml` (base files and server overrides alike) claim
overlapping IPv4 subnets. A block stays unique across svlnas and svlazext, so
an app can move between them. The test skips subnets read from secrets, such as
`arr-egress`'s `${EGRESS_SUBNET}`, and cannot see open pull requests: check
their diffs before picking a block.

#### Recreating Networks After a Configuration Change

Docker cannot change `enable_ipv6`, IPAM/subnet, `internal` or the driver of an
existing network. Compose then tries to recreate the network, but it only
disconnects containers of its own project. The 2026-12-17 `svlnas` rollout of
`enable_ipv6: false` showed every way this goes wrong:

- **A plain deploy takes apps down.** Compose stops the app's containers,
    fails to remove its network with `network X has active endpoints` because
    Traefik or Alloy (another project) is still attached, and leaves the app
    stopped. A scheduled DCCD run does the same as soon as the change merges.
- **Removing only the networks is not enough.** Stopped containers still
    reference the deleted network, and the next `up` fails with
    `container <id> is not connected to the network <net>`.
- **Order matters.** Alloy and Traefik use external networks owned by apps
    that deploy after them alphabetically. DCCD now defers an app that fails with
    `declared as external, but could not be found` and retries it once after the
    remaining apps, so Alloy and Traefik come up last in the same run.

The working order is: pause DCCD, merge, remove every app's containers, remove
the leftover networks, deploy, verify, and only then resume DCCD. Every app is
down from the container removal until its redeploy finishes.

**Before merging** (owner): pause the scheduled DCCD job on every server that
runs an affected app, and wait for a running deployment to finish
(`pgrep -af dccd.sh` prints nothing). On `svlnas` the job is under
**System → Advanced Settings → Cron Jobs**: edit the `dccd.sh` job and clear
**Enabled**. On `svlazext`, comment out the `dccd.sh -S svlazext` line in the
crontab that runs it (`crontab -e`). Then merge the PR.

Run both procedures in Bash. The login shell on the hosts may be Zsh, which
does not word-split `and`, so the loops would treat the whole list
as one name. Start Bash and source the aliases first:

```sh
bash
source /mnt/vm-pool/apps/scripts/aliases.sh # svlazext: /opt/apps/scripts/aliases.sh
```

On `svlnas`:

```sh
cd /mnt/vm-pool/apps
# 1. Pull and decrypt the merged change without deploying.
dccd-decrypt
# Repository apps; each runs as Compose project ix-<app> (leading _ stripped).
apps=$(for d in services/*/; do a=$(basename "$d"); [ "$a" = shared ] || echo "$a"; done)
# 2. Volume safety check. `down` without -v keeps named and anonymous volumes,
#    but a recreated container gets a new, empty anonymous volume. Prints each
#    container with Docker volumes; stop and back up any anonymous volume (a
#    64-hex name) that holds data. On 2026-12-17 only immich-server and
#    immich-schema-check had one, an empty /data; all app data is bind-mounted.
for a in $apps; do
    sudo docker ps -aq --filter "label=com.docker.compose.project=ix-${a#_}" |
        xargs -r sudo docker inspect --format \
            '{{.Name}}{{range .Mounts}}{{if eq .Type "volume"}} {{.Name}}={{.Destination}}{{end}}{{end}}'
done | awk 'NF > 1'
# 3. Remove every app's containers. "has active endpoints" errors for apps
#    before Traefik and Alloy are expected; step 4 removes those networks.
for a in $apps; do
    sudo docker compose -p "ix-${a#_}" down --remove-orphans
done
# 4. Remove the leftover networks the repository defines (external ones excluded).
nets=$(for a in $apps; do
    [ -f "services/$a/compose.yaml" ] || continue
    sudo docker compose -p "ix-${a#_}" -f "services/$a/compose.yaml" config --format json 2>/dev/null |
        jq -r '.networks // {} | to_entries[] | select(.value.external != true) | .value.name'
done | sort -u)
for n in $nets; do
    sudo docker network inspect "$n" >/dev/null 2>&1 || continue
    sudo docker network rm "$n" ||
        sudo docker network inspect "$n" --format '{{.Name}} still used by: {{range .Containers}}{{.Name}} {{end}}'
done
# 5. Deploy everything. Alloy and Traefik are retried after the network owners.
dccd-all
# 6. Verify: both print nothing when every network is IPv4-only and every
#    container is healthy.
for n in $nets; do
    sudo docker network inspect "$n" --format '{{.Name}} ipv6={{.EnableIPv6}}' 2>/dev/null
done | grep -v 'ipv6=false'
dps-bad -l
```

`dccd-all` must end with `All N app(s) deployed successfully`. A network that
step 4 reports as still used belongs to a container outside the repository:
stop or disconnect it, then repeat step 4. If an app fails with
`is not connected to the network`, run its `down` from step 3 again and then
`dccd-app <app>`.

On `svlazext`, the same steps use its app list from `servers.yaml`, its overrides and its project names. In
server mode `dccd.sh` runs Compose without `--project-name` and no compose file
sets `name:`, so each project is named after its directory (`traefik`, not
`ix-traefik`):

```sh
cd /opt/apps
bash scripts/dccd.sh -d /opt/apps -S svlazext -k /opt/apps/age.key -x shared -D
apps=$(yq -r '.servers.svlazext.apps[]' servers.yaml)
for a in $apps; do
    sudo docker ps -aq --filter "label=com.docker.compose.project=$a" |
        xargs -r sudo docker inspect --format \
            '{{.Name}}{{range .Mounts}}{{if eq .Type "volume"}} {{.Name}}={{.Destination}}{{end}}{{end}}'
done | awk 'NF > 1'
for a in $apps; do
    sudo docker compose -p "$a" down --remove-orphans
done
nets=$(for a in $apps; do
    o=""
    [ -f "services/$a/compose.svlazext.yaml" ] && o="-f services/$a/compose.svlazext.yaml"
    sudo docker compose -p "$a" -f "services/$a/compose.yaml" $o config 2>/dev/null |
        yq -r '.networks // {} | to_entries[] | select(.value.external != true) | .value.name'
done | sort -u)
for n in $nets; do
    sudo docker network inspect "$n" >/dev/null 2>&1 || continue
    sudo docker network rm "$n" ||
        sudo docker network inspect "$n" --format '{{.Name}} still used by: {{range .Containers}}{{.Name}} {{end}}'
done
bash scripts/dccd.sh -d /opt/apps -S svlazext -k /opt/apps/age.key -x shared -f
for n in $nets; do
    sudo docker network inspect "$n" --format '{{.Name}} ipv6={{.EnableIPv6}}' 2>/dev/null
done | grep -v 'ipv6=false'
dps-bad -l
```

**Afterwards**: re-enable the cron job on each server only once the
deployment summary and both checks are clean.

A change to a single network can limit `apps` to the projects with a container
on that network, always including Traefik, Alloy and vmagent when they join it, and
`nets` to that network. Taking every app down is slower but cannot miss a
consumer.

### Retired Arr Stack

Bazarr, Lidarr, Prowlarr, qBittorrent, Radarr, SABnzbd, Sonarr, and Spottarr
were retired from the repository on **2026-10-25** because they were unused.
Only those eight apps' containers, frontend attachments, and app-specific routes
are retired. The shared Traefik Forward Auth service and `_bootstrap` remain active.

On full deployment, `_bootstrap` still creates `api-dawarich`, `api-openclaw`, `api-trek`, `api-trek-export`, `arr-egress`,
`arr-stack-backend`, `dawarich-backend`, `iot-backend`, `openclaw-home-assistant`, and
`warehouse-backend` through `arr-egress-init`, which attaches to all ten networks. Its egress validation
still compares the ipify result
with `${DDNS_DOMAIN}`. Retain its SOPS configuration, `${DDNS_DOMAIN}`,
`${EGRESS_INIT_IP}`, `${EGRESS_INIT_MAC}`, `${EGRESS_PARENT_INTERFACE}`,
`${EGRESS_SUBNET}`, `${EGRESS_GATEWAY}`, and the required DNS/internet
connectivity. Despite its name, this init container also creates networks
needed by active Dawarich, IoT, OpenClaw, TREK, TREK exporter, and Warehouse services; it is not part of the
retirement.

The egress check logs only `OK` or `FAIL` with a fixed reason. It never prints
the DDNS hostname or either public IP, because container logs are shipped
unredacted: on svlnas, Vector ships them only to the local VictoriaLogs; on
svlazext, Alloy ships them to Grafana Cloud.
It reads `DDNS_DOMAIN` from its environment at run
time, so the hostname is not stored in the container's `Cmd` either. It counts
only the A records in the answer. Before this, BusyBox `nslookup`'s own resolver
`Address:` line let an unresolvable name pass the check.

**Plex remains active** with its existing frontend network, authentication
policy, monitoring, and read-only media mount. `_bootstrap`'s `content-init` still prepares the
shared content tree for Plex and the other media consumers; dataset retention
does not require keeping the eight retired apps' containers or frontend attachments.
The shared `tz.env` file remains in use by active services and is not retired.

See [Retired Services](RETIRED-SERVICES.md#arr-stack-retirement) for the
operator shutdown/restore procedure and
[Infrastructure](INFRASTRUCTURE.md#retained-arr-account-reservations) for
retained accounts and the historical Spottarr init ownership target.

### Exception: dawarich-backend

Dawarich and vmagent share the external `dawarich-backend` internal bridge:
Dawarich uses it for PostGIS, Redis, backup, and exporter traffic, while vmagent
uses it only to scrape `dawarich-db-exporter`. The `_bootstrap` stack creates
the network before vmagent and Dawarich because its directory sorts first in a
full `dccd.sh` deployment. This ownership and ordering prevent vmagent from
failing on a fresh deployment while keeping the network internal. Redis remains
backend-only. The database backup container also stays backend-only and sets
`ENABLE_NOTIFICATIONS=FALSE`; the remaining `NOTIFICATIONS_EMAIL_*` variables
configure only Dawarich application email.

`dawarich-db-backup` uses the unsupported
`docker.io/nfrastack/db-backup:4.9.2` v4 compatibility artifact from an actively
maintained upstream project. It runs
`backup-now` in one-shot `MODE=MANUAL` mode on every full `dccd.sh` deployment.
The backup job depends on the healthy `dawarich` Rails service rather than only
PostgreSQL, so startup migrations, data migrations, and seeding finish before
the dump can run.
`DEFAULT_COMPRESSION=ZSTD`, `DEFAULT_CHECKSUM=SHA1`,
`DEFAULT_ENCRYPT=TRUE`, and
`DEFAULT_ENCRYPT_PASSPHRASE=${DB_ENC_PASSPHRASE}` produce a ZSTD-compressed,
GPG-encrypted PostgreSQL dump with a SHA1 sidecar.
`DEFAULT_CLEANUP_TIME=2880` retains the artifacts for 2880 minutes. Runtime
testing successfully decrypted the dump and restored it into a fresh PostgreSQL
database.

Version 5.0.0 was intentionally not selected because runtime restore validation
failed with an invalid bigint conversion. Version 4.9.2 preserves the proven v4
workflow, not upstream support for this tag. Pocket ID's backup-only exception
does not cover Dawarich; see the [v4 compatibility constraint](BACKUP.md#v4-compatibility-constraint).

### Exception: iot-backend

The IoT stack (Home Assistant, Mosquitto, ESPHome, Frigate, wmbusmeters) shares a single `iot-backend` internal bridge network so the services can communicate directly. For example, wmbusmeters publishes MQTT messages to Mosquitto, Home Assistant subscribes to MQTT topics, and Frigate sends events via MQTT. This network is created by the `_bootstrap` service and referenced as `external: true` by each IoT app. The backend bridge is `internal: true` and carries no internet route. Matter Server is excluded — it uses `network_mode: host` for mDNS device discovery and Thread border router communication. ESPHome's Device Builder requires its own login (`ESPHOME_USERNAME`/`ESPHOME_PASSWORD`), so `iot-backend` peers cannot use it unauthenticated.

### Exception: openclaw-home-assistant

OpenClaw and Home Assistant share the external `openclaw-home-assistant` internal bridge so OpenClaw can read the svlnas Home Assistant over `http://home-assistant:8123/api/mcp` (Home Assistant's built-in Model Context Protocol Server). Access is read-only first. See [OpenClaw: Home Assistant Access](services/openclaw.md#home-assistant-access-read-only) for the layers that enforce it.

| Property        | Value                                                                                                                                                          |
| --------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Owner           | `_bootstrap`, attached to `arr-egress-init` so the network exists before its consumers (the same pattern as `iot-backend`)                                     |
| Members         | `openclaw` and `home-assistant` only                                                                                                                           |
| Type            | `internal: true` bridge, no internet route. Docker allocates the subnet, it is not pinned                                                                      |
| Not joined      | `iot-backend`. Sharing it would expose Mosquitto, ESPHome, Frigate, and wmbusmeters to OpenClaw                                                                |
| Production HA   | The compose files add no macvlan, host routes, `extra_hosts` or DNS entries for the production Home Assistant on VLAN50. A verified firewall block is required |
| Traefik         | Not used. The Home Assistant router is `chain-no-auth-home-assistant`, and a hostname path would add a DNS and TLS hop and widen the exposure                  |
| Trusted proxies | The existing `trusted_proxies` range in Home Assistant's `configuration.yaml` template already covers the Docker bridge, so no configuration change is needed  |

<!-- dprint-ignore -->
!!! warning "Router firewall block is a prerequisite"
    OpenClaw keeps routed egress through its non-internal `openclaw-frontend`
    bridge, so the internal `openclaw-home-assistant` network does not by
    itself prevent requests to a VLAN50 address. This repository cannot
    enforce the router or UniFi firewall. Verify there that the `svlnas` host
    and its containers cannot reach VLAN50 before setting
    `HOME_ASSISTANT_TOKEN`.

### Internal API gateway

The Internal API gateway lets internal services call allowlisted provider API
paths through Traefik without the browser Forward Auth hop. Consumers call
`http://<provider>.internal-api:8446`. The provider's own API authentication
(for example an API key) still applies to every request.

Dawarich is the motivating example. A direct network from TREK to Dawarich does
not work: `APPLICATION_PROTOCOL=https` enables Rails `force_ssl`, which
redirects plain HTTP requests that lack `X-Forwarded-Proto: https`, and TREK
cannot add that header. Rails host authorization also accepts only
`APPLICATION_HOSTS` (`dawarich.${DOMAINNAME}`), and the public Dawarich route is
behind Forward Auth, which TREK cannot complete. See
[TREK: Dawarich integration](services/trek.md#dawarich-integration).

The TREK exporter is a second consumer, with TREK as provider: router
`trek-api-trek-export` and chain `chain-internal-api-trek`. See
[TREK exporter: network and router](services/trek-export.md#network-and-router).

Dawarich is a third consumer, also with TREK as provider: router
`trek-api-dawarich` on the same `chain-internal-api-trek` chain, for
Dawarich's TREK trip import. See
[Dawarich: TREK integration (internal API consumer)](services/dawarich.md#trek-integration-internal-api-consumer).

Immich is a second provider for TREK: router `immich-api-trek` and chain
`chain-internal-api-immich`, for TREK's read-only Immich photo provider.
Containers cannot resolve the public `photos.${DOMAINNAME}` name, and that
route is behind Forward Auth. Immich does not check `Host`, so no Host rewrite
is needed. See [TREK: Immich integration](services/trek.md#immich-integration).

```mermaid
flowchart LR
    TREK["trek"] -->|"api-trek"| EP["Traefik :8446 internal-api + ipAllowList"]
    EP --> RTR["dawarich-api-trek: ClientIP, GET, six paths"]
    RTR -->|"dawarich-frontend"| DW["dawarich: API key"]
    EP --> RTR4["immich-api-trek: ClientIP, GET, POST search"]
    RTR4 -->|"immich-ingress"| IM["immich-server: API key"]
    EXP["trek-export"] -->|"api-trek-export"| EP
    EP --> RTR2["trek-api-trek-export: ClientIP, GET, four paths"]
    RTR2 -->|"trek-frontend"| TK["trek: API key"]
    DWC["dawarich, dawarich-sidekiq"] -->|"api-dawarich"| EP
    EP --> RTR3["trek-api-dawarich: ClientIP, GET, two paths"]
    RTR3 -->|"trek-frontend"| TK
```

#### Internal API layered controls

| Layer                | Control                                                                                                                                                   |
| -------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Port                 | `internal-api` listens on `:8446` and is not published to the host                                                                                        |
| Network              | One `internal: true` `api-<consumer>` bridge per consumer, owned by `_bootstrap` and joined only by the consumer and Traefik. Providers do not join it    |
| Entrypoint allowlist | `internal-api-ipallowlist@file` admits the union of all consumer subnets and is the single list of consumers                                              |
| Router source pin    | Each router matches `ClientIP` on its consumer's subnet, so another consumer admitted by the entrypoint cannot use this pair's router                     |
| Host                 | Each router matches ``Host(`<provider>.internal-api`)``; Traefik carries that alias on each consumer network allowed to reach the provider                |
| Method and path      | Explicit `Method` plus `Path` or `PathPrefix` allowlist, read-only `GET` by default; `POST` only for a read-only query (Immich metadata search)           |
| Middlewares          | `chain-internal-api-<provider>@file` (rate limit and provider headers) and, when the app checks `Host`, `<provider>-internal-api-host`                    |
| App auth             | The provider still authenticates each request; the gateway never replaces its API keys                                                                    |
| Not a default        | `http`, `https`, `monitoring` and `metrics` set `asDefault: true`; `internal-api` does not, so routers that declare no entrypoint never attach to `:8446` |

#### Internal API naming conventions

| Object                         | Pattern                         | TREK to Dawarich              |
| ------------------------------ | ------------------------------- | ----------------------------- |
| Entrypoint                     | `internal-api` (`:8446`)        | `internal-api`                |
| Consumer network               | `api-<consumer>`                | `api-trek`                    |
| Traefik alias and router Host  | `<provider>.internal-api`       | `dawarich.internal-api`       |
| Router                         | `<provider>-api-<consumer>`     | `dawarich-api-trek`           |
| Chain                          | `chain-internal-api-<provider>` | `chain-internal-api-dawarich` |
| Host rewrite header middleware | `<provider>-internal-api-host`  | `dawarich-internal-api-host`  |

#### Internal API subnet ranges

Consumer networks use `/29` blocks carved from the reserved `172.30.100.32/27`.
In each block the dynamic `ip_range` is the first `/30`, and Traefik takes the
static block base + 6 address, outside the dynamic range.

Every `api-*` network sets `enable_ipv6: false`, like every network in the
repository ([IPv4-Only Networks](#ipv4-only-networks)). The TrueNAS Docker daemon
otherwise gives new networks an IPv6 subnet from its default pool (`fdd0::/..`).
A client that prefers the AAAA answer for `<provider>.internal-api` then
reaches Traefik from an `fdd0::` address, the IPv4 `ClientIP` matcher does not
match, and every call returns `404`. Dawarich's Ruby client does this; TREK's
Node client happened to use IPv4.

| Block              | Dynamic `ip_range` | Traefik address | Network           | Status    |
| ------------------ | ------------------ | --------------- | ----------------- | --------- |
| `172.30.100.32/29` | `172.30.100.32/30` | `172.30.100.38` | `api-trek`        | Allocated |
| `172.30.100.40/29` | `172.30.100.40/30` | `172.30.100.46` | `api-openclaw`    | Allocated |
| `172.30.100.48/29` | `172.30.100.48/30` | `172.30.100.54` | `api-trek-export` | Allocated |
| `172.30.100.56/29` | `172.30.100.56/30` | `172.30.100.62` | `api-dawarich`    | Allocated |

#### Internal API observability

Routers on `internal-api` set `observability.accesslogs=true` and
`observability.metrics=true`. Do not copy `observability.accesslogs=false` from
TREK's browser router.

- **Access logs:** Traefik's global access log keeps only `400-599` responses
    (`accessLog.filters.statusCodes`). Denied and failed calls, for example
    `401` for a wrong key or `404` for an off-list path, method or consumer,
    are logged with source IP, method and path, plus the router name when a
    router matched (`401` lines show `dawarich-api-trek@docker`; unmatched
    `404` lines show `-`).
- **Metrics:** successful calls are not access-logged. They are counted in
    `traefik_router_requests_total{router="dawarich-api-trek@docker"}` and
    `traefik_entrypoint_requests_total{entrypoint="internal-api"}`, which
    vmagent scrapes into the local VictoriaMetrics.
- **Headers:** `accessLog.fields.headers` keeps only `User-Agent` and
    `Content-Type` and drops `Authorization`. Traefik drops all unlisted headers
    by default, so API keys sent as headers are never logged.
- **Query strings:** the logged path includes the query string, so consumers
    must send keys in headers. TREK sends `Authorization: Bearer` to Dawarich
    and `x-api-key` to Immich.

Where to look: Traefik container logs (`docker logs traefik`; on svlnas also
forwarded by Vector to the local VictoriaLogs, on svlazext by Alloy to Grafana
Cloud Loki) filtered on the pair's router (`dawarich-api-trek`
or `airtrail-api-trek`) or on sources from the `api-*` subnets, and the router's
metrics in the VictoriaMetrics UI.

#### Adding an internal API consumer

1. Allocate the next free `/29` from
    [Internal API subnet ranges](#internal-api-subnet-ranges).
2. In `services/_bootstrap/compose.yaml`, add `api-<consumer>` as an
    `internal: true` bridge with `enable_ipv6: false`, `ipam.config` `subnet`
    and `ip_range`, and attach it to `arr-egress-init` like the other networks.
3. In `services/traefik/compose.yaml`, add the network to Traefik with
    `ipv4_address` base + 6 and the `<provider>.internal-api` aliases the
    consumer needs, and declare it `external: true`.
4. Add the subnet to `internal-api-ipallowlist` in
    `services/traefik/config/rules/middlewares.yml`.
5. Attach the consumer service to `api-<consumer>` and declare the network
    external in its compose file.
6. Update the subnet range table and the
    [current pairs](#internal-api-current-pairs) table, and add BATS assertions.
7. Roll out with `dccd-app _bootstrap` before Traefik redeploys (Traefik fails
    to start if an external network does not exist yet), then `dccd-all`.

#### Adding an internal API provider or pair

1. Add router `<provider>-api-<consumer>` on entrypoint `internal-api` with
    `ClientIP` on the consumer's subnet, ``Host(`<provider>.internal-api`)``,
    and an explicit `Method` plus `Path` or `PathPrefix` allowlist.
2. Add `chain-internal-api-<provider>` to
    `services/traefik/config/rules/middlewares-chains.yml`.
3. Add a `<provider>-internal-api-host` header middleware if the app checks
    `Host`.
4. Add the alias `<provider>.internal-api` to Traefik on each consumer network
    that may reach the provider.
5. Set `observability.accesslogs=true` and `observability.metrics=true` on the
    router.
6. Confirm the provider still requires app-level authentication on every
    allowed path.
7. Prove allowed and denied requests with a disposable Traefik test.

Every router on `internal-api` must meet these requirements. They are checked
in CI once the outer-gate check from pull request #1280
(`scripts/check-outer-gates.mjs`) lands.

#### Internal API current pairs

| Consumer      | Provider | Router                  | Allowed                                                                                                                                              | Consumer URL                        | Purpose                                                      |
| ------------- | -------- | ----------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------- | ------------------------------------------------------------ |
| Dawarich      | TREK     | `trek-api-dawarich`     | `GET` on two Public API v1 paths ([Dawarich: TREK integration (internal API consumer)](services/dawarich.md#trek-integration-internal-api-consumer)) | `http://trek.internal-api:8446`     | Read-only trip import                                        |
| OpenClaw      | Karakeep | `karakeep-api-openclaw` | `GET` on two paths, search and single bookmark ([OpenClaw: Karakeep Access](services/openclaw.md#karakeep-access-read-only))                         | `http://karakeep.internal-api:8446` | Read-only bookmark search (stdio MCP server inside OpenClaw) |
| TREK          | AirTrail | `airtrail-api-trek`     | `GET` on three paths ([AirTrail: TREK integration](services/airtrail.md#trek-integration))                                                           | `http://airtrail.internal-api:8446` | Read-only flight log (`flight.read.own` key)                 |
| TREK          | Dawarich | `dawarich-api-trek`     | `GET` on six paths ([Dawarich: TREK integration](services/dawarich.md#trek-integration))                                                             | `http://dawarich.internal-api:8446` | Read-only location history                                   |
| TREK          | Immich   | `immich-api-trek`       | `GET` on eight paths and `POST` on metadata search ([TREK: Immich integration](services/trek.md#immich-integration))                                 | `http://immich.internal-api:8446`   | Read-only photo library                                      |
| TREK exporter | TREK     | `trek-api-trek-export`  | `GET` on four Public API v1 paths ([TREK exporter](services/trek-export.md#network-and-router))                                                      | `http://trek.internal-api:8446`     | Read-only trip export                                        |

TREK needs `ALLOW_INTERNAL_NETWORK: "true"`, a global TREK switch with no
per-host allowlist. It is accepted while TREK has only the administrator user;
loopback and link-local addresses stay blocked.

#### Internal API migration candidates

Not migrated yet; each needs its own review:

- OpenClaw to Home Assistant, currently the internal
    [`openclaw-home-assistant`](#exception-openclaw-home-assistant) network.
    It would become a `home-assistant-api-openclaw` router on the existing
    `api-openclaw` network.
- Karakeep API access for internal clients other than OpenClaw, which
    already uses `karakeep-api-openclaw`.
- TREK's MCP endpoint for OpenClaw's machine client.

### Exception: immich-ingress

Immich's Traefik-facing network is named `immich-ingress` instead of `immich-frontend`, and it is `internal: true`. Traefik declares it as an external network and `immich-server` sets `traefik.docker.network=immich-ingress`. The name deviates from the `<app>-frontend` convention because Docker cannot change an existing network to internal in place while Traefik, another Compose project, is attached; Compose would try to remove and recreate the network and fail. See the [Immich network and egress model](#immich-network-and-egress-model).

### Browser Egress Policy (Public Websites Only)

**Current decision: browser execution enabled with the version floor enforced.** Both
apps use `dhi.io/playwright:1.63.0-debian13` and a dedicated Squid proxy,
active by default without profiles. Normal Compose deployment recreates the
changed browser definitions. Initial DHI adoption remains tag-only under the
repository rule; Renovate will add a digest pin. No custom image publication
is needed.

A fresh pull of the unchanged DHI tag to a disposable
rootful Podman VM reported **Chromium `153.0.8010.52`** from the actual binary,
meeting the configured fixed-version floor.

Both app-specific browser command sets then returned valid CDP discovery
without a version override, with the fixed 512-task cap, UID 65532, read-only
root and 2 GiB memory. Both stopped cleanly. These isolated checks used no
network access; they do not revalidate complete app/proxy workflows. The old
cached `153.0.8010.47` build was rejected with exit code 1 without an override.

| Verified image reference | Digest                                                                    |
| ------------------------ | ------------------------------------------------------------------------- |
| Registry image index     | `sha256:41e897d34bf35331d360bf9a63ecb2aa2d29e38139ab1640897947db674a66c4` |
| Linux amd64 manifest     | `sha256:b7f5663a4c94286c6181b031b9625d02f25066cd0004b1b3b56688e48da3b8b9` |

These are verification references, not Compose digest pins. This confirms the
binary version only, not a production deployment or full application/proxy
revalidation with this build.

The previously inspected DHI image contained Chromium `153.0.8010.47-2~deb13u1`.
Its confirmed Linux issue was the **high-severity V8**
[CVE-2026-93377](https://security-tracker.debian.org/tracker/CVE-2026-93377).
At that review, the CNA description of
[CVE-2026-93372](https://www.cve.org/CVERecord?id=CVE-2026-93372) was
Android-specific; critical Linux applicability was not confirmed.
The known-exploited CVE-2026-85046 finding concerned the former Chromium 151
image, not the September 17 issue. CVE-2026-93377 was not listed in CISA KEV
when checked; absence from that catalog does not establish safety.

`services/shared/config/browser/launch.mjs` retains Google's September 17
fixed-version floor, `153.0.8010.52`. Neither browser definition sets
`BROWSER_ALLOW_UNPATCHED_VERSION`, so the floor is mandatory for both stacks:
older cached `153.0.8010.47` images fail closed. The launcher's exact-version
exception compatibility remains in code but is dormant; it is not an active
deployment exception.

<!-- dprint-ignore -->
!!! warning "Meeting the version floor is not a complete security assessment"
    The verified binary meets the fixed-version floor for the reviewed V8
    issue. This does not establish that all CVEs are fixed, validate production
    TrueNAS, or eliminate browser risk. Squid and container hardening do not
    replace browser security updates.

**Existing-app deployment:** with the aliases already sourced, run
`dccd-app karakeep`, `dccd-app changedetection`, then `dccd-all`.
Verify the actual Chromium version in **both** containers is at least
`153.0.8010.52`, with no exception warning, and verify service health and
browser workflows. The unchanged tag alone does not prove which build is
running. Do not restore the obsolete override to start an older cached image.

The launcher mounts read-only at `/opt/browser/launch.mjs` and runs as
`65532:65532`. After its version check passes, it launches Chromium
with `--no-sandbox` on loopback port `9223` and relays internal port `9222`
to it. A Node health check validates `/json/version` and its WebSocket URL.

changedetection.io and Karakeep each use a dedicated `<app>-browser-proxy`.
Both use the operator-approved Canonical image
`docker.io/ubuntu/squid:7.2-26.04_edge@sha256:77585a8f42b57872b96c6c10de8d0199642256b9390beeb6e99afa5de8a71e1c`
and mount `services/shared/config/browser/squid.conf` read-only at
`/etc/squid/squid.conf`.

Chrome joins only its app's internal browser network. Only the Squid proxy
joins both that control network and the existing browser-egress bridge.
Chrome has no direct internet route, published port, or frontend membership.
The proxy also has no published port or frontend membership. App clients
retain their existing networks; this policy does not filter non-browser
Basic HTTP paths or optional AI calls.

| Control                  | Configuration                                                                                                                                 |
| ------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------- |
| Browser proxy            | `--proxy-server=http://<app>-browser-proxy:3128`                                                                                              |
| Implicit loopback bypass | Removed with `--proxy-bypass-list=<-loopback>`                                                                                                |
| Non-proxied UDP paths    | `--disable-quic` and `--force-webrtc-ip-handling-policy=disable_non_proxied_udp`                                                              |
| Allowed ports            | `80` and `443`; `CONNECT` only to `443`                                                                                                       |
| Destinations             | Eligible public IPv4/native IPv6, excluding configured private, loopback, link-local, reserved/special-use, and transition ranges             |
| IPv6 transitions         | IPv4-mapped addresses checked against IPv4 policy; NAT64 and 6to4 excluded by eligibility/deny rules                                          |
| Request checks           | `host_verify_strict on`; cache-manager access denied                                                                                          |
| Proxy runtime            | Explicit `65534:65534`, read-only root, `cap_drop: ALL`, `no-new-privileges`, 100 PIDs, `${BROWSER_PROXY_MEM_LIMIT:-256m}`, `/tmp` tmpfs only |
| State and logs           | No disk cache or persistent state; access/store logs disabled; diagnostics to stderr; pinger disabled                                         |
| Readiness                | Bundled Perl sends a loopback-destination HTTP request and requires `403`, not just an open socket                                            |

Chrome depends on a healthy proxy, and both applications depend on healthy
Chrome. The denial probe tests one policy path, not every destination rule
or browser workflow.

Immich reuses the same Squid image, runtime hardening, destination deny rules,
and health check for two non-browser proxies, but with a fixed host allowlist
instead of a public-website policy. See the
[Immich network and egress model](#immich-network-and-egress-model).

Both browser and proxy declare `config.watch=../shared/config/browser` and
`config.sha256=${CONFIG_HASH:-}`. The
[config-change mechanism](#config-change-container-recreation) recreates
enabled consumers on their next dccd deployment when the shared launcher or
policy changes.
There are no new host firewall rules, host dependencies, secrets, databases,
or persistent-volume init containers.

<!-- dprint-ignore -->
!!! warning "Public websites only is an intentional restriction"
    Internal-site crawling/monitoring is unsupported. Do not add `DIRECT`
    fallbacks, proxy bypass rules, or additional Chrome egress networks to
    work around denied requests. Unreviewed per-watch proxy overrides are
    outside this policy's assurance and must not be used to bypass it.

The policy targets browser HTTP(S) redirect/subresource SSRF and removes
Chrome's direct internet route. It is **not full native-code compromise
containment**: the launcher uses `--no-sandbox`, and the internal
control network necessarily includes app clients and the proxy. A compromised
native browser can reach those peers. Neither the flags nor Squid make browser
zero-days safe or guarantee protection for arbitrary application fetch/proxy
overrides. Complete DNS-rebinding protection has not been established.

Standalone tests of the pinned Squid image passed public HTTP,
certificate-validated HTTPS, and controlled denial tests for private
literals/hostnames, IPv4-mapped IPv6, NAT64, 6to4, forbidden ports, and
disallowed `CONNECT`. These tests exercised the controlled proxy without
contacting real LAN services.

#### Browser Runtime Validation

The following historical checks predate both the fixed 512-task browser cap
and removal of the version exception. The DHI browser/proxy configuration
passed synthetic runtime checks on a
**rootful Podman test VM**, using the cached DHI image with actual Chromium
`153.0.8010.47`. Both browser logs emitted the explicit unpatched-version
exception warning.

- **Startup and isolation:** both apps, browsers, and proxies were healthy.
    Browser UID `65532`, proxy UID `65534`, read-only browser/proxy roots,
    100-PID limits, no published host ports, and internal-only Chrome network
    membership were confirmed.
- **changedetection.io:** an API-created public-site browser watch persisted
    history and a PNG. Python Playwright passed public HTTPS, a JavaScript
    button click, and screenshot capture through its DHI browser.
- **Karakeep client:** the worker image's actual Playwright `1.59.1` client
    resolved the configured browser URL to IPv4 and passed public HTTPS,
    JavaScript, and screenshot checks through its DHI browser.
- **Private-destination probes:** both actual browsers blocked private
    image/subresource and redirect tests against a controlled canary.
    Positive-control clients reached the canary; browser probes added **zero
    connections**.
- **Restart recovery:** both browsers were restarted without restarting the
    apps. Public fetches, reconnection, and the changedetection watch succeeded
    again; the canary connection count remained unchanged.

These checks did **not** validate production TrueNAS, real Entra/SSO or TLS
termination, the full Karakeep signup/bookmark job flow, or changedetection.io's
browser-step UI/visual selector. Those checks remain pending. The historical
file-state restore evidence remains separate. These checks used the older,
unpatched image, not the newly verified `153.0.8010.52` build, and do not
close the DNS-rebinding assurance gap or prove
native-code compromise containment. See the
[test-runtime requirement](INFRASTRUCTURE.md#stateless-browser-proxies).

### AirTrail Network and Access Model

[AirTrail](services/airtrail.md) runs on svlnas. Its image gate is cleared
by an owner-accepted exception; see its
[adoption status](services/airtrail.md#adoption-status-2026-12-16).
Unbound resolves `airtrail.${DOMAINNAME}` to `${IP_SVLNAS}`, shared Traefik
joins the external `airtrail-frontend` network, and registry key `airtrail`
declares the account and dataset. No service has a Compose profile.

```mermaid
flowchart LR
    User["Browser"] --> FA["Traefik https: chain-auth"]
    Copilot["Copilot app"] --> MCP["Traefik https: airtrail-mcp-rtr"]
    Gatus["Gatus"] --> Mon["Traefik monitoring: GET /api/ping"]
    TREK["trek"] --> GW["Traefik internal-api: airtrail-api-trek"]
    FA --> App["airtrail: Pocket ID OIDC"]
    MCP --> App
    Mon --> App
    GW --> App
    App -->|"airtrail-frontend"| PID["Pocket ID via Traefik alias"]
    App -->|"airtrail-egress"| Squid["airtrail-egress-proxy"]
    Squid -->|"airtrail-proxy-out"| Net["Allowlisted public hosts"]
    App -->|"airtrail-backend"| DB["airtrail-db"]
```

| Network              | Type             | Members and access                                                                                         |
| -------------------- | ---------------- | ---------------------------------------------------------------------------------------------------------- |
| `airtrail-frontend`  | `internal: true` | `airtrail` and Traefik; browser, MCP, monitor and gateway routers, and the issuer alias. No internet route |
| `airtrail-backend`   | `internal: true` | App, PostgreSQL, backup, exporter, and vmagent's `postgres_airtrail` scrape                                |
| `airtrail-egress`    | `internal: true` | App and egress proxy only                                                                                  |
| `airtrail-proxy-out` | Normal bridge    | Egress proxy only; the stack's single route to the internet                                                |

`airtrail-init` and `airtrail-db-upgrade` run with `network_mode: none`. No
container publishes a host port.

**Egress.** AirTrail fetches reference data and lookups on the server side.
`NODE_USE_ENV_PROXY=1` makes Node's `fetch` honour `HTTP_PROXY`/`HTTPS_PROXY`,
so those requests leave only through Squid. Its `dstdomain` allowlist is
`davidmegginson.github.io`, `raw.githubusercontent.com`, `api.github.com`,
`codeload.github.com`, `api.adsbdb.com` and `aviationweather.gov`; it also
denies private and special-use addresses and ports other than 80 and 443. The
[service documentation](services/airtrail.md#networks-and-egress) lists what
each host is for. Map tiles load in the browser, and aircraft photos are
disabled.

**Issuer path.** AirTrail has no direct internet route, so Traefik carries the
alias `id.${DOMAINNAME}` on `airtrail-frontend`. AirTrail reaches the Pocket ID
issuer through Traefik, and `NO_PROXY` lists that host so the request skips
Squid.

| Router              | Entrypoint     | Match and middleware                                                                                                                                                                                                                                | Purpose                                                                      |
| ------------------- | -------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------- |
| `airtrail-rtr`      | `https`        | ``Host(`airtrail.${DOMAINNAME}`)``; `chain-auth-airtrail@file` (Forward Auth outer gate, [#1280](https://github.com/DevSecNinja/truenas-apps/issues/1280); AirTrail CSP for the globe's tile hosts; loose rate limit for the cold-load chunk burst) | Browser UI                                                                   |
| `airtrail-mcp-rtr`  | `https`        | Host, exact ``Path(`/api/mcp`)``, `POST` or `GET`, header `X-Airtrail-Mcp-Token` equal to SOPS `AIRTRAIL_MCP_PROXY_TOKEN` with a 128-hex guard; `chain-no-auth-mobile@file` and `airtrail-mcp-strip` (priority 110)                                 | Copilot app MCP, read-only key ([AirTrail MCP Router](#airtrail-mcp-router)) |
| `airtrail-monitor`  | `monitoring`   | Host, exact ``Path(`/api/ping`)`` and `GET`; `chain-no-auth@file` (exact-path form, [#1364](https://github.com/DevSecNinja/truenas-apps/issues/1364))                                                                                               | Gatus, expects `pong`                                                        |
| `airtrail-api-trek` | `internal-api` | ``Host(`airtrail.internal-api`)``, ``ClientIP(`172.30.100.32/29`)``, `GET`, three exact paths; `chain-internal-api-airtrail@file`                                                                                                                   | TREK, read-only                                                              |

The gateway pair reuses TREK's `api-trek` network and Traefik's alias
`airtrail.internal-api`; AirTrail does not join `api-trek`. AirTrail still
requires the user's API key, and TREK's key has scope `flight.read.own` only.
See [Internal API gateway](#internal-api-gateway) and
[AirTrail: TREK integration](services/airtrail.md#trek-integration).

**Sign-in.** Behind Forward Auth, AirTrail uses native Pocket ID OIDC: a
dedicated confidential client, PKCE S256, callback
`https://airtrail.${DOMAINNAME}/login`, scopes `openid profile email`,
auto-registration on, and the password login form hidden. The instance owner
can be created only on `/setup` before any other user exists; see
[Owner Bootstrap](services/airtrail.md#owner-bootstrap-setup). AirTrail links
OAuth sign-ins to existing accounts by username, which relies on Pocket ID
being a trusted IdP.

### changedetection.io Network and Access Model

Browser fetching and both browser/proxy services are enabled by default in
Compose; no profile activation is required.

| Network                          | Members and access                                                                       |
| -------------------------------- | ---------------------------------------------------------------------------------------- |
| `changedetection-browser`        | App, dedicated Chrome, and browser proxy; internal, IPv4-only CDP and HTTP proxy traffic |
| `changedetection-browser-egress` | Browser proxy only; outbound connections to permitted public websites                    |
| `changedetection-frontend`       | App and Traefik; HTTPS UI/API routing and app outbound traffic                           |

Traefik routes `https://changedetection.${DOMAINNAME}` to the app's fixed
internal port `5000` through `chain-auth@file`. The entire UI and API use this
SSO-protected router. The only other router, `changedetection-monitor`, serves
one static favicon to `GET` requests from Gatus on the internal monitoring
entrypoint; see
[Gatus Internal Monitoring Entrypoint](#gatus-internal-monitoring-entrypoint).
Neither app nor Chrome publishes a host port. Chrome has no Traefik labels
and does not join the frontend network.

```mermaid
flowchart LR
    User[UI or API client] --> Proxy[Traefik: chain-auth]
    Proxy -->|frontend: port 5000| App[changedetection]
    App -->|internal browser network: CDP| Chrome[changedetection-chrome]
    Chrome -->|HTTP proxy| Squid[changedetection-browser-proxy]
    Squid --> Egress[Dedicated egress bridge]
    Egress --> Web[Public websites only]
```

`changedetection-chrome` uses the same DHI tag as Karakeep, but uses a
separate container/network stack. Neither browser nor proxy instance is
shared between apps. The browser's configured identity is `65532:65532`;
the proxy remains `65534:65534`.

| Browser control reservation | Compose value                                   |
| --------------------------- | ----------------------------------------------- |
| Subnet                      | `172.30.100.16/29`                              |
| Dynamic allocation range    | `172.30.100.16/30`                              |
| Chrome `ipv4_address`       | `172.30.100.22` (outside the dynamic range)     |
| App `PLAYWRIGHT_DRIVER_URL` | `http://172.30.100.22:9222`; HTTP CDP discovery |

The reservation provides an IP-based HTTP CDP endpoint, avoiding Docker
hostname `Host` headers and a hardcoded transient WebSocket ID. HTTP discovery
obtains the current endpoint on each connection. IPv4-only control matches
the shared launcher's relay. Keep the subnet/range, Chrome address, and app
driver URL coordinated.

`DEFAULT_FETCH_BACKEND=html_webdriver` selects browser fetching with
`${FETCH_WORKERS:-2}` adjustable workers. Startup waits for successful init
and healthy Chrome. Existing Basic HTTP watch settings are not automatically
migrated; explicitly select the browser fetcher where wanted. DHI browser-step
and visual-selector integration remain pending validation.
The [public-website-only policy and residual risks](#browser-egress-policy-public-websites-only)
apply to this stack; arbitrary per-watch proxy overrides are not covered.

Operational setup and file-state backup limitations are documented in the
[changedetection.io service guide](services/changedetection.md).

### Immich Network and Egress Model

As defense in depth, `immich-server` and `immich-machine-learning` join only
internal networks. Each reaches the internet solely through its own Squid
sidecar, which permits HTTPS `CONNECT` on port 443 to an explicit host
allowlist and denies private and special-use destinations. The proxies are
per-service and deliberately not shared, so each allowlist stays minimal.
The database, Redis, exporter, backup, and schema check containers remain on
`immich-backend` only. Traefik also routes TREK's
[Internal API gateway](#internal-api-gateway) requests (router
`immich-api-trek`) to the server over `immich-ingress`; the server joins no new
network.

| Network                  | Members and access                                                                                                 |
| ------------------------ | ------------------------------------------------------------------------------------------------------------------ |
| `immich-backend`         | Server, ML, Redis, Postgres, exporter, backup, schema check, and vmagent; internal app, cache, ML, metrics traffic |
| `immich-ingress`         | Server and Traefik; internal HTTPS routing, see [naming exception](#exception-immich-ingress)                      |
| `immich-ml-egress`       | `immich-ml-proxy` only; outbound connections to allowlisted model hosts                                            |
| `immich-ml-outbound`     | ML and `immich-ml-proxy`; internal HTTP proxy traffic                                                              |
| `immich-server-egress`   | `immich-server-proxy` only; outbound connections to allowlisted Entra ID hosts                                     |
| `immich-server-outbound` | Server and `immich-server-proxy`; internal HTTP proxy traffic                                                      |

| Proxy                 | Allowlist                                          | Purpose                                                     |
| --------------------- | -------------------------------------------------- | ----------------------------------------------------------- |
| `immich-ml-proxy`     | `huggingface.co`, `.hf.co`, `.modelscope.cn`       | CLIP and facial recognition models; RapidOCR models         |
| `immich-server-proxy` | `login.microsoftonline.com`, `graph.microsoft.com` | Entra ID OIDC discovery, token exchange, JWKS, and userinfo |

```mermaid
flowchart LR
    Traefik -->|immich-ingress| Server[immich-server]
    Server -->|immich-server-outbound| SP[immich-server-proxy]
    SP --> Entra[Microsoft Entra ID]
    Server -->|immich-backend| ML[immich-machine-learning]
    ML -->|immich-ml-outbound| MP[immich-ml-proxy]
    MP --> Models[Hugging Face and ModelScope]
```

`immich-server` sets `NODE_USE_ENV_PROXY=1` alongside `HTTP_PROXY` and
`HTTPS_PROXY`, because Node 24's built-in `fetch` ignores the proxy variables
without it. `NO_PROXY` includes `immich-machine-learning`, so server-to-ML
traffic stays direct over `immich-backend`. Each client depends on its proxy
being healthy; Entra ID OAuth login therefore depends on `immich-server-proxy`.
The Immich version check is disabled and Renovate tracks releases. SMTP
notifications are disabled, reverse geocoding uses data bundled in the image,
and the browser loads map tiles directly.

Both proxies run as `65534:65534` with a read-only root, `/tmp` tmpfs,
`cap_drop: ALL`, `no-new-privileges`, 100 PIDs, and
`${PROXY_MEM_LIMIT:-256m}`, and use the same `403` readiness probe as the
browser proxies. Access logging and caching are disabled. Configs live in
`services/immich/config/squid/`, so the
[config hash](#config-change-container-recreation) recreates the proxies on
change.

Runtime tests in Podman with internal client networks confirmed:

- `huggingface_hub` snapshot downloads and RapidOCR model downloads succeed
    through `immich-ml-proxy`; non-allowlisted hosts are denied and direct
    egress without the proxy fails
- Node `fetch` with `NODE_USE_ENV_PROXY` reaches Entra OIDC discovery and the
    Graph userinfo endpoint through `immich-server-proxy`; non-allowlisted
    hosts are denied, and without the variable `fetch` fails
- `NO_PROXY` keeps `immich-machine-learning` traffic direct

`tests/immich/egress-policy.bats` checks these invariants statically in CI.
Operator procedures (adding a host, troubleshooting, and the `immich-ingress`
migration) are in the [Immich service documentation](services/immich.md#egress-controls).

### Karakeep Network and Access Model

Karakeep uses `karakeep-frontend` for Traefik access to the web container and
outbound worker crawling and optional AI calls. The internal
`karakeep-backend` network carries communication between the web, worker, and
Meilisearch containers. Meilisearch is backend-only; only the web container is
exposed through Traefik.

`CRAWLER_HEADLESS_BROWSER=true` and
`BROWSER_WEB_URL=http://karakeep-chrome:9222` enable browser crawling.
The web service depends on healthy Chrome; Chrome and Squid have no profiles.

| Network                   | Members and access                                                           |
| ------------------------- | ---------------------------------------------------------------------------- |
| `karakeep-backend`        | Web, workers, and Meilisearch; internal application and search traffic       |
| `karakeep-browser`        | Web, workers, Chrome, and browser proxy; internal CDP and HTTP proxy traffic |
| `karakeep-browser-egress` | Browser proxy only; outbound connections to permitted public websites        |
| `karakeep-frontend`       | Web and workers; Traefik access and their outbound traffic                   |

The `karakeep-browser` control network is IPv4-only, matching the
shared launcher's CDP relay. IPv4-only control is not an SSRF mitigation.
The browser definition uses only this internal network; the separate
`karakeep-browser-egress` bridge belongs only to the filtering proxy.

Chrome does not join the frontend or backend networks and has no published
ports or Traefik labels. Over the internal browser network it shares CDP and
HTTP proxy reachability with Karakeep web, workers, and the proxy. It cannot
route directly to the internet.

<!-- dprint-ignore -->
!!! warning "Residual browser and SSRF risk"
    Chrome processes attacker-controlled pages using the
    shared launcher's `--no-sandbox` option. This is an explicit residual
    browser-engine risk, not a safe mode. Non-root execution, container
    hardening, resource limits, and network separation reduce blast radius;
    they do not eliminate browser exploitation. A native-code compromise can
    still reach app/proxy peers on the shared internal control network.

Karakeep validates HTTP(S) URLs, resolved A/AAAA addresses, redirects, and
browser subrequests against private and reserved ranges. This deployment does
not configure internal hostname allowlists. The plain HTTP crawler pins its
validated DNS result. The browser HTTP(S) path adds Squid checks rather
than relying only on app-side validation before browser resolution. The
[public-website-only policy](#browser-egress-policy-public-websites-only)
targets redirect/subresource SSRF without claiming complete DNS-rebinding or
native-code compromise containment. Plain HTTP crawling and optional AI calls
retain their existing app egress, outside this browser proxy.
Review the upstream
[security considerations](https://docs.karakeep.app/administration/security-considerations/)
and
[reviewed source revision](https://github.com/karakeep-app/karakeep/tree/a1a887d5a0c311aacfbe13fcc080b1ddef5b8175)
before changing these controls. Browser configuration and the mandatory
version floor are documented in the
[Karakeep service documentation](services/karakeep.md).

The one-shot `karakeep-db-backup` sidecar is network-isolated. It starts with
the tiredofit image's s6 supervisor as root, then maps
`USER_DBBACKUP=3130` and `GROUP_DBBACKUP=3130` to drop the backup process to
Karakeep's app-owned identity. It reads `db.db` from a read-only mount. The
sidecar mounts `./backups` at `/backup-data` and writes to the pre-owned
`/backup-data/db-backup` child because the image resets read-write mount roots
to root ownership; host output remains `./backups/db-backup`.

The sidecar drops all capabilities and adds only `CHOWN`, `DAC_OVERRIDE`,
`FOWNER`, `SETGID`, `SETUID`, and `SETPCAP`. Reduced-capability runtime testing
proved `DAC_OVERRIDE` necessary for s6 to create root-owned runtime paths
before dropping privileges. The remaining capabilities are the documented s6
path-preparation and privilege-drop set.

The standard `karakeep-rtr` web router applies `chain-auth@file`, and Karakeep
retains its own local user authentication behind that middleware. All
unspecified web and API requests use this router.

The higher-priority `karakeep-mobile-rtr` permits the official mobile app to
bypass interactive Forward Auth only when the request supplies
`X-Karakeep-Proxy-Token: ${KARAKEEP_MOBILE_PROXY_TOKEN}` and its method and
path are in this exact envelope:

| Method | Path                                                 |
| ------ | ---------------------------------------------------- |
| `GET`  | `/api/health`                                        |
| `GET`  | `/api/version`                                       |
| `GET`  | `/api/assets/{single-path-segment}`                  |
| `POST` | `/api/assets`                                        |
| `GET`  | `/api/trpc/{allowlisted-query-or-query-batch}`       |
| `POST` | `/api/trpc/{allowlisted-mutation-or-mutation-batch}` |

The GET tRPC allowlist contains `config.clientConfig`;
`bookmarks.getBookmarks`, `bookmarks.getBookmark`,
`bookmarks.searchBookmarks`, `bookmarks.getReadingProgress`; `lists.list`,
`lists.stats`, `lists.get`, `lists.getListsOfBookmark`; `tags.list`,
`tags.get`; `highlights.getAll`, `highlights.getForBookmark`; and
`users.whoami`, `users.settings`, `users.stats`.

The POST tRPC allowlist contains `apiKeys.exchange`, `apiKeys.validate`,
`apiKeys.revoke`; `bookmarks.createBookmark`, `bookmarks.updateBookmark`,
`bookmarks.deleteBookmark`, `bookmarks.updateTags`,
`bookmarks.summarizeBookmark`, `bookmarks.updateReadingProgress`;
`lists.create`, `lists.edit`, `lists.delete`, `lists.addToList`,
`lists.removeFromList`, `lists.leaveList`; `tags.create`, `tags.update`,
`tags.delete`; `highlights.create`, `highlights.update`,
`highlights.delete`; and `users.updateSettings`, `users.deleteAccount`. Each
tRPC request may name one allowlisted procedure or a comma-separated batch made
entirely from the corresponding method's list.

After a match, the router applies `chain-no-auth@file` and
`karakeep-mobile-strip`; the latter removes `X-Karakeep-Proxy-Token` before
the request reaches Karakeep. A missing or incorrect token, a different
method, or any unlisted path falls through to `karakeep-rtr` and SSO.

Karakeep's discovery/version/config and `apiKeys.exchange` and
`apiKeys.validate` procedures are public upstream, but the mobile router
token-gates them at Traefik. Assets and other user-data routes still require a
Karakeep API key or session and the applicable scope checks. No dedicated
mobile sync or push endpoints exist. `/signup` also remains on the standard
router because the native app opens it in a browser without custom headers.

```mermaid
flowchart LR
    Request --> Match{Correct token, method, and allowlisted path?}
    Match -->|No| SSO[chain-auth]
    SSO --> Standard[Web UI or unspecified API]
    Match -->|Yes| Bypass[chain-no-auth]
    Bypass --> Strip[Strip proxy token]
    Strip --> App{Karakeep route auth}
    App -->|Public upstream| Discovery[Discovery or API-key exchange]
    App -->|Protected| Data[API key/session and scope checks]
```

The mobile app accepts arbitrary custom header name/value pairs in its Server
Address form and applies them to tRPC, health/version, upload, and
Karakeep-local asset requests. Settings are stored in Expo SecureStore, but
their values are visible in the configuration UI. Configure the server as
`https://karakeep.${DOMAINNAME}` with header name
`X-Karakeep-Proxy-Token` and the decrypted
`KARAKEEP_MOBILE_PROXY_TOKEN` value.

Rotate the token by updating the encrypted variable through the approved
[SOPS workflow](CONTRIBUTING.md#generating-random-sops-secrets), deploying,
and then replacing the value on every device. The old token stops working
immediately when the deployment takes effect. The
[Karakeep service documentation](services/karakeep.md) provides the operator
procedure and upstream source references pinned to the audited mobile commit.

### Open Archiver Network and Access Model

**Blocked candidate; production adoption is not approved.** The
[2026-09-27 per-image review](https://github.com/DevSecNinja/truenas-apps/issues/789#issuecomment-5859558979)
records all eight image inputs, exact-digest/platform scan inventories,
maintenance evidence, confidence, and gaps. The inventory gap is closed,
but every image remains **NOT APPROVED**. The published derivative has
fixable HIGH/CRITICAL dependencies.
The hardening and synthetic results below do not establish a secure image or
authorize deployment. Remediation must remain upstream; no patched dependency
fork will be maintained here. Require a verified upstream-fixed artifact or
explicit operator acceptance through a narrowly documented exception under
the [adoption policy](#adoption-gate-and-remediation-ownership).
The integration is implemented with no TrueNAS deployment. Image-bootstrap
commit `831954bc4caac4edee212c2bf07cbabca6267c35` records the published
derivative image's provenance. Findings are recorded
in `services/open-archiver/README.md`.

Open Archiver uses `https://open-archiver.${DOMAINNAME}` with
`chain-auth@file` (ItalyPaleAle's Traefik Forward Auth, not Authelia), then
the app-local `open-archiver-access` Forward Auth middleware with condition
`Role("open-archiver-access")`, followed by local authentication and MFA.
The role gate covers every request, including `GET /setup` and
`POST /api/v1/auth/setup`; a missing role denies access.
Built-in SSO is not available in OSS. Before Custom App creation or route
exposure, create the enabled Users/Groups role in the Entra registration used
by `${AZURE_CLIENT_ID}` and assign only the bootstrap administrator in its
Enterprise application. The shared `main` portal remains unchanged.
Follow the [bootstrap role and fresh-session acceptance procedure](services/open-archiver.md#bootstrap-access-role);
keep the gate after local setup locks and MFA is enabled.
There are no published host ports or UI/API/monitoring bypasses.
Open Archiver intentionally has no Gatus integration or unauthenticated
monitoring router; in-container health checks remain enabled. Adding any
route, including monitoring, requires review.

Shared Traefik currently has neither an `open-archiver-frontend` attachment
nor an external declaration for that network. All eight Open Archiver services,
including init, migration, and backup, have **no Compose profile** and are
selected normally. Initial enrollment is manual TrueNAS Custom App creation:
`dccd.sh -t` skips a missing app config directory, but generic/unscoped dccd
outside TrueNAS mode and raw Compose do not have that enrollment guard and
select this stack. Use the existing TrueNAS aliases and app-first
[rollout](services/open-archiver.md#first-run-setup), not generic discovery.

Per-image adoption and runtime clearance and a reviewed Compose pin of the
approved current-source, published and digest-verified derivative are still
required. Assign only the Entra bootstrap administrator before Custom App
creation. Keep shared Traefik's entries deferred until the Custom App creates
`open-archiver-frontend`; then add the attachment and external declaration to
tracked `services/traefik/compose.yaml` through normal review before the final
`dccd-all`. The include-only Custom App YAML retains `services: {}`.
Do not create untracked overrides or manually connect networks. The diagram
below describes the intended flow after onboarding, not a currently exposed
service.

| Network                  | Members and access                                                                              |
| ------------------------ | ----------------------------------------------------------------------------------------------- |
| `open-archiver-backend`  | Internal: app, migrations, PostgreSQL, Valkey, Meilisearch, and database backup                 |
| `open-archiver-frontend` | App only: outbound mailbox-provider connectivity; Traefik attachment awaits reviewed activation |
| `open-archiver-parser`   | Internal: app and Tika only; no database, queue, search, or Traefik membership                  |

```mermaid
flowchart LR
    User --> Gate["Traefik + chain-auth"]
    Gate --> Role["App-local open-archiver-access role gate"]
    Role --> App["Open Archiver: local auth + MFA"]
    App --> Backend["Internal: PostgreSQL / Valkey / Meilisearch"]
    App --> Parser["Separate internal network: Tika OCR"]
    App --> Mail["Mailbox providers"]
```

| Component            | Security boundary                                                                                                                                                                          |
| -------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| App                  | Five direct Node children under a non-root supervisor; build-time dependencies, separate migrations, read-only root, private disk-backed scratch                                           |
| Backup               | Approved writable-root exception because `/init` writes `/etc/bash/bashrc`; drops all capabilities except `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETUID`, `SETGID`; mounts only backup output |
| PostgreSQL           | Native psql `\getenv` in read-only `config/init-database.sql`; nonsuperuser database owner and authenticated `SELECT 1` health check; admin password never passed to app/migrations/backup |
| Tika                 | Full OCR image; no archive mount, secrets, frontend membership, or direct internet route. Parser exploits can still reach its app peer                                                     |
| Valkey / Meilisearch | Private backend state: queue/transient MFA data and rebuildable but sensitive searchable plaintext, respectively                                                                           |

All containers retain `no-new-privileges` and a 100-task PID limit.
[Identity details](INFRASTRUCTURE.md#open-archiver-identity) cover the backup
pre-init account check and `DBBACKUP_USER`/`DBBACKUP_GROUP` selection.
Detailed runtime settings and image tradeoffs remain in
`services/open-archiver/README.md`.

Earlier local rootless Podman testing passed init/migrations, all five long-running
service health checks, and
[synthetic database/archive/queue recovery](BACKUP.md#open-archiver-synthetic-restore-evidence).
Compose pins the published GHCR derivative, anonymously pulled and recreated
healthy. Repeated init, restart persistence, full reindex, and real HTTPS
proxy-boundary checks passed. Proxy tests used official upstream Traefik
`3.7.10` (not the DHI build), the earlier app labels/repository middleware,
and a synthetic Forward Auth responder. These results do not validate the new
role gate, non-recursive routine init/explicit repair mode, revised
Dockerfile/publication workflow, or Valkey memory
limits under load. The pinned derivative is unchanged; revised
image source has not yet been published or runtime tested. Actual Entra role
configuration, authorization checks, and TrueNAS deployment still require
operator validation under
[issue #789](https://github.com/DevSecNinja/truenas-apps/issues/789).
See [Restore Open Archiver](BACKUP.md#restore-open-archiver): database dumps
alone are not a coordinated archive backup.

### TREK Network and Access Model

[TREK](services/trek.md) `5.3.0` runs on svlnas, deployed through the
[post-merge steps](services/trek.md#post-merge-deployment). The owner created
the dedicated confidential Pocket ID client on 2026-12-12. Live sign-in checks
are optional post-deploy checks (user decision 2026-12-12). Pocket's backup
exception expires 2026-12-21 and does not cover TREK.
TREK's separate [backup-only exception](services/trek.md#temporary-backup-risk-exception-2026-11-22)
records @DevSecNinja's **2026-11-22** acceptance; the coordinator-defined scope
expires **2026-12-22**, with owner review by that date and no automatic renewal.
The `5.3.0` app image change also requires immediate owner review under that
exception. Expiry removes clearance without automatically stopping backups.
Unbound resolves `trek.${DOMAINNAME}` to `${IP_SVLNAS}`, shared Traefik joins
the external `trek-frontend` network, and registry key `trek` declares the
account and dataset. No service has a Compose profile.

| Component          | Access and isolation                                                                                                                                                                                                              |
| ------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `trek`             | `trek-frontend` and internal `api-trek` ([Internal API gateway](#internal-api-gateway)); no host ports; direct non-root Node, read-only root, dropped capabilities, private `/tmp`; native Pocket ID OIDC only                    |
| `trek-db-backup`   | No network; `./data/app:ro` source and writable backup output; exact writable-root s6/capability risk conditionally [accepted until 2026-12-22](services/trek.md#temporary-backup-risk-exception-2026-11-22)                      |
| `trek-export`      | Internal `api-trek-export` only ([Internal API gateway](#internal-api-gateway)); reaches TREK only through router `trek-api-trek-export`; no host ports; direct `3137:3137`, read-only root, dropped capabilities, private `/tmp` |
| `trek-export-init` | No network; validates `TREK_API_KEY`, then prepares only `./data/export` and `./data/state` with `CHOWN`, `FOWNER`, `DAC_OVERRIDE`                                                                                                |
| `trek-init`        | No network; validates secrets, then prepares only runtime data paths with `CHOWN`, `FOWNER`, `DAC_OVERRIDE`                                                                                                                       |

TREK explicitly sets `TREK_SERVICES: "off"` to opt out of upstream's
default automatic enrollment in upstream hosted map services. The tested app
accepted the setting and booted in `off` mode; no community-sharing consent
has been granted. This opt-out is not a network-egress control.

Request flow:

```mermaid
flowchart LR
    User --> Proxy["Traefik: chain-no-auth-trek"]
    Proxy --> App["TREK: native OIDC + authorization"]
    App <-->|OIDC| ID["Pocket ID: dedicated client"]
```

Use issuer `https://id.${DOMAINNAME}`, exact callback
`https://trek.${DOMAINNAME}/api/auth/oidc/callback`, a confidential dedicated
client, scopes `openid email profile`, and username claim `preferred_username`.
No Forward Auth or inferred admin-group mapping applies. Restrict Pocket ID
client assignment to a separate group containing only the bootstrap administrator.
The first SSO user becomes TREK administrator per the upstream v5 wiki.
Then set TREK's invitation/SSO auto-provisioning policy before widening access.

The [TFA template at `a22c8a3f`](https://github.com/DevSecNinja/truenas-apps/blob/a22c8a3fac0d611c4dd3a5a8f948d2b5a69014c2/services/traefik-forward-auth/config/config.yaml)
offers Entra and Pocket in svlnas default portal `main`; svlazext remains
Entra-only. TFA's confidential client uses `POCKET_ID_CLIENT_*` and
`https://auth.${DOMAINNAME}/oauth2/callback`. TREK uses independent
`OIDC_CLIENT_*` credentials and its own callback above. Do not reuse TFA's
client or add `chain-auth`: it does not establish native TREK identity and
may cause two logins. Retain `chain-no-auth-trek` and `OIDC_ONLY=true`. That
chain uses `middlewares-trek-secure-headers`, which matches the shared secure
headers but leaves TREK's own CSP in place so its map tile and routing hosts load.

`trek-monitor` restricts `monitoring` requests to the TREK Host, the
exact `/api/health/ready` path and `GET`, using `chain-no-auth@file`. Gatus targets
`http://172.30.100.6:8444/api/health/ready` with `Host: trek.${DOMAINNAME}` and
`client.ignore-redirect=true`. The shared entrypoint's existing
`monitoring-ipallowlist@file` (`172.30.100.0/29`) and unpublished port remain
unchanged; this is not a general UI/API bypass.

Public `trek-rtr` disables only its own access logs with
`observability.accesslogs=false`: shared Traefik's `400-599` access logs retain
query strings, and Alloy forwards them without redaction. App redaction cannot
protect rejected OIDC `code` or invitation `token` values at the proxy.
TREK therefore loses public-router access diagnostics, not app `LOG_LEVEL=info`,
health checks, metrics, or backup receipts; other routers are unchanged.
The monitoring entrypoint already disables access logs. The
[November 22 synthetic proxy fixture](services/trek.md#november-22-proxy-fixture)
against `5.1.4` is reported successful; full Docker-provider, production TLS, and real
native TREK OIDC sign-in were not tested before merge.

Without a Compose profile, raw Compose or generic dccd outside TrueNAS mode
would start TREK; use the [post-merge steps](services/trek.md#post-merge-deployment).
The [2026-11-21 Linux AMD64 evidence](services/trek.md#november-21-candidate-514)
records the real `5.1.0` → `5.1.4` upgrade, 554-object recovery,
read-only live-WAL backup, retention, app hardening, and repeated direct-app
authorization checks against the superseded `5.1.4`. It does not prove real provider login or Traefik/SSO.
Keys/uploads were unchanged during the database writer test; a coherent
storage-layer recovery set is still required. The
[supplied shared review](services/trek.md#shared-image-review-pocket-coordinator)
was updated by Pocket's coordinator on 2026-11-21. Its narrow local-pipeline
findings and Pocket's later approval are not TREK approval; only TREK's separate
dated exception conditionally accepts the scoped backup risk. Broader review
of TREK's unchanged BusyBox digest remains open. The
[November 21 image scan](services/trek.md#november-21-artifact-scan) and the
[December 5 release review](services/trek.md#release-review-2026-12-05) covered
`5.1.4` and are historical. The
[adopted release review](services/trek.md#adopted-release-530-2026-12-12)
records the 2026-12-12 Trivy scan of `5.3.0` (no fixable HIGH/CRITICAL findings),
the six December 5 advisories as fixed, and `GHSA-g6cr-f6rq-3vcv` as fixed; the
`5.1.4` libxml2 parser findings have not been re-reviewed for `5.3.0`.
The `trek-register-deny` router remains as defence in depth. Registering
`5.3.0`'s back-channel logout URL in Pocket ID is optional and not live-tested.
Read-only source is not a confidentiality boundary: root plus `DAC_OVERRIDE`
can read persisted key files, plaintext scratch and passphrase material, and modify outputs.
Network isolation and the short lifecycle reduce exposure; GPG/SHA1 does not protect against
a compromised backup container or establish output authenticity.

### Pocket ID Isolation

Pocket ID runs on svlnas as the production passkey identity provider. All
three Pocket ID services are profile-free. DNS maps `id.${DOMAINNAME}` to `${IP_SVLNAS}`; active
`services/traefik/compose.yaml` attaches to the stack-owned external
`pocket-id-frontend` bridge.

```mermaid
flowchart LR
    Client["Client: id.${DOMAINNAME}"] --> Traefik["HTTPS Traefik: chain-no-auth-pocket-id"]
    Traefik --> App["Pocket ID: native passkeys"]
```

- **Startup:** init completion → healthy app → one-shot backup. Create the
    frontend network before deploying Traefik; for a rebuild, coordinate cron
    and use the [fresh deployment runbook](services/pocket-id.md#fresh-deployment-runbook).
- **Access:** no host ports or shared backend. The bridge does not restrict
    outbound egress. Native authentication/recovery must not depend on Entra/TFA
    or a Pocket ID-backed Forward Auth chain.
- **Rate limit:** `chain-no-auth-pocket-id` is `chain-no-auth` with the loose
    rate limit. The cold login load preloads 62 JavaScript chunks, and the
    default limit's `429` responses caused "A critical error occurred"; see
    [Traefik rate limit](services/pocket-id.md#traefik-rate-limit).
- **Bootstrap:** the [operator's bootstrap decision](services/pocket-id.md#bootstrap-decision-2026-11-22)
    accepts first-admin claim risk on a fresh instance without a technical
    restriction. Immediately claim and verify the intended admin; an unexpected claim requires isolation
    and security-reviewed recovery, not just an account reset.
- **Privacy:** app Docker log retention, OTEL logs/traces and Pocket ID router
    access logs are disabled. Health/state and backup receipts remain available;
    see [recovery-token controls](services/pocket-id.md#recovery-token-log-privacy).
- **Isolation:** init uses the pinned BusyBox image above, read-only root,
    no network and only `CHOWN`, `FOWNER`, `DAC_OVERRIDE`. It validates inputs
    before changing only `./data` root to the
    [declared identity](INFRASTRUCTURE.md#pocket-id-identity).
    Backup also has no network and reads the SQLite source read-only.
- **Environment:** all three load `tz.env`; only app/init load per-app `.env`.
    Backup receives explicit `DEFAULT_ENCRYPT_PASSPHRASE` without inheriting
    `ENCRYPTION_KEY`, `DOMAINNAME` or raw `DB_ENC_PASSPHRASE`. Restore still
    requires the original app key independently.

The [adoption review](services/pocket-id.md#current-adoption-review-2026-11-22)
owns exact artifact identities, scoped app/init clearance, the backup-only
exception and dated evidence limits.
[Traefik Forward Auth](services/traefik-forward-auth.md#identity-providers)
offers Pocket ID as a second login provider on svlnas (see
[Forward Auth login flow](#forward-auth-login-providers)), and Dozzle,
AirTrail, Dawarich and TREK sign in with it natively. Entra ID remains a
provider.

### Warehouse Network and Access Model

[Warehouse](services/warehouse.md) has a foundation layer and a loader with
TripIt and Untappd sources, pending their first deployment through the
[rollout after merge](services/warehouse.md#rollout-after-merge).
It has no web UI, Traefik router, published port, DNS record, or Homepage tile.
All database traffic stays on the internal `warehouse-backend` network.

| Component               | Access and isolation                                                                                                                                                                                  |
| ----------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `warehouse-db`          | `warehouse-backend` only; runs as `70:70`, read-only root, dropped capabilities; repo-tracked `pg_hba.conf` rejects the `postgres` superuser over TCP and requires SCRAM-SHA-256 for every other role |
| `warehouse-db-backup`   | `warehouse-backend`; starts after a successful `warehouse-load`; dumps as `warehouse`; approved s6 exception (five capabilities)                                                                      |
| `warehouse-db-exporter` | `warehouse-backend`; connects as `pg_monitor` role `dw_exporter` with read-only transactions                                                                                                          |
| `warehouse-init`        | No network; validates secrets, then prepares only `./data/postgres` with `CHOWN`, `FOWNER`, `DAC_OVERRIDE`                                                                                            |
| `warehouse-load`        | `warehouse-backend`; one-shot as `3139:3139`, read-only root; roles `warehouse` and `dw_loader`; inbox read-only                                                                                      |

```mermaid
flowchart LR
    vmagent["vmagent: job postgres_warehouse"] -->|":9187"| Exporter["warehouse-db-exporter"]
    Exporter -->|"dw_exporter"| DB["warehouse-db"]
    Backup["warehouse-db-backup"] -->|"pg_dump as warehouse"| DB
    Inbox["SMB inbox (read-only)"] --> Load["warehouse-load"]
    Load -->|"warehouse, dw_loader"| DB
    Load -.->|"completed successfully"| Backup
```

[vmagent](services/vmagent.md) joins `warehouse-backend` to scrape the exporter. At the network level it
can also reach `warehouse-db:5432`, but it holds no warehouse credentials.
`_bootstrap` creates `warehouse-backend` as an internal network, the same as
`dawarich-backend`, and both the warehouse stack and vmagent declare it
`external: true`. vmagent can therefore join it regardless of deploy order.
The inbox is a separate SMB-shared dataset, `vm-pool/warehouse-inbox`, so
the share does not loosen permissions on the apps tree. `warehouse-load`
holds advisory lock `727500101` for its whole run, so only one loader runs at
a time. The backup sidecar waits for that lock when started on its own, and
the loader waits for any running `pg_dump` before it rebuilds views; see
[Backup Ordering](services/warehouse.md#backup-ordering). Read-only
workstation access through a Traefik TCP route with mTLS is a planned
follow-up, not part of this model. The reader roles `dw_mcp` and `dw_bi`
exist as `NOLOGIN`; the layers that enable their logins own their passwords,
limits, and settings. See the
[Warehouse roadmap](services/warehouse.md#roadmap).

### Victoria Network and Access Model

[Victoria](services/victoria.md) runs VictoriaMetrics and VictoriaLogs on
svlnas. Unbound resolves
`victoria-metrics.${DOMAINNAME}` and `victoria-logs.${DOMAINNAME}` to
`${IP_SVLNAS}`, and Traefik joins the stack's IPv4-only `victoria-frontend`
bridge. No container publishes a host port. `victoria-init` runs with
`network_mode: none`.

```mermaid
flowchart LR
    User["Browser"] --> FA["Traefik https: chain-auth"]
    Gatus["Gatus"] --> Mon["Traefik monitoring: GET /health"]
    FA -->|"read-only paths"| VM["victoria-metrics :8428"]
    FA -->|"read-only paths"| VL["victoria-logs :9428"]
    Mon --> VM
    Mon --> VL
```

| Router                           | Entrypoint   | Match and middleware                                                                                                                                                | Purpose                                                                                  |
| -------------------------------- | ------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------- |
| `victoria-logs-monitor`          | `monitoring` | Host, exact ``Path(`/health`)`` and `GET`; `chain-no-auth@file`                                                                                                     | Gatus                                                                                    |
| `victoria-logs-rtr`              | `https`      | ``Host(`victoria-logs.${DOMAINNAME}`)`` and ``Path(`/`)`` or ``PathPrefix(`/select/`)``; `chain-auth@file`                                                          | Web UI at `/select/vmui/` and the `/select` API                                          |
| `victoria-metrics-monitor`       | `monitoring` | Host, exact ``Path(`/health`)`` and `GET`; `chain-no-auth@file`                                                                                                     | Gatus                                                                                    |
| `victoria-metrics-query-monitor` | `monitoring` | Host, exact ``Path(`/api/v1/query`)`` and `GET`; `chain-no-auth@file`                                                                                               | Gatus `TrueNAS syslog - freshness`; instant queries only, the query string is not pinned |
| `victoria-metrics-rtr`           | `https`      | ``Host(`victoria-metrics.${DOMAINNAME}`)`` and `/`, `/vmui`, `/vmui/*`, exact read-only `/api/v1/` query and status paths, and five VMUI helpers; `chain-auth@file` | VMUI and the read-only query API                                                         |

The UI routers allowlist read paths only. Write, import and insert endpoints,
admin delete, snapshots, `/internal/*`, `/flags`, `/metrics` and `/-/reload`
are never routed, so Traefik answers `404`. The full path list is in the
[Victoria README](services/victoria.md#read-only-path-allowlist).
`tests/victoria/compose.bats` checks both rules against allowed and denied
path fixtures. Both stores disable their Compose health checks (scratch and
distroless images); Gatus probes `/health` through the
[monitoring entrypoint](#gatus-internal-monitoring-entrypoint) instead.
[vmagent](services/vmagent.md) writes svlnas metrics to `victoria-metrics:8428` over the internal
`victoria-backend` network, which this stack owns and vmagent joins as external.
[Vector](services/vector.md) writes svlnas Docker container logs, the
svlnas journal and the TrueNAS middleware and audit logs to
`victoria-logs:9428` over the same network.
No router serves the write path.

### Vector Network and Access Model

[Vector](services/vector.md) ships svlnas Docker container logs (`vector`),
the svlnas systemd journal (`vector-journal`) and the TrueNAS middleware and
audit logs (`vector-syslog`) to VictoriaLogs. Alloy no longer ships svlnas
logs. Vector has no UI, no Homepage tile and no DNS record. The only
published port is `vector-syslog`'s `127.0.0.1:5514/tcp`, on loopback only,
for TrueNAS's remote syslog; nothing on the LAN can reach it. Logs are read
in the [VictoriaLogs UI](#victoria-network-and-access-model).

```mermaid
flowchart LR
    Proxy["vector-docker-proxy (read-only socket)"] -->|"vector-backend"| Vector["vector :8686"]
    Host["host journal, read-only"] --> Journal["vector-journal :8686"]
    TrueNAS["TrueNAS syslog-ng"] -->|"TCP 127.0.0.1:5514"| Syslog["vector-syslog :8686"]
    Vector -->|"victoria-backend"| VL["victoria-logs :9428"]
    Journal -->|"victoria-backend"| VL
    Syslog -->|"victoria-backend"| VL
    Gatus["Gatus"] --> Mon["Traefik monitoring: GET /health"]
    Mon -->|"vector-frontend"| Vector
    Mon -->|"vector-frontend"| Journal
    Mon -->|"vector-frontend"| Syslog
```

| Network            | Members                                                                                     | Access                                                                                                                         |
| ------------------ | ------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------ |
| `vector-backend`   | `vector`, `vector-docker-proxy`                                                             | Internal; the only path to the Docker API                                                                                      |
| `vector-frontend`  | `vector`, `vector-journal`, `vector-syslog`, Traefik                                        | Monitoring only: routers `vector-monitor`, `vector-journal-monitor` and `vector-syslog-monitor` on the `monitoring` entrypoint |
| `victoria-backend` | `vector`, `vector-journal`, `vector-syslog`, `victoria-logs`, `victoria-metrics`, `vmagent` | Internal, owned by the Victoria stack; Vector's push path                                                                      |

`vector-docker-proxy` mounts the Docker socket read-only and allows only
`CONTAINERS`, `EVENTS`, `INFO`, `PING`, `VERSION` and `ALLOW_LOGS`, with
`POST=0`. `vector-journal` does not join `vector-backend` and has no Docker
socket access; it mounts only the host journal and `/etc/machine-id`
read-only. `vector-syslog` does not join `vector-backend` either and mounts
neither the Docker socket nor the journal. `scripts/image-exposure.sh` ignores
loopback ports, so its published port does not change the exposure tier.
`vector-init` runs with `network_mode: none`. Gatus reaches
`vector-monitor`, `vector-journal-monitor` and `vector-syslog-monitor`
through Traefik's monitoring IP with a `Host: vector.${DOMAINNAME}`,
`Host: vector-journal.${DOMAINNAME}` or `Host: vector-syslog.${DOMAINNAME}`
header, so no DNS record is needed.

### vmagent Network and Access Model

[vmagent](services/vmagent.md) and node_exporter collect the svlnas metrics
and write them to VictoriaMetrics. Alloy no longer collects svlnas metrics.
vmagent has no UI, no Homepage tile and no DNS record, and no container
publishes a host port. Metrics are read in the
[VictoriaMetrics UI](#victoria-network-and-access-model).

```mermaid
flowchart LR
    Node["node-exporter :9100"] -->|"vmagent-backend"| Agent["vmagent :8429"]
    Traefik["Traefik :8082 metrics"] -->|"vmagent-frontend"| Agent
    Exporters["app db-exporters :9187"] -->|"app backend networks"| Agent
    Agent -->|"victoria-backend"| VM["victoria-metrics :8428"]
    Gatus["Gatus"] --> Mon["Traefik monitoring: GET /health"]
    Mon -->|"vmagent-frontend"| Agent
```

| Network                                                                                          | Members                                                | Access                                                                                                                                                |
| ------------------------------------------------------------------------------------------------ | ------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------- |
| `vmagent-frontend`                                                                               | `vmagent`, Traefik                                     | IPv4-only, pinned `172.30.100.144/29`; vmagent's scrape of the [metrics entrypoint](#metrics-scrape-entrypoint) and the `vmagent-monitor` router only |
| `vmagent-backend`                                                                                | `vmagent`, `node-exporter`                             | Internal; the only path to node_exporter                                                                                                              |
| `victoria-backend`                                                                               | `vmagent`, `victoria-metrics`, `victoria-logs`, Vector | Internal, owned by the Victoria stack; vmagent's write path                                                                                           |
| `airtrail-backend`, `dawarich-backend`, `immich-backend`, `outline-backend`, `warehouse-backend` | `vmagent` and each `<app>-db-exporter`                 | Internal, external to this stack; the PostgreSQL exporter scrapes                                                                                     |

node_exporter mounts the host `/`, `/proc` and `/sys` read-only and joins
only `vmagent-backend`. vmagent joins the same five app backend networks that
Alloy joined on svlnas, and Alloy on svlnas leaves them, so the set of
collectors that can reach the database networks does not grow. vmagent holds
no database credentials. Its HTTP server, which also accepts unauthenticated
pushed samples, listens only on `127.0.0.1:8429` and its reserved
`vmagent-frontend` address `172.30.100.146:8429`, so nothing on the app
backend networks or `victoria-backend` can write through it (see
[vmagent § Listener](services/vmagent.md#listener)). `vmagent-init` runs with `network_mode: none`. Gatus
reaches `vmagent-monitor` (``Host(`vmagent.${DOMAINNAME}`) && Path(`/health`) && Method(`GET`)``,
`chain-no-auth@file`) through Traefik's monitoring IP with a
`Host: vmagent.${DOMAINNAME}` header, so no DNS record is needed.

### Forward Auth Login Providers

Traefik Forward Auth's `main` portal lists Entra ID and Pocket ID on svlnas. A
portal with more than one provider shows a provider chooser before login, so
every app on `chain-auth@file` or a `chain-auth-*` variant offers both. svlazext
keeps a single provider (Entra ID) and shows no chooser.

```mermaid
flowchart LR
    User["Browser"] --> Gate["Traefik: chain-auth"]
    Gate --> TFA["Traefik Forward Auth"]
    TFA --> Chooser["Provider chooser"]
    Chooser --> Entra["Entra ID"]
    Chooser --> Pocket["Pocket ID: id.${DOMAINNAME}"]
```

- **Pocket ID access:** restricted only in Pocket ID, by limiting the OIDC client
    to one allowed user group. No Forward Auth `?if=` condition is used.
- **Dependency:** Pocket ID is a login option for these apps. Its credentials
    are required to deploy, even for Entra-only users, but Entra sign-in does not
    need Pocket ID to be reachable.
- **Secrets:** `POCKET_ID_CLIENT_ID` and `POCKET_ID_CLIENT_SECRET` live in the
    svlnas `secret.sops.env` only. Missing values fail the init container.
- **Setup:** see the [manual setup steps](services/traefik-forward-auth.md#pocket-id-manual-setup).

### Trusted-Proxy Identity (OpenClaw)

OpenClaw runs `gateway.auth.mode = "trusted-proxy"` and takes the user from `X-Forwarded-User`, which the `main` portal fills from the `email` claim (identical for Entra ID and Pocket ID). The trust boundary has four parts:

- **Source IP:** `openclaw-frontend` has the fixed subnet `172.30.100.24/29` (dynamic range `.24/30`). Traefik's static address on it is `172.30.100.30`, the only entry in `gateway.trustedProxies`. Keep the subnet, the Traefik `ipv4_address` and the OpenClaw setting in step.
- **Header origin:** every shared chain runs `middlewares-strip-identity-headers@file` before `middlewares-forward-auth`, so client-supplied identity headers are deleted on both Forward Auth routes (`openclaw-rtr` on `chain-auth-openclaw`) and routes that skip it (`openclaw-mobile-rtr`, `openclaw-monitor`). Forward Auth then sets `X-Forwarded-User` from its response (`authResponseHeaders`). Stripping after Forward Auth would delete that value. `tests/traefik/config.bats` enforces the order, the strip list and that every Docker-label router to a backend starts with a `chain-*@file`. Traefik deletes request headers with aliasing names on every entry point (`global.aliasHeadersStrategy: delete` in `services/traefik/config/traefik.yml`), so a normalizing backend cannot read a client-supplied alias of an identity header.
- **Authorisation:** `allowUsers` in OpenClaw (exact, case-sensitive). The Pocket ID client group and the Entra enterprise-app assignment gate sign-in. No `?if=` condition is used because Entra ID has no group claim here.
- **Shared token:** removed. OpenClaw refuses to start in this mode while a token is set. Recovery is a switch back to `token` mode (see the [service README](https://github.com/DevSecNinja/truenas-apps/blob/main/services/openclaw/README.md#trusted-proxy-authentication)).

### Dawarich Split Authentication Routers

Dawarich's main HTTPS router uses `chain-auth-dawarich@file` as defense in depth
for the web UI, including protection against exposure of the upstream seeded
demo administrator. The chain combines the loose rate limit, Forward Auth, and
`middlewares-dawarich-secure-headers`. It uses `middlewares-rate-limit-loose`,
like Immich and Home Assistant, because Dawarich 1.24 loads many JS chunks per
page and tripped the default limit with 429 responses. The secure headers set a
restrictive CSP that permits `connect-src 'self' https: wss:`. HTTPS permits
upstream's user-configurable vector, raster, and style basemap URLs; custom
basemap endpoints must use HTTPS, and HTTP custom origins remain intentionally
blocked. Explicit `wss:` permits ActionCable updates for the live map, family
locations, tracks, and notifications because browsers do not consistently treat
`'self'` as authorizing WSS. `worker-src` stays limited to `'self' blob:` for
MapLibre, and the other directives remain restrictive.

Behind Forward Auth, Dawarich signs users in with native Pocket ID OIDC (see
[Pocket ID Sign-In](services/dawarich.md#pocket-id-sign-in)). The
`dawarich-auth-rtr` router (priority 90) matches exactly
`/users/auth/openid_connect/callback` and `/auth/account_link`, uses the same
`chain-auth-dawarich@file`, and sets `observability.accesslogs=false`. Their
query strings carry one-time credentials (`code` and `state`, or the emailed
account-link `token`), and Traefik logs 4xx and 5xx requests with the query,
which would record them.

All other requests use the main router unless one of two higher-priority,
`chain-no-auth@file` routers matches:

| Router                | Match                                                                                                 | Application authentication |
| --------------------- | ----------------------------------------------------------------------------------------------------- | -------------------------- |
| Mobile health         | Correct `X-Dawarich-Proxy-Token` and `/api/v1/health`                                                 | None; returns no user data |
| Mobile data           | Correct `X-Dawarich-Proxy-Token` and any other allowlisted `/api/v1` mobile resource                  | User's Dawarich API key    |
| Third-party ingestion | `POST` to exactly `/api/v1/owntracks/points`, `/api/v1/overland/batches`, or `/api/v1/traccar/points` | Dawarich API key           |

The mobile allowlist contains `health`, `users/me`, `plan`, `settings/mobile`,
`points`, `timeline`, `tracks`, `visits`, `stats`, `insights`, `digests`,
`demo_data`, `families`, `photos`, `countries`, `maps`, `tiles`, and `places`.
The proxy token comes from `DAWARICH_MOBILE_PROXY_TOKEN` in the SOPS-encrypted
service environment and limits the Forward Auth bypass to configured official
clients. `/api/v1/health` intentionally skips API-key authentication upstream
because the iOS app uses it for server and version discovery; it requires only
the proxy token at Traefik and returns no user data. Every other allowlisted
mobile data endpoint requires both the proxy token and the user's Dawarich API
key.

The main router also covers `/sidekiq`. With `SELF_HOSTED=true` on Dawarich
1.24.0, that dashboard requires a signed-in Dawarich administrator account
rather than separate dashboard credentials.

```mermaid
flowchart LR
    Request --> Mobile{Mobile header and allowlisted path?}
    Mobile -->|Yes| Health{Health endpoint?}
    Health -->|Yes| Discovery[Discovery; no user data]
    Health -->|No| MobileAPI[Mobile data with Dawarich API key]
    Mobile -->|No| Ingest{POST to exact ingestion path?}
    Ingest -->|Yes| IngestAPI[Ingestion API with Dawarich API key]
    Ingest -->|No| Entra[chain-auth-dawarich]
    Entra --> Default[Web UI or other route]
```

GPSLogger and PhoneTrack use the OwnTracks endpoint. API login and registration,
`/api-docs`, non-`POST` requests to ingestion paths, and all other endpoints
remain on the main router. Requests with a missing or incorrect mobile proxy
token also fall through to Forward Auth. This prevents the known seeded
`demo@dawarich.app` / `safepassword` credentials from being exchanged for an
API key without first passing SSO; the credentials must still be changed
immediately after first login.

Third-party clients may send API keys in query strings. Because query strings
can be recorded in proxy access logs, access to those logs must be restricted
and exposed keys must be rotated.

A separate `dawarich-api-trek` router serves TREK's read-only add-on on the
internal `internal-api` entrypoint only, so it does not affect the routing
above. See [Internal API gateway](#internal-api-gateway).

### Dozzle MCP Router

The UI router `dozzle-rtr` keeps `chain-auth@file` on the whole host. Behind
Forward Auth, Dozzle signs users in with native Pocket ID OIDC
(`DOZZLE_AUTH_PROVIDER=oidc`) and takes roles and filters from Pocket ID custom
claims (see
[Authentication and Authorization](services/dozzle.md#authentication-and-authorization)).

The `dozzle-mcp-rtr` router takes priority over `dozzle-rtr` and lets Copilot
app agents reach Dozzle's read-only MCP server without Forward Auth, but only on
exactly `/api/mcp` with `POST` or `GET` (Dozzle's handler is stateless, so
`DELETE` is not routed) and an `X-Dozzle-Mcp-Token` header equal to the
SOPS-encrypted `DOZZLE_MCP_PROXY_TOKEN`. After a match,
`chain-no-auth-mobile@file` limits the source to `mobile-ipallowlist` (LAN and
VPN) and strips identity headers, and `dozzle-mcp-strip` removes the header
secret before the request reaches Dozzle. The router passes `Authorization`
through: because an auth provider is set, Dozzle requires
`Authorization: Bearer` with the SOPS-encrypted `DOZZLE_MCP_TOKEN` as an inner
gate. Requests that do not match fall through to Forward Auth. A `HeaderRegexp`
guard that requires 128 hex characters makes the router unmatchable if the
secret is missing at deploy. The `dozzle-monitor` router serves only
`GET /healthcheck`, so the monitoring entrypoint cannot reach the UI or the
MCP endpoint.

Dozzle's own MCP OAuth and discovery endpoints (`/.well-known/*` and
`/api/oauth/*`) and its `/api/auth/*` login paths have no router of their own
and stay behind Forward Auth. Dozzle-native MCP OAuth is app-native, so it does
not count as a gate under the outer-gate rule from
[#1280](https://github.com/DevSecNinja/truenas-apps/pull/1280). The tokens are
for the owner's desktop Copilot app only, never for OpenClaw, Hermes, Paperclip
or other automated agents. The
[Dozzle MCP server documentation](services/dozzle.md#mcp-server) covers the
reasoning, data exposure decision, client setup and validation.

### AirTrail MCP Router

The `airtrail-mcp-rtr` router (priority 110) takes priority over the browser
router `airtrail-rtr` (`chain-auth-airtrail@file`) and lets Copilot app agents reach
AirTrail's MCP server without Forward Auth, but only on exactly `/api/mcp`
with `POST` or `GET` and an `X-Airtrail-Mcp-Token` header equal to the
SOPS-encrypted `AIRTRAIL_MCP_PROXY_TOKEN`. After a match,
`chain-no-auth-mobile@file` limits the source to `mobile-ipallowlist` (LAN and
VPN) and strips identity headers, and `airtrail-mcp-strip` removes the header
secret before the request reaches AirTrail. Requests that do not match fall
through to Forward Auth. A `HeaderRegexp` guard that requires 128 hex
characters makes the router unmatchable if the secret is missing at deploy.
`airtrail-init` does not check the secret, so a missing value closes only the
MCP route and AirTrail still starts.

AirTrail is the inner gate. `Authorization: Bearer <AirTrail API key>` passes
through, AirTrail's `/api/mcp` authenticates from that header only, and every
tool call needs the key's scopes and the user's role permission. The
**Copilot MCP** key holds nine read scopes, so the write tools fail. Header
secrets in labels are readable through `docker inspect` and Dozzle's MCP
server (see [Gatus Internal Monitoring Entrypoint](#gatus-internal-monitoring-entrypoint)),
which makes the API key the gate that matters. The header secret and the key
are for the owner's desktop Copilot app only, never for OpenClaw, Hermes,
Paperclip or other automated agents. The TREK router `airtrail-api-trek`
still returns 404 for `/api/mcp`. The
[AirTrail MCP server documentation](services/airtrail.md#mcp-server) covers
the scopes, data exposure, client setup and validation.

### Edge-Validated Bearer Tokens (jwt-gate)

Machine clients that cannot pass Forward Auth, such as the GitHub Copilot app's
MCP client, sign in to Pocket ID once and send short-lived Pocket ID API
access tokens. The first-party [jwt-gate](services/jwt-gate.md) validates them
at the edge as a ForwardAuth server, out of Traefik's process:

- **Outer gate.** A route uses the `jwt-gate-<route>@docker` ForwardAuth
    middleware together with `chain-no-auth-mobile@file` (LAN and VPN). The
    gate accepts only RFC 9068 access tokens signed with `RS256` by Pocket ID's
    JWKS keys. It checks `iss`, `aud` (the route's resource URL), the time
    claims and a 10-minute lifetime cap, requires `sub` and `jti`, requires
    `client_id` to be on the route's `allowed_clients`, and requires the
    route's scope in the `scope` claim. A token for one API is refused on
    every other route.
- **Upstream credential.** Every route has one: the gate returns the
    service's static bearer in `Authorization` through `authResponseHeaders`,
    which replaces the client's JWT, so the client's token is never passed
    through. The static token lives only in the
    `jwt-gate` stack's environment, not in Traefik's environment or in labels.
- **Discovery.** The gate's 401 carries
    `WWW-Authenticate: Bearer resource_metadata=...`, and a LAN/VPN-only,
    `GET`-only metadata router per host serves the RFC 9728 document at
    `/.well-known/oauth-protected-resource/<path>`. That router has no outer
    gate by design (clients read it before they hold a token); the owner
    approved it as an [exception](services/jwt-gate.md#metadata-routes) on
    2026-12-21.
- **Clients.** Pocket ID has one public client per consuming app (PKCE,
    loopback redirects, the owner's group, 5-minute access tokens, 7-day
    refresh tokens), and each API is granted per service.
- **Only Traefik asks.** The gate answers `/verify` only for its
    `trusted_proxies` (Traefik's static address on `jwt-gate-frontend`) and
    only with Traefik's `X-Forwarded-Host` and `X-Forwarded-Proto`; anything
    else gets 403. A caller that reached the gate directly could otherwise
    trade a valid token for the upstream token.

Traefik reaches the gate over the internal `jwt-gate-frontend` network
(`172.30.100.152/29`, Traefik at `.158`), which also carries Traefik's
`id.${DOMAINNAME}` alias, so the gate reaches Pocket ID without an internet
route. Until the signing keys load, or when they are
older than an hour because Pocket ID is unreachable, the gate answers 503;
there is no fallback credential. The design follows #1387 and the owner's
decision of 2026-12-21 for an out-of-process gate.

### Victoria MCP Routers

The `victoria-metrics-mcp-rtr` and `victoria-logs-mcp-rtr` routers (priority
110, `https`) let Copilot app agents reach the two read-only Victoria MCP
servers on svlnas, but only on exactly `/mcp` with `POST`, `GET` or `DELETE`
(the SSE stream and session teardown). The middlewares are
`chain-no-auth-mobile@file` (the `mobile-ipallowlist` LAN/VPN allowlist and
identity header stripping) and the [jwt-gate](services/jwt-gate.md)
ForwardAuth `jwt-gate-victoria-metrics@docker` or
`jwt-gate-victoria-logs@docker`. jwt-gate validates the client's Pocket ID
access token (signature, issuer, the route's `/mcp` audience and the
`read:metrics` or `read:logs` scope) and, on success, replaces
`Authorization` with the SOPS-encrypted bearer of that server
(`VICTORIA_METRICS_MCP_TOKEN` or `VICTORIA_LOGS_MCP_TOKEN`). Each server checks
that bearer as its inner gate, and its entrypoint wrapper refuses to start
without a valid one. The bearers live only in the jwt-gate and MCP container
environments, never in labels. If a `jwt-gate-*` middleware is missing,
Traefik drops the router and the route is unavailable, not open.

No Forward Auth router matches `/mcp` on these hosts, so a request that does
not match gets Traefik's 404 rather than a Forward Auth fallback. The
`victoria-metrics-mcp-monitor` and `victoria-logs-mcp-monitor` routers serve
only `GET /health/readiness` on the monitoring entrypoint; nothing else on the
MCP listener is routed. The jwt-gate stack serves the RFC 9728 metadata at
`/.well-known/oauth-protected-resource/mcp` on both hosts. Access is for the
owner's desktop Copilot app only, never for OpenClaw, Hermes, Paperclip or
other automated agents. The
[Victoria MCP server documentation](services/victoria.md#mcp-servers) covers
the tools, data exposure, client setup and the adoption gate.

### Cloudflare Tunnel through Traefik

Services that need internet exposure without opening inbound ports use **Cloudflare Tunnel** (`cloudflared`) combined with Traefik. The cloudflared agent establishes an outbound-only connection to Cloudflare's edge network, then forwards requests to Traefik over the shared Docker network. Traefik applies its standard label-based routing and middleware chain before reaching the backend service.

**Traffic flow:**

```text
Internet → Cloudflare edge → cloudflared container → Traefik → backend service
```

All three containers (cloudflared, Traefik, and the backend) share the same frontend network (e.g., `<app>-frontend`). In the Cloudflare Zero Trust dashboard, the tunnel target is set to `https://traefik` with `noTLSVerify` enabled (Traefik presents a self-signed certificate on this hop; TLS is terminated at Cloudflare's edge for the external client). The backend service carries standard Traefik labels (e.g., `chain-no-auth@file` for a public API) so Traefik routes by `Host` header as usual.

No services currently use this pattern — the cloudflared compose stack is retained but paused. When a new public-facing service is added, cloudflared must be re-attached to that app's frontend network.

**Why route through Traefik instead of directly to the backend?**

- Traefik middleware (rate limiting, headers, CORS) applies consistently whether traffic arrives from Cloudflare Tunnel or from the LAN.
- Observability: all requests appear in Traefik's access logs and metrics.
- One routing model: every service is configured via Traefik labels — no split between "Traefik services" and "tunnel-only services."

**When to use Cloudflare Tunnel + Traefik vs Traefik alone:**

| Criteria                       | Traefik only            | Cloudflare Tunnel + Traefik      |
| ------------------------------ | ----------------------- | -------------------------------- |
| Internal services (LAN only)   | ✓                       | —                                |
| Auth-protected public services | ✓                       | ✓ (with `chain-auth@file`)       |
| Public APIs (no auth)          | ✓                       | ✓ Preferred (zero inbound ports) |
| Requires inbound ports         | Yes (80, 443)           | No (outbound only)               |
| TLS termination (external)     | Traefik (Let's Encrypt) | Cloudflare edge                  |

### Gatus Internal Monitoring Entrypoint

Auth-protected services (those using `chain-auth@file`) redirect Gatus health checks to the OAuth login page, causing false-negative alerts. To monitor these services without bypassing network isolation, Traefik exposes a dedicated **monitoring entrypoint** on port 8444.

**How it works:**

1. Each service that Gatus checks through `:8444` (a `gatus.url` on `http://172.30.100.6:8444` or a static endpoint) declares a secondary Traefik router (`<app>-monitor`) that listens on the `monitoring` entrypoint and uses `chain-no-auth@file` instead of `chain-auth@file`. The router matches only the service Host, the exact path Gatus requests and the `GET` method (see **Router scope** below).
2. Gatus sends HTTP requests to `http://172.30.100.6:8444` with the appropriate `Host` header. The IP is Traefik's **static address** on `gatus-frontend` (set via `ipv4_address` in `traefik/compose.yaml`) to avoid Docker DNS falling through to the host's external resolver.
3. Traefik routes the request to the target container over that service's dedicated frontend network.
4. Gatus endpoints also set `client.ignore-redirect: true` as defense-in-depth — if the monitoring router were misconfigured, Gatus would still detect a redirect rather than silently passing.

**Security model — three independent layers:**

1. **Unpublished port.** Port 8444 does not appear in Traefik's `ports:` mapping — the internet cannot reach it regardless of middleware misconfiguration.
2. **Docker network isolation.** Only containers that share a Docker network with Traefik can open a TCP connection to it. However, Traefik joins every service's frontend network, so this alone is insufficient — any container could reach `:8444`.
3. **Entrypoint-level `ipAllowList`.** The `monitoring` entrypoint in `traefik.yml` applies `monitoring-ipallowlist@file` (defined in `middlewares.yml`) which restricts source IPs to the `gatus-frontend` subnet (`172.30.100.0/29`). This runs before any router-level middleware, so it blocks all traffic from other frontend subnets. The `gatus-frontend` network uses a fixed IPAM subnet in `gatus/compose.yaml` to make this deterministic.

All three layers must be defeated for a container on another frontend network to bypass auth via the monitoring entrypoint.

**Router scope (fourth layer):** The `monitoring` entrypoint has no authentication. The source allowlist is its only access control, and `chain-no-auth@file` skips Forward Auth, so a monitor router that matches `Host()` alone serves the whole application to any address in the Gatus subnet. Each monitor router is therefore limited to the single request Gatus makes:

```text
Host(`<host>`) && Path(`<exact Gatus path>`) && Method(`GET`)
```

- Prefer a dedicated health endpoint over `/`. Keep `/` only when the app has no usable unauthenticated one.
- Use `PathPrefix` only when an exact path is impossible. Add the router to `PREFIX_ROUTERS` in `tests/monitoring/routers.bats` with a comment giving the reason. ``PathPrefix(`/`)`` is never allowed.
- Every router must set `entrypoints`. No entrypoint sets `asDefault`, so a router without `entrypoints` attaches to every entrypoint, including `monitoring` and `metrics`, and serves the full app there. This includes routers in server overrides that replace the labels with `labels: !override` (the svlazext AdGuard and Traefik Forward Auth routers). Pinning such routers to `https` does not change client behavior, because the `http` entrypoint redirects to `https` at the entrypoint level.

| Router                           | Health path                          | Note                                                                                                                  |
| -------------------------------- | ------------------------------------ | --------------------------------------------------------------------------------------------------------------------- |
| `adguard-monitor`                | `/`                                  |                                                                                                                       |
| `alloy-monitor`                  | `/-/ready`                           | svlazext override uses Host `alloy-ext`                                                                               |
| `bitwarden-monitor`              | `/alive`                             | Gatus URL changed from `/`; matches the container healthcheck                                                         |
| `changedetection-monitor`        | `/static/favicons/favicon-32x32.png` | Bundled static asset; the main router uses `chain-auth@file`                                                          |
| `dawarich-monitor`               | `/api/v1/health`                     |                                                                                                                       |
| `dozzle-monitor`                 | `/healthcheck`                       |                                                                                                                       |
| `drawio-monitor`                 | `/`                                  |                                                                                                                       |
| `echo-server-monitor`            | `/`                                  |                                                                                                                       |
| `esphome-monitor`                | `/`                                  | Login page while ESPHome login is enabled                                                                             |
| `excalidraw-monitor`             | `/`                                  |                                                                                                                       |
| `frigate-monitor`                | `/api/version`                       |                                                                                                                       |
| `home-assistant-monitor`         | `/`                                  | Frontend shell; Home Assistant enforces its own login                                                                 |
| `homepage-monitor`               | `/api/healthcheck`                   | Gatus URL changed from `/`                                                                                            |
| `immich-monitor`                 | `/api/server/ping`                   |                                                                                                                       |
| `karakeep-monitor`               | `/api/health`                        |                                                                                                                       |
| `memos-monitor`                  | `/healthz`                           | Gatus URL changed from `/`                                                                                            |
| `metube-monitor`                 | `/`                                  | Static SPA shell                                                                                                      |
| `openclaw-monitor`               | `/healthz`                           |                                                                                                                       |
| `outline-monitor`                | `/_health`                           |                                                                                                                       |
| `plex-monitor`                   | `/identity`                          |                                                                                                                       |
| `pocket-id-monitor`              | `/healthz`                           | Access logs disabled, like `pocket-id-rtr`                                                                            |
| `sqlite-web-monitor`             | `/`                                  | Database overview page                                                                                                |
| `traefik-forward-auth-monitor`   | `/healthz`                           |                                                                                                                       |
| `traefik-monitor`                | `/ping`                              | Serves `ping@internal`, never `api@internal` (see below)                                                              |
| `trek-monitor`                   | `/api/health/ready`                  |                                                                                                                       |
| `tubesync-monitor`               | `/`                                  | `/healthcheck` returns 403 to non-localhost clients                                                                   |
| `unifi-guest-monitor`            | `/guest/s/default/`                  | Static endpoint in `services/gatus/config/config.yaml`                                                                |
| `unifi-monitor`                  | `/status`                            | Gatus URL changed from `/`, which redirected to `/manage`                                                             |
| `vector-journal-monitor`         | `/health`                            | `vector-journal`'s Vector API on `:8686`; no UI router and no DNS record                                              |
| `vector-monitor`                 | `/health`                            | Vector API on `:8686`; no UI router and no DNS record                                                                 |
| `vector-syslog-monitor`          | `/health`                            | `vector-syslog`'s Vector API on `:8686`; no UI router and no DNS record                                               |
| `victoria-logs-monitor`          | `/health`                            |                                                                                                                       |
| `victoria-metrics-monitor`       | `/health`                            |                                                                                                                       |
| `victoria-metrics-query-monitor` | `/api/v1/query`                      | Static endpoint in `services/gatus/config/config.yaml`; instant queries only, any metric readable by the Gatus subnet |
| `vmagent-monitor`                | `/health`                            | vmagent on `172.30.100.146:8429`; no UI router and no DNS record                                                      |

An upstream release can rename the changedetection static asset; the check then fails until the `Path()` and `gatus.url` point at a file that exists. See [changedetection.io monitoring](services/changedetection.md#monitoring) and [Pocket ID monitoring](services/pocket-id.md#monitoring).

Some health paths still return data, reachable only from the Gatus subnet:

- SQLite Web `/` is the database overview: table names and database metadata, no rows. Table pages, `/query/` and `POST` return 404 on `:8444`.
- Plex `/identity` returns the machine identifier and version.
- Frigate `/api/version` returns the version. UniFi `/status` returns the version and the server UUID.
- VictoriaMetrics `/api/v1/query` answers any PromQL instant query over every metric, never log content. See [Victoria monitoring query router](services/victoria.md#monitoring-query-router).

`tests/monitoring/routers.bats` enforces the scope offline. It runs in the `monitoring-router-tests` lefthook pre-commit command and in the Tests workflow, and fails when:

- a router on `monitoring` does not match exactly `Host && Path && Method(GET|HEAD)`, or uses `PathPrefix` without a `PREFIX_ROUTERS` entry. It reads Docker labels in every Compose file `dccd.sh` deploys under `services/` (`compose.yaml`, `compose.yml`, `docker-compose.yaml`, `docker-compose.yml`, recursively, skipping `data/` and `backups/`) and in `compose.<server>.yaml` overrides, merged over their base file (a `labels: !override` or `!reset` list replaces the base labels) and every YAML file under `services/traefik/config/rules/`, recursively. A TOML file there fails the guard, because it is not parsed.
- any router has no entrypoints (`entrypoints` label or `entryPoints` key), or a service enables Traefik (any value Traefik parses as true, such as `true`, `1` or `t`; a non-boolean or interpolated value fails) without an HTTP router label and Traefik would still generate its default HTTP router on every entrypoint (it skips that only for TCP- or UDP-only containers without HTTP service or middleware labels). Traefik label keys are matched case-insensitively, as Traefik reads them. Entrypoint lists are compared with whitespace removed, as Traefik trims each item; an empty item (`https,` or `,internal`) fails the guard. A list label without `=` and a null map value count as empty, as Compose passes them to Traefik, and a label key set twice in one service fails the guard. A service fails when any hop of its `extends` chain (followed across files, as Compose merges every hop) defines `labels`, because inherited labels are not resolved; declare them locally. An `extends` chain with a cycle, a missing service or more than ten hops also fails.
- a TCP router (Docker label or file provider) has no entrypoints or uses `monitoring`. A TCP router would bypass the HTTP path scoping.
- a Gatus check through `http://172.30.100.6:8444` (`gatus.url` labels or static endpoints in `services/gatus/config/config.yaml`) has no scoped monitoring router for the same Host, path and method (Gatus defaults to `GET`).
- a routed service in a base Compose file sets neither `gatus.enabled=false` nor a `:8444` `gatus.url` with alerts. This is the coverage check described under **Alerts are required** below.

It also fails on a monitoring router that no Gatus check requests, and on entrypoints set through `${...}` interpolation. The guard fails when a file cannot be read or a directory cannot be scanned, instead of passing with no findings. `scripts/check-outer-gates.mjs` exempts `monitoring` as a single-consumer entrypoint; this guard covers that entrypoint instead.

Verified on 2026-12-14 with rootless Podman: upstream Traefik v3.7.19 with the `https` and `monitoring` entrypoints and the repo's file-provider rules (allowlist moved to a test subnet), router labels from the repo compose files, and the pinned images for SQLite Web 0.8.2 (synthetic Home Assistant database), Memos 0.31.0, Homepage v2.8.0, TubeSync v0.19.3 and MeTube 2026.11.24, plus upstream Grafana Alloy v1.18.1 in place of the DHI image. From the Gatus subnet each health path returned 200. Other paths, methods and hosts returned 404, for example SQLite Web `/states/content/`, `/query/` and `POST /`, Alloy `/api/v0/web/components`, `POST /-/reload` and `HEAD /-/ready`, Memos `/api/v1/memos` and Homepage `/` (which also confirms the `entrypoints=https` pin on `homepage-rtr`). From another subnet both checks returned 403. All 24 checks passed. Queried directly, bypassing Traefik, SQLite Web served table rows at `/states/content/`, which is the exposure the scoping blocks.

**Never route a monitor router to `api@internal`.** The monitoring entrypoint has no authentication, so a monitor router exposes its whole service to the Gatus subnet. The Traefik API is not a health check: `/api/rawdata` and `/api/http/routers` list every router rule, including the `Header(...)` secret values of header-secret routers. Use `ping@internal` for Traefik's own health:

- **`traefik-monitor`:** serves `ping@internal` with rule ``Host(`traefik.${DOMAINNAME}`) && Path(`/ping`) && Method(`GET`)``. Gatus checks `http://172.30.100.6:8444/ping`. It previously served `api@internal` with a `Host()`-only rule. A disposable Traefik 3.7.19 test from the Gatus IP returned 200 for `GET /ping` and 404 for `/api/rawdata`, `/api/http/routers`, `/api/overview`, `/dashboard/` and `POST /ping`.
- **`traefik-rtr` (dashboard):** sets `entrypoints=https` on svlnas and svlazext. A router without an `entrypoints` label attaches to every entrypoint, including `monitoring` and `metrics`. Before this fix, the svlazext dashboard router had no such label.
- **Test:** `tests/traefik/config.bats` asserts that every `api@internal` router in any compose file is https-only.

**Why not a shared secret header instead of an IP allowlist?** Any container with a socket proxy (Dozzle, Homepage) could read the secret from `docker inspect` labels, so the secret is only as strong as the weakest socket-proxy consumer. Dozzle's MCP server also returns labels to MCP clients (`list_containers` with `include_labels`), so header secrets stored in labels are readable by agents that use it. The IP allowlist is infrastructure-derived, not stored anywhere a container can read it, and cannot be brute-forced.

**Traffic flow comparison:**

This illustrative example uses the now-retired Sonarr stack; it is not a live integration.

```text
Browser request (authenticated):
  Browser → Host:443 → Traefik :443 → chain-auth → (sonarr-frontend) → Sonarr

Gatus health check (internal monitoring):
  Gatus → (gatus-frontend 172.30.100.0/29) → Traefik :8444 [172.30.100.6]
    → ipAllowList ✓ → chain-no-auth → (sonarr-frontend) → Sonarr

Other container attempting to use monitoring entrypoint:
  Sonarr → (sonarr-frontend 172.x.x.x) → Traefik :8444
    → ipAllowList ✗ (403 Forbidden)
```

**Services with monitoring routers:** Every Gatus check through `:8444` (a `gatus.url` on `http://172.30.100.6:8444` or a static endpoint) uses a `-monitor` router on the monitoring entrypoint, scoped to the health path in the router scope table above. This includes both auth-protected services (which need it to bypass forward-auth) and no-auth services (which need it to avoid TLS/SNI issues when checking by IP address). Gatus itself opts out with `gatus.enabled=false`. The sidecar also derives HTTPS checks from router hosts for services without a `gatus.url`; those requests use the normal `https` entrypoint and its middleware chain, not `:8444`. Open Archiver is the only such service and is temporarily allowlisted in the coverage check ([#1222](https://github.com/DevSecNinja/truenas-apps/issues/1222)). A new check must use a dedicated health path and add a matching `Path(...) && Method(GET)` rule, otherwise `tests/monitoring/routers.bats` fails.

**Alerts are required:** A monitor router alone gives a status-page entry with no notifications. Each monitored container also needs a `gatus.alerts` label, normally `[{"type": "email"}, {"type": "custom"}]`; see [Gatus alerting](services/gatus.md#alerting). The coverage check in `tests/monitoring/routers.bats` enforces this in the `monitoring-router-tests` lefthook pre-commit command and the Tests workflow. Every service with a `traefik.http.routers.*.rule` label in a base Compose file that `dccd.sh` deploys must set either `gatus.enabled=false`, or both a `gatus.url` on `http://172.30.100.6:8444` and a `gatus.alerts` the sidecar can parse: exactly one valid JSON value that is a non-empty array of objects, each with a non-empty string `type`. Malformed JSON such as `[{type: email}]` counts as missing, because the sidecar silently drops any label it cannot parse. Server overrides (`compose.<server>.yaml`) are not checked, because the NAS Gatus sidecar only reads containers deployed from the base files. `COVERAGE_ALLOWLIST` holds only Open Archiver ([#1222](https://github.com/DevSecNinja/truenas-apps/issues/1222)), and a second test fails once an allowlisted entry no longer needs the exemption.

**Static endpoints with internal-only hostnames:** Endpoints in `services/gatus/config/config.yaml` that probe a real hostname, for TLS SNI or the certificate-expiry condition, cannot use the IP-plus-`Host` pattern. Docker's embedded DNS in the Gatus container forwards to the UniFi gateway, and names that exist only in Unbound fail with `no such host`. Set a per-endpoint `client.dns-resolver: "udp://${IP_SVLNAS}:53"` to query the NAS DNS server instead, as `traefik-ext - HTTP` and `adguard-ext - HTTP` do. Don't add a container-wide `dns:` override: alert delivery would then depend on AdGuard.

**Configuration locations (keep in sync when changing the subnet):**

| File                                            | What to update                                   |
| ----------------------------------------------- | ------------------------------------------------ |
| `services/gatus/compose.yaml`                   | `gatus-frontend` network `ipam.config[0].subnet` |
| `services/traefik/compose.yaml`                 | Traefik `gatus-frontend` `ipv4_address`          |
| `services/traefik/config/rules/middlewares.yml` | `monitoring-ipallowlist.ipAllowList.sourceRange` |
| `services/traefik/config/traefik.yml`           | Comment documenting the subnet (for reference)   |

### Metrics Scrape Entrypoint

The metrics collector on each host scrapes Traefik's Prometheus metrics over a second internal entrypoint, `metrics`, listening on port 8082: [vmagent](services/vmagent.md) on svlnas and Alloy on svlazext. The entrypoint is **not host-published**: only containers on a Docker network Traefik joins can reach it. An entrypoint-level `metrics-ipallowlist@file` middleware further restricts source IPs to the collectors' pinned subnets: `vmagent-frontend` (`172.30.100.144/29`, `services/vmagent/compose.yaml`) and `alloy-frontend` (`172.30.100.8/29`, `services/alloy/compose.yaml`). This mirrors the Gatus monitoring-entrypoint security model (unpublished port, Docker network isolation and an entrypoint-level `ipAllowList`).

The `/metrics` router comes from the file provider, not the internal provider.
`metrics.prometheus.manualRouting: true` stops Traefik from generating
`prometheus@internal`, and `services/traefik/config/rules/routers-internal.yml`
defines a `metrics` router instead: entrypoint `metrics`, rule
``PathPrefix(`/metrics`)``, service `prometheus@internal`. The reason is a
startup race. The `metrics` entrypoint prepends `metrics-ipallowlist@file` to
every router on it. The internal provider sends its configuration without
throttling, while the file provider sends through a throttled goroutine
(`maybeThrottledProvide` in Traefik's provider aggregator). The generated router
could therefore be applied before the middleware existed. Traefik v3.7.19 then
logged `middleware "metrics-ipallowlist@file" does not exist` and disabled the
router until the file configuration loaded. A disposable test confirmed the
window fails closed (404 for allowed and denied clients) and heals on its own
(then 200 for Alloy, 403 for others). Now the router and the middleware arrive
in the same file-provider configuration.

- **Priority:** `2147483647`, because routers without explicit entrypoints also
    attach to `:8082`. This keeps the `metrics` router evaluated first.
- **Metric labels:** the router label in Prometheus metrics is `metrics@file`.
- **Unchanged:** the entrypoint `ipAllowList` and the unpublished port.
- **svlazext:** uses the same `traefik.yml` and rules, so it gets the same fix.
- **Monitoring entrypoint:** `monitoring` uses the same entrypoint-level
    `monitoring-ipallowlist@file` pattern, but its routers come from the Docker
    provider. That provider must reach the socket proxy first, so the file
    configuration loads first in practice. If it does not, the monitoring
    routers fail closed and recover the same way. No startup error has been
    observed for it.

The `metrics.prometheus` block in `traefik.yml` enables `addRoutersLabels`, `addServicesLabels`, and `addEntryPointsLabels` so per-router, per-service, and per-entrypoint cardinality is exposed. Each host's collector scrapes the local Traefik instance: vmagent over `vmagent-frontend` on svlnas, and Alloy (`services/alloy/config/metrics.alloy`) over `alloy-frontend` on svlazext, which Traefik's `compose.svlazext.yaml` lists in its network list. Both use `job=traefik` and `instance` set to the host name. svlnas keeps the `traefik_(router|service|entrypoint)_request_duration_seconds_bucket` histograms for p95/p99 latency per router; svlazext drops the buckets, keeping `_count` and `_sum`, to stay inside Grafana Cloud Free's active-series budget (see [Grafana Alloy § Grafana Cloud Series Budget (svlazext)](services/alloy.md#grafana-cloud-series-budget-svlazext)).

On svlnas, vmagent also scrapes the per-app **`postgres_exporter` sidecars** for AirTrail (`postgres_airtrail` job → `airtrail-db-exporter:9187`), Dawarich (`postgres_dawarich` job → `dawarich-db-exporter:9187`), Immich (`postgres_immich` job → `immich-db-exporter:9187`), Outline (`postgres_outline` job → `outline-db-exporter:9187`), and Warehouse (`postgres_warehouse` job → `warehouse-db-exporter:9187`) at 60s intervals, with `instance=<app>-db`. Each sidecar runs with `--web.disable-exporter-metrics`, so it exports only PostgreSQL (`pg_*`) and scrape-status metrics, not the exporter's own Go runtime and process series. vmagent keeps the per-table and per-index statistics (`pg_stat_user_tables_*`, `pg_stat_user_indexes_*`, `pg_statio_user_*`) from every exporter, including the warehouse (owner decision 2026-12-21). The exporters live in each app's own compose file. AirTrail, Dawarich, Immich, and Outline reuse that app's existing `*_DB_PASSWORD` secret; Warehouse's exporter connects as the dedicated `pg_monitor` role `dw_exporter` with `DW_EXPORTER_PASSWORD`. vmagent holds no DB credentials. Reachability is provided by joining vmagent to the five app backend networks (declared `external: true` in `services/vmagent/compose.yaml`), the same networks Alloy joined before; `_bootstrap` creates the internal `dawarich-backend` and `warehouse-backend` before vmagent and their apps. Dawarich's Rails exporter is disabled with `PROMETHEUS_EXPORTER_ENABLED=false`; vmagent scrapes only `postgres_dawarich` from `dawarich-db-exporter`, not the application container. Unifi is intentionally **not** included: it uses MongoDB, not Postgres. The svlnas host metrics come from node_exporter with the same 23 collectors and `job=integrations/node_exporter` labels as Alloy's `prometheus.exporter.unix`, which now runs on svlazext only. Alloy's GitHub repository statistics exporter (`prometheus.exporter.github`) was removed by owner decision and has no replacement.

Docker container logs are shipped per host. On svlnas, [Vector](services/vector.md) reads them, through its own read-only socket proxy, and writes them only to the local VictoriaLogs over `victoria-backend`. It sets the same labels Alloy uses (`host`, `job=docker`, `container`, `compose_project`, `compose_service`) and applies the same drops: `alloy.logs=false` containers and the warehouse Compose project. Vector also drops replays after a log stream error: lines more than 15 minutes old, plus a 20-minute dedupe ([Vector § Replays After Stream Errors](services/vector.md#replays-after-stream-errors)). Alloy's `discovery.relabel "containers"` drops every svlnas target after setting the `host` label, so Alloy's `loki.source.docker` ships container logs to Grafana Cloud from svlazext only, with its own 167-hour limit. Query svlnas container logs in the VictoriaLogs UI, for example `{host="svlnas", job="docker", compose_service="dozzle"}`.

The **host systemd journal** is also shipped per host. On svlnas, `vector-journal` in the [Vector](services/vector.md) app reads it with the upstream `timberio/vector` Debian image's `journalctl` and writes it only to the local VictoriaLogs, with `job=journal`, `unit` (the systemd unit) and `identifier` (the syslog tag) as separate fields, stream fields `host,job,identifier`, sudo `runenv`/`submitenv` redaction and the same privacy drops as Alloy's `cloud_filter`, plus a drop of `dccd` lines with secret-looking assignments ([Vector § Journal Pipeline](services/vector.md#journal-pipeline)). It runs as UID 3146 with the svlnas `systemd-journal` GID `102` via `group_add` and resumes from a cursor checkpoint in `./data/vector-journal`. Alloy cannot do this on svlnas: the DHI Alloy image cannot read zstd-compressed journal entries. Query the svlnas journal in the VictoriaLogs UI, for example `{host="svlnas", job="journal", identifier="dccd"}`.

The **TrueNAS middleware and audit logs**, which syslog-ng writes past the journal, reach the local VictoriaLogs through `vector-syslog` in the [Vector](services/vector.md) app: TrueNAS's remote syslog sends them over loopback, and Vector keeps only TrueNAS's own programs, applies the same redaction and privacy drops as `vector-journal`, stores audit records as allowlisted `audit_*` fields only and labels them `job=truenas` ([Vector § TrueNAS Syslog Pipeline](services/vector.md#truenas-syslog-pipeline)).

On svlazext, Alloy tails the host journal via `loki.source.journal` in `services/alloy/config/journal.alloy`, so `dccd.sh` deploy logs (already emitted to journald via `logger -t dccd`) and host-level signals not visible from container logs — sshd auth events, smartd disk warnings, kernel/OOM messages, ZFS events — land in Loki alongside container logs. svlnas runs `config.alloy` alone; `compose.svlazext.yaml` overrides `command` to run the whole `/etc/alloy` directory, so `metrics.alloy` and `journal.alloy` load there, and `journal.alloy` forwards to `config.alloy`'s `cloud_filter`. The component reads `/var/log/journal` directly: `compose.svlazext.yaml` bind-mounts the persistent journal directory, `/run/log/journal`, and `/etc/machine-id` read-only into the container, and `group_add` adds the svlazext `systemd-journal` group GID (`999`) to UID 3125 so it can read mode-0640 journal files owned by `root:systemd-journal`. The GID is hardcoded in the per-host override, the same pattern as `HOSTNAME_OVERRIDE`, since `secret.sops.env` decrypts to the same plaintext on every host and so cannot carry per-host values. The pipeline promotes `__journal_syslog_identifier`, `__journal__transport`, and `__journal_priority_keyword` to indexed labels (`syslog_identifier`, `transport`, `level`) alongside the static `host`, `instance=$HOSTNAME_OVERRIDE`, and `job=integrations/node_exporter`. The `unit` label is populated transport-aware: when `transport=syslog` it takes `__journal_syslog_identifier`, otherwise it takes `__journal__systemd_unit`. This split exists because TrueNAS' cron spawns the user shell inside a transient `session-<N>.scope` unit, so `__journal__systemd_unit` is set to that scope rather than empty for `dccd.sh` lines; preferring the syslog identifier when transport is syslog makes `dccd` (and any other `logger -t …` producer) selectable from the Grafana Cloud "Linux Server / Logs" dashboard's `unit` dropdown, while real services (`sshd.service`, `smartd.service`, etc.) continue to use their proper unit names because they don't use the syslog transport — the same `job`/`instance` pair carried by the host metrics stream, so Grafana Cloud's "Linux Server" integration "Logs" dashboard works against this Alloy without modification. `__journal__boot_id` is intentionally **not** promoted (bounded but a fresh stream per reboot accumulates over months); every other journal field stays on the log line, keeping Loki stream cardinality flat. Four `loki.process` stages run on the stream, in order: a `stage.replace` replaces every complete `"runenv":[...]` and `"submitenv":[...]` array in sudo audit records with the string `"<redacted>"`; a fail-closed `stage.drop` discards any line where either key is still followed by anything other than a string, such as a truncated array (counted in `loki_process_dropped_lines_total{reason="sudo_env_unredacted"}`); a `match` stage suppresses high-volume, zero-signal `pam_unix .* session (opened|closed)` messages from `CRON` and `systemd-logind`; and a 167h stale-entry `drop` stage matches the docker pipeline's Cloud Free 168h ingest-window protection. `runargv` is shipped unredacted, so host scripts must never put secrets on argv (see [Infrastructure § Sudo Audit Logging and Secret Hygiene](INFRASTRUCTURE.md#sudo-audit-logging-and-secret-hygiene)). Both the container and journal pipelines then pass through `loki.process "cloud_filter"`, the only component that forwards to `loki.write.grafana_cloud`. It drops warehouse container logs and journal audit records that could carry ad-hoc SQL (SQL clients and every `docker` or `podman` `exec` or `run`), which keeps personal warehouse data out of Grafana Cloud (see [Grafana Alloy § Off-Site Filter for Warehouse Data](services/alloy.md#off-site-filter-for-warehouse-data)). The source itself is capped with `max_age = "12h0m0s"` so a fresh tail (first start, or after losing its cursor) cannot read far enough back to produce rejected batches. The component's read cursor lives at `/var/lib/alloy/data/<component>/positions.yml` (already on the chowned `./data` mount), so restarts resume cleanly. Both hosts have persistent journaling enabled. svlazext routes its journal through Alloy to Grafana Cloud; the svlnas journal reaches only the local VictoriaLogs.

**Subnets and entrypoints in use:**

| Entrypoint     | Port | Source range allowed                                                              | Purpose                                                            |
| -------------- | ---- | --------------------------------------------------------------------------------- | ------------------------------------------------------------------ |
| `monitoring`   | 8444 | `gatus-frontend` (`172.30.100.0/29`)                                              | Gatus auth-free health checks                                      |
| `metrics`      | 8082 | `vmagent-frontend` (`172.30.100.144/29`) and `alloy-frontend` (`172.30.100.8/29`) | Prometheus scrape of Traefik: vmagent on svlnas, Alloy on svlazext |
| `internal-api` | 8446 | `api-<consumer>` networks (`172.30.100.32/27`)                                    | [Internal API gateway](#internal-api-gateway)                      |

**Configuration locations (keep in sync when changing the subnet):**

| File                                            | What to update                                            |
| ----------------------------------------------- | --------------------------------------------------------- |
| `services/vmagent/compose.yaml`                 | `vmagent-frontend` network `ipam.config[0].subnet`        |
| `services/alloy/compose.yaml`                   | `alloy-frontend` network `ipam.config[0].subnet`          |
| `services/traefik/config/rules/middlewares.yml` | `metrics-ipallowlist.ipAllowList.sourceRange`             |
| `services/traefik/config/traefik.yml`           | `metrics` entrypoint address + `metrics.prometheus`       |
| `services/vmagent/config/scrape.yml`            | `traefik` job target host:port                            |
| `services/alloy/config/metrics.alloy`           | `prometheus.scrape "traefik"` target host:port            |
| `services/_bootstrap/compose.yaml`              | `api-trek` network `ipam.config[0].subnet` and `ip_range` |
| `services/traefik/compose.yaml`                 | Traefik `api-trek` `ipv4_address` (`172.30.100.38`)       |
| `services/traefik/config/rules/middlewares.yml` | `internal-api-ipallowlist.ipAllowList.sourceRange`        |
| `services/dawarich/compose.yaml`                | `dawarich-api-trek` router `ClientIP` matcher             |
| `services/airtrail/compose.yaml`                | `airtrail-api-trek` router `ClientIP` matcher             |

| `services/_bootstrap/compose.yaml` | `api-trek-export` network `ipam.config[0].subnet` and `ip_range` |
| `services/traefik/compose.yaml` | Traefik `api-trek-export` `ipv4_address` (`172.30.100.54`) |
| `services/trek/compose.yaml` | `trek-api-trek-export` router `ClientIP` matcher |
| `services/_bootstrap/compose.yaml` | `api-openclaw` network `ipam.config[0].subnet` and `ip_range` |
| `services/traefik/compose.yaml` | Traefik `api-openclaw` `ipv4_address` (`172.30.100.46`) |
| `services/karakeep/compose.yaml` | `karakeep-api-openclaw` router `ClientIP` matcher |
| `services/_bootstrap/compose.yaml` | `api-dawarich` network `ipam.config[0].subnet` and `ip_range` |
| `services/traefik/compose.yaml` | Traefik `api-dawarich` `ipv4_address` (`172.30.100.62`) |
| `services/trek/compose.yaml` | `trek-api-dawarich` router `ClientIP` matcher |

### Permissions-Policy

Every `*-secure-headers` middleware in `services/traefik/config/rules/middlewares.yml`
sets `permissionsPolicy` (`middlewares-strip-identity-headers` only removes
request headers). Browsers parse `Permissions-Policy` as a
structured-field dictionary (`feature=(allowlist)`) and drop the whole header
on any parse error. Until [#1447](https://github.com/DevSecNinja/truenas-apps/issues/1447)
the middlewares sent the old Feature-Policy form
(`camera 'none'; geolocation 'none'; ...`), which browsers ignored, so nothing
was enforced. `vr` was dropped because it is no longer a policy-controlled
feature.

Traefik's headers middleware replaces (`Header.Set`) any `Permissions-Policy`
the backend sends, so Traefik's value is the effective one. For example, the
OpenClaw gateway sends `camera=(self), microphone=*, geolocation=*, clipboard-write=*`,
but the browser only sees `middlewares-openclaw-secure-headers`. Features
Traefik does not list, such as `clipboard-write`, fall back to the browser
default.

**Rule:**

- **Default (deny-all):** `camera=(), geolocation=(), microphone=(), payment=(), usb=()`
    on `middlewares-secure-headers`, `middlewares-plex-secure-headers` and
    `middlewares-bitwarden-secure-headers`.
- **Grants:** `(self)` only, and only when upstream source shows the app's web
    UI uses the feature at the pinned version. Record the evidence in a comment
    above the middleware.
- **How:** copy `middlewares-secure-headers` into a standalone
    `middlewares-<app>-secure-headers` that differs only in `permissionsPolicy`,
    and add a `chain-<auth|no-auth>-<app>` that swaps it in. Do not chain an
    override after the shared middleware (see the Plex note on response header
    order in `middlewares.yml`).
- **Never** loosen the shared `middlewares-secure-headers`.

**Grants:**

| App                                  | Middleware                                  | Chain                                       | Grant                                 | Evidence                                                                                                 |
| ------------------------------------ | ------------------------------------------- | ------------------------------------------- | ------------------------------------- | -------------------------------------------------------------------------------------------------------- |
| Dawarich 1.24.0                      | `middlewares-dawarich-secure-headers`       | `chain-auth-dawarich`                       | `geolocation`                         | Onboarding "use my location" calls `navigator.geolocation` (`onboarding_modal_controller.js`)            |
| ESPHome 2026.11.2                    | `middlewares-esphome-secure-headers`        | `chain-auth-esphome`                        | `usb`                                 | Device Builder frontend 0.1.387 Raspberry Pi Pico installer uses WebUSB                                  |
| Frigate 0.18.3                       | `middlewares-frigate-secure-headers`        | `chain-auth-frigate`                        | `microphone`                          | Two-way talk in the WebRTC live view (`WebRTCPlayer.tsx`)                                                |
| Home Assistant (frontend 20261125.5) | `middlewares-home-assistant-secure-headers` | `chain-no-auth-home-assistant`              | `camera`, `geolocation`, `microphone` | QR scanner (`ha-qr-scanner`), Assist voice (`audio-recorder`), onboarding and zone location              |
| Immich v3.2.4                        | `middlewares-immich-secure-headers`         | `chain-auth-immich`, `chain-no-auth-immich` | `geolocation`                         | Map locate-me button, a MapLibre `GeolocateControl` (`Map.svelte`)                                       |
| Memos 0.31.0                         | `middlewares-memos-secure-headers`          | `chain-auth-memos`                          | `geolocation`, `microphone`           | Audio memo recorder (`useAudioRecorder`) and insert location                                             |
| OpenClaw 2026.12.2                   | `middlewares-openclaw-secure-headers`       | `chain-auth-openclaw`                       | `camera`, `microphone`                | Control UI chat camera capture and Talk mode; location lookup is IP-based, so `geolocation` stays denied |
| TREK 5.3.0                           | `middlewares-trek-secure-headers`           | `chain-no-auth-trek`                        | `geolocation`                         | Client `useGeolocation`                                                                                  |

The Dawarich, Immich and TREK internal API chains reuse the app middleware.
Their API responses are not documents, so the policy has no effect there. Web
Serial and Web Bluetooth (ESPHome) are separate features and not restricted.

**Known limitations (left denied on purpose):**

- **draw.io 32.7.4:** chat dictation uses the Web Speech API, which needs the
    microphone. Accepted loss: the dictate button does not work.
- **Homepage v2.9.1:** weather widgets can request browser location. This
    repository's Homepage config has no weather widget (`settings.yaml` only has
    commented examples), so nothing breaks. If you add one, use fixed
    coordinates.
- **Embedded iframes:** a top-level `()` also denies these features to
    embedded frames, for example Excalidraw custom embeds.
- **UniFi and Plex:** closed source. No use was found in their public docs,
    so they stay on the deny-all default. Check the browser console after
    upgrades.

**Audited without a grant** (shared deny-all): changedetection.io, Dozzle,
Gatus, AdGuard Home, Excalidraw, MeTube, sqlite-web, Open Archiver,
traefik-forward-auth, Homepage, TubeSync, Alloy, the Traefik dashboard,
echo-server, Bitwarden Lite (QR codes are display-only, billing uses Stripe card
elements rather than PaymentRequest, and WebAuthn is not `usb`), Pocket ID
(WebAuthn, not WebUSB), Karakeep, Outline, Plex and UniFi.

**Tests.** `tests/traefik/config.bats` guards the policy:

- Every `permissionsPolicy` parses as a structured-field dictionary, with no
    duplicate feature and no `vr`.
- Each secure-headers middleware has an exact expected policy, so a new grant needs a
    test change.
- The per-app copies match `middlewares-secure-headers` apart from
    `permissionsPolicy`.
- Only the Frigate, ESPHome, Memos and Home Assistant routers use their
    chains, and each app chain swaps in its own headers middleware.

### Encoded Characters in Request Paths

Since v3.6.7, Traefik allows seven percent-encodings in the request path by
default and logs a startup warning until an entrypoint rejects at least one.
The risk is a split view: Traefik routes or authorizes one path while a backend
that decodes these characters serves another. Examples are
`/foo%2F..%2Fadmin`, a path truncated at `%00`, or a server that treats a
backslash as `/`. Traefik checks only the escaped path, never the query string.
A rejected request gets a bare HTTP 400.

| Encoding | Character | Option                      |
| -------- | --------- | --------------------------- |
| `%2F`    | `/`       | `allowEncodedSlash`         |
| `%5C`    | Backslash | `allowEncodedBackSlash`     |
| `%00`    | NUL       | `allowEncodedNullCharacter` |
| `%3B`    | `;`       | `allowEncodedSemicolon`     |
| `%25`    | `%`       | `allowEncodedPercent`       |
| `%3F`    | `?`       | `allowEncodedQuestionMark`  |
| `%23`    | `#`       | `allowEncodedHash`          |

**Mechanism (Traefik v3.7.19).** There are two controls:

- **Entrypoint** `http.encodedCharacters`: copied onto every root router and
    checked before the router's middlewares. Omitted keys default to `true`
    (allowed).
- **Middleware** `encodedCharacters`: router-scoped. Omitted keys default to
    `false` (rejected). It can only add denials. It cannot re-allow an encoding
    the entrypoint rejects.

The `https` entrypoint must therefore allow the union of what any service
needs, and a strict middleware restores the denial everywhere else. Both
`traefik.yml` and `middlewares.yml` set all seven keys explicitly so each
decision is visible.

**Policy:**

| Layer                                                                        | Rejects      | Allows                            |
| ---------------------------------------------------------------------------- | ------------ | --------------------------------- |
| `https` and `http` entrypoints                                               | `%00`, `%5C` | `%2F`, `%3B`, `%25`, `%3F`, `%23` |
| `monitoring` and `metrics` entrypoints (fixed health-check and scrape paths) | All seven    | None                              |
| `internal-api` entrypoint (fixed provider API paths)                         | All seven    | None                              |
| `middlewares-encoded-characters` (strict default)                            | All seven    | None                              |
| `middlewares-encoded-characters-<app>` (exemptions)                          | All others   | See the exemption table           |

The strict middleware is the first middleware in every shared chain:
`chain-auth`, `chain-no-auth`, `chain-no-auth-mobile`, `chain-no-auth-plex`,
`chain-no-auth-immich`, `chain-auth-immich`, `chain-no-auth-bitwarden`,
`chain-no-auth-pocket-id`, `chain-auth-frigate`, `chain-auth-esphome`, `chain-auth-memos`,
`chain-auth-bitwarden`, `chain-auth-dawarich`, `chain-auth-airtrail`, `chain-internal-api-airtrail`, `chain-internal-api-dawarich`, `chain-internal-api-immich`, `chain-internal-api-karakeep` and `chain-internal-api-trek`. A rejected path gets its 400
before rate limiting, headers or Forward Auth run. Every shared chain also runs
`middlewares-strip-identity-headers` before Forward Auth (see
[Trusted-Proxy Identity](#trusted-proxy-identity-openclaw)).

```mermaid
flowchart LR
    Req["Request on https"] --> EP{"%00 or %5C?"}
    EP -->|Yes| Bad["400"]
    EP -->|No| MW{"Encoding not allowed by the chain's first middleware?"}
    MW -->|Yes| Bad
    MW -->|No| Rest["Rate limit, headers, Forward Auth"]
    Rest --> App["Backend"]
```

**Exemptions.** Each variant allows only what upstream source shows the app puts
in the path, and it rejects everything else. Each has its own chain, used only
by the listed router.

| App            | Chain                          | Router               | Allows                            |
| -------------- | ------------------------------ | -------------------- | --------------------------------- |
| Home Assistant | `chain-no-auth-home-assistant` | `home-assistant-rtr` | `%2F`, `%3B`, `%25`, `%3F`, `%23` |
| MeTube         | `chain-auth-metube`            | `metube-rtr`         | `%2F`, `%23`, `%25`, `%3B`        |
| OpenClaw       | `chain-auth-openclaw`          | `openclaw-rtr`       | `%2F`                             |
| TREK           | `chain-no-auth-trek`           | `trek-rtr`           | `%2F`, `%3B`, `%3F`, `%23`        |

- **Home Assistant:** Media Browser panel URLs `encodeURIComponent` the whole
    media-source ID, folder names included
    ([frontend `ha-panel-media-browser.ts` L45-L53](https://github.com/home-assistant/frontend/blob/20261125.5/src/panels/media-browser/ha-panel-media-browser.ts#L45-L53)).
    The `/` separators give `%2F`, and a folder name such as `Album #1`,
    `Why?` or `Mix;2026` gives `%23`, `%3F` or `%3B`. The browser sends these
    URLs only on reload, bookmark or deep link. Local media URLs use
    `quote(path)`
    ([core `browse_media.py` L65-L70](https://github.com/home-assistant/core/blob/2026.12.2/homeassistant/components/media_player/browse_media.py#L65-L70)),
    so a file name with `%` gives `%25`.
- **MeTube:** completed-download links use
    `encodeURIComponent(download.filename)`
    ([`completed-section.component.ts` L314](https://github.com/alexta69/metube/blob/2026.11.24/ui/src/app/components/completed-section.component.ts#L314),
    [L413-L422](https://github.com/alexta69/metube/blob/2026.11.24/ui/src/app/components/completed-section.component.ts#L413-L422)).
    The file name is the path relative to the download directory
    ([`ytdl.py` L1246](https://github.com/alexta69/metube/blob/2026.11.24/app/ytdl.py#L1246)).
    The default `OUTPUT_TEMPLATE` is `%(title)s.%(ext)s`, and the playlist and
    channel templates add a folder (`%(playlist_title)s/…`, `%(channel)s/…`),
    which gives `%2F`
    ([`main.py` L86-L89](https://github.com/alexta69/metube/blob/2026.11.24/app/main.py#L86-L89)).
    yt-dlp keeps `#`, `%` and `;` in titles. MeTube's own test requests
    `/download/` + `quote("100% done.mp4")`
    ([`test_api.py` L644](https://github.com/alexta69/metube/blob/2026.11.24/app/tests/test_api.py#L644)).
- **OpenClaw:** Control UI deep links encode scoped plugin names. A test
    asserts `/ui/settings/plugins/%40openclaw%2Fcalendar`
    ([`app-route-paths.ts` L398-L426](https://github.com/openclaw/openclaw/blob/v2026.12.2/ui/src/app-route-paths.ts#L398-L426),
    [`app-route-paths.test.ts` L412-L416](https://github.com/openclaw/openclaw/blob/v2026.12.2/ui/src/app-route-paths.test.ts#L412-L416)).
    In-app navigation uses `pushState`, so only reloads and deep links reach
    Traefik. `openclaw-mobile-rtr` stays on the strict `chain-no-auth-mobile`.
- **TREK:** packing and todo category-assignee endpoints put
    `encodeURIComponent(categoryName)` in the path
    ([`client.ts` L526](https://github.com/liketrek/TREK/blob/v5.3.0/client/src/api/client.ts#L526),
    [L544](https://github.com/liketrek/TREK/blob/v5.3.0/client/src/api/client.ts#L544)).
    Express keeps `%2F` inside one segment. `%25` stays rejected: TREK
    double-decodes, so category names with `%` already fail upstream.

**Audited without an exemption.** A source review found no need for any of the
seven in normal use:

- AdGuard, Alloy, changedetection.io, Dozzle, draw.io, echo-server, ESPHome,
    Excalidraw, Gatus, Homepage, Pocket ID, TubeSync and traefik-forward-auth.
- Bitwarden: hash routing and GUIDs.
- Dawarich: photo IDs are not encoded.
- Frigate: camera names are regex-restricted. Uvicorn decodes `%2F` before
    routing, so rejecting it is protective.
- Karakeep: cuid2 IDs.
- Open Archiver: the download path is in the query string.
- Outline: RPC API and slugified paths.
- Traefik dashboard: all router names match `^[a-z0-9-]+$`.
- Immich, Memos and sqlite-web: only edge cases with user-chosen names can get
    a 400. Examples are an Immich custom share-link slug with special
    characters, a Memos attachment whose file name contains a literal `%2F`,
    or a sqlite-web table name with `%`, `?` or `#`.

**Watch list (not verified).** After a deploy, check these routers for 400s:

- **Plex native apps:** Plex Web is clean. `/services/browse/<base64>` (Add
    library > Browse) could contain `%2F` if a client encodes it.
- **UniFi Network:** closed source.
- **Home Assistant Companion apps.**

**Routers outside the shared chains.** `trek-register-deny` (deny-all) and
`svlnas-rtr` (redirect) get only the entrypoint `%00` and `%5C` rejection. That
is enough for a deny-all and a redirect. The implicit `traefik` entrypoint
(`:8080`, ping only, unpublished) is not configured.

**Diagnosing a 400.** The access log keeps status `400-599` in Common Log Format
and includes the router name:

```sh
docker logs --since 1h traefik 2>&1 | grep '" 400 '
```

`trek-rtr` and `pocket-id-rtr` disable their access logs, and the `monitoring`
and `metrics` entrypoints have none, so 400s there do not appear.

**Adding an exemption:**

1. Find upstream source evidence for each encoding the app puts in the path.
2. Add `middlewares-encoded-characters-<app>` to
    `services/traefik/config/rules/middlewares.yml`. Set all seven keys and
    allow only the evidenced encodings. Never allow `%00` or `%5C`.
3. Add a dedicated chain to `middlewares-chains.yml` with that middleware first.
4. Point only the affected router at the new chain.
5. Update `tests/traefik/config.bats`. It pins the allowed set per middleware
    and which routers use exemption chains.
6. Add the app to the exemption table above.

### Entrypoint Timeouts

The `https` entrypoint sets `transport.respondingTimeouts` explicitly. Only
`https` changes: `http` only redirects, and the `monitoring` and `metrics`
entrypoints serve tiny requests. svlazext uses the same `traefik.yml`.

| Setting        | Value           | Traefik v3 default | Reason                                                                                                                                                                                                                     |
| -------------- | --------------- | ------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `readTimeout`  | `600s`          | `60s`              | Covers reading the whole request body. Immich iOS uploads of large videos failed with HTTP 502 after exactly 60s (39 failures, the same 3 assets). 600s allows about 750 MB at 10 Mbit/s and still closes stalled clients. |
| `writeTimeout` | `0s` (no limit) | `0s`               | Spans from the end of the header read to the end of the response write, so it includes the body read. Long downloads and streams (Plex, Immich) need it unbounded.                                                         |
| `idleTimeout`  | `180s`          | `180s`             | Default, set explicitly.                                                                                                                                                                                                   |

**Evidence.** A Podman reproduction with Traefik v3.7.19 and the repository's
`traefik.yml` uploaded 800 KB at 10 KB/s. Before the change it got a 502 at
60.6s. After the change it got a 200 at 78s with all bytes received.
`tests/traefik/config.bats` pins the three values.

## Docker Socket Proxy

Services never mount `/var/run/docker.sock` directly. Instead, each gets its own [LinuxServer socket-proxy](https://github.com/linuxserver/docker-socket-proxy) instance with minimal permissions:

- `CONTAINERS=1` — read container metadata only
- `POST=0` — read-only, no mutations (Homepage)
- `ALLOW_LOGS=1`: required since socket-proxy 3.4.3 to read `/containers/{id}/logs`, even with `CONTAINERS=1`. Granted only to proxies whose consumer reads logs (Alloy, Dozzle, Vector).
- The other `ALLOW_*` subpath options (`ALLOW_ARCHIVE`, `ALLOW_CHANGES`, `ALLOW_EXPORT`, `ALLOW_TOP`) stay unset (default `0`) on every proxy.
- Separate proxy per service to prevent lateral movement

**Why one proxy per service instead of sharing?**

If Traefik and Homepage shared one proxy, compromising either would grant the attacker the union of both permission sets. Separate proxies enforce least privilege per consumer.

## Docker Compose Profiles

**Repository policy:** reserve profiles for genuinely optional runtime
workloads, such as `surveillance`. Do not automatically add a staging,
adoption, or onboarding profile to normal TrueNAS apps. Initial enrollment
uses manual Custom App creation through the
[existing app-first rollout](INFRASTRUCTURE.md#brand-new-custom-app-rollout).
TREK's temporary candidate profile was removed on 2026-12-12 when TREK was activated.

TrueNAS mode (`dccd.sh -t`) skips an app when
`/mnt/.ix-apps/app_configs/<app>/versions` is missing. This enrollment guard
belongs to dccd's TrueNAS mode, **not ordinary Compose**. Open Archiver has no
profile and normal Compose selection includes all eight services.
Generic/unscoped dccd outside TrueNAS mode and raw Compose do not check that
enrollment and select this stack. Use the sourced TrueNAS aliases and the
existing onboarding sequence; lack of a Custom App is not an
inactive-by-default guarantee outside TrueNAS mode. Manual enrollment does
not waive image-adoption or vulnerability-risk review.

Services with a `profiles:` key are **excluded from default service selection**
when no matching profile is active and no service is explicitly targeted.
`dccd.sh` skips stacks with zero selected services in both TrueNAS and generic
modes. Profiles are selection controls, not authorization or risk approval:
explicit named-service targeting and `--profile '*'` bypass default selection.

**Services using profiles:**

| Profile        | Services                  | Purpose                               |
| -------------- | ------------------------- | ------------------------------------- |
| `surveillance` | `frigate-init`, `frigate` | NVR — only needed when away from home |

### Activating a Profile

The examples below apply to the optional `surveillance` workload.

**Environment variable (recommended):** Docker Compose natively reads the `COMPOSE_PROFILES` variable. Set it before running `dccd.sh`:

```sh
export COMPOSE_PROFILES=surveillance
```

Multiple profiles can be comma-separated:

```sh
export COMPOSE_PROFILES=surveillance,other
```

**On TrueNAS, for operational profiles such as `surveillance`:** Add the export
to the cron job that runs `dccd.sh`, or to the deployment user's shell startup
file for interactive runs. dccd forwards it as Compose CLI profile flags.
This does not establish that the TrueNAS UI receives the variable.

**CLI flag (one-off):** For a single manual run without persisting:

```sh
docker compose --profile surveillance up -d
```

### Deactivating a Profile

Unset the variable or remove the export line:

```sh
unset COMPOSE_PROFILES
```

Removing a profile prevents its services from being selected for a normal
deployment; it does not guarantee that already-running containers are stopped
or removed. Explicitly stop the affected services and verify their state.
For the surveillance stack, an explicit teardown is:

```sh
docker compose --profile surveillance down
```

### Gatus Monitoring

Once profiled containers are stopped and removed, their Traefik labels are
not discoverable by the Gatus sidecar. Merely deactivating a profile does not
prove that old containers or their monitoring labels have disappeared.

## Config-Change Container Recreation

`scripts/dccd.sh` computes a hash of watched configuration files and exports it as `CONFIG_HASH`. Services can use this hash in Docker Compose service labels to automatically recreate/restart containers when configuration changes.

**How to opt in:**

1. Specify what to watch via the `config.watch` label — this is an **app-level setting** that controls which path to hash. Set it exactly once at the top of the service list:
    - Omit or set `config.watch=config` (default) — hash the entire `./config` directory
    - Set `config.watch=none` — disable config-change detection (no hashing)
    - Set `config.watch=config/subdir` — hash only a specific config path (relative to service directory)

2. On all services that should recreate when config changes, add a label with the `config.sha256` key:
    ```yaml
    services:
      example:
        labels:
          - "config.watch=config/app.conf"    # App-level setting (set exactly once)
          - "config.sha256=${CONFIG_HASH:-}"  # Recreate when config changes
      example-init:
        labels:
          - "config.sha256=${CONFIG_HASH:-}"  # Also references the same hash
    ```

**How it works:**

- On each deploy, `dccd.sh` reads `config.watch` labels across services; the **first one found** controls a single `CONFIG_HASH` value
- The hash is computed as a deterministic SHA256 of the watched path and exported as `${CONFIG_HASH}`
- Multiple services can reference `${CONFIG_HASH}` in their labels; all see the same hash value
- When config changes, Docker Compose recreates/restarts all services that reference `${CONFIG_HASH}`
- If the watched path does not exist or is set to `none`, `CONFIG_HASH` is empty, and service labels referencing it keep an empty value — no container recreation is triggered

<!-- dprint-ignore -->
!!! note "Generated Config and Git-Tracked Paths"
    CONFIG_HASH computation itself does not write files. Services that are recreated by this mechanism must write any generated or substituted config only under ignored runtime paths such as `./data/` or `./backups/`, never under `./config/` or other git-tracked paths. Since `services/**/data/` and `services/**/backups/` are gitignored, generated outputs (e.g., Unbound's `./data/unbound/`) will not block `git pull` when containers are restarted.

<!-- dprint-ignore -->
!!! warning "Server overrides must repeat the config-change labels"
    `labels: !override` or `labels: !reset` in a `compose.<server>.yaml` override replaces the whole base label list. Without the `config.sha256=${CONFIG_HASH:-}` label in the override, the container on that server is never recreated when `./config` changes. Repeat `config.sha256=${CONFIG_HASH:-}` in every overridden label list, and also `config.watch` when the base sets it. `dccd.sh` still finds `config.watch` by grepping the base `compose.yaml` first, so the hash itself is correct, but the effective container labels should match across servers.

    The duplication is deliberate. Compose merges list-form labels by key but cannot remove single inherited keys, and the overrides must drop server-specific labels such as the svlnas redirect router in Traefik. YAML anchors do not work across compose files.

    `tests/dccd/unit/server_override_config_hash.bats` renders every `services/*/compose.*.yaml` override with its base (`docker compose -f compose.yaml -f compose.<server>.yaml config --format json`) and fails when a service that has `config.sha256` in the base loses it, or gets a different `config.watch`, in the merged model. The pre-commit bats hook runs this suite when any `services/*/compose.*.yaml` file changes.

    Apps that do not watch their config files rely on this label for config changes to take effect. Alloy only reloads `config.alloy` on `SIGHUP` or a `POST` to `/-/reload` ([Grafana docs](https://grafana.com/docs/alloy/latest/reference/cli/run/#update-the-configuration-file)), so the `config.sha256` label is what applies config edits on each deploy.

## Directory Conventions

Each service follows a consistent layout:

```text
services/<service>/
  compose.yaml       # Service definition — committed to Git
  secret.sops.env    # SOPS-encrypted secrets — committed to Git
  config/            # Static configuration — committed to Git
  data/              # Runtime data — NOT committed to Git
  backups/           # Backup output — NOT committed to Git
```

**`compose.yaml`** defines the service: images, networks, volumes, labels, and resource limits. It is the source of truth for how the service runs and is always committed to Git.

**`secret.sops.env`** stores secrets (API keys, passwords, tokens) encrypted with SOPS + Age. Because the values are encrypted, the file is safe to commit to Git. At deploy time, the CD script decrypts it to `.env` which is excluded from Git.

**`config/`** holds files that you author and version-control: configuration files, rule sets, and any other inputs the container reads at startup. For example, Traefik's `config/` contains `traefik.yml` and the dynamic rules under `rules/`. These are mounted `:ro` into the container because the container should only read them, never write to them.

**`data/`** holds files that are produced or mutated by the running container: databases, certificates, caches, state files, and other dynamic output. This directory lives only on the host machine and is excluded from Git via `.gitignore`. It is mounted read-write so the container can persist its runtime state across restarts.

**Named Docker volumes are not used in this repo.** All persistent container data uses bind mounts to `./data/` (or a subdirectory of it). This ensures that TrueNAS ZFS snapshots — taken at the dataset level — capture all container state without needing to snapshot opaque Docker-managed volumes. It also makes data locations explicit and auditable from the host filesystem.

**ZFS datasets do not need to be created manually for individual services.** The full dataset hierarchy is established once during initial setup (see `README.md § Setup`). Each `services/<app>/` directory lives on the `vm-pool/apps` dataset (or a child dataset created at setup time). TrueNAS handles snapshots and replication of these datasets automatically — no per-service backup containers are needed for file-level data (only for databases, which require consistent pg_dump / mongodump exports).

**`vm-pool/homes`** is a native-host sibling of `vm-pool/apps`, not app storage.
The approved [Personal Home Folders](HOME-FOLDERS.md) design uses **one shared
Multiprotocol dataset** (NFSv4/Passthrough, case-sensitive, Atime Off, Exec On),
with automatic SMB/NFS shares disabled at creation. Its administrative root
grants ordinary users only non-inheriting traversal, not listing or creation.
For each personal account, **Create Home Directory checked** with parent
`/mnt/vm-pool/homes` makes TrueNAS create the ordinary
`/mnt/vm-pool/homes/<username>` directory with the personal owner/private group
and explicit `0700`. Verify the saved path and folder ACLs; no per-user dataset
or separate manual home creation is needed. Existing/restored homes instead use
the full path with creation unchecked.

Separately create each private `Files/` directory and individual SMB share;
`.ssh`, `.config`, and shell dotfiles remain SSH/local-only. Folder/file ACLs
provide privacy between ordinary users, not protection from administrators or
a jailed SSH shell. Optional user quotas are ownership-based; dataset properties,
encryption, snapshots, and replication are shared. A shared dataset rollback
affects **every user**. No app/service accounts or the `truenas_admin` home and
boot-time mirror are changed. Snapshot/replication coverage of `homes` and
off-site copies of each user's files must be
[verified](BACKUP.md#personal-home-protection), not inferred from a pool-level
task. Host setup and tests are pending.

**`backups/`** holds database backup files produced by backup sidecars such as `tiredofit/db-backup` and `nfrastack/db-backup`. Like `data/`, this directory is excluded from Git and mounted read-write. Each backup type gets its own subdirectory (e.g., `backups/db-backup/`).

## Secret Management

Secrets are encrypted with [SOPS](https://github.com/getsops/sops) + [Age](https://github.com/FiloSottile/age) and stored in git as `secret.sops.env`. The CD script decrypts them to `.env` at deploy time using an Age key stored on the TrueNAS host.

`PUID` and `PGID` are hardcoded directly in each service's `compose.yaml` so they are visible, auditable, and self-documenting. See [Infrastructure § UID/GID Allocation](INFRASTRUCTURE.md#uidgid-allocation).

## Shared Environment Files

Reusable env files live in `services/shared/env/` and are referenced via relative paths in `env_file` blocks. They are committed to Git because they contain no secrets.

| File     | Purpose                    | When to include                                                                                                                                                                 |
| -------- | -------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `tz.env` | Sets `TZ=Europe/Amsterdam` | Every container, including changedetection app, init, Chrome, and browser proxy; all eight Open Archiver containers; Pocket ID app, init, and backup; all three TREK containers |

UID and GID values are **not** stored in shared env files or in `secret.sops.env`. They are hardcoded directly in each service's `compose.yaml` (in the `user:` directive and init container commands) so they are visible, auditable, and not treated as secrets. See [Infrastructure § UID/GID Allocation](INFRASTRUCTURE.md#uidgid-allocation) for the full allocation table.

## Shell Script Logging

Utility scripts under `scripts/` source the vendored [`lib/log.sh`](https://github.com/DevSecNinja/dotfiles) library (pinned to a tagged release) for consistent, colorized, timestamped output with severity-aware routing (`INFO`/`STATE`/`RESULT`/`HINT`/`STEP` to stdout; `WARN`/`ERROR`/`FATAL` to stderr).

Every script sources `lib/log.sh` and sets a `LOG_TAG` matching the script's purpose:

```sh
_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/log.sh disable=SC1091
. "${_SCRIPT_DIR}/lib/log.sh"
# shellcheck disable=SC2034
LOG_TAG="dccd"
```

`compose_up_wait_tolerant` logs actual Compose failure output through
`log_data ERROR` on stderr. On TrueNAS, `dump_project_logs_tail` adds selected
container state and failed health probe output alongside log tails; the summary
reports deployment failure rather than assuming a timeout. Cron may hide
standard output, but **must not hide standard error**. Diagnostics omit the full
container environment; review logs and probe output for secrets before sharing.

### Helpers

Severity helpers (pick by intent, not by colour):

| Helper       | Use for                                              |
| ------------ | ---------------------------------------------------- |
| `log_error`  | Failures that abort the operation                    |
| `log_warn`   | Recoverable issues, fallbacks, deprecations          |
| `log_info`   | Neutral progress and informational messages          |
| `log_state`  | An action that is **in progress** (e.g. "Deploying") |
| `log_result` | A completed outcome or summary line                  |
| `log_hint`   | Suggested next steps for the user                    |
| `log_step`   | Numbered steps inside a wizard or multi-stage flow   |

Structural helpers for visual grouping:

| Helper                      | Renders                                 |
| --------------------------- | --------------------------------------- |
| `log_banner <title> [KIND]` | Boxed banner for major phase boundaries |
| `log_rule [KIND] <title>`   | Titled horizontal divider               |
| `log_sep [KIND]`            | Plain horizontal rule                   |

`KIND` is one of `INFO`, `STATE`, `RESULT`, `HINT`, `STEP`, `WARN`, `ERROR` and selects the colour.

### Constraints

- **Functions that return data via stdout** (`printf '%s' "$value"`) must redirect any internal log calls to stderr — otherwise log lines contaminate the captured value:

    ```sh
    get_thing() {
        log_info "looking up thing" >&2
        printf '%s' "${value}"
    }
    ```

- **Heredoc / grouped redirects to a file** (`{ echo …; echo …; } > FILE`) must keep using plain `echo`. Those blocks produce file content, not log output, and routing them through `log_*` would prepend timestamps and tags into the written file.

- **GitHub Actions annotation scripts** (`scripts/gha-image-age-check.sh`, `scripts/gha-trivy-image-scan.sh`) intentionally use plain `echo` so that `::warning::` / `::error::` workflow commands reach the runner verbatim. Do not migrate these to `log.sh`.

### Refreshing the vendored copy

`scripts/lib/log.sh` is vendored from a pinned upstream release. To bump it, run:

```sh
bash scripts/update-log-sh.sh
```

The refresher script downloads the configured release, verifies the SHA-256 against `scripts/lib/log.sh.sha256`, and updates both files in place. Commit the result as a `chore` change.
