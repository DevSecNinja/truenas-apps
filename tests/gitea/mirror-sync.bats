#!/usr/bin/env bats
# Exercises services/gitea/config/mirror-sync/mirror_sync.py against an
# in-memory fake of the GitHub, Gitea and Gatus APIs (tests/gitea/helpers).
# No network, containers or real credentials are used.

setup() {
    command -v python3 >/dev/null || skip "python3 is not installed"
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
        bash "${REPO_ROOT}/tests/setup_libs.sh"
    fi
    load "${REPO_ROOT}/tests/libs/bats-support/load"
    load "${REPO_ROOT}/tests/libs/bats-assert/load"
    load "${REPO_ROOT}/tests/libs/bats-file/load"

    JOB="${REPO_ROOT}/services/gitea/config/mirror-sync/mirror_sync.py"
    WORK="$(mktemp -d "${BATS_TMPDIR}/dccd-test.XXXXXX")"
    export PYTHONDONTWRITEBYTECODE=1
    export FAKE_STATE="${WORK}/fake.json"
    mkdir -p "${WORK}/state"
    printf 'synthetic-gitea-token\n' >"${WORK}/state/gitea-token"
    seed_state
    python3 "${REPO_ROOT}/tests/gitea/helpers/fake_apis.py" "${FAKE_STATE}" "${WORK}/port" &
    FAKE_PID=$!
    for _ in $(seq 1 50); do
        [ -s "${WORK}/port" ] && break
        sleep 0.1
    done
    PORT="$(cat "${WORK}/port")"

    export GITHUB_MIRROR_TOKEN="ghp_synthetic_token_value"
    export GITHUB_OWNER="DevSecNinja"
    export GITHUB_API_URL="http://127.0.0.1:${PORT}/gh"
    export GITHUB_CLONE_BASE="https://github.test"
    export GITEA_URL="http://127.0.0.1:${PORT}"
    export GITEA_TOKEN_FILE="${WORK}/state/gitea-token"
    export STATE_DIR="${WORK}/state"
    export GITEA_MIRROR_INTERVAL="1h"
    export GITEA_WAIT_SECONDS=5
    # Every other job input is unset so the caller's environment cannot leak in.
    unset GITEA_MIRROR_EXCLUDE GITEA_MIRROR_INCLUDE_FORKS GITEA_MIRROR_INCLUDE_ARCHIVED \
        GITEA_MIRROR_MAX_NEW_PER_RUN GITEA_MIRROR_ALLOW_MASS_PAUSE GATUS_URL GATUS_MIRROR_TOKEN \
        GATUS_ENDPOINT_KEY GITEA_MIRROR_FORCE_CREDENTIAL_UPDATE GITEA_MIRROR_ORG \
        GITEA_MIRROR_STALE_FACTOR GITEA_MIRROR_STALE_GRACE GITEA_MIGRATE_TIMEOUT MIN_RUNTIME_SECONDS \
        NO_PROXY no_proxy HTTP_PROXY http_proxy HTTPS_PROXY https_proxy
}

teardown() {
    [ -z "${FAKE_PID:-}" ] || kill "${FAKE_PID}" 2>/dev/null || true
    [ -z "${WORK:-}" ] || rm -rf "${WORK}"
}

# Default upstream: three owned repos (one fork, one archived) plus one repo the
# account can see but does not own. A page size of 2 forces pagination.
seed_state() {
    python3 - "${FAKE_STATE}" <<'PY'
import json, sys
def repo(i, name, **kw):
    item = {"id": i, "name": name, "owner": {"login": kw.pop("owner", "DevSecNinja")},
            "clone_url": f"https://github.test/DevSecNinja/{name}.git", "archived": False,
            "fork": False, "has_wiki": True, "description": f"{name} description",
            "created_at": "2020-01-01T00:00:00Z"}
    item.update(kw)
    return item
state = {
    "github": {"token": "ghp_synthetic_token_value", "login": "DevSecNinja", "page_size": 2, "repos": [
        repo(101, "alpha"), repo(102, "beta", fork=True), repo(103, "gamma", archived=True),
        repo(900, "foreign", owner="someone-else"),
    ]},
    "gitea": {"token": "synthetic-gitea-token", "org": "DevSecNinja", "org_exists": False, "repos": {}},
}
json.dump(state, open(sys.argv[1], "w"))
PY
}

