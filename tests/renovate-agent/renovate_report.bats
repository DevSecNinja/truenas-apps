#!/usr/bin/env bats
# scripts/renovate-agent/renovate_report.py: the weekly report is computed
# from GitHub data only, lists owner waits first, and keeps one issue per ISO
# week (design section 7).

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    SCRIPTS="${REPO_ROOT}/scripts/renovate-agent"
    WORK="$(mktemp -d "${BATS_TMPDIR}/renovate-agent-report.XXXXXX")"
    export PYTHONDONTWRITEBYTECODE=1 PYTHONIOENCODING=utf-8
    export NOW_EPOCH=1798545600 # 2026-12-29T12:00:00Z, ISO week 2026-W53
    python3 - "${WORK}" <<'EOF'
import json, sys
work = sys.argv[1]
ok = {"state": "success", "soak": "done", "failing": []}
prs = [
    {"pr": 1, "head_sha": "a" * 40, "update_type": "major", "automerge": "manual", "age_days": 21, "draft": False, "gate": ok},
    {"pr": 2, "head_sha": "b" * 40, "update_type": "minor", "automerge": "auto", "age_days": 30, "draft": False, "gate": ok},
    {"pr": 3, "head_sha": "c" * 40, "update_type": "patch", "automerge": "auto", "age_days": 2, "draft": False,
     "gate": {"state": "failure", "soak": "soaking", "failing": ["Lint @owner"]}},
    {"pr": 4, "head_sha": "d" * 40, "update_type": "minor", "automerge": "auto", "age_days": 35, "draft": False,
     "gate": {"state": "pending", "soak": "soaking", "failing": [], "pending": ["pr-cooldown"]}},
]
json.dump({"repo": "DevSecNinja/truenas-apps", "prs": prs, "skipped": []}, open(f"{work}/bundle.json", "w"))
def closed(number, merged, auto, title="chore: update x"):
    labels = [{"name": "merge: auto" if auto else "merge: manual"}]
    return {"number": number, "title": title, "user": {"login": "renovate[bot]"}, "labels": labels,
            "created_at": "2026-12-20T12:00:00Z", "closed_at": "2026-12-26T12:00:00Z", "updated_at": "2026-12-26T12:00:00Z",
            "merged_at": "2026-12-26T12:00:00Z" if merged else None}
route = "/repos/DevSecNinja/truenas-apps/pulls"
routes = {
    route: [closed(10, True, True, "chore: update y [x](https://evil.example.test)"), closed(11, True, True), closed(12, False, True),
            closed(13, True, False), dict(closed(14, True, True), user={"login": "mallory"})],
    f"{route}/10": {"merged_by": {"login": "renovate[bot]"}},
    f"{route}/11": {"merged_by": {"login": "DevSecNinja"}},
}
issues = [
    {"number": 50, "title": "h", "body": "", "state": "open", "user": {"login": "github-actions[bot]"}, "created_at": "2026-12-19T12:00:00Z",
     "labels": [{"name": "renovate-health"}, {"name": "renovate-health:needs-log"}]},
    {"number": 51, "title": "s", "body": "", "state": "open", "user": {"login": "github-actions[bot]"}, "created_at": "2026-11-29T12:00:00Z",
     "labels": [{"name": "stale-dependency"}]},
]
json.dump({"issues": issues, "comments": {}, "routes": routes}, open(f"{work}/state.json", "w"))
json.dump({"mode": "report", "phases": {"effectiveness": True}, "thresholds": {"automerge_success_rate": 0.8}}, open(f"{work}/config.json", "w"))
EOF
    python3 "${BATS_TEST_DIRNAME}/fixtures/github_stub.py" "${WORK}/state.json" "${WORK}/port" "${WORK}/requests.log" &
    STUB_PID=$!
    for _ in $(seq 50); do [[ -s "${WORK}/port" ]] && break; sleep 0.1; done
    export GITHUB_API_URL="http://127.0.0.1:$(cat "${WORK}/port")" GITHUB_TOKEN=synthetic REPO=DevSecNinja/truenas-apps
}

