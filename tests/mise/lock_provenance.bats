#!/usr/bin/env bats
# Offline guard for the provenance mise.lock records. .mise.toml sets
# locked_verify_provenance, so every install re-verifies the GitHub artifact
# attestation, cosign signature or SLSA provenance a lock entry records. A tool
# whose upstream publishes nothing mise can verify installs on its checksum
# alone: it must be listed below (and in docs/CONTRIBUTING.md), so a new
# checksum-only tool is a decision rather than an accident.

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    # Upstream publishes no attestation, signature or provenance that mise verifies.
    CHECKSUM_ONLY=(
        aqua:google/go-containerregistry
        bats
        cocogitto
        dotenv-linter
        git-cliff
        gitleaks
        node
        pipx
        shellcheck
        shfmt
        task
        yamlfmt
    )
}

@test "every locked tool records provenance on all platforms or is listed as checksum-only" {
    run python3 - "${REPO_ROOT}/mise.lock" "${CHECKSUM_ONLY[@]}" <<'PY'
import sys
import tomllib

with open(sys.argv[1], "rb") as lockfile:
    tools = tomllib.load(lockfile)["tools"]
checksum_only = set(sys.argv[2:])
problems = []
for name, entries in sorted(tools.items()):
    for entry in entries:
        platforms = {
            key.removeprefix("platforms."): value
            for key, value in entry.items()
            if key.startswith("platforms.")
        }
        if not platforms:
            # PyPI packages: mise locks no artifact, so there is nothing to verify.
            if not name.startswith("pipx:"):
                problems.append(f"{name}: no platform entries in mise.lock")
            continue
        missing = sorted(p for p, value in platforms.items() if "provenance" not in value)
        if name in checksum_only:
            if len(missing) != len(platforms):
                problems.append(f"{name}: now records provenance; remove it from CHECKSUM_ONLY")
        elif missing:
            problems.append(
                f"{name}: no provenance for {', '.join(missing)}; "
                "re-run `mise lock` or list it as checksum-only"
            )
for name in sorted(checksum_only - tools.keys()):
    problems.append(f"{name}: listed as checksum-only but not in mise.lock")
print("\n".join(problems))
sys.exit(1 if problems else 0)
PY
    if [ "${status}" -ne 0 ]; then
        printf '%s\n' "${output}"
        return 1
    fi
}