# Applies a Python statement to the fake state; `s` is the parsed state.
mutate() {
    python3 - "${FAKE_STATE}" "$1" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
exec(sys.argv[2])
json.dump(s, open(sys.argv[1], "w"))
PY
}

# Evaluates a Python expression against the fake state and prints the result.
query() {
    python3 - "${FAKE_STATE}" "$1" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
print(eval(sys.argv[2]))
PY
}

run_job() {
    run python3 "${JOB}"
    refute_output --partial "ghp_synthetic_token_value"
    refute_output --partial "synthetic-gitea-token"
}

@test "mirror_sync: creates the organization and private mirrors for every owned repository" {
    run_job
    assert_success
    assert_output --partial 'msg="mirror sync summary" created=3'
    run query 'sorted(s["gitea"]["repos"])'
    assert_output "['alpha', 'beta', 'gamma']"
    run query 's["gitea"]["org_exists"]'
    assert_output "True"
    run query 'all(m["mirror"] and m["private"] and m["auth_password_matches"] and m["auth_username"] == "DevSecNinja" and m["mirror_interval"] == "1h" and not m["issues"] for m in s["gitea"]["migrations"])'
    assert_output "True"
    run query 's["gitea"]["repos"]["gamma"]["topics"]'
    assert_output "['github-id-103', 'upstream-archived']"
}

@test "mirror_sync: a second run creates no duplicate mirrors" {
    run_job
    assert_success
    run_job
    assert_success
    assert_output --partial "created=0"
    run query 'len(s["gitea"]["migrations"])'
    assert_output "3"
}

@test "mirror_sync: scope settings exclude forks, archived and listed repositories and pause existing mirrors" {
    run_job
    assert_success
    export GITEA_MIRROR_INCLUDE_FORKS=false GITEA_MIRROR_INCLUDE_ARCHIVED=false
    run_job
    assert_success
    assert_output --partial "paused=2"
    run query '(s["gitea"]["repos"]["beta"]["mirror_interval"], s["gitea"]["repos"]["beta"]["topics"])'
    assert_output "('0s', ['github-id-102', 'mirror-excluded'])"
    export GITEA_MIRROR_INCLUDE_FORKS=true GITEA_MIRROR_INCLUDE_ARCHIVED=true GITEA_MIRROR_EXCLUDE=alpha
    run_job
    assert_success
    assert_output --partial "resumed=2"
    run query 's["gitea"]["repos"]["alpha"]["topics"]'
    assert_output "['github-id-101', 'mirror-excluded']"
}

@test "mirror_sync: a missing upstream pauses the mirror without deleting it and resumes when it returns" {
    run_job
    assert_success
    mutate 's["github"]["saved"] = s["github"]["repos"].pop(0)'
    run_job
    assert_success
    assert_output --partial "paused=1"
    run query '(sorted(s["gitea"]["repos"]), s["gitea"]["repos"]["alpha"]["mirror_interval"], s["gitea"]["repos"]["alpha"]["topics"])'
    assert_output "(['alpha', 'beta', 'gamma'], '0s', ['github-id-101', 'upstream-missing'])"
    mutate 's["github"]["repos"].insert(0, s["github"].pop("saved"))'
    run_job
    assert_success
    assert_output --partial "resumed=1"
    run query '(s["gitea"]["repos"]["alpha"]["mirror_interval"], s["gitea"]["repos"]["alpha"]["topics"])'
    assert_output "('1h0m0s', ['github-id-101'])"
}

@test "mirror_sync: refuses to pause most mirrors at once" {
    mutate 's["github"]["repos"] += [{"id": 200 + i, "name": f"r{i}", "owner": {"login": "DevSecNinja"}, "clone_url": f"https://github.test/DevSecNinja/r{i}.git"} for i in range(4)]'
    run_job
    assert_success
    mutate 's["github"]["repos"] = s["github"]["repos"][:2]; s["gitea"]["repos"]["r3"]["private"] = False'
    run_job
    assert_failure
    assert_output --partial "refusing to pause 5 of 7 active mirrors"
    run query 'sum(r["mirror_interval"] == "0s" for r in s["gitea"]["repos"].values())'
    assert_output "0"
    # The refusal never stops a public mirror from being made private.
    run query 's["gitea"]["repos"]["r3"]["private"]'
    assert_output "True"
    export GITEA_MIRROR_ALLOW_MASS_PAUSE=1
    run_job
    assert_success
    assert_output --partial "paused=5"
}