teardown() {
    kill "${STUB_PID}" 2>/dev/null || true
    rm -rf "${WORK}"
}

compute() {
    python3 "${SCRIPTS}/renovate_report.py" "${WORK}/bundle.json" "${WORK}/config.json" "${WORK}/requests.jsonl" "${WORK}/summary.md"
}

apply() {
    while IFS= read -r request; do
        printf '%s' "${request}" | python3 "${SCRIPTS}/issue_sync.py"
        printf '\n'
    done <"${WORK}/requests.jsonl"
}

@test "renovate-report: findings put owner waits first, and the numbers come from GitHub only" {
    run compute
    assert_success
    assert_output 'renovate-report: 2026-W53, 5 findings'
    run grep -vc '"method": "GET"' "${WORK}/requests.log"
    assert_output 0
    run grep -m1 '^- ' "${WORK}/summary.md"
    assert_output '- #1 waits on the owner for 21 days (major)'
    run cat "${WORK}/summary.md"
    assert_line --partial '#2 automerge overdue: open 30 days with soak done and checks green'
    assert_line --partial '#3 has failing checks'
    assert_line '- #4 still soaking after 35 days: pr-cooldown pending'
    # Two of the four automerge PRs (10, 11, 12, open 2) merged by Renovate: only #10.
    assert_line '- Automerge success rate 25% is below the threshold 80% (30 days)'
    assert_line '- Automerge success rate: 25% (1 of 4).'
    assert_line '- Median open to merge: 6.0 days.'
    assert_line '| #1 | major | manual | 21 | done | success | yes |'
    assert_line '- Open renovate-health issues: 1 (needs-log 1; oldest 10 days).'
    assert_line '- Open stale-dependency issues: 1 (oldest 30 days).'
    refute_output --partial '@owner'
    refute_output --partial '](https://evil'
    refute_output --partial '#14'
}

@test "renovate-report: one issue per ISO week, updated in place, and last week's is closed" {
    compute && run apply
    assert_line '{"result": "created", "number": 52}'
    assert_line '{"result": "noop", "number": null}'
    compute && run apply
    assert_line --partial '"number": 52}'
    run python3 -c 'import json, sys; s = json.load(open(sys.argv[1])); print([(i["number"], i["title"], i["state"]) for i in s["issues"] if i["number"] >= 52])' "${WORK}/state.json"
    assert_output "[(52, 'Renovate report 2026-W53', 'open')]"
    export NOW_EPOCH=$((NOW_EPOCH + 7 * 86400))
    compute && run apply
    assert_line '{"result": "created", "number": 53}'
    assert_line '{"result": "closed", "number": 52}'
    run python3 -c 'import json, sys; s = json.load(open(sys.argv[1])); print([(i["title"], i["state"]) for i in s["issues"] if i["number"] >= 52])' "${WORK}/state.json"
    assert_output "[('Renovate report 2026-W53', 'closed'), ('Renovate report 2027-W01', 'open')]"
}

@test "renovate-report: without closed automerge PRs the rate is n/a and raises no finding" {
    python3 -c 'import json, sys; s = json.load(open(sys.argv[1])); s["routes"]["/repos/DevSecNinja/truenas-apps/pulls"] = []; json.dump(s, open(sys.argv[1], "w"))' "${WORK}/state.json"
    python3 -c 'import json, sys; b = json.load(open(sys.argv[1])); b["prs"] = [p for p in b["prs"] if p["pr"] != 2]; json.dump(b, open(sys.argv[1], "w"))' "${WORK}/bundle.json"
    run compute
    assert_success
    run cat "${WORK}/summary.md"
    assert_line '- Automerge success rate: n/a.'
    refute_output --partial 'below the threshold'
}
