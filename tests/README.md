# Test Framework

This repository uses [BATS](https://github.com/bats-core/bats-core) (Bash Automated Testing System)
to test `scripts/dccd.sh` and the SOPS random-secret helper. The suite contains **218 tests** across
unit, integration, and end-to-end categories.

## Directory Structure

```text
tests/
├── setup_libs.sh              # Downloads BATS helper libraries (version-pinned, Renovate-managed)
├── libs/                      # Downloaded BATS libraries (gitignored)
│   ├── bats-support/          # Output formatting and common assertions
│   ├── bats-assert/           # Value and status assertions
│   └── bats-file/             # File existence and content assertions
├── dccd/
│   ├── helpers/
│   │   ├── common.bash        # Shared setup/teardown, sources dccd.sh with DCCD_TESTING=1
│   │   └── mocks.bash         # Mock generators for external commands
│   ├── unit/                  # Fast, isolated function tests (121 tests)
│   ├── integration/           # Multi-function workflow tests (69 tests)
│   └── e2e/                   # Real Docker container tests (4 tests)
├── host/                      # By-hand host tests on the real server (see "Host tests")
│   ├── run.sh                 # Runner: list, plan, run, clean, check
│   ├── run.bats               # Runner guards, mocked (runs in CI)
│   └── db-backup-v5/          # One directory per scenario
├── sops-secrets/
│   ├── helpers/               # Shared fixtures and command mocks
│   ├── unit/                  # Mocked secret-generation tests (21 tests)
│   └── integration/           # Real Age/SOPS integration tests (3 tests)
└── truenas-destroy-app/
    ├── helpers/               # Shared fixtures and command mocks
    └── integration/           # Mocked destroy-app guardrail, dry-run, wipe and purge tests (49 tests)
```

## Setup

BATS and [go-task](https://taskfile.dev) are managed by mise. Install all tools and libraries:

```sh
task install
```

Or install just the BATS helper libraries:

```sh
task install:bats-libs
```

This runs `tests/setup_libs.sh`, which downloads bats-support, bats-assert, and bats-file into
`tests/libs/` (gitignored). The helper versions are pinned in the script and updated automatically
by Renovate.

<!-- dprint-ignore -->
!!! note
    The `common.bash` helper auto-detects missing libraries and runs `setup_libs.sh`
    automatically, so tests will still work without a manual install step — but the first run
    will be slower.

## Running Tests

### With go-task (preferred)

| Command                               | What it runs                                          |
| ------------------------------------- | ----------------------------------------------------- |
| `task test`                           | All DCCD and SOPS tests; DCCD E2E is skipped locally  |
| `task test:unit`                      | DCCD and SOPS unit tests                              |
| `task test:integration`               | DCCD and SOPS integration tests                       |
| `task test:e2e`                       | DCCD E2E tests (sets `DCCD_E2E=1` automatically)      |
| `task test:file -- path/to/test.bats` | A single test file                                    |
| `task test:ci`                        | DCCD unit and integration tests with JUnit XML output |

### With mise

```sh
mise exec -- bats tests/dccd/unit/ tests/dccd/integration/ tests/dccd/e2e/ tests/sops-secrets/unit/ tests/sops-secrets/integration/
mise exec -- bats tests/dccd/unit/
mise exec -- bats tests/dccd/integration/
mise exec -- bats tests/sops-secrets/unit/
mise exec -- bats tests/sops-secrets/integration/
mise exec -- bats tests/truenas-destroy-app/integration
DCCD_E2E=1 mise exec -- bats tests/dccd/e2e/
```

### Direct bats command

If BATS is on your `PATH`:

```sh
bats tests/ --recursive
bats tests/dccd/integration/quiet_mode.bats
```

## Test Categories

### Unit tests (`tests/dccd/unit/`)

Unit tests exercise individual functions from `dccd.sh` in complete isolation. Every external
command (docker, git, sops, curl, etc.) is mocked. These tests are fast and deterministic.

Each file tests a single function:

| File                             | Function under test           |
| -------------------------------- | ----------------------------- |
| `quiet_mode.bats`                | quiet mode buffering          |
| `ensure_sops.bats`               | `ensure_sops()`               |
| `decrypt_sops_files.bats`        | `decrypt_sops_files()`        |
| `parse_server_apps.bats`         | `parse_server_apps()`         |
| `get_project_image_info.bats`    | `get_project_image_info()`    |
| `log_image_changes.bats`         | `log_image_changes()`         |
| `remove_compose_project.bats`    | `remove_compose_project()`    |
| `cleanup_orphaned_projects.bats` | `cleanup_orphaned_projects()` |
| `flush_output_buffer.bats`       | `flush_output_buffer()`       |
| `report_cd_status_to_gatus.bats` | `report_cd_status_to_gatus()` |

### Integration tests (`tests/dccd/integration/`)

Integration tests exercise multiple functions working together or test the script's control flow.
External commands are still mocked, but tests verify end-to-end behaviour of larger workflows
like option parsing, deploy orchestration, and cleanup.

| File                    | Workflow under test                |
| ----------------------- | ---------------------------------- |
| `option_parsing.bats`   | `getopts` argument parsing         |
| `deploy_standard.bats`  | Standard (non-TrueNAS) deploy flow |
| `deploy_truenas.bats`   | TrueNAS-mode deploy flow           |
| `deploy_server.bats`    | Multi-server deploy (`-S` flag)    |
| `decrypt_only.bats`     | Decrypt-only mode (`-D` flag)      |
| `remove_mode.bats`      | App removal (`-R` flag)            |
| `orphan_cleanup.bats`   | Orphaned project auto-cleanup      |
| `traefik_ordering.bats` | Traefik deploy-last ordering       |
| `quiet_mode.bats`       | Quiet/buffered output mode         |
| `root_guard.bats`       | Root-user rejection guard          |
| `edge_cases.bats`       | Edge cases and error handling      |

### SOPS secret tests (`tests/sops-secrets/`)

The SOPS secret suite contains 21 unit tests with mocked external commands and three integration tests
that use real mise-managed Age and SOPS binaries. It covers validation, generate-once idempotency,
key-source handling, encryption, and value preservation.

Each real integration test creates a fresh temporary Age identity and encrypts its own fixture. The
happy path supplies that disposable identity through an offline fake `op`, generates the requested
values, decrypts and verifies them, and reruns the helper to prove no-op idempotency. Failure paths
prove the encrypted target SHA-256 is unchanged and no generated temporary files remain. CI uses no
production key.

### Destroy-app tests (`tests/truenas-destroy-app/`)

The `scripts/truenas-destroy-app.sh` suite contains 49 mock-based integration tests. It needs no
TrueNAS host, ZFS, or Docker: `docker`, `zfs`, `midclt`, `sudo`, and the related commands are
replaced by PATH mocks. Run it with:

```sh
mise exec -- bats tests/truenas-destroy-app/integration
```

- **Guardrails:** unknown and protected apps, invalid names, option errors, missing terminal,
  dataset checks, nested foreign mounts, ZFS inventory failures, symlinked state directories,
  pending recovery marker, `--accept-data-loss`, `--recursive`, snapshot and child refusal,
  db-backup freshness (including empty or checksum-less dumps and a missing `compose.yaml`),
  `--skip-backup-check`.
- **Dry run:** lists every wipe and purge item, works without a terminal, takes no lock, changes
  nothing.
- **Wipe:** typed app name, item order, declined and failed items, failed container checks, EOF
  fail-closed, `--include-backups`, `--remove-images`.
- **Purge:** item order, dataset-name prompt, `--recursive`, failed dataset destroy, group
  deletion prerequisites, admin membership update, missing Custom App.

The mocks validate the command sequence only. The `midclt` `app.delete`, `user.delete`, and
`group.delete` payloads have not been confirmed on a real TrueNAS host, so use `--dry-run` first on
the first real run.

### Outer-gate tests (`tests/outer-gate/`)

`tests/outer-gate/outer-gate.bats` holds 19 offline tests for
`scripts/check-outer-gates.mjs` (needs Node and yq). The first runs the checker
against the repository; the others write synthetic compose fixtures, Traefik
rules, and SOPS secret files to a temporary directory and check that:

- a no-auth router without an exception fails;
- Forward Auth, header-secret (backtick or double-quoted), deny-all,
  `noop@internal`, and internal-entrypoint routers need no exception;
- a header secret is not a gate when a top-level alternative or a parenthesis
  inside a double-quoted string can bypass it, when the value is a literal, or
  when its variable is missing from `secret.sops.env` or stored there as
  plaintext;
- a `compose.<server>.yaml` override whose `labels: !override` drops Forward
  Auth is ungated, while a plain label merge keeps the base gate;
- an approval needs `DevSecNinja`, dates, and an unexpired review;
- only routes in the checker's `PENDING_BASELINE` can be `pending-owner-review`,
  whatever their `recorded` date, and a stale exception fails;
- an entrypoint is internal only with a file-provider IP allowlist and an
  unpublished port, so a published or non-allowlisted entrypoint stays
  client-facing, including a port published inside a range such as
  `8440-8450:8440-8450/tcp`, and a non-literal port target such as
  `8444:${MONITOR_PORT:-8444}` fails;
- a router on a shared internal entrypoint must match `ClientIP`, `Method`, and a
  path matcher in every alternative of its rule;
- a request must stay `requested`, and a single-consumer entrypoint must be a
  derived internal entrypoint;
- mixed-case labels are inspected, a service that enables Traefik without an
  HTTP router fails (Traefik would create an ungated default router) unless it
  is TCP-only, a TCP service with HTTP service labels or with only TCP
  middleware labels still fails, `traefik.enable=1` and `traefik.enable=T`
  count as enabled, an interpolated value such as `${TRAEFIK_ENABLED:-true}`
  fails as not a literal boolean, and ungated
  routers in `services/traefik/config/rules/`, including a nested file such as
  `rules/apps/open.yml`, are reported while gated ones pass; a `.TOML` rules
  file and a middleware name duplicated in a `.YAML` rules file fail;
- header secrets follow dccd's secret-file selection: an override cannot borrow
  a variable from `secret.sops.env` when `secret.<server>.sops.env` exists, and
  a base Compose file needs the variable encrypted in every
  `secret*.sops.env` in its directory;
- a middleware-only override that swaps Forward Auth out of an inherited router
  is reported under the override file, not the base file, for both a
  `compose.yaml` and a `compose.yml` base;
- a client certificate gates a router when a plaintext monitoring router shares
  its host, but not once any rule is unreadable (a Go escape such as
  `Host("cert\u002eexample")`), a second TLS router for the same host uses the
  default TLS options (also when that router writes the host as
  `host("CERT.example")` or `!!Host(...)`), two routers spell the same host as
  `vars.${DOMAIN}` and `vars.$DOMAIN`, two hosts with crossing variables such
  as `cross.${DOMAIN}` and `${PREFIX}.example` may match, or an override
  changes only that router's `tls.options`;
- the Docker provider fails when `exposedByDefault` is `true` or missing;
- a router in a `docker-compose.yaml` file is inspected, and a disabled
  sidecar's `forwardauth` middleware labels do not gate an enabled service's
  router;
- labels inherited through `extends` from `config/base.yml` are inspected, an
  `extends` that cannot be resolved fails the whole check, and a service-level
  `svc: !override` that drops Forward Auth is reported under the override file;
- a router without `entrypoints` on an internal entrypoint marked
  `asDefault: true` must still match `ClientIP`, `Method`, and a path matcher,
  and a same-file `extends: {service: base}` resolves and keeps the base gate;
- a top-level `include` fails, a `labels: !reset []` in an intermediate
  `extends` template drops the Forward Auth it would inherit, and a router on a
  service with `traefik.enable=false` is not inspected.

```sh
mise exec -- bats tests/outer-gate
```

CI runs the suite from `.github/workflows/test.yml`. The Lefthook pre-commit
command `outer-gate-check` runs the checker directly. See the
[Outer-Gate Policy](../docs/ARCHITECTURE.md#outer-gate-policy).

### E2E tests (`tests/dccd/e2e/`)

End-to-end tests use **real Docker containers** — no mocks. They create temporary compose stacks,
run actual `docker compose` commands, and verify container state.

| File                       | Scenario                              |
| -------------------------- | ------------------------------------- |
| `deploy_real.bats`         | Real deploy with health check waiting |
| `remove_real.bats`         | Real app teardown                     |
| `orphan_cleanup_real.bats` | Real orphan detection and cleanup     |

E2E tests are **skipped by default** in local development. To run them:

```sh
task test:e2e
```

Or manually:

```sh
DCCD_E2E=1 mise exec -- bats tests/dccd/e2e/
```

In CI, E2E tests run in a separate workflow job with Docker available.

### Host tests (`tests/host/`)

Host tests run one scenario **by hand on the real server**, for what CI runners can't show: the
host kernel, ZFS and its ACLs, TrueNAS tooling and service UIDs. They are never part of CD:
`scripts/dccd.sh` skips everything under `tests/`, and nothing runs them on a schedule. The
output ends with a short summary block to paste back into the PR or chat.

Run them from a fresh clone, never from the deployed checkout (the runner refuses a checkout with
decrypted `.env` files, `age.key` or `.dccd.lock`):

```sh
git clone --depth 1 --branch <ref> https://github.com/DevSecNinja/truenas-apps /tmp/truenas-apps-hosttest
cd /tmp/truenas-apps-hosttest
sudo bash tests/host/run.sh plan db-backup-v5       # dry run: preflight, nothing created
sudo bash tests/host/run.sh run db-backup-v5 --yes  # run it; paste the === hosttest === block
cd / && rm -rf /tmp/truenas-apps-hosttest
```

| Command                                      | What it does                                                   |
| -------------------------------------------- | -------------------------------------------------------------- |
| `run.sh list`                                | Scenarios and leftovers from earlier runs                      |
| `run.sh plan <scenario>`                     | Dry run: guards, isolation check and missing host tools        |
| `run.sh run <scenario> --yes`                | Run it; without `--yes` this is `plan`                         |
| `run.sh run <scenario> --yes --zfs <parent>` | Scratch on a throwaway child dataset instead of `/tmp`         |
| `run.sh run <scenario> --yes --keep`         | Keep the scratch directory for debugging (remove with `clean`) |
| `run.sh clean [--yes]`                       | Remove leftovers; without `--yes` it only lists them           |
| `run.sh check`                               | Static isolation check of every scenario (also runs in CI)     |

Isolation, for every run:

- Docker objects are named `hosttest-<run id>-*` and labelled `io.github.devsecninja.hosttest=<run id>`;
  the runner refuses to start while labelled objects from an earlier run exist.
- Networks are `--internal` (no egress), containers have memory, CPU and PID limits, and
  `run.sh check` rejects published ports, Traefik or `dccd.*` labels, host networking,
  `privileged`, the Docker socket, `/mnt/` paths and SOPS in scenario files.
- The scenario runs under `env -i`: it gets `PATH`, `HOME` and `HOSTTEST_*` only, never SOPS keys.
  Encryption uses a throwaway AGE key pair generated per run. Only the local default Docker
  daemon is used: the runner refuses `DOCKER_HOST`, `DOCKER_CONTEXT` or another selected context.
- Cleanup runs on every exit, failure and Ctrl-C included (the scenario is stopped first so its
  own cleanup runs), and the summary reports leftovers. `clean` only removes scratch directories
  holding the runner's run-id marker. The whole scenario is limited to `HOSTTEST_TIMEOUT`
  (default `20m`).
- `--zfs <parent>` only works on a parent with an absolute mountpoint that you marked once by
  hand with `zfs set org.devsecninja:hosttest-parent=on <parent>`. The runner creates
  `<parent>/hosttest-<run id>` and only destroys datasets whose name and
  `org.devsecninja:hosttest` property both match a run id.

| Scenario       | What it proves on the host                                                                                                                                                                                 |
| -------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `db-backup-v5` | nfrastack/db-backup v5 PostgreSQL and SQLite backups, AGE decrypt, restore and a consistent dump under writes, by running `scripts/gha-backup-restore-test-v5.sh` (the CI test) with a non-root backup UID |

A new scenario is `tests/host/<name>/scenario.sh`: exit 0 on pass, list host tools on a
`# requires:` line, print `hosttest-step <name> PASS|FAIL` and `hosttest-image <ref>` lines, and
put the `HOSTTEST_PREFIX` name and `HOSTTEST_LABEL` label on every Docker object. Prefer calling a
script CI already runs, so both exercise the same logic.

## Writing New DCCD Tests

### Test file template

```bash
#!/usr/bin/env bats
# Unit tests for my_function()

setup() {
    load '../helpers/common'
    load '../helpers/mocks'
    common_setup
}

teardown() {
    common_teardown
}

@test "my_function: describes expected behaviour" {
    run my_function "arg1" "arg2"
    assert_success
    assert_output --partial "expected output"
}
```

### Conventions

- **One function per unit test file** — name the file after the function (`my_function.bats`).
- **Descriptive test names** — use the format `"function_name: describes what is being tested"`.
- **Always call `common_setup` in `setup()`** — this creates isolated temp directories, prepends
  the mock `bin/` to `PATH`, and sources `dccd.sh` with the testing guard.
- **Always call `common_teardown` in `teardown()`** — cleans up temp directories.
- **Load `mocks` for unit tests** — integration tests may also use mocks, but E2E tests should not.

### Helper reference

**`common.bash`** provides:

- `common_setup` — creates `MOCK_BIN`, `MOCK_LOG`, and `BASE_DIR` temp directories, sources
  `dccd.sh` with `DCCD_TESTING=1`, and resets all mutable globals.
- `common_teardown` — removes all temp directories.
- `REPO_ROOT`, `MOCK_BIN`, `MOCK_LOG`, `BASE_DIR` — directory variables available in every test.

**`mocks.bash`** provides:

| Function                                        | Purpose                                                  |
| ----------------------------------------------- | -------------------------------------------------------- |
| `create_mock <cmd> [exit_code] [stdout]`        | Create a stub that logs calls and returns fixed output   |
| `create_sequential_mock <cmd> <exit1:out1> ...` | Stub that returns different output on each call          |
| `create_default_mocks`                          | Creates stubs for docker, git, curl, dig, sops, sudo, yq |
| `assert_mock_called <cmd>`                      | Assert a mock was called at least once                   |
| `assert_mock_not_called <cmd>`                  | Assert a mock was never called                           |
| `assert_mock_called_with <cmd> <substring>`     | Assert a mock was called with specific arguments         |
| `get_mock_call_count <cmd>`                     | Return the number of times a mock was called             |
| `get_mock_call_args <cmd>`                      | Return all recorded call arguments                       |

### The source guard (`DCCD_TESTING=1`)

The `dccd.sh` script contains a source guard near the end of its function definitions:

```bash
if [[ "${DCCD_TESTING:-}" == "1" ]]; then
    return 0 2>/dev/null || true
fi
```

When `common_setup` sources `dccd.sh` with `DCCD_TESTING=1`, the script loads all function
definitions but exits before the main execution flow (option parsing, root guard, deploy logic).
This lets tests call individual functions in isolation.

### PATH-based mocking

Tests use a PATH-prepend strategy to intercept external commands:

1. `common_setup` creates a temporary `MOCK_BIN` directory and prepends it to `PATH`.
2. Mock scripts are created as executable files in `MOCK_BIN` (e.g., `${MOCK_BIN}/docker`).
3. When `dccd.sh` functions call `docker`, the shell finds the mock in `MOCK_BIN` first.
4. Each mock logs its arguments to `${MOCK_LOG}/<cmd>.calls` for later assertion.

This avoids modifying `dccd.sh` for testability — the same script runs in production and tests.

## CI Integration

Tests run automatically on pull requests and can also be started manually.

| Workflow            | File                             | What it runs             |
| ------------------- | -------------------------------- | ------------------------ |
| Tests               | `.github/workflows/test.yml`     | Caller workflow          |
| BATS (reusable)     | `.github/workflows/bats.yml`     | Unit + integration tests |
| BATS E2E (reusable) | `.github/workflows/bats-e2e.yml` | E2E tests with Docker    |

The test caller workflow (`.github/workflows/test.yml`) invokes both reusable workflows. Unit and
integration tests run in a standard runner after `mise-action` installs the pinned tools, including
Age and SOPS. The real SOPS tests may skip locally when those tools are unavailable, but missing
`mise`, Age, or SOPS is a hard failure under CI. E2E tests run in a runner with Docker available.

Lefthook's unit checks run both `tests/dccd/unit/` and `tests/sops-secrets/unit/`, catching fast
regressions before they reach CI. CI runs both projects' unit and integration suites; DCCD E2E tests
run separately with Docker available.
