#!/usr/bin/env bats
# scripts/renovate-agent/renovate_health.py with issue_sync.py: dashboard
# problems become own-labelled issues that are updated, reopened and closed
# by fingerprint, and only after Renovate itself edited the dashboard
# (design section 9.4, RAS-12).

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    SCRIPTS="${REPO_ROOT}/scripts/renovate-agent"
    WORK="$(mktemp -d "${BATS_TMPDIR}/renovate-agent-health.XXXXXX")"
    export PYTHONDONTWRITEBYTECODE=1 PYTHONIOENCODING=utf-8
    export NOW_EPOCH=1798545600 # 2026-12-29T12:00:00Z
    python3 - "${WORK}" <<'EOF'
import json, sys
work = sys.argv[1]
body = "\n".join([
    "This issue lists Renovate updates and detected dependencies. Read the docs.",
    "## Repository Problems",
    " - ⚠️ WARN: Some release(s) did not have a releaseTimestamp, but as we're running with minimumReleaseAgeBehaviour=timestamp-optional, proceeding.",
    " - ⚠️ WARN: Could not determine new digest for update @owner [x](https://evil.example.test).",
    "## Errored",
    " - [ ] <!-- retry-branch=renovate/foo-1.x -->chore(deps): update foo to v1.2.3",
    "```",
    "## Repository Problems",
    " - ⚠️ WARN: inside a fence, not a problem",
    "```",
])
dashboard = {"number": 115, "title": "Renovate Dashboard", "body": body, "state": "open",
             "user": {"login": "renovate[bot]"}, "labels": [], "updated_at": "2026-12-29T11:00:00Z"}
forged = dict(dashboard, number=116, user={"login": "mallory"}, body=body.replace("foo", "evil"))
json.dump({"issues": [dashboard, forged], "comments": {}}, open(f"{work}/state.json", "w"))
json.dump({"mode": "report", "phases": {"dashboard_health": True}, "caps": {"new_issues_per_day": 5}}, open(f"{work}/config.json", "w"))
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

# seed PYTHON and state EXPR see the stub state `s` and N, the number of the
# agent's issue for the Repository Problems warning (None before it exists).
seed() {
    python3 - "${WORK}/state.json" "$1" <<'EOF'
import json, sys
s = json.load(open(sys.argv[1]))
N = next((i["number"] for i in s["issues"] if "Repository Problems" in i.get("title", "")), None)
exec(sys.argv[2])
json.dump(s, open(sys.argv[1], "w"))
EOF
}

state() {
    python3 -c 'import json, sys; s = json.load(open(sys.argv[1])); N = next((i["number"] for i in s["issues"] if "Repository Problems" in i.get("title", "")), None); print(json.dumps(eval(sys.argv[2]), sort_keys=True))' \
        "${WORK}/state.json" "$1"
}

plan() {
    python3 "${SCRIPTS}/renovate_health.py" "${WORK}/config.json" "${WORK}/plan.jsonl" "${WORK}/summary.md"
}

apply() {
    while IFS= read -r request; do
        printf '%s' "${request}" | python3 "${SCRIPTS}/issue_sync.py"
        printf '\n'
    done <"${WORK}/plan.jsonl"
}


# own: the agent's renovate-health issues as [number, state, title].
own() {
    state '[[i["number"], i["state"], i["title"]] for i in s["issues"] if i["user"]["login"] == "github-actions[bot]"]'
}

@test "renovate-health: files one issue per needs-log problem; informational and fenced text never file" {
    run plan
    assert_success
    run grep -vc '"method": "GET"' "${WORK}/requests.log"
    assert_output 0
    run apply
    assert_success
    run own
    assert_output --partial '"open", "Renovate: needs-log: Errored ('
    assert_output --partial '"open", "Renovate: needs-log: Repository Problems ('
    run state 'len([i for i in s["issues"] if i["user"]["login"] == "github-actions[bot]"])'
    assert_output 2
    run state '[i for i in s["issues"] if i["number"] == N][0]["labels"]'
    assert_output '[{"name": "renovate-health"}, {"name": "renovate-health:needs-log"}]'
    run state '[i for i in s["issues"] if i["number"] == N][0]["body"]'
    assert_output --partial '<!-- renovate-agent:renovate-health fp='
    refute_output --partial '@owner'
    refute_output --partial '](https://evil'
    refute_output --partial 'inside a fence'
    run cat "${WORK}/summary.md"
    assert_output --partial 'informational: WARN: Some release'
}

@test "renovate-health: a rerun updates the same issues; a class change fixes title and class label and comments" {
    plan && apply >/dev/null
    seed 'i = [i for i in s["issues"] if i["number"] == N][0]; i["body"] = i["body"].replace("class=needs-log", "class=blocked-upstream"); i["title"] = i["title"].replace("needs-log", "blocked-upstream"); i["labels"] = [{"name": "renovate-health"}, {"name": "renovate-health:blocked-upstream"}, {"name": "owner-note"}]'
    plan && run apply
    assert_line --partial "\"number\": $(state N)}"
    run state 'len(s["issues"])'
    assert_output 4
    run state '[c["body"] for c in s["comments"][str(N)]]'
    assert_output '["The class changed from blocked-upstream to needs-log."]'
    run state '[[i["title"].split(" (")[0], sorted(x["name"] for x in i["labels"])] for i in s["issues"] if i["number"] == N][0]'
    assert_output '["Renovate: needs-log: Repository Problems", ["owner-note", "renovate-health", "renovate-health:needs-log"]]'
}