@test "mirror_sync: an empty upstream listing never pauses existing mirrors" {
    run_job
    assert_success
    mutate 's["github"]["repos"] = []'
    run_job
    assert_failure
    assert_output --partial "refusing to pause 3 of 3 active mirrors"
}

@test "mirror_sync: a rename freezes the old mirror, mirrors the new name, and never adopts a reused name" {
    run_job
    assert_success
    mutate 'r = s["github"]["repos"][0]; r["name"] = "alpha-renamed"; r["clone_url"] = "https://github.test/DevSecNinja/alpha-renamed.git"'
    run_job
    assert_success
    assert_output --partial "renamed=1"
    run query '(s["gitea"]["repos"]["alpha"]["mirror_interval"], s["gitea"]["repos"]["alpha"]["topics"], s["gitea"]["repos"]["alpha-renamed"]["topics"])'
    assert_output "('0s', ['github-renamed-101', 'upstream-renamed'], ['github-id-101'])"
    mutate 's["github"]["repos"].append({"id": 555, "name": "alpha", "owner": {"login": "DevSecNinja"}, "clone_url": "https://github.test/DevSecNinja/alpha.git"})'
    run_job
    assert_failure
    assert_output --partial "alpha: a different Gitea repository already uses this name"
    run query 's["gitea"]["repos"]["alpha"]["mirror_interval"]'
    assert_output "0s"
}

@test "mirror_sync: an unmanaged mirror of the same upstream is made private and paused until its ID is recorded" {
    mutate 's["gitea"]["org_exists"] = True; s["gitea"]["repos"]["alpha"] = {"name": "alpha", "mirror": True, "private": False, "mirror_interval": "8h0m0s", "original_url": "https://github.test/DevSecNinja/alpha", "topics": ["keep-me"], "created_at": "2026-12-12T00:00:00Z", "mirror_last_sync_at": "2099-01-01T00:00:00Z"}'
    run_job
    assert_failure
    assert_output --partial "alpha: an unmanaged mirror already uses this name; it is paused until its GitHub ID is verified"
    run query '(s["gitea"]["repos"]["alpha"]["topics"], s["gitea"]["repos"]["alpha"]["mirror_interval"], s["gitea"]["repos"]["alpha"]["private"])'
    assert_output "(['keep-me'], '0s', True)"
    run query '[p[1] for p in s["gitea"]["patches"] if p[0] == "alpha"]'
    assert_output "[['private'], ['mirror_interval']]"
    # The operator verified it and recorded the ID; a forced refresh gives it the current token.
    mutate 's["gitea"]["repos"]["alpha"]["topics"].append("github-id-101")'
    export GITEA_MIRROR_FORCE_CREDENTIAL_UPDATE=1
    run_job
    assert_success
    run query '(s["gitea"]["repos"]["alpha"]["mirror_interval"], s["gitea"]["repos"]["alpha"]["credential_matches"])'
    assert_output "('1h0m0s', True)"
}

@test "mirror_sync: a managed mirror that became public is made private again" {
    run_job
    assert_success
    mutate 's["gitea"]["repos"]["beta"]["private"] = False'
    run_job
    assert_success
    assert_output --partial 'msg="made mirror private" repo="beta"'
    run query 's["gitea"]["repos"]["beta"]["private"]'
    assert_output "True"
}

@test "mirror_sync: a credential refresh makes a public mirror private before giving it the new token" {
    run_job
    assert_success
    mutate 's["gitea"]["repos"]["beta"]["private"] = False; s["gitea"]["patches"] = []'
    rm -f "${WORK}/state/state.json"
    run_job
    assert_success
    assert_output --partial "credentials_updated=3"
    run query '[p[1] for p in s["gitea"]["patches"] if p[0] == "beta"][:2]'
    assert_output "[['private'], ['mirror_password', 'mirror_username']]"
}

