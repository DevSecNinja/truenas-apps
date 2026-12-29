#!/usr/bin/env bats
# scripts/renovate-agent/collect.py and report.py: the Phase 1 triage keeps
# only Renovate PRs from this repository, reads their gate state as data and
# reports; it writes PR comments only when the config enables them (RAS-11).

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    SCRIPTS="${REPO_ROOT}/scripts/renovate-agent"
    FIXTURE="${BATS_TEST_DIRNAME}/fixtures/pr-gated-minor.json"
    WORK="$(mktemp -d "${BATS_TMPDIR}/renovate-agent-triage.XXXXXX")"
    export PYTHONDONTWRITEBYTECODE=1 PYTHONIOENCODING=utf-8
    # The fixture's Renovate PR, a PR by a person, and a fork PR from Renovate.
    python3 - "${FIXTURE}" "${WORK}/state.json" <<'EOF'
import copy, json, sys
fx = json.load(open(sys.argv[1]))
pr = dict(fx["pr"], created_at="2026-12-19T10:00:00Z", draft=False)
person = copy.deepcopy(pr); person.update(number=7, user={"login": "mallory", "node_id": "x"})
fork = copy.deepcopy(pr); fork["number"] = 8; fork["head"]["repo"] = {"full_name": "mallory/truenas-apps"}
sha = pr["head"]["sha"]
routes = {
    "/repos/DevSecNinja/truenas-apps/pulls": [pr, person, fork],
    "/repos/DevSecNinja/truenas-apps/pulls/1633/files": fx["files"],
    "/repos/DevSecNinja/truenas-apps/pulls/8/files": fx["files"],
    f"/repos/DevSecNinja/truenas-apps/commits/{sha}/check-runs": {"check_runs": [
        {"name": "Lint", "status": "completed", "conclusion": "success"},
        {"name": "Tests @owner [x](https://evil.example.test)", "status": "completed", "conclusion": "failure"}]},
    f"/repos/DevSecNinja/truenas-apps/commits/{sha}/status": {"statuses": [
        {"context": "Renovate PR cooldown", "state": "pending"}]},
}
json.dump({"issues": [], "comments": {}, "routes": routes}, open(sys.argv[2], "w"))
EOF
    python3 "${BATS_TEST_DIRNAME}/fixtures/github_stub.py" "${WORK}/state.json" "${WORK}/port" "${WORK}/requests.log" &
    STUB_PID=$!
    for _ in $(seq 50); do [[ -s "${WORK}/port" ]] && break; sleep 0.1; done
    export GITHUB_API_URL="http://127.0.0.1:$(cat "${WORK}/port")" GITHUB_TOKEN=synthetic REPO=DevSecNinja/truenas-apps
    export NOW_EPOCH=1798000000
    yq -o=json "${REPO_ROOT}/.github/renovate-agent.yaml" >"${WORK}/config.json"
}

teardown() {
    kill "${STUB_PID}" 2>/dev/null || true
    rm -rf "${WORK}"
}

# bundle_field EXPR: a Python expression over the bundle `b`, as JSON.
bundle_field() {
    python3 -c 'import json, sys; b = json.load(open(sys.argv[1])); print(json.dumps(eval(sys.argv[2]), sort_keys=True))' \
        "${WORK}/bundle.json" "$1"
}

# set_config PYTHON: edits the config `c`.
set_config() {
    python3 -c 'import json, sys; c = json.load(open(sys.argv[1])); exec(sys.argv[2]); json.dump(c, open(sys.argv[1], "w"))' \
        "${WORK}/config.json" "$1"
}

report() {
    python3 "${SCRIPTS}/report.py" "${WORK}/bundle.json" "${WORK}/config.json" "${WORK}/summary.md" "${WORK}/requests.jsonl"
}

@test "collect: keeps only the Renovate PR from this repository and reads its gate as data" {
    run python3 "${SCRIPTS}/collect.py"
    assert_success
    printf '%s' "${output}" >"${WORK}/bundle.json"
    run bundle_field '[p["pr"] for p in b["prs"]], b["skipped"]'
    assert_output '[[1633], [{"pr": 8, "reason": "fork"}]]'
    run bundle_field 'b["prs"][0]["gate"]["state"], b["prs"][0]["gate"]["soak"], b["prs"][0]["age_days"]'
    assert_output '["failure", "soaking", 3]'
    # Only GET requests: collect never writes.
    run grep -vc '"method": "GET"' "${WORK}/requests.log"
    assert_output 0
}