@test "renovate-health: a gone problem closes only after 6 absent runs and 3 dashboard edits by Renovate" {
    plan && apply >/dev/null
    seed 'd = s["issues"][0]; d["body"] = d["body"].replace("Could not determine", "Fixed:").replace("WARN: Fixed:", "INFO: Fixed:")'
    seed 'i = [i for i in s["issues"] if i["number"] == N][0]; i["body"] = i["body"].replace(" absent=0 ", " absent=4 ")'
    edits='{"editedAt": "2026-12-29T12:30:00Z", "editor": {"login": "renovate"}}'
    owner='{"editedAt": "2026-12-29T12:30:00Z", "editor": {"login": "DevSecNinja"}}'
    seed "s['graphql'] = {'data': {'repository': {'issue': {'userContentEdits': {'nodes': [${edits}, ${edits}, ${owner}, ${owner}, ${owner}]}}}}}"
    plan && apply >/dev/null
    run state '[[i["state"], "absent=5" in i["body"], "| Runs without it | 5 |" in i["body"]] for i in s["issues"] if i["number"] == N][0]'
    assert_output '["open", true, true]'
    plan && apply >/dev/null
    run state '[i["state"] for i in s["issues"] if i["number"] == N][0]'
    assert_output '"open"'
    seed "s['graphql']['data']['repository']['issue']['userContentEdits']['nodes'].append(${edits})"
    plan && apply >/dev/null
    run state '[i["state"] for i in s["issues"] if i["number"] == N][0]'
    assert_output '"closed"'
    run state 's["comments"][str(N)][-1]["body"]'
    assert_output --partial 'Renovate edited the dashboard 3 times'
}

@test "renovate-health: a problem that returns within 30 days reopens its issue, after that it files anew" {
    plan && apply >/dev/null
    seed 'i = [i for i in s["issues"] if i["number"] == N][0]; i["state"] = "closed"; i["closed_at"] = "2026-12-19T12:00:00Z"'
    plan && run apply
    assert_line "{\"result\": \"reopened\", \"number\": $(state N)}"
    seed 'i = [i for i in s["issues"] if i["number"] == N][0]; i["state"] = "closed"; i["closed_at"] = "2026-11-19T12:00:00Z"'
    plan && run apply
    assert_line '{"result": "created", "number": 119}'
}

@test "renovate-health: a stale or missing dashboard and an Action Required issue are outages" {
    seed 's["issues"][0]["updated_at"] = "2026-12-27T12:00:00Z"; s["issues"].append({"number": 120, "title": "Action Required: Fix Renovate Configuration", "body": "x", "state": "open", "user": {"login": "renovate[bot]"}, "labels": []})'
    plan
    run python3 -c 'import json, sys; print(sorted(json.loads(l)["title"].split(" (")[0] for l in open(sys.argv[1])))' "${WORK}/plan.jsonl"
    assert_output --partial "'Renovate: renovate-outage: Action Required'"
    assert_output --partial "'Renovate: renovate-outage: Dashboard'"
    seed 's["issues"] = [i for i in s["issues"] if i["number"] != 115]'
    plan
    run grep -c 'No Dependency Dashboard by renovate' "${WORK}/plan.jsonl"
    assert_output 1
}

@test "renovate-health: a returning problem reopens its issue even when the daily budget is spent" {
    plan && apply >/dev/null
    seed 'i = [i for i in s["issues"] if i["number"] == N][0]; i["state"] = "closed"; i["closed_at"] = "2026-12-19T12:00:00Z"'
    python3 -c 'import json, sys; c = json.load(open(sys.argv[1])); c["caps"]["new_issues_per_day"] = 0; json.dump(c, open(sys.argv[1], "w"))' "${WORK}/config.json"
    plan && run apply
    assert_line "{\"result\": \"reopened\", \"number\": $(state N)}"
}

@test "renovate-health: new issues stay within caps.new_issues_per_day, counting today's own issues" {
    seed 's["issues"].append({"number": 130, "title": "t", "body": "<!-- renovate-agent:renovate-health fp=0000000000000000 -->", "state": "closed", "created_at": "2026-12-29T08:00:00Z", "user": {"login": "github-actions[bot]"}, "labels": [{"name": "renovate-health"}]})'
    python3 -c 'import json, sys; c = json.load(open(sys.argv[1])); c["caps"]["new_issues_per_day"] = 2; json.dump(c, open(sys.argv[1], "w"))' "${WORK}/config.json"
    run plan
    run grep -c . "${WORK}/plan.jsonl"
    assert_output 1
    run cat "${WORK}/summary.md"
    assert_output --partial 'deferred by caps.new_issues_per_day'
}

@test "renovate-health: an issue with the marker by someone else is never the agent's own" {
    plan && apply >/dev/null
    seed 'i = [i for i in s["issues"] if i["number"] == N][0]; i["user"] = {"login": "mallory"}'
    plan && run apply
    assert_line '{"result": "created", "number": 119}'
    run state '[i["state"] for i in s["issues"] if i["number"] == N][0]'
    assert_output '"open"'
}