@test "mirror_sync: a token change refreshes the credentials of every managed mirror" {
    run_job
    assert_success
    assert_file_exists "${WORK}/state/state.json"
    refute_output --partial "credentials_updated=3"
    mutate 's["github"]["token"] = "ghp_rotated_synthetic"'
    export GITHUB_MIRROR_TOKEN="ghp_rotated_synthetic"
    run python3 "${JOB}"
    assert_success
    refute_output --partial "ghp_rotated_synthetic"
    assert_output --partial "credentials_updated=3"
    run query 'all(r["credential_matches"] and r["mirror_username"] == "DevSecNinja" for r in s["gitea"]["repos"].values())'
    assert_output "True"
    run python3 "${JOB}"
    assert_output --partial "credentials_updated=0"
}

@test "mirror_sync: lost or corrupt job state refreshes every managed mirror's credentials" {
    run_job
    assert_success
    printf 'not json' >"${WORK}/state/state.json"
    run_job
    assert_success
    assert_output --partial "credentials_updated=3"
    rm -f "${WORK}/state/state.json"
    run_job
    assert_success
    assert_output --partial "credentials_updated=3"
    run_job
    assert_output --partial "credentials_updated=0"
}

@test "mirror_sync: stale active mirrors fail the run; paused mirrors are ignored" {
    run_job
    assert_success
    mutate 's["gitea"]["repos"]["alpha"]["mirror_last_sync_at"] = "2000-01-02T00:00:00Z"; s["gitea"]["repos"]["beta"]["mirror_last_sync_at"] = "2000-01-02T00:00:00Z"; s["gitea"]["repos"]["beta"]["mirror_interval"] = "0s"; s["gitea"]["repos"]["beta"]["topics"].append("upstream-missing")'
    mutate 's["github"]["repos"] = [r for r in s["github"]["repos"] if r["name"] != "beta"]'
    run_job
    assert_failure
    assert_output --partial 'msg="stale mirror" repo="alpha'
    refute_output --partial 'repo="beta'
}

@test "mirror_sync: creation is capped per run and continues on the next run" {
    export GITEA_MIRROR_MAX_NEW_PER_RUN=2
    run_job
    assert_success
    assert_output --partial "created=2 deferred=1"
    run_job
    assert_success
    assert_output --partial "created=1 deferred=0"
}

@test "mirror_sync: a failed migration's leftover fails closed and is never deleted automatically" {
    mutate 's["gitea"]["fail_migrate"] = ["beta"]'
    run_job
    assert_failure
    assert_output --partial "beta: POST /api/v1/repos/migrate returned HTTP 422"
    mutate 's["gitea"]["fail_migrate"] = []; s["gitea"]["repos"]["beta"]["created_at"] = "2026-01-01T00:00:00Z"'
    run_job
    assert_failure
    assert_output --partial "beta: an incomplete migration is left behind; inspect it and delete it manually"
    run query '(sorted(s["gitea"]["repos"]), "mirror_interval" in s["gitea"]["repos"]["beta"], [r for r in s["requests"] if r.startswith("DELETE")])'
    assert_output "(['alpha', 'beta', 'gamma'], False, [])"
    # After the operator removes the leftover, the next run migrates it again.
    mutate 's["gitea"]["repos"].pop("beta")'
    run_job
    assert_success
    assert_output --partial "created=1"
    run query 's["gitea"]["repos"]["beta"]["topics"]'
    assert_output "['github-id-102']"
}

@test "mirror_sync: a concurrent run skips while another holds the lock, and state writes leave no temp files" {
    python3 -c 'import fcntl, sys, time; h = open(sys.argv[1], "a"); fcntl.flock(h, fcntl.LOCK_EX); open(sys.argv[2], "w").close(); time.sleep(30)' \
        "${WORK}/state/.lock" "${WORK}/locked" &
    local holder=$!
    for _ in $(seq 1 50); do
        [ -e "${WORK}/locked" ] && break
        sleep 0.1
    done
    run_job
    kill "${holder}"
    wait "${holder}" 2>/dev/null || true
    assert_success
    assert_output --partial "another mirror sync run holds the lock; skipping this run"
    run query 'len(s["gitea"]["repos"])'
    assert_output "0"
    run_job
    assert_success
    run bash -c "ls -A '${WORK}/state' | LC_ALL=C sort | tr '\n' ' '"
    assert_output ".lock gitea-token state.json "
}

