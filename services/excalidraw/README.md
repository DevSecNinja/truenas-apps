# Excalidraw

Excalidraw is a browser-based virtual whiteboard for sketching hand-drawn-style diagrams collaboratively.

## Why

Self-hosting Excalidraw keeps your sketches and brainstorming sessions private: drawings stay in the browser unless you use live collaboration or share links, which go through excalidraw.com services. It's completely stateless (drawings are stored in the browser or exported manually), making it trivial to deploy and maintain.

## Compose File

- [compose.yaml](https://github.com/DevSecNinja/truenas-apps/blob/main/services/excalidraw/compose.yaml)

## Access

| URL                                | Description                   |
| ---------------------------------- | ----------------------------- |
| `https://excalidraw.${DOMAINNAME}` | Web UI (Traefik forward-auth) |

## Architecture

- **Image**: `ghcr.io/devsecninja/excalidraw`, self-built from [excalidraw/excalidraw](https://github.com/excalidraw/excalidraw) by [DevSecNinja/excalidraw-image](https://github.com/DevSecNinja/excalidraw-image) on a `dhi.io/nginx` runtime serving the static app (see [Self-Built Image](#self-built-image))
- **Runtime**: nginx as the image's default nonroot user (UID 65532), listening on port 8080
- **Networks**: `excalidraw-frontend` (Traefik-facing)
- **Reverse proxy**: Traefik with `chain-auth@file` middleware, service port 8080
- **Stateless**: No persistent volumes, no init container

### Hardening

The hardened runtime runs as a nonroot user on an unprivileged port, so the container needs no capabilities:

- **No `cap_add`**: `cap_drop: ALL` only, plus `no-new-privileges`
- **`user:` is omitted**: the image default UID 65532 applies; there are no host paths to own
- **`read_only: true`**: the only writable path is a `/tmp` tmpfs. The builder repo's nginx.conf keeps the pid file and all temp paths there
- **Health check**: `CMD wget -q -O /dev/null http://127.0.0.1:8080/`, the same probe as upstream's image, using the runtime's busybox `wget`. The Gatus monitor checks HTTP through Traefik

## Self-Built Image

This image is an explicit exception to the rule against taking ownership of downstream rebuilds or forks ("Remediation belongs upstream" in [Adoption Gate and Remediation Ownership](../ARCHITECTURE.md#adoption-gate-and-remediation-ownership)).

### Owner Decisions

@DevSecNinja, 2026-12-20:

> "How about we fork Excalidraw and set up automatic pulling from remote and then publish to our own gh image repo?"

> "Lets do a small builder repo indeed. Can we keep this minimal and easy to maintain? It will just be temporary until the GH issue is resolved."

On 2026-12-21 the owner moved the soak out of the builder and into this repository: the builder takes new upstream commits and base images without waiting, and this repository soaks each published release tag for 14 days through the first-seen release ledger.

### Reason

Upstream's Docker Hub push fails with `insufficient_scope` ([excalidraw/excalidraw#11781](https://github.com/excalidraw/excalidraw/issues/11781)), so `docker.io/excalidraw/excalidraw:latest` has not moved since 2026-05-06 ([#693](https://github.com/DevSecNinja/truenas-apps/issues/693)).

Fixable HIGH/CRITICAL findings, 2026-12-20:

- **Previous upstream pin** (`docker.io/excalidraw/excalidraw:latest@sha256:f7ee194addd607bf831d2af0f0a34463dd4225e426cf35199ef0b12a803398e9`, `linux/amd64`, Trivy 0.77.0): 80 entries, 62 unique CVEs, 3 CRITICAL. All are in Alpine 3.21.3 OS packages: libexpat, libxml2, OpenSSL, libpng, curl, pcre2, libxslt, musl and zlib
- **`dhi.io/nginx:1.30.9-alpine3.23`** (base alone, 13 packages): 0, and 0 findings of any severity
- **`dhi.io/nginx:1.30.9-debian13`** (alternative base, 18 packages): 0 fixable; 42 findings of any severity, including 2 unfixed HIGH
- **Self-built image, first published digest** (`ghcr.io/devsecninja/excalidraw:2026.12.21@sha256:072c1195603c5d18ec5d45098909f6f016e235280c0f97af38e90cd73d32634d`, `linux/amd64` and `linux/arm64`, Trivy 0.77.0, DB 2026-12-21): 0, and 0 findings of any severity on both platforms (Alpine 3.23, 13 packages). The earlier local Podman build of `d9c9e1c` (2026-12-20) gave the same result. `gh attestation verify` passes for this digest, with SLSA provenance from DevSecNinja/excalidraw-image on `refs/heads/main`
- **Self-built image, first semver release** (`ghcr.io/devsecninja/excalidraw:1.0.0@sha256:533e8ac5626329423cd5e3b65e29396c27c8de20df1de4c9afed3ebaee610f52`, published 2026-12-22, `linux/amd64` `sha256:09ae46c380ad44b033e379f9215a3824bd49e41aa1934c70a6c4261fe7d8ed85` and `linux/arm64` `sha256:cb6341a16ee132640556fc47c4f0225d1b44fb68d4592be40982ba5acd5a1777`, Trivy 0.77.0, 2026-12-22): 0 on both platforms. `gh attestation verify --owner DevSecNinja` passes for this digest, with provenance from DevSecNinja/excalidraw-image `.github/workflows/build.yml` on `refs/tags/v1.0.0`

A local functional test of that build on 2026-12-20 ran it read-only as UID 65532 behind `127.0.0.1` and drove it with Playwright: the page loaded, a rectangle and an ellipse were drawn and kept in local storage, and the PNG export produced a valid image.

### Scope

Packaging only. There are no source patches and no dependency overrides: the app code and lockfile are upstream's at the pinned commit.

### Build Pipeline

[DevSecNinja/excalidraw-image](https://github.com/DevSecNinja/excalidraw-image) builds and publishes the image:

- **Build stage**: upstream's own Dockerfile from the `release` branch (`node:24`, corepack pnpm, `pnpm build:app:docker`), unchanged except for an explicit registry prefix
- **Runtime**: `dhi.io/nginx:1.30.9-alpine3.23` (Docker Hardened Image, nginx stable line, Alpine 3.23, the same base family as upstream's `nginx:stable-alpine-slim`), with the builder repo's own nginx.conf: port 8080, all writable paths under `/tmp`. It has no package manager but ships busybox (`sh`, `wget` and other applets). The Debian 13 variant has no shell but is twice the size and carries 42 unfixed findings; Alpine 3.24 is not used because Trivy 0.77.0 detects no OS in it, so the scan gate would pass without scanning
- **App configuration**: the same `.env.production` as upstream, so the app behaves like upstream's image. Collaboration, share links and libraries use excalidraw.com services
- **Upstream pin**: a full commit SHA on upstream's `release` branch, currently [`d9c9e1c`](https://github.com/excalidraw/excalidraw/commit/d9c9e1cedb295af1f2357394464c486fd66be23f) (2026-12-06)
- **Build job**: runs without a write or OIDC token. It builds `linux/amd64` and `linux/arm64` with an SBOM and `mode=max` provenance into an OCI archive, then Trivy-scans each platform and fails on any fixable HIGH/CRITICAL finding
- **Publish job**: runs only for Release Please `vX.Y.Z` tags and never runs upstream code. It pushes the image to GHCR as `X.Y.Z` plus a `<upstream-sha12>-<repo-sha12>` traceability tag, adds a GitHub build provenance attestation, moves `latest` only forward to the highest release, and then publishes the GitHub Release with the digest in its notes
- **Lockfile report**: a report-only Trivy scan of upstream's `pnpm-lock.yaml` goes to the job summary

To verify the attestation of a digest, set `DIGEST` to the `sha256:` value pinned in `compose.yaml`:

```sh
gh attestation verify "oci://ghcr.io/devsecninja/excalidraw@${DIGEST}" --owner DevSecNinja
```

### Upstream Dependency Maintenance

Reviewed 2026-12-20 under [Upstream Dependency Maintenance](../ARCHITECTURE.md#image-selection-upstream-dependency-maintenance).

- **App layer**: actively developed; the [`release` branch](https://github.com/excalidraw/excalidraw/commits/release) gets commits several times a week, latest 2026-12-17. The repository has no Renovate or Dependabot configuration and no SECURITY.md. Dependency updates are manual commits. Since 2026-12-02 ([excalidraw/excalidraw#12797](https://github.com/excalidraw/excalidraw/issues/12797)), pnpm refuses package versions younger than 7 days (`minimumReleaseAge`). There are 3 published [GitHub security advisories](https://github.com/excalidraw/excalidraw/security/advisories)
- **Runtime and base layer**: upstream's published image was not rebuilt for 7 months
- **Flag**: **partial**, confidence medium. The app layer is maintained manually; base image delivery is broken

Our rebuild replaces the base layer with DHI, tracked by Renovate, and keeps upstream's app layer.

### Known Gap: Bundled JavaScript

Image scans cannot attribute the bundled JavaScript to npm packages. A Trivy scan of upstream's `pnpm-lock.yaml` at `d9c9e1c` on 2026-12-20 reports 84 fixable HIGH/CRITICAL entries (65 unique CVEs, 9 CRITICAL):

- Mostly build tooling (brace-expansion, minimatch, cross-spawn, vite, rollup, postcss, immutable) and the `examples/` Next.js workspace (next 14.1.4)
- A few may be in the browser bundle (socket.io-parser, nanoid, protobufjs)

Applicability, assessed 2026-12-21 against the published `2026.12.21` image. The image ships only the static bundle served by nginx, and its source maps list every bundled module with its exact version:

- **Not shipped** (build-time, dev-time, examples or Node-only): brace-expansion, browserslist, cross-spawn, immutable, minimatch, picomatch, postcss, rollup, source-map-js and vite (the Vite and Sass toolchain, ESLint, cross-env); next 14.1.4 (the `examples/with-nextjs` workspace, which the image build never compiles); `@grpc/grpc-js`, protobufjs and websocket-driver (Node builds of Firebase; the browser bundle uses Firestore's WebChannel transport); ws (engine.io-client uses the browser's native WebSocket)
- **Shipped, not reachable**: nanoid 3.3.8 and 4.0.2 (CVE-2026-67213, CVE-2026-67214, CVE-2026-73086). Each needs a caller-controlled size of 0, a negative size or one of at least 2^31, `customAlphabet`/`customRandom` or `nanoid/non-secure`. Every call site passes a constant (default 21, 12 or 40), and the browser build draws from `crypto.getRandomValues` per call without the shared pool
- **Shipped, server-side advisory**: socket.io-parser 4.2.4 (CVE-2026-33151, CVE-2026-69185) describes a server buffering attachments from a crafted client packet. The client's decoder is the same code, so the only path in this app is the collaboration server (`oss-collab.excalidraw.com`) exhausting the memory of a user's own tab during a live session. That server already relays all scene data

The `1.0.0` image builds the same upstream commit (`d9c9e1c`) on the same base (`dhi.io/nginx:1.30.9-alpine3.23`) as `2026.12.21` and ships no source maps ([DevSecNinja/excalidraw-image#12](https://github.com/DevSecNinja/excalidraw-image/pull/12)). With `sourceMappingURL` comments removed, all 403 files under `/usr/share/nginx/html` of the two `linux/amd64` images are identical except `sitemap.xml`, which differs only in its `<lastmod>` build timestamp. The 138 bundled JavaScript files are unchanged, and the assessment above applies to `1.0.0` unchanged. Because the image no longer ships source maps, later assessments must read module versions from upstream's `pnpm-lock.yaml` and a local build at the pinned commit.

The owner accepted the two shipped packages for this pin on 2026-12-21 at 14:05 CET. Asked whether to "Accept the 2 shipped-but-not-exploitable packages as an exception for this pin only", expiring at the next upstream update or on 2027-03-21, and whether to mark [#1583](https://github.com/DevSecNinja/truenas-apps/pull/1583) ready for review, @DevSecNinja answered, verbatim:

> "1 2"

Image scans do not attribute these findings to the image, so no `.trivyignore.yaml` entry exists; this record is the exception.

```text
Status:            APPROVED by the owner in chat, 2026-12-21 14:05 CET (quoted above)
Image:             ghcr.io/devsecninja/excalidraw:2026.12.21@sha256:072c1195603c5d18ec5d45098909f6f016e235280c0f97af38e90cd73d32634d (linux/amd64 sha256:fcc79ecec66e42d6d3b5d58df0c1ff22c9e7d9498fe191f102f6ea75df37be16, linux/arm64 sha256:6b5427b5d4e3d6ae865f0250da34c4401848b9d0ff70292097c7bcbcd8be3cfb)
Covers:            nanoid 3.3.8 and 4.0.2 (CVE-2026-67213, CVE-2026-67214, CVE-2026-73086) and socket.io-parser 4.2.4 (CVE-2026-33151, CVE-2026-69185), bundled in the static JavaScript under /usr/share/nginx/html/assets/
Does not cover:    any other finding, any other digest, or these packages in any later build
Impact:            nanoid: none in this app; the CVEs hang the tab or make IDs predictable only for a caller-controlled size, and every call site passes a constant. socket.io-parser: low; memory exhaustion of the user's own browser tab, no data access
Exposure:          private; svlnas only, Traefik https entrypoint behind chain-auth@file, LAN and WireGuard VPN
Reachability:      nanoid: not reachable; call sites pass 21, 12 or 40, and customAlphabet, customRandom and nanoid/non-secure are not used. socket.io-parser: reachable only from excalidraw's collaboration server (oss-collab.excalidraw.com) during a live session, affecting only that user's own tab
Exploitation:      Not in CISA KEV (catalog 2026.12.18); EPSS 0.0033 to 0.0056 (2026-12-20)
Likelihood:        low; nanoid none, socket.io-parser very low (the collaboration server would have to be malicious or compromised)
Risk:              low
Compensating:      stateless static app; private exposure behind authentication; the builder reports the lockfile findings in every run's summary
Expiry:            the next upstream update of the pin or 2027-03-21, whichever comes first
Approved by:       DevSecNinja (owner), chat decision "1 2"
Approval date:     2026-12-21
Review date:       2027-03-21
```

The owner approved the same exception for the `1.0.0` digest on 2026-12-22 at 23:27 CET. Asked to approve the record below for this digest only (decision D113, [#1626](https://github.com/DevSecNinja/truenas-apps/issues/1626)), @DevSecNinja answered, verbatim:

> "D113 approved"

```text
Status:            APPROVED by the owner in chat, 2026-12-22 23:27 CET (quoted above)
Image:             ghcr.io/devsecninja/excalidraw:1.0.0@sha256:533e8ac5626329423cd5e3b65e29396c27c8de20df1de4c9afed3ebaee610f52 (linux/amd64 sha256:09ae46c380ad44b033e379f9215a3824bd49e41aa1934c70a6c4261fe7d8ed85, linux/arm64 sha256:cb6341a16ee132640556fc47c4f0225d1b44fb68d4592be40982ba5acd5a1777)
Covers:            nanoid 3.3.8 and 4.0.2 (CVE-2026-67213, CVE-2026-67214, CVE-2026-73086) and socket.io-parser 4.2.4 (CVE-2026-33151, CVE-2026-69185), bundled in the static JavaScript under /usr/share/nginx/html/assets/
Does not cover:    any other finding, any other digest, or these packages in any later build
Impact:            nanoid: none in this app; the CVEs hang the tab or make IDs predictable only for a caller-controlled size, and every call site passes a constant. socket.io-parser: low; memory exhaustion of the user's own browser tab, no data access
Exposure:          private; svlnas only, Traefik https entrypoint behind chain-auth@file, LAN and WireGuard VPN
Reachability:      nanoid: not reachable; call sites pass 21, 12 or 40, and customAlphabet, customRandom and nanoid/non-secure are not used. socket.io-parser: reachable only from excalidraw's collaboration server (oss-collab.excalidraw.com) during a live session, affecting only that user's own tab
Exploitation:      Not in CISA KEV (catalog 2026.12.22); EPSS 0.0033 to 0.0056 (2026-12-22)
Likelihood:        low; nanoid none, socket.io-parser very low (the collaboration server would have to be malicious or compromised)
Risk:              low
Compensating:      stateless static app; private exposure behind authentication; the builder reports the lockfile findings in every run's summary
Expiry:            the next upstream update of the pin or 2027-03-21, whichever comes first
Approved by:       DevSecNinja (owner), chat decision "D113 approved"
Approval date:     2026-12-22
Review date:       2027-03-21
```

Remediation belongs upstream; the builder repo reports these findings in each run's summary.

### Risk Statement

Risk of the exception itself: the supply chain of building upstream code ourselves.

- **Impact**: a compromised upstream commit or npm dependency would be built and served to authenticated users' browsers, where the drawings are stored. The container holds no server-side state
- **Exposure**: `private`. svlnas only, on the Traefik `https` entrypoint behind `chain-auth@file`, reachable from the LAN and over the WireGuard VPN
- **Likelihood**: low. Every published digest soaks 14 days in this repository before it is deployed, except the first (`2026.12.21`), which the owner waived once on 2026-12-21 (see [#1583](https://github.com/DevSecNinja/truenas-apps/pull/1583)). The build runs without write tokens, and publishing happens only after the scan gate
- **Risk**: low

### Exit Criteria and Review

- **Exit**: switch back to the upstream image and archive [DevSecNinja/excalidraw-image](https://github.com/DevSecNinja/excalidraw-image) once upstream publishes a current image again. Watch [excalidraw/excalidraw#11781](https://github.com/excalidraw/excalidraw/issues/11781) and [#693](https://github.com/DevSecNinja/truenas-apps/issues/693)
- **Review date**: 2027-03-20

## Secrets

Managed via `secret.sops.env` (SOPS-encrypted, decrypted to `.env` at deploy time):

- `DOMAINNAME` — base domain for Traefik routing

## First-Run Setup

1. Deploy — no dataset, service account, or configuration needed. Excalidraw is fully stateless.

## Upgrade Notes

No special upgrade procedures. Stateless container. Image updates arrive in two steps:

1. **Build** in [DevSecNinja/excalidraw-image](https://github.com/DevSecNinja/excalidraw-image): Renovate opens a weekly PR for the upstream `release` pin (`feat(deps)`, a minor release) and a weekly build-inputs PR for the `node:24` builder digest and `dhi.io/nginx` (`fix(deps)`, a patch release). Both merge without a soak once the build and Trivy gate pass. Merged changes publish nothing until the owner merges the next Release Please PR, which publishes `X.Y.Z`.
2. **Release tag** in this repository: the builder publishes an `X.Y.Z` release tag per Release Please release, and [DevSecNinja/image-release-ledger](https://github.com/DevSecNinja/image-release-ledger) records when each tag was first seen. Through the ledger rule in `renovate.json5` (see [Contributing](../CONTRIBUTING.md#enforcing-the-soak-without-a-trusted-timestamp)), Renovate proposes the newest tag that is at least 14 days old, pinned to the digest the ledger first saw, so builder rebuilds never restart the soak. These PRs never automerge: the owner reviews each tag, because image scans can't see the bundled JavaScript and its exception covers one digest only. A tag merges before it is 14 days old only on the owner's explicit waiver in chat for that specific digest, for example to ship a fixable HIGH or CRITICAL fix; the waiver is recorded verbatim with its date in the PR. Agents never expedite.