@test "collect: reads every page of statuses, and fails rather than report a partial gate" {
    sha="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["pr"]["head"]["sha"])' "${FIXTURE}")"
    python3 - "${WORK}/state.json" "${sha}" <<'EOF'
import json, sys
s = json.load(open(sys.argv[1])); route = f"/repos/DevSecNinja/truenas-apps/commits/{sys.argv[2]}/status"
first = [{"context": f"ok-{n}", "state": "success"} for n in range(100)]
s["routes"][route] = {"_pages": [{"total_count": 101, "statuses": first},
                                 {"total_count": 101, "statuses": [{"context": "Renovate PR cooldown", "state": "pending"}]}]}
json.dump(s, open(sys.argv[1], "w"))
EOF
    run python3 "${SCRIPTS}/collect.py"
    assert_success
    printf '%s' "${output}" >"${WORK}/bundle.json"
    run bundle_field 'b["prs"][0]["gate"]["soak"], "Renovate PR cooldown" in b["prs"][0]["gate"]["pending"]'
    assert_output '["soaking", true]'
    python3 - "${WORK}/state.json" "${sha}" <<'EOF'
import json, sys
s = json.load(open(sys.argv[1])); route = f"/repos/DevSecNinja/truenas-apps/commits/{sys.argv[2]}/status"
s["routes"][route] = {"_pages": [{"total_count": 150, "statuses": [{"context": "a", "state": "success"}]}, {"total_count": 150, "statuses": []}]}
json.dump(s, open(sys.argv[1], "w"))
EOF
    run python3 "${SCRIPTS}/collect.py"
    assert_failure 1
    assert_output --partial 'returned 1 of 150 statuses; nothing was changed'
}
@test "report: the summary lists each PR with sanitized values and no comments by default" {
    python3 "${SCRIPTS}/collect.py" >"${WORK}/bundle.json"
    run report
    assert_success
    assert_output 'report: mode report'
    run cat "${WORK}/summary.md"
    assert_output --partial '| #1633 | minor | container | auto | 3 | soaking |'
    assert_output --partial 'PR comments: **off**'
    # A forged check name cannot mention or link anyone.
    refute_output --partial '@owner'
    refute_output --partial '](https://evil'
    run cat "${WORK}/requests.jsonl"
    assert_output ''
}

@test "report: comments are requested only when phases.pr_comments is on; the cap applies to writes later" {
    python3 "${SCRIPTS}/collect.py" >"${WORK}/bundle.json"
    set_config 'c["phases"]["pr_comments"] = True; c["caps"]["comments_per_day"] = 0'
    run report
    run python3 -c 'import json, sys; r = [json.loads(l) for l in open(sys.argv[1])]; print(len(r), r[0]["pr"], r[0]["author"], "| Decision | report only |" in r[0]["body"])' "${WORK}/requests.jsonl"
    assert_output '1 1633 github-actions[bot] True'
}

@test "report --flags: triage needs its switch and at least report mode; the judge also needs triage" {
    run python3 "${SCRIPTS}/report.py" --flags "${WORK}/config.json"
    assert_line 'triage=true'
    assert_line 'judge=false'
    set_config 'c["phases"]["judge"] = True'
    run python3 "${SCRIPTS}/report.py" --flags "${WORK}/config.json"
    assert_line 'judge=true'
    set_config 'c["phases"]["triage"] = False'
    run python3 "${SCRIPTS}/report.py" --flags "${WORK}/config.json"
    assert_line 'triage=false'
    assert_line 'judge=false'
    set_config 'c["phases"]["triage"] = True; c["mode"] = "off"'
    run python3 "${SCRIPTS}/report.py" --flags "${WORK}/config.json"
    assert_line 'triage=false'
    assert_line 'judge=false'
    set_config 'c["mode"] = "report"'
    RENOVATE_AGENT_MODE=bogus run python3 "${SCRIPTS}/report.py" --flags "${WORK}/config.json"
    assert_line 'triage=false'
    assert_line 'judge=false'
}

@test "report: RENOVATE_AGENT_MODE only lowers the mode; an unknown value means off" {
    python3 "${SCRIPTS}/collect.py" >"${WORK}/bundle.json"
    set_config 'c["phases"]["pr_comments"] = True'
    RENOVATE_AGENT_MODE=act run report
    assert_output 'report: mode report'
    RENOVATE_AGENT_MODE=off run report
    assert_output 'report: mode off'
    run cat "${WORK}/requests.jsonl"
    assert_output ''
    RENOVATE_AGENT_MODE=bogus run report
    assert_output 'report: mode off'
}