@test "mirror_sync: a leftover that is not empty or still has its mirror row is never deleted" {
    mutate 's["gitea"]["org_exists"] = True; s["gitea"]["repos"]["alpha"] = {"name": "alpha", "mirror": True, "empty": False, "original_url": "https://github.test/DevSecNinja/alpha", "topics": [], "created_at": "2026-12-12T00:00:00Z", "mirror_last_sync_at": "2099-01-01T00:00:00Z"}'
    run_job
    assert_failure
    assert_output --partial "alpha: an unmanaged mirror already uses this name"
    run query '[r for r in s["requests"] if r.startswith("DELETE")]'
    assert_output "[]"
}

@test "mirror_sync: GitHub authentication failures and rate limits fail with a clear message" {
    export GITHUB_MIRROR_TOKEN="ghp_wrong_synthetic"
    run python3 "${JOB}"
    assert_failure
    assert_output --partial "GitHub authentication failed (HTTP 401)"
    refute_output --partial "ghp_wrong_synthetic"
    export GITHUB_MIRROR_TOKEN="ghp_synthetic_token_value"
    mutate 's["github"]["rate_limited"] = True'
    run_job
    assert_failure
    assert_output --partial "GitHub rate limit reached (HTTP 403"
}

@test "mirror_sync: rejects a token for another account and unconfigured secrets" {
    mutate 's["github"]["login"] = "someone-else"'
    run_job
    assert_failure
    assert_output --partial "belongs to a different account"
    export GITHUB_MIRROR_TOKEN=GENERATE
    run python3 "${JOB}"
    assert_failure
    assert_output --partial "GITHUB_MIRROR_TOKEN is not configured"
    export GITHUB_MIRROR_TOKEN="ghp_synthetic_token_value"
    printf 'synthetic-wrong\n' >"${WORK}/state/gitea-token"
    mutate 's["github"]["login"] = "DevSecNinja"'
    run python3 "${JOB}"
    assert_failure
    assert_output --partial "Gitea bot token was rejected"
}

@test "mirror_sync: rejects clone URLs outside the GitHub host" {
    mutate 's["github"]["repos"][0]["clone_url"] = "https://evil.test/DevSecNinja/alpha.git"'
    run_job
    assert_failure
    assert_output --partial "alpha: unexpected clone URL"
    run query 'sorted(s["gitea"]["repos"])'
    assert_output "['beta', 'gamma']"
}

@test "mirror_sync: warns before the GitHub token expires" {
    mutate 's["github"]["expires_in_days"] = 10'
    run_job
    assert_success
    assert_output --regexp 'level=warn msg="GitHub token expiry" days_left=(9|10)'
}

@test "mirror_sync: reports the result to a Gatus external endpoint when configured" {
    export GATUS_URL="http://127.0.0.1:${PORT}/gatus" GATUS_MIRROR_TOKEN="synthetic-gatus-token"
    run_job
    assert_success
    run query '(s["gatus"][-1]["path"], s["gatus"][-1]["success"], s["gatus"][-1]["auth"])'
    assert_output "('/gatus/api/v1/endpoints/Webhooks_gitea-mirror-sync/external', 'true', 'Bearer synthetic-gatus-token')"
    mutate 's["gitea"]["fail_migrate"] = ["beta"]; s["gitea"]["repos"].pop("beta")'
    run_job
    assert_failure
    run query '(s["gatus"][-1]["success"], s["gatus"][-1]["error"])'
    assert_output "('false', '1 error(s), 0 stale mirror(s)')"
}

@test "mirror_sync: a recent incomplete leftover is treated as a migration that may still be running" {
    mutate 's["gitea"]["fail_migrate"] = ["beta"]'
    run_job
    assert_failure
    mutate 's["gitea"]["fail_migrate"] = []'
    run_job
    assert_success
    assert_output --partial 'msg="migration may still be running; checking again next run" repo="beta"'
    assert_output --partial "deferred=1"
}

@test "mirror_sync: a repository renamed back resumes its frozen mirror" {
    run_job
    assert_success
    mutate 'r = s["github"]["repos"][0]; r["name"] = "alpha-renamed"; r["clone_url"] = "https://github.test/DevSecNinja/alpha-renamed.git"'
    run_job
    assert_success
    mutate 'r = s["github"]["repos"][0]; r["name"] = "alpha"; r["clone_url"] = "https://github.test/DevSecNinja/alpha.git"'
    run_job
    assert_success
    assert_output --partial 'msg="upstream renamed back; resumed the earlier mirror" repo="alpha"'
    run query '(s["gitea"]["repos"]["alpha"]["topics"], s["gitea"]["repos"]["alpha"]["mirror_interval"], s["gitea"]["repos"]["alpha-renamed"]["topics"], s["gitea"]["repos"]["alpha-renamed"]["mirror_interval"])'
    assert_output "(['github-id-101'], '1h0m0s', ['github-renamed-101', 'upstream-renamed'], '0s')"
    run_job
    assert_success
    assert_output --partial "created=0 deferred=0 paused=0 resumed=0 renamed=0"
}

