# Contributing

This page covers the development workflow for maintaining this repository: dependency management, commit conventions, and the release process.

## Generating Random SOPS Secrets

For app-owned passwords, passphrases, and tokens, set the initial dotenv value to the literal `GENERATE` and encrypt the template. Keep user-supplied values such as OAuth or SMTP credentials out of the helper arguments, and reference existing shared secrets rather than generating duplicates.

The variables must already exist in `services/<app>/secret.sops.env`, and that dotenv file must already be SOPS-encrypted. With a usable age key configured, run:

```sh
bash scripts/generate-sops-secrets.sh services/<app>/secret.sops.env VARIABLE=BYTE_COUNT [VARIABLE=BYTE_COUNT ...]
```

The helper is generate-once bootstrap only. It generates a cryptographically secure hexadecimal value only when a requested variable exists and its decrypted value is exactly `GENERATE`. Every existing non-sentinel value is preserved. When nothing needs generation, it exits successfully without rewriting the file.

Do not run the helper concurrently against the same encrypted file. Rotate existing values manually:

```sh
sops edit services/<app>/secret.sops.env
```

Never commit `CHANGE_ME` placeholders for generated secrets.

### Recommended age key setup: 1Password CLI

Use SOPS-native `SOPS_AGE_KEY_CMD` so the private key remains in 1Password:

1. [Install the 1Password CLI (`op`)](https://developer.1password.com/docs/cli/get-started/) for the local platform.
2. In 1Password Desktop, enable **Settings > Developer > Integrate with 1Password CLI**.
3. Sign in to 1Password Desktop, unlock the app, and approve any CLI authorization prompt.
4. Verify that `op` is available and authenticated without printing any secret:

    ```sh
    command -v op >/dev/null
    op account list >/dev/null
    op whoami >/dev/null
    ```

5. Configure the secret reference in the current shell. Every angle-bracket component is a placeholder that must be replaced:

    ```sh
    export SOPS_AGE_KEY_CMD='op read "op://<vault>/<item>/<field>"'
    ```

SOPS invokes this command internally when it needs the key. Do not invoke or
shell-evaluate `SOPS_AGE_KEY_CMD` yourself: SOPS tokenizes it and directly
executes the resulting argument vector, while a shell would interpret
metacharacters differently. Never print or log the command output. Keep the
1Password item and field narrowly targeted to the required Age key.

Before generating or editing, verify that the selected identity can decrypt the target while discarding stdout:

```sh
target='services/<app>/secret.sops.env'
mise exec -- sops decrypt --input-type dotenv --output-type dotenv "${target}" >/dev/null
```

A normal multiline Age identity file is accepted: comment lines may surround
one supported identity. A password field flattened into one line beginning with
`#` is invalid because the private key becomes part of the comment. Store only
the `AGE-SECRET-KEY-...` line or preserve real newlines in a Secure Note.

Alternatively, create a local `sops.op.env` file (the `*.op.env` pattern is gitignored) containing only an `SOPS_AGE_KEY=op://<vault>/<item>/<field>` reference, then inject it for one command:

```sh
op run --env-file sops.op.env -- bash scripts/generate-sops-secrets.sh services/<app>/secret.sops.env VARIABLE=BYTE_COUNT
```

If the key cannot be retrieved or used to decrypt the template, the helper stops with actionable guidance.

### Safe human review

Open the encrypted target through SOPS with VS Code:

```sh
target='services/<app>/secret.sops.env'
SOPS_EDITOR='code --wait' mise exec -- sops edit "${target}"
```

Replace remaining sentinels and required user-supplied or shared values in the editor. Save and close the file; SOPS then re-encrypts it. Never redirect decrypted output to a plaintext file.

SOPS writes the decrypted content to a temporary file outside the repository (for example `%TEMP%\<digits>\secret.sops.env`), and VS Code Local History can keep a plaintext copy of it. The tracked workspace setting `workbench.localHistory.exclude` in `.vscode/settings.json` excludes these files, so no user-level setting is needed. It only applies when the file opens in a window that uses this workspace's settings. If in doubt, check `%APPDATA%\Code\User\History` and delete any entry whose `entries.json` `resource` points at the SOPS temporary file.

Check encryption status, reject unresolved sentinels without printing
plaintext, review the Git status, scan the working tree for leaks, and confirm
that no generated temporary files remain:

```bash
status="$(mise exec -- sops filestatus "${target}")"
printf '%s\n' "${status}" | grep -Eq '"encrypted"[[:space:]]*:[[:space:]]*true' || {
    printf '%s\n' 'ERROR: target is not SOPS-encrypted' >&2
    exit 1
}
unset status

set +e
mise exec -- sops decrypt --input-type dotenv --output-type dotenv "${target}" |
    awk -F= '$2 == "GENERATE" || $2 == "CHANGE_ME" { found = 1 } END { exit found ? 42 : 0 }'
pipeline_status=("${PIPESTATUS[@]}")
set -e
if ((pipeline_status[0] != 0)); then
    printf '%s\n' 'ERROR: target cannot be decrypted' >&2
    exit 1
fi
if ((pipeline_status[1] == 42)); then
    printf '%s\n' 'ERROR: unresolved secret sentinel' >&2
    exit 1
fi
if ((pipeline_status[1] != 0)); then
    printf '%s\n' 'ERROR: sentinel validation failed' >&2
    exit 1
fi
unset pipeline_status

git status --short -- "${target}"
mise exec -- gitleaks dir --redact .
leftover="$(
    find "$(dirname "${target}")" -maxdepth 1 -type f \
        -name "$(basename "${target}").generated.*" -print -quit
)"
test -z "${leftover}" || {
    printf 'ERROR: generated temporary file remains: %s\n' "${leftover}" >&2
    exit 1
}
unset leftover
```

### Optional key-file fallback

Use `SOPS_AGE_KEY_FILE` only when 1Password CLI is unavailable. Without that variable, SOPS checks `%APPDATA%\sops\age\keys.txt` on Windows or `${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/keys.txt` on Linux/WSL. Do not print, log, or read the private key through scripts.

For an already provisioned Windows fallback, restrict the key file ACL to the current user:

```powershell
$keyFile = if ($env:SOPS_AGE_KEY_FILE) {
    $env:SOPS_AGE_KEY_FILE
} else {
    Join-Path $env:APPDATA 'sops\age\keys.txt'
}
$identity = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$acl = New-Object System.Security.AccessControl.FileSecurity
$acl.SetAccessRuleProtection($true, $false)
$rule = New-Object System.Security.AccessControl.FileSystemAccessRule($identity, 'FullControl', 'Allow')
$acl.AddAccessRule($rule)
Set-Acl -Path $keyFile -AclObject $acl
```

For an already provisioned Linux/WSL fallback, restrict the key file to mode `600`:

```sh
key_file="${SOPS_AGE_KEY_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/sops/age/keys.txt}"
chmod 600 "$key_file"
```

## Renovate

Dependency updates are managed by Renovate. Only `renovate.json5` lives in this repository — every other file below is a **remote preset** in [`DevSecNinja/.github`](https://github.com/DevSecNinja/.github), pulled in through the `extends` list. There is no `.renovate/` directory here.

| File | Purpose |
| - | - |
| `renovate.json5` | Root config — global settings, `extends` index, repo-local creation schedule, concurrency cap and digest exceptions |
| `github>DevSecNinja/.github//.renovate/autoMerge.json5` | Auto-merge policy (`pin`, `pinDigest`, `digest`, `minor`, `patch`) |
| `github>DevSecNinja/.github//.renovate/base.json5` | Shared baseline settings common to all `DevSecNinja` repositories |
| `github>DevSecNinja/.github//.renovate/customManagers.json5` | Regex managers for SOPS version, mise min_version, workflow versions |
| `github>DevSecNinja/.github//.renovate/groups.json5` | Grouped updates (weekly "all non-major dependencies" batch, postgres, mise) |
| `github>DevSecNinja/.github//.renovate/labels.json5` | PR labels by update type and datasource |
| `github>DevSecNinja/.github//.renovate/packageRules.json5` | Release age gates, non-Docker-Hub registry gating, stale flag, linuxserver versioning |
| `github>DevSecNinja/.github//.renovate/semanticCommits.json5` | Scoped commit messages with version arrows |

### Update timing policy

The root-level `schedule: ["at any time"]` in `renovate.json5` overrides the shared `base.json5` creation window of `["every weekend", "on Friday"]` in timezone `Europe/Amsterdam`. Eligible update candidates may be created on normal hosted Renovate runs any day. Hosted run frequency is unchanged.

The repository-local capacity change sets root-level `prConcurrentLimit: 20`. `branchConcurrentLimit` remains unset and inherits `prConcurrentLimit`, raising the effective branch/PR cap from the default 10 to 20. More cooldown candidates can start soaking concurrently, but `prHourlyLimit` remains at its inherited default of 2: creation is still limited to two PRs per hour, subject to hosted run frequency and queue bottlenecks.

This is a capacity-only change: the `rebaseWhen: "never"` frozen cohort, grouping, major manual merge policy, and all automerge/digest policies remain unchanged. Increased capacity does not bypass age gates or required checks, fix existing failing checks, reset existing HEADs, or guarantee immediate clearance of the entire backlog.

Creation timing is separate from merge eligibility. Native `minimumReleaseAge` checks remain in place where configured and trusted release timestamps are available. Independently, the required `pr-cooldown` check on `renovate/docker-gated-*` branches still waits 14 days from the HEAD committer time. The age policies are:

| Update type | Manager / datasource | Minimum age | Merge |
| - | - | - | - |
| minor / patch | `actions/*` GitHub Actions | 3 days | Auto-merged |
| minor / patch | All other GitHub Actions | 14 days | Auto-merged |
| minor / patch | Docker images | 14 days | Auto-merged |
| minor / patch | GitHub Releases | 14 days | Auto-merged |
| minor / patch | `mise` tools | 14 days | Auto-merged |
| digest | Docker images pinned to `:latest` / `:beta` or explicitly matched rolling tags | 0 (native; see below) | Auto-merged |
| digest | GitHub Actions refs pinned to `main` | 14 days | Auto-merged |
| major | Everything | 14 days | Manual merge |

The existing Docker mutable-channel and rolling-tag digest rules set `minimumReleaseAge: "0"`. Docker Hub digest updates covered by these rules are outside the Docker-gated scope and can flow sooner, subject to other required checks and queue limits; not every update waits 14 days. This native age exception does not bypass `pr-cooldown` on Docker-gated branches.

Auto-merged PRs require CI to pass and carry the `[automerge]` commit-message suffix. Most rules use `automergeType: "pr"` with `platformAutomerge: true`, so GitHub merges the PR itself once every required check is green, regardless of the creation window; Renovate's `automergeSchedule` is not enforced with platform automerge. The 3-day `actions/*` exception uses `automergeType: "branch"` (direct push, no PR). **Major** updates always require a manual merge, regardless of datasource.

Digest-only updates are **disabled by the shared preset** to reduce PR noise and to avoid auto-merging a hijacked mutable tag. This repository re-enables them in `renovate.json5` for mutable Docker channels (`:latest` / `:beta`), explicitly matched rolling Docker version tags, and GitHub Actions / reusable-workflow refs pinned to `main` (#636).

### Grouping exceptions

The shared `groups.json5` preset batches every non-major update into one weekly "all non-major dependencies" PR. A single failing update in that PR blocks every other update in it. Four local rules near the end of `renovate.json5`, just before the AirTrail and Trek review rules (the Trek rule must stay last), take updates out of the batch:

- **`mise` group:** `jdx/mise` only, which covers the `min_version` pin in `.mise.toml` and the workflow `version:` / `mise-version:` pins (all `custom.regex`).
- **`mise tools` group (slug `mise-tools`):** minor and patch updates from the `mise` manager, together with `mise.lock`. A broken tool release or lock update blocks only this branch, not the image updates in the weekly batch.
- **One PR per app (`groupName: null`):** minor and patch updates for `docker.io/amir20/dozzle`, `docker.io/dgtlmoon/changedetection.io`, `docker.io/freikin/dawarich` and `docker.io/outlinewiki/outline`. Security updates for these apps must not wait on an unrelated failure in the batch, and Dawarich and changedetection.io ship large releases with data migrations. The 14-day soak and automerge are unchanged.
- **`dns stack` group (slug `dns-stack`):** minor and patch updates for `docker.io/adguard/adguardhome` and `docker.io/madnuttah/unbound`, in one PR so a DNS rollout is one deploy to verify. Every LAN client depends on this resolver, and its security fixes must not wait on an unrelated failure in the batch, which held 16 Unbound CVE fixes for weeks in [#985](https://github.com/DevSecNinja/truenas-apps/pull/985). The 14-day soak and automerge are unchanged; majors (such as AdGuard Home v1, #1107) keep their own manually merged PR. `dhi.io/redis` (adguard-redis) stays out on purpose because it already gets its own `docker-gated-` PR, and grouping it would drop that branch prefix and with it the `pr-cooldown` soak; `tests/dccd/unit/adguard_renovate_group.bats` enforces this policy.

`jdx/mise` must stay out of the `mise tools` branch. Renovate passes every updated dependency of `.mise.toml` to `mise lock`, which rejects `jdx/mise` because it is not a `[tools]` entry. `mise.lock` then keeps the old versions, Renovate reports an artifact update failure, and every CI job fails to install the bumped tools ("not in the lockfile"), as seen in [#985](https://github.com/DevSecNinja/truenas-apps/pull/985). A branch with only `jdx/mise` has no `mise` manager update, so Renovate never runs `mise lock` for it.

These rules add branches, not capacity. `prConcurrentLimit: 20` still applies, so extra branches can show as **Rate-Limited** on the Dependency Dashboard ([#115](https://github.com/DevSecNinja/truenas-apps/issues/115)) until slots free up.

### Enforcing the soak without a trusted timestamp

Renovate only derives a release timestamp for Docker images from Docker Hub — it reads `tag_last_pushed` from the `hub.docker.com` API, which is Hub-specific and not part of the OCI specification. The standard Registry V2 `/tags/list` endpoint every other registry serves returns tag names only, and Renovate will not fall back to the OCI `org.opencontainers.image.created` label because the publisher controls it and could forge it to skip the soak.

The 14-day soak is **still enforced** for those images — just by a different mechanism:

1. A rule in `packageRules.json5` matches Docker dependencies whose package name carries an explicit registry host other than Docker Hub (`/^[^/]*\./` combined with `!/^docker\.io\//`).
2. That rule sets `minimumReleaseAgeBehaviour: "timestamp-optional"` — so Renovate can open the PR on a normal hosted run instead of blocking on a timestamp it cannot obtain — and stamps the branch via `additionalBranchPrefix: "docker-gated-"`.
3. `.github/workflows/renovate-pr-cooldown.yml` calls the shared reusable workflow, which posts the required `pr-cooldown` status check on those `renovate/docker-gated-*` branches. The check stays pending until the PR branch HEAD committer date is at least 14 days old, with scheduled reevaluation every six hours. Eligible PRs can then merge via GitHub auto-merge once all required checks pass; major updates still require manual merge.

Because the same rule sets both the behaviour and the branch prefix, and the workflow gates exactly that prefix, the Renovate config and the gate cannot drift apart.

Two consequences worth knowing:

- There is **no registry allowlist** (removed in `DevSecNinja/.github` PR #312). Any registry nobody has explicitly configured is gated by default, which is fail-safe. Under the previous allowlist a new registry silently got nothing — `dhi.io` was missing for roughly 3.5 months and those images received no updates at all, including security updates (#634).
- Bare Docker Hub names (e.g. `nginx`, `library/nginx`) use native release-age rules and are not Docker-gated. This repository mandates an explicit registry prefix on every image, so bare names should not appear here anyway.

Background: ADR 0005 in `DevSecNinja/.github` (`docs/design-decisions/0005-pr-age-cooldown-for-untrusted-timestamps.md`), which classifies `pr-cooldown` as a load-bearing control. For why `docker.io` is preferred when the same image is available on several registries, see [Architecture § Image Selection: Registry Preference](ARCHITECTURE.md#image-selection-registry-preference).

**First-seen release ledger.** Images listed in the `renovate.json5` rule **Release dates for non-Docker-Hub images from the first-seen ledger** skip the gate above. They take their release dates from [DevSecNinja/image-release-ledger](https://github.com/DevSecNinja/image-release-ledger), which records when each tag was first seen, so the shared 14-day `minimumReleaseAge` applies natively and Renovate proposes the newest version that is at least 14 days old. Each image must also be listed in the ledger's `images.txt`, or it gets no updates at all (fails closed). Our own Excalidraw build (`ghcr.io/devsecninja/excalidraw`) uses this route: its builder does not soak, and it publishes a `YYYY.MM.DD` release tag per build that the ledger dates.

#### Frozen-candidate cohort

Only Docker Hardened Images still use this rule. Homepage, both Immich app images and Home Assistant take their release dates from the first-seen release ledger (T207), where the 14-day soak is native and nothing needs freezing. The local `renovate.json5` rule **Freeze dhi.io update candidates while they complete the cooldown** sets `rebaseWhen: "never"` for datasource `docker`, overriding the shared `DevSecNinja/.github` setting `rebaseWhen: "conflicted"` only for:

- **Docker Hardened Images:** `dhi.io/**`, every `dhi.io` image. DHI re-pushes exact tags often (`dhi.io/playwright` 1.66.1 got five new digests in four days). Under the shared `rebaseWhen: "conflicted"`, Renovate rewrote the open `renovate/docker-gated-*` branch for each re-push, which moved the HEAD committer date and restarted the 14-day `pr-cooldown`; Alloy [#1030](https://github.com/DevSecNinja/truenas-apps/pull/1030) was rewritten 14 times and Playwright [#1035](https://github.com/DevSecNinja/truenas-apps/pull/1035) 34 times, so neither finished its soak ([#1686](https://github.com/DevSecNinja/truenas-apps/issues/1686)). `tests/dccd/unit/dhi_renovate_freeze.bats` checks that this is the only rule setting `rebaseWhen: "never"`, that it matches `dhi.io/**`, that every `dhi.io` image in the compose files falls under it, and that no later rule sets `rebaseWhen` for a `dhi.io` image again.

Matching is by package-name pattern, not by stack; every non-`dhi.io` image is excluded. The aim is to let existing candidates finish their soak instead of repeatedly restarting it as newer candidates appear.

- **Existing branch:** Ordinary automatic Renovate version/digest rewrites to the same existing branch stop. This freezes that branch's candidate; it is **not a per-digest queue**. Separate major-update branches and stale-branch cleanup remain normal.
- **Cooldown:** The independent required `pr-cooldown` check on `renovate/docker-gated-*` branches still waits 14 days from the HEAD committer date and reevaluates every six hours. Expanding the rule does not rewrite existing HEADs or reset their elapsed age; current candidates retain time already accrued.
- **Mutable channels:** Digest updates for `:latest` / `:beta` remain enabled with `minimumReleaseAge: "0"`. That existing Renovate setting is unchanged and does not bypass the independent Docker-gated cooldown.
- **Merge:** GitHub `platformAutomerge` is already enabled. Non-strict up-to-date protection allows an eligible PR that is behind the base branch but has no conflicts to merge once all required checks pass, without rebasing merely to catch up.
- **Next candidate:** After merge, a normal hosted Renovate run may propose the latest candidate on any day, subject to the rate/concurrency limits described above and queue bottlenecks. The new candidate starts a fresh soak. Intermediate versions/digests are not queued individually.

**Operator intervention:** Conflicts, failing builds, and known-bad releases need an operator; the frozen branch will not automatically repair them. Disable automerge for a known-bad candidate before diagnosing it so a passing cooldown cannot cause an unwanted merge. A frozen `dhi.io` candidate that is known-bad, or one superseded by a newer release with a needed security fix, needs manual rejection or refresh; Traefik is the most important case because it is core infrastructure. This policy does not force unsafe candidates to finish soaking or merge.

<!-- dprint-ignore -->
!!! warning "Rebasing can replace the candidate and restart the cooldown"
    Resolving conflicts manually or requesting a Renovate rebase from the PR or Dependency Dashboard, including **Rebase all open PRs**, can refresh the candidate and reset its HEAD age. Even a manual Git rebase that preserves the image target restarts this gate by writing a new committer date. Rebase deliberately, then review the resulting target and required checks; automatic conflict resolution is not promised.

**Observed first cycle:** Homepage [#722](https://github.com/DevSecNinja/truenas-apps/pull/722) retained HEAD `6d3dfe8` (2026-09-10 02:32:56 UTC) and candidate `v2.3.0@sha256:f820276654539cdc2cf0169f28188d135919a7984fad76d83d8d5ff1383f3705` through the newer `v2.4.0` release on 2026-09-17. After 55 pending cooldown status posts, the check succeeded on 2026-09-24 at 04:48:54 UTC and automerge followed at 04:49:22 UTC. This demonstrates one freeze/soak/automerge cycle. As of 2026-09-28, the next `v2.4.0` candidate was only **Rate-Limited** in dashboard [#115](https://github.com/DevSecNinja/truenas-apps/issues/115); no next PR or new soak had been observed.

**Scope and rollback:** The original frozen-cohort expansion was repository-local, not a global or shared-config change. It included no workflow, cooldown algorithm/duration, branch naming, grouping, automerge, rate-limit, digest-enabling, or image-pin changes. To roll back the freeze, narrow or remove the local freeze rule in `renovate.json5` (and update `tests/dccd/unit/dhi_renovate_freeze.bats` to match); the `dhi.io` images it no longer matches then inherit the shared `rebaseWhen: "conflicted"` behavior again.

Broader rollout tracking remains open in [#758](https://github.com/DevSecNinja/truenas-apps/issues/758); related: [#759](https://github.com/DevSecNinja/truenas-apps/issues/759).

References: [Renovate `rebaseWhen`](https://docs.renovatebot.com/configuration-options/#rebasewhen) and [renovatebot/renovate#26294](https://github.com/renovatebot/renovate/discussions/26294).

### Silently skipped dependencies (`dhi.io`)

Docker Hardened Images prune entire minor lines. When the tag a compose file is pinned to stops existing, `getCurrentVersion` returns null (the shared preset uses `rangeStrategy: "pin"`) and Renovate marks the dependency `skipReason: invalid-value`. The dependency dashboard filters skipped dependencies out, so the image **disappears from the dashboard with no warning** and silently stops receiving updates. This is how four hardened images went roughly 3.5 months without any updates (#634).

<!-- dprint-ignore -->
!!! warning "Symptom"
    A `dhi.io` image that used to appear on the dependency dashboard and no longer does is not up to date — it is unparseable. Check the [catalog](https://hub.docker.com/hardened-images/catalog) and re-pin the compose file to a tag that still exists.

### Rule precedence note

`packageRules` are applied in the order they appear across all `extends` entries — **last matching rule wins** for each property. `autoMerge.json5` is loaded before `packageRules.json5`, so `packageRules.json5` must not contain a `matchManagers: ["github-actions"]` timing rule or it would override the 3-day exception for `actions/*`.

### Renovate agent configuration

`.github/renovate-agent.yaml` configures the Renovate agent: GitHub Actions workflows that triage Renovate PRs, verify deploys and report on them. `.github/renovate-agent.schema.json` defines the allowed keys and values. The file currently sets `mode: report` with only `phases.triage` on, so the triage workflow writes its job summary from the moment it is merged. Every other phase is off. `phases.judge` stays off until the owner turns it on, because each judged PR head uses Copilot premium requests (at most `judge.daily_cap` per day). Later PRs add the workflows, and each phase is switched on as its workflow lands.

`mode` sets the most the agent may do:

| Mode | What runs |
| - | - |
| `off` | Nothing |
| `report` | Job summaries, comments and issues only |
| `propose` | Everything in `report`, plus holds and hand-off issues |
| `act` | Everything in `propose`, plus reverts and delegated merges |

The repository variable `RENOVATE_AGENT_MODE` can only lower the mode set in the file, never raise it. For example, the variable set to `act` with `mode: report` in the file still runs in `report` mode.

A phase runs only when its switch under `phases:` is `true` and the mode allows it:

| Switch | What it does | Lowest mode |
| - | - | - |
| `triage` | Classify Renovate PRs and write the job summary | `report` |
| `pr_comments` | Keep one status comment per Renovate PR up to date | `report` |
| `judge` | Copilot reads release notes and writes a verdict that can only add friction | `report` |
| `verification_issues` | File issues for failed, missing and silent deploy verification | `report` |
| `effectiveness` | Compute Renovate effectiveness metrics and the weekly report | `report` |
| `stale_images` | Triage stale-dependency issues in the report | `report` |
| `dashboard_health` | File issues for Dependency Dashboard repository problems | `report` |
| `holds` | Add the hold label to risky PRs | `propose` |
| `rollback` | Open revert PRs and, under strict rules, merge them | `act` |
| `delegated_merges` | Merge stuck automerge-eligible PRs | `act` |

Safety rules:

- **Delegation:** the `security` label never widens delegation or shortens a soak. `delegation.classes` accepts only `stuck-automerge`, and `delegation.min_soak_days` cannot be lower than 14.
- **Reverts:** automatic reverts are default-deny per app. An app is revert-safe only when `apps.<name>.revert_safe` is `true`.
- **Verifier:** `verifier.app_id` pins the GitHub App whose `deploy-verified` statuses are trusted; statuses from any other creator are ignored. An enabled verifier needs a numeric `app_id`.
- **Stale-image exceptions:** every `stale_images.ignore` entry needs a `reason`, an `expires` date and `approved`, the owner's verbatim decision. Agents never fill `approved` on their own.

The schema also rejects unknown keys and any phase switch the mode does not allow. CI validates the file in the **Validate .github/renovate-agent.yaml schema** step of the `validate servers.yaml` job in `.github/workflows/lint.yml`, and `tests/renovate-agent/config.bats` tests these rules.

#### Renovate agent scripts

The agent's logic lives in standard-library Python helpers under `scripts/renovate-agent/`. The [triage workflow](#renovate-agent-triage-workflow) calls them, and workflows added in later PRs will too.

| Script | What it guarantees | Tests |
| - | - | - |
| `classify.py` | Classifies a Renovate PR from structured fields only and never reads the PR title or body, because Renovate embeds upstream release notes there (RAS-08). A PR is eligible only when its author is the Renovate App by node ID, the head repository is this repository, the base is the default branch and the branch starts with `renovate/`. Conflicting signals resolve to the stricter result: a `renovate/major-` branch beats a non-major label, `merge: manual` beats `merge: auto`, and an unknown type label gives `unknown`. The `security` label is reported for information only. Because the shared preset adds `merge: auto` even where a local rule turns automerge off, every rule in `renovate.json5` with `automerge: false` must also add the `merge: manual` label; a test in `classify.bats` enforces this. | `tests/renovate-agent/classify.bats`, including forged-body cases |
| `collect.py` | Lists the open PRs through the API as data and never checks out a PR branch. It keeps only `renovate[bot]` PRs from this repository, through `classify.py` (RAS-11), and adds each head commit's check and status state and the soak signal from Renovate's minimum release age status or the docker-gated cooldown. It reads every page of a commit's check runs and statuses, using `total_count`; when a list is incomplete or longer than 5 pages, it fails and reports nothing, because a missing failing check would read as green. Read-only. | `tests/renovate-agent/triage.bats` |
| `issue_sync.py` | Opens, updates (body edit and/or comment) or closes one issue per key. It finds the issue through the REST issue list, not search, which lags, by its first label and the hidden marker `<!-- renovate-agent:<key> -->`. An issue counts as the agent's own only when author, label and marker all match (RAS-12); an issue with the marker by anyone else is ignored and never closed. A generic, marker-keyed version of the central ci-failure-issue `sync.sh`. An `open` request may carry `reopen_days` (1 to 365): when the key has no open issue, the key's own issue closed less than that many days ago is reopened, with a comment, instead of a new one. It may also carry `sync_title`, which updates the title of the existing issue, and `managed_label_prefix`, for example `renovate-health:`: labels with that prefix are replaced by the request's labels, and all other labels stay. Both also apply when an issue is reopened. Labels may contain `:` (for example `renovate-health:needs-log`). | `tests/renovate-agent/github_sync.bats` |
| `judge.py` | Asks the Copilot CLI for one advisory verdict per new Renovate PR head. The evidence per PR is the PR body (Renovate's release notes, capped), the diff (capped) and the gate state from `collect.py`, read through the API as data; each item carries its source URL, and the prompt (`scripts/renovate-agent/judge-prompt.txt`, rubric from ai-toolkit's `renovate-triage-and-merge` skill) marks the evidence as untrusted. After reading the diff it checks the PR head again; if Renovate pushed during the reads, the PR is unreviewed instead of judging a newer diff under the old head. No tools: `--available-tools=` leaves the model none, `--deny-tool` rules for shell, write, read, url and memory back that up, and `--disable-builtin-mcps` and `--no-custom-instructions` are set. `COPILOT_HOME` is an empty temporary directory (no user MCP servers, plugins or saved approvals), `COPILOT_ALLOW_PROCESS_SPAWN=0`, and the CLI runs in an empty directory with a minimal environment whose only secret is the Copilot token. Every call's JSONL event stream is checked, and any `tool.*` event or tool request fails the job with exit 3, because the model's own report cannot be trusted: in a test without tools it still wrote fake tool calls and made up their results. A CLI that times out is still checked: its partial event stream goes through the same tool guard, so a tool event followed by a hang fails the job. A canary prompt asking for shell, file and URL access runs whenever the CLI version changes; if it gets no answer, nothing is judged. The verdict must match `scripts/renovate-agent/verdict.schema.json` (`pr`, `head_sha`, `summary` of at most 600 characters, `breaking` yes/no/unknown, `migrations`, `new_config`, `risk` low/medium/high, `recommendation` none/hold/needs-owner, `reasons` with `source_url`); `pr` and `head_sha` must match the PR, and every `source_url` must be in the evidence manifest. Anything else, including a CLI failure, is "unreviewed"; a failed head is retried once, then left unreviewed. At most `judge.daily_cap` CLI calls run per UTC day, canary included, and manual PRs (`merge: manual`) are judged first. The UTC day is checked before every call, also within one batch. Each call is saved to the state before it starts and each result after it ends, so a job that times out cannot repeat paid calls or lose the count. No new call starts after `JUDGE_DEADLINE` seconds (default 1200), which leaves time in the 30-minute job for the last call and the cache save. Reaching the cap, or failing to resolve the model, gives a workflow warning, never a silent skip. The model comes from the shared policy `copilot-models.json` (`models.default`) in `DevSecNinja/.github`, the same as wazzup; `auto` or an invalid ID is refused. | `tests/renovate-agent/judge.bats`, with a fake CLI in `tests/renovate-agent/fixtures/fake_copilot.py` |
| `pr_status_comment.py` | Keeps exactly one status comment per PR, found by the marker `<!-- renovate-agent:pr-status -->` together with its author. The comment is edited in place only when a content hash changes, because edits send no notifications, and keeps a history of the last five changes. The body and summary must already be sanitized; the script rejects a body that contains the marker. With `--batch MAX` it reads one request per line, validates them all before the first API call and stops after MAX writes (created or updated) per UTC day. The writes already made today are counted from the history timestamps of the agent's own comments on these PRs, and only the rest of the budget is spent. Unchanged comments do not count, so a cap smaller than the number of PRs still reaches every PR whose status changed over successive days. It prints a workflow warning when the cap stops it, saying the rest waits for tomorrow. | `tests/renovate-agent/github_sync.bats` |
| `report.py` | Renders the job summary and, only when the effective mode is at least `report` and `phases.pr_comments` is on, a deterministic status-comment request for every PR; the cap applies to writes in the `comment` job. Every value from GitHub goes through `sanitize.py`. `RENOVATE_AGENT_MODE` can only lower the mode, and an unknown value means `off`. `report.py --flags CONFIG_JSON` prints which phases this run may perform, as `triage=`, `judge=`, `dashboard_health=` and `effectiveness=` lines with `true` or `false`, using the same mode rules. It optionally takes `judge.py`'s verdicts and adds an "AI review" column and section to the job summary and the status comment. A verdict counts only for the PR head it was given for. AI text goes only through `sanitize.render_block` under the fixed "AI-written, unverified" heading, with links allowed only for the evidence manifest URLs. | `tests/renovate-agent/triage.bats` |
| `renovate_health.py` | Plans own-labelled issues for Dependency Dashboard problems (design section 9). Read-only: it only writes `issue_sync.py` requests and a job summary. It finds the dashboard by its author `renovate[bot]` and Renovate's canonical introduction, never by its title. It reads "Repository Problems" warnings and errors, "Errored" branches, an open "Action Required" issue by `renovate[bot]` and the dashboard's age. Classes are fixed rules for now: the `releaseTimestamp` warnings under `timestamp-optional` are `informational` and never file; any other warning is `needs-log`, because it names no reliable cause without the Renovate run log; no dashboard, no update for 24 hours or an Action Required issue is `renovate-outage`. Each problem gets a fingerprint of the repository, section, normalised message (versions, digests and counts stripped) and dependency, which keys the issue marker `<!-- renovate-agent:renovate-health fp=... -->`. A new problem opens one issue, at most `caps.new_issues_per_day` a day, counting the agent's own issues created that UTC day. A known problem updates its issue in place, with a comment only when the class changes; a class change also updates the title and the `renovate-health:<class>` label, through `sync_title` and `managed_label_prefix`. An own issue closed less than 30 days ago is reopened instead of filing a new one, and a reopen never uses the new-issue budget. An issue whose problem is gone closes only after 6 consecutive runs without it and at least 3 edits of the dashboard by `renovate[bot]` since it was last seen, counted from GraphQL `userContentEdits`, so owner edits or a stalled Renovate never look like a fix (RAS-12). Titles come from the class, section and the first 8 characters of the fingerprint, never from dashboard text, and dashboard text goes through `sanitize.py`. | `tests/renovate-agent/renovate_health.bats` |
| `renovate_report.py` | Computes the weekly Renovate report (design section 7). Read-only. Its input is `collect.py`'s bundle of open Renovate PRs; it also reads the Renovate PRs closed in the last 30 days and the open `renovate-health` and `stale-dependency` issues. Findings, in this order: PRs waiting on the owner for more than 14 days (manual, soak done, checks green); failing checks; PRs still soaking after 21 days (the 14-day soak plus a week); automerge overdue (eligible, soak done, checks green and still open after 21 days, urgent after 35); and a 30-day automerge success rate below `thresholds.automerge_success_rate`. The rate is the automerge-eligible PRs merged by `renovate[bot]` divided by all eligible PRs closed in 30 days plus the overdue ones. It also lists the open PRs, the merges of the last 7 days, the median time from open to merge (in hours below 2 days), the open `renovate-health` issues by class and the `stale-dependency` issues by age. Every number is computed from GitHub data, nothing is written by AI, and GitHub values go through `sanitize.py`. The output is one issue per ISO week, "Renovate report YYYY-Www" (label `renovate-agent`), updated in place on every run; last week's issue is closed with a pointer to the new one. | `tests/renovate-agent/renovate_report.bats` |
| `sanitize.py` | Makes untrusted or AI-written text safe for public comments and issues (RAS-10) by rendering it as inert plain text instead of filtering Markdown. HTML and images are removed, and links survive only when their URL is on the allowlist. An allowlisted link is matched against the whole URL candidate up to whitespace and rendered as an explicit link with an angle-bracket destination, so every character of the URL is kept and a trusted prefix cannot carry a different host. The visible length is capped per segment: plain text is cut before it is escaped, and generated links or "link removed" markers are kept or dropped whole, so truncation cannot undo the escaping. Every other URL gets a zero-width space after its scheme or "www", so it cannot autolink, and mentions and issue references are neutralised. Every Markdown-active character, `!` included, is escaped, so the text cannot form code spans, emphasis, reference links, tables or fences, a restored link can never become an image, and the text cannot break out of its quote block. Line-start block markers (headings, list items, setext underlines, thematic breaks and indentation) are neutralised too. `render_block` quotes the text under an "AI-written, unverified" heading. | `tests/renovate-agent/sanitize.bats` |

Composite actions under `.github/actions/renovate-agent/issue-sync` and `.github/actions/renovate-agent/pr-status-comment` wrap `issue_sync.py` and `pr_status_comment.py` for single calls, for example one issue per key. Each receives the request JSON through `env`, never inlined into the script, and a token input (the job's `GITHUB_TOKEN`). A composite action cannot loop over requests, so the triage workflow's `comment` job calls `pr_status_comment.py --batch` directly with all its requests. At the port to `DevSecNinja/.github` the actions move there and are pinned by SHA.

`.github/actions/renovate-agent/copilot-judge` installs the Copilot CLI with `npm ci --ignore-scripts` from its own `package.json` and `package-lock.json`. The lockfile pins the CLI and its platform packages by integrity hash. Renovate updates them under a rule in `renovate.json5` that requires owner review (`merge: manual`), and a new CLI version reruns the canary before it judges anything.

#### Renovate agent triage workflow

`.github/workflows/renovate-agent-triage.yml` is a thin caller. It runs twice an hour on a schedule, after the Lint and Tests workflows complete (`workflow_run`) and on manual dispatch. Schedule and `workflow_run` always run the default branch's file; a manual dispatch from any other branch is skipped, because it would run unmerged scripts and configuration. Setting the repository variable `RENOVATE_AGENT_MODE` to `off` skips it. Nothing runs unless `phases.triage` is on and the mode is at least `report`: the `collect` job decides this from the file first (`report.py --flags`) and otherwise skips collection and every later job. It calls `renovate-agent-triage-reusable.yml`, which runs these jobs:

| Job | Permissions | What it does |
| - | - | - |
| `collect` | Read-only | Runs `collect.py` and uploads the evidence bundle |
| `judge` | `contents: read`, `pull-requests: read`, `copilot-requests: write` | Runs only when `phases.judge` is on and the mode is at least `report`. Runs `judge.py` through the `copilot-judge` composite action and uploads the verdicts |
| `report` | Read-only | Runs `report.py` and writes the job summary. Runs even when the judge is off or failed, then without AI review |
| `comment` | `pull-requests: write` | Upserts the PR status comments with `pr_status_comment.py --batch`, with `caps.comments_per_day` as the write cap; runs only when there are comment requests |

The `judge` job authenticates with the job's `GITHUB_TOKEN` and `copilot-requests: write` (GitHub docs: "Using Copilot CLI in GitHub Actions with GITHUB_TOKEN"), billed to the owner's Copilot seat, with no stored PAT. Its state (the daily call count and the verdicts per PR head) lives in a GitHub Actions cache entry that is restored and saved on every run, also after a failure, so the count stays right. Caches are branch-scoped: this workflow's runs (schedule, `workflow_run` and dispatch, all on the default branch) use the default branch's entries, and pull request runs can neither write nor replace them.

Phase 1 only reports: no merges, holds or reverts, no environment and no stored secrets. `tests/workflows/renovate_agent_rules.bats` enforces these rules for every `renovate-agent-*` workflow (RAS-02, RAS-11):

- No `pull_request_target`.
- Deny-all top-level permissions.
- No `${{ }}` expressions in `run:` scripts.
- Checkouts without a PR ref and without kept credentials.
- `renovate-act` only in `renovate-agent-*` workflows.
- Only first-party actions in jobs that use an environment.
- A job with `copilot-requests: write` has no other write permission, no environment and no secret.

actionlint 1.7.12 does not know the `copilot-requests` scope yet, so `.github/actionlint.yaml` ignores exactly that message for the two triage workflow files until a Renovate bump of actionlint supports it ([rhysd/actionlint#686](https://github.com/rhysd/actionlint/issues/686)).

#### Renovate agent dashboard health workflow

`.github/workflows/renovate-agent-health.yml` is a thin caller. It runs when an issue by `renovate[bot]` is edited (the Dependency Dashboard), hourly as a backstop (`23 * * * *`) and on manual dispatch. A dispatch from a branch other than the default is skipped, and setting `RENOVATE_AGENT_MODE` to `off` skips it. It calls `renovate-agent-health-reusable.yml`, which runs these jobs:

| Job | Permissions | What it does |
| - | - | - |
| `plan` | `contents: read`, `issues: read` | Runs `report.py --flags`, then, only when `phases.dashboard_health` is on and the mode is at least `report`, `renovate_health.py`. Writes the job summary and uploads the requests |
| `apply` | `issues: write` | Runs each request through `issue_sync.py`; runs only when there are requests |

No job uses an environment or a stored secret. The labels come from `.github/labels.yaml` (`renovate-health` and `renovate-health:<class>`). `phases.dashboard_health` stays off until the owner turns it on. The AI fix suggestions of design section 9.3, with the RAS-07 diff denylist, come in a later PR.

#### Renovate agent report workflow

`.github/workflows/renovate-agent-report.yml` is a thin caller. It runs daily at 05:41 UTC and on manual dispatch. A dispatch from a branch other than the default is skipped, and setting `RENOVATE_AGENT_MODE` to `off` skips it. It calls `renovate-agent-report-reusable.yml`, which runs these jobs:

| Job | Permissions | What it does |
| - | - | - |
| `compute` | `contents: read`, `checks: read`, `statuses: read`, `pull-requests: read`, `issues: read` | Runs `report.py --flags`, then, only when `phases.effectiveness` is on and the mode is at least `report`, `collect.py` and `renovate_report.py`. Writes the job summary and uploads the requests |
| `apply` | `issues: write` | Runs the requests through `issue_sync.py` |

No job uses an environment or a stored secret. `phases.effectiveness` stays off until the owner turns it on. Later PRs add the alerts issue, release-to-merge times from the image-release ledger and the registries, and the stale-image triage of design section 8.

## Changing an Existing Docker Network

Docker cannot change `enable_ipv6`, IPAM/subnet, `internal` or the driver of a
network that already exists. A PR that changes any of these on an existing
network must start its description with this owner step:

> **Owner step before merging:** pause scheduled DCCD on every affected server,
> then follow
> [Recreating Networks After a Configuration Change](ARCHITECTURE.md#recreating-networks-after-a-configuration-change).

Merging it while DCCD is scheduled lets the next run stop apps whose network
is still attached to Traefik or Alloy and leave them down, as on 2026-12-17.
Adding a new network needs no owner step. Neither does changing only which
networks a service joins.

## Commit Message Convention

All commits follow the [Conventional Commits](https://www.conventionalcommits.org) specification:

```
<type>(<scope>): <description>
```

Common types: `feat`, `fix`, `chore`, `docs`, `refactor`, `ci`. The scope is typically the service folder name (e.g. `feat(immich):`, `fix(traefik):`). Compliance is enforced locally by a lefthook `commit-msg` hook using `cog verify`.

## Release Process

Releases are version-tagged on `main` and automatically published as GitHub Releases via a CI workflow.

### Creating a release

```sh
# Bump the minor version (updates CHANGELOG.md, commits, tags, and pushes)
cog bump --minor

# Or patch for bug-fix releases
cog bump --patch

# Dry-run to preview the next version without making changes
cog bump --minor --dry-run
```

`cog bump` orchestrates the full release:

1. Calculates the next semver version from conventional commits since the previous tag
2. Runs `git-cliff --tag <version> --output CHANGELOG.md` to regenerate the full changelog
3. Runs `dprint fmt CHANGELOG.md` to ensure the changelog passes CI formatting checks
4. Creates a `chore(release): bump version to <version>` commit containing the changelog update
5. Creates the `v<version>` git tag
6. Pushes the commit and tag to `origin`

The tag push triggers `.github/workflows/release.yml`, which runs `git-cliff --latest --strip all`
to produce release-scoped notes and creates the GitHub Release automatically.

### Tools

| Tool | Role |
| - | - |
| `cog` | Version bump, bump commit, git tag, push orchestration |
| `git-cliff` | Changelog generation (`CHANGELOG.md` + GitHub Release notes) |
| `cliff.toml` | Commit grouping, body template, GitHub commit link configuration |
| `cog.toml` | Bump hooks, tag prefix, merge-commit filtering |

## Task Runner

[go-task](https://taskfile.dev) provides a unified interface for all repository tasks — testing,
linting, formatting, compose validation, deployment, and more. It is managed by mise alongside the
other tools.

Verify the installation:

```sh
task --version
```

List all available tasks:

```sh
task --list
```

Common workflows:

| Command | What it does |
| - | - |
| `task install` | Install all dependencies (mise tools + BATS libraries) |
| `task test` | Run the full test suite |
| `task lint` | Run all linters (YAML, shell, actions, security) |
| `task format` | Auto-format all files (YAML, shell, Markdown) |
| `task format:check` | Check formatting without modifying files |
| `task ci:local` | Run the full CI pipeline locally (format check + lint + compose validate + test) |
| `task ci:quick` | Quick checks — format and lint only, no tests |
| `task compose:validate` | Validate all compose files |
| `task pre-commit` | Run lefthook pre-commit hooks |
| `task docs:serve` | Live-preview the MkDocs site locally |

Run `task help` for detailed usage examples.

## Testing

The repository has a [BATS](https://github.com/bats-core/bats-core) suite for `scripts/dccd.sh` and
the SOPS random-secret helper, with 214 tests:

| Category | Count | What it tests |
| - | - | - |
| Unit | 142 | DCCD functions and 21 mocked SOPS secret-helper tests |
| Integration | 72 | DCCD workflows and three integration tests using real Age and SOPS |
| E2E | 4 | Real Docker containers for DCCD — skipped locally and run separately |

### Running tests

```sh
task test
task test:unit
task test:integration
task test:e2e
task test:file -- tests/dccd/unit/log_message.bats
```

E2E tests require Docker and are skipped unless `DCCD_E2E=1` is set. The `task test:e2e` command
sets this automatically.

### Pre-commit hook

From the repository root, install or regenerate Git hooks after changes to the
launcher in `.lefthook.toml`:

```sh
mise install && mise exec -- lefthook install -f
```

Generated hooks finish `mise install` before executing the pinned Lefthook
through `mise exec`; checks still run in parallel. If tool installation fails,
the checks do not start and the commit is blocked. Ensure `mise` is on `PATH`
in the environment that launches Git, including VS Code or other GUI clients.

This ordering prevents parallel checks within the same commit from racing to
auto-install tools or repair mise runtime symlinks. It does not serialize
independent processes or bypass sandbox restrictions.

For manual checks, use `task pre-commit`, which performs setup before running
Lefthook, or run:

```sh
mise install && mise exec -- lefthook run pre-commit
```

Direct `lefthook run` invocations bypass the generated hook launcher and its
setup step.

A `pre-push` hook (`scripts/pre-push-conflict-check.sh`, synced from DevSecNinja/.github) blocks a push whose branch conflicts with its PR's base branch and lists the conflicting files.

Lefthook runs both the DCCD and SOPS secret unit suites before every commit. CI and the Taskfile also
include both projects' unit and integration tests; DCCD E2E tests run separately with Docker.

The Tests workflow (`.github/workflows/test.yml`) runs on pull requests and again on every push to
`main`, because two PRs that pass on their own can still break `main` together. Push runs happen only
while the repository is public, where Actions minutes are free, and a failing run on `main` opens a
`ci-failure` issue through the CI failure issue workflow.

The SOPS integration suite creates a fresh temporary Age identity for every test, encrypts a fixture,
runs generate-once replacement through an offline fake `op`, decrypts and verifies the result, then
reruns the helper to prove no-op idempotency. Failure paths prove the encrypted SHA-256 is unchanged
and leave no generated temporary files. CI never uses a production Age key.

### Writing tests

See [tests/README.md](https://github.com/DevSecNinja/truenas-apps/blob/main/tests/README.md) for
the full test writing guide — directory structure, helper reference, mock patterns, and conventions.

## Per-Service Documentation

Each service can have a `README.md` in its directory (e.g. `services/adguard/README.md`). These files are the source of truth for service-specific documentation — architecture, access URLs, init containers, secrets, first-run setup, and upgrade notes.

### MkDocs integration via symlinks

MkDocs can only serve files inside its `docs/` directory. To make service READMEs appear in the MkDocs site without duplicating content, the repo uses symlinks:

```text
docs/services/adguard.md → ../../services/adguard/README.md
docs/services/plex.md    → ../../services/plex/README.md
```

A script generates and maintains these symlinks:

```sh
bash scripts/generate-docs-symlinks.sh
```

**When to run it:**

- After adding a new service with a `README.md`
- After retiring a service (stale symlinks are cleaned up automatically)

The symlinks are committed to Git. Git stores them as text files containing the relative target path, so they work across clones on all platforms that support symlinks.

dprint skips these links because `docs/dprint.json`, which owns the `docs/` subtree, excludes `services/**`. `tests/repo/paths.bats` fails a commit or PR when a `docs/services` link is retyped, retargeted or gets a line break; fix it by rerunning `bash scripts/generate-docs-symlinks.sh` or restoring the link with `git checkout HEAD -- <path>`.

### Link paths in service READMEs

Because MkDocs resolves links relative to `docs/services/` (the symlink location), cross-references to other docs must use paths relative to that directory — **not** relative to `services/<app>/`. For example, use `[Infrastructure](../INFRASTRUCTURE.md)` (not `../../docs/INFRASTRUCTURE.md`). These links work in MkDocs strict mode; on GitHub the README content is still readable even though the relative link won't resolve from the `services/<app>/` path.

### Adding a new service to MkDocs

1. Create `services/<app>/README.md`
2. Run `bash scripts/generate-docs-symlinks.sh`
3. Add the entry to the `Services:` section in `mkdocs.yml` (alphabetical order by display name):

    ```yaml
    - Services:
        - AdGuard Home: services/adguard.md
        - New App: services/new-app.md
    ```

4. Commit the symlink and `mkdocs.yml` change together