@test "mirror_sync: a rename onto a name used by another repository pauses the old mirror and keeps its ID" {
    run_job
    assert_success
    mutate 's["gitea"]["repos"]["taken"] = {"name": "taken", "mirror": False, "topics": [], "created_at": "2026-01-01T00:00:00Z"}'
    mutate 'r = s["github"]["repos"][0]; r["name"] = "taken"; r["clone_url"] = "https://github.test/DevSecNinja/taken.git"'
    run_job
    assert_failure
    assert_output --partial "taken: renamed upstream, but a different Gitea repository already uses the new name; the old mirror is paused"
    run query '(s["gitea"]["repos"]["alpha"]["topics"], s["gitea"]["repos"]["alpha"]["mirror_interval"])'
    assert_output "(['github-id-101'], '0s')"
}

@test "mirror_sync: pausing an excluded mirror also makes it private" {
    run_job
    assert_success
    mutate 's["gitea"]["repos"]["alpha"]["private"] = False'
    export GITEA_MIRROR_EXCLUDE=alpha
    run_job
    assert_success
    run query '(s["gitea"]["repos"]["alpha"]["private"], s["gitea"]["repos"]["alpha"]["mirror_interval"])'
    assert_output "(True, '0s')"
    mutate 's["gitea"]["repos"]["alpha"]["private"] = False'
    run_job
    assert_success
    run query 's["gitea"]["repos"]["alpha"]["private"]'
    assert_output "True"
}

@test "mirror_sync: a created mirror counts toward the cap even if its topic write fails" {
    export GITEA_MIRROR_MAX_NEW_PER_RUN=1
    mutate 's["gitea"]["fail_topics"] = ["alpha"]'
    run_job
    assert_failure
    assert_output --partial "created=1 deferred=2"
    mutate 's["gitea"]["fail_topics"] = []'
    run_job
    assert_output --partial 'msg="recovered mirror identity" repo="alpha"'
    run query 's["gitea"]["repos"]["alpha"]["topics"]'
    assert_output "['github-id-101']"
}

@test "mirror_sync: a mirror whose ID topic write failed is frozen, not left running, after an upstream rename" {
    mutate 's["gitea"]["fail_topics"] = ["alpha"]'
    run_job
    assert_failure
    run python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["pending_ids"])' "${WORK}/state/state.json"
    assert_output "{'alpha': 101}"
    mutate 's["gitea"]["fail_topics"] = []; r = s["github"]["repos"][0]; r["name"] = "delta"; r["clone_url"] = "https://github.test/DevSecNinja/delta.git"'
    run_job
    assert_success
    assert_output --partial "renamed=1"
    run query '(s["gitea"]["repos"]["alpha"]["mirror_interval"], s["gitea"]["repos"]["alpha"]["topics"], s["gitea"]["repos"]["delta"]["topics"])'
    assert_output "('0s', ['github-renamed-101', 'upstream-renamed'], ['github-id-101'])"
    run python3 -c 'import json, sys; print("pending_ids" in json.load(open(sys.argv[1])))' "${WORK}/state/state.json"
    assert_output "False"
}

@test "mirror_sync: a mirror whose ID is still unrecorded is never adopted by a repository reusing its name" {
    mutate 's["gitea"]["fail_topics"] = ["alpha"]'
    run_job
    assert_failure
    mutate 'r = s["github"]["repos"][0]; r["name"] = "delta"; r["clone_url"] = "https://github.test/DevSecNinja/delta.git"; s["github"]["repos"].append({"id": 555, "name": "alpha", "owner": {"login": "DevSecNinja"}, "clone_url": "https://github.test/DevSecNinja/alpha.git"}); s["gitea"]["repos"]["alpha"]["private"] = False'
    run_job
    assert_failure
    assert_output --partial "alpha: could not record its GitHub ID"
    assert_output --partial "alpha: an existing mirror's GitHub ID is not recorded yet"
    assert_output --partial "delta: an existing mirror's GitHub ID is not recorded yet"
    run query '(s["gitea"]["repos"]["alpha"]["mirror_interval"], s["gitea"]["repos"]["alpha"]["topics"], "delta" in s["gitea"]["repos"], s["gitea"]["repos"]["alpha"]["private"])'
    assert_output "('0s', [], False, True)"
    mutate 's["gitea"]["fail_topics"] = []'
    run_job
    assert_failure
    assert_output --partial "alpha: a different Gitea repository already uses this name"
    run query '(s["gitea"]["repos"]["alpha"]["mirror_interval"], s["gitea"]["repos"]["alpha"]["topics"])'
    assert_output "('0s', ['github-renamed-101', 'upstream-renamed'])"
}

@test "mirror_sync: a mirror whose ID was lost with the job state is paused, never adopted by a repository reusing its name" {
    mutate 's["gitea"]["fail_topics"] = ["alpha"]'
    run_job
    assert_failure
    rm -f "${WORK}/state/state.json"
    mutate 's["gitea"]["fail_topics"] = []; r = s["github"]["repos"][0]; r["name"] = "delta"; r["clone_url"] = "https://github.test/DevSecNinja/delta.git"; s["github"]["repos"].append({"id": 555, "name": "alpha", "owner": {"login": "DevSecNinja"}, "clone_url": "https://github.test/DevSecNinja/alpha.git"})'
    run_job
    assert_failure
    assert_output --partial "alpha: an unmanaged mirror already uses this name; it is paused"
    run query '(s["gitea"]["repos"]["alpha"]["mirror_interval"], s["gitea"]["repos"]["alpha"]["topics"])'
    assert_output "('0s', [])"
}

@test "mirror_sync: a mirror whose ID was lost with the job state is paused after an upstream rename" {
    mutate 's["gitea"]["fail_topics"] = ["alpha"]'
    run_job
    assert_failure
    rm -f "${WORK}/state/state.json"
    mutate 's["gitea"]["fail_topics"] = []; r = s["github"]["repos"][0]; r["name"] = "delta"; r["clone_url"] = "https://github.test/DevSecNinja/delta.git"'
    run_job
    assert_failure
    assert_output --partial "alpha: mirror without a recorded GitHub ID; paused until verified"
    run query '(s["gitea"]["repos"]["alpha"]["mirror_interval"], s["gitea"]["repos"]["delta"]["topics"])'
    assert_output "('0s', ['github-id-101'])"
}

@test "mirror_sync: an upstream rename during a pending migration creates no second mirror" {
    run_job
    assert_success
    mutate 'import datetime; s["gitea"]["repos"]["alpha"] = {"name": "alpha", "mirror": True, "empty": True, "original_url": "https://github.test/DevSecNinja/alpha.git", "topics": [], "created_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}; r = s["github"]["repos"][0]; r["name"] = "delta"; r["clone_url"] = "https://github.test/DevSecNinja/delta.git"'
    python3 -c 'import json, sys; p = sys.argv[1]; d = json.load(open(p)); d["pending_ids"] = {"alpha": 101}; json.dump(d, open(p, "w"))' "${WORK}/state/state.json"
    run_job
    assert_failure
    assert_output --partial "delta: a migration of this repository under an earlier name is still pending"
    run query '"delta" in s["gitea"]["repos"]'
    assert_output "False"
}

@test "mirror_sync: an overdue incomplete migration of a repository no longer upstream fails the run" {
    run_job
    assert_success
    mutate 's["gitea"]["repos"]["orphan"] = {"name": "orphan", "mirror": True, "empty": True, "original_url": "https://github.test/DevSecNinja/orphan.git", "topics": [], "created_at": "2026-01-01T00:00:00Z"}'
    run_job
    assert_failure
    assert_output --partial "orphan: an incomplete migration is left behind"
    run query '[r for r in s["requests"] if r.startswith("DELETE")]'
    assert_output "[]"
}

@test "mirror_sync: a token rotation is not recorded while a migration is pending" {
    run_job
    assert_success
    mutate 'import datetime; s["gitea"]["repos"]["alpha"] = {"name": "alpha", "mirror": True, "empty": True, "original_url": "https://github.test/DevSecNinja/alpha.git", "topics": [], "created_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}'
    python3 -c 'import json, sys; p = sys.argv[1]; d = json.load(open(p)); d["pending_ids"] = {"alpha": 101}; json.dump(d, open(p, "w"))' "${WORK}/state/state.json"
    mutate 's["github"]["token"] = "ghp_rotated_synthetic"'
    old_fp="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["token_fingerprint"])' "${WORK}/state/state.json")"
    export GITHUB_MIRROR_TOKEN="ghp_rotated_synthetic"
    run python3 "${JOB}"
    assert_success
    assert_output --partial "credentials_updated=2"
    run python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["token_fingerprint"])' "${WORK}/state/state.json"
    assert_output "${old_fp}"
    # The timed-out migration finishes with the old token.
    mutate 's["gitea"]["repos"]["alpha"].update({"empty": False, "mirror_interval": "1h0m0s", "credential_matches": False, "mirror_last_sync_at": "2099-01-01T00:00:00Z"})'
    run python3 "${JOB}"
    assert_success
    assert_output --partial 'msg="recovered mirror identity" repo="alpha"'
    run query '(s["gitea"]["repos"]["alpha"]["topics"], s["gitea"]["repos"]["alpha"]["credential_matches"])'
    assert_output "(['github-id-101'], True)"
    run python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); print(d["token_fingerprint"] != sys.argv[2], "pending_ids" in d)' "${WORK}/state/state.json" "${old_fp}"
    assert_output "True False"
}

@test "mirror_sync: invalid staleness settings are rejected" {
    export GITEA_MIRROR_STALE_FACTOR=nan
    run_job
    assert_failure
    assert_output --partial "GITEA_MIRROR_STALE_FACTOR must be a positive number"
    export GITEA_MIRROR_STALE_FACTOR=3 GITEA_MIRROR_STALE_GRACE=-1h
    run_job
    assert_failure
}

@test "mirror_sync: a malformed Gitea listing fails instead of counting as empty" {
    mutate 's["gitea"]["listing_garbage"] = True'
    run_job
    assert_failure
    assert_output --partial "Gitea repository listing is not a JSON list"
}

@test "mirror_sync: a truncated HTTP response is a controlled failure" {
    mutate 's["github"]["truncate_user"] = True'
    run_job
    assert_failure
    assert_output --partial 'msg="mirror sync failed" error="GET /gh/user failed:'
    refute_output --partial "Traceback"
}

@test "mirror_sync: frozen and active managed mirrors are made private on every run" {
    run_job
    assert_success
    mutate 'r = s["github"]["repos"][0]; r["name"] = "alpha-renamed"; r["clone_url"] = "https://github.test/DevSecNinja/alpha-renamed.git"'
    run_job
    assert_success
    mutate 's["gitea"]["repos"]["alpha"]["private"] = False; s["gitea"]["repos"]["gamma"]["private"] = False'
    run_job
    assert_success
    run query '(s["gitea"]["repos"]["alpha"]["private"], s["gitea"]["repos"]["gamma"]["private"], "upstream-renamed" in s["gitea"]["repos"]["alpha"]["topics"])'
    assert_output "(True, True, True)"
}

@test "mirror_sync: a frozen mirror resumes when its repository returns and no active copy exists" {
    run_job
    assert_success
    mutate 'r = s["github"]["repos"][0]; r["name"] = "alpha-renamed"; r["clone_url"] = "https://github.test/DevSecNinja/alpha-renamed.git"'
    run_job
    assert_success
    mutate 's["gitea"]["repos"].pop("alpha-renamed"); r = s["github"]["repos"][0]; r["name"] = "alpha"; r["clone_url"] = "https://github.test/DevSecNinja/alpha.git"'
    run_job
    assert_success
    assert_output --partial 'msg="upstream renamed back; resumed the earlier mirror" repo="alpha"'
    run query '(s["gitea"]["repos"]["alpha"]["topics"], s["gitea"]["repos"]["alpha"]["mirror_interval"])'
    assert_output "(['github-id-101'], '1h0m0s')"
}

@test "mirror_sync: failed migrations consume the per-run creation budget" {
    export GITEA_MIRROR_MAX_NEW_PER_RUN=1
    mutate 's["gitea"]["fail_migrate"] = ["alpha", "beta", "gamma"]'
    run_job
    assert_failure
    assert_output --partial "created=0 deferred=2"
    run query 'len(s["gitea"]["migrations"])'
    assert_output "1"
}
