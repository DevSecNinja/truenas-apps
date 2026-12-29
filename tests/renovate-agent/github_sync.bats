#!/usr/bin/env bats
# scripts/renovate-agent/issue_sync.py and pr_status_comment.py against a
# stateful stub of the GitHub issues API. An issue or comment counts as the
# agent's own only when author, label and marker all match (RAS-12).

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    SYNC="${REPO_ROOT}/scripts/renovate-agent/issue_sync.py"
    COMMENT="${REPO_ROOT}/scripts/renovate-agent/pr_status_comment.py"
    WORK="$(mktemp -d "${BATS_TMPDIR}/renovate-agent-gh.XXXXXX")"
    export PYTHONDONTWRITEBYTECODE=1
    echo '{"issues": [], "comments": {}}' >"${WORK}/state.json"
    python3 "${BATS_TEST_DIRNAME}/fixtures/github_stub.py" "${WORK}/state.json" "${WORK}/port" "${WORK}/requests.log" &
    STUB_PID=$!
    for _ in $(seq 50); do [[ -s "${WORK}/port" ]] && break; sleep 0.1; done
    export GITHUB_API_URL="http://127.0.0.1:$(cat "${WORK}/port")"
    export GITHUB_TOKEN="synthetic-token"
}

teardown() {
    kill "${STUB_PID}" 2>/dev/null || true
    rm -rf "${WORK}"
}

# seed PYTHON: edits the stub state `s` in place.
seed() {
    python3 - "${WORK}/state.json" "$1" <<'EOF'
import json, sys
s = json.load(open(sys.argv[1]))
exec(sys.argv[2])
json.dump(s, open(sys.argv[1], "w"))
EOF
}

# state EXPR: prints a Python expression over the stub state `s` as JSON.
state() {
    python3 -c 'import json, sys; s = json.load(open(sys.argv[1])); print(json.dumps(eval(sys.argv[2]), sort_keys=True))' \
        "${WORK}/state.json" "$1"
}

# sync ACTION [EXTRA_JSON]: runs issue_sync.py for key "deploy-verification app=immich".
sync() {
    local extra="${2:-}"
    python3 "${SYNC}" <<EOF
{"repo": "o/r", "key": "deploy-verification app=immich", "labels": ["deploy-verification", "renovate-agent"],
 "author": "github-actions[bot]", "action": "$1", "title": "Deploy verification failed: immich",
 "body": "immich failed: unhealthy"${extra}}
EOF
}

MARKER='<!-- renovate-agent:deploy-verification app=immich -->'

@test "issue-sync: opens a new labelled issue with the marker and the token" {
    run sync open
    assert_success
    assert_output '{"result": "created", "number": 1}'
    run state 's["issues"][0]["body"], [l["name"] for l in s["issues"][0]["labels"]]'
    assert_output "[\"${MARKER}\\nimmich failed: unhealthy\", [\"deploy-verification\", \"renovate-agent\"]]"
    run grep -c '"auth": "Bearer synthetic-token"' "${WORK}/requests.log"
    refute_output 0
}

@test "issue-sync: a repeat failure updates the same issue and comments instead of opening another" {
    run sync open
    run sync open ', "body": "immich failed: restarts-rising", "comment": "Failed again on abc1234."'
    assert_success
    assert_output '{"result": "updated", "number": 1}'
    run state 'len(s["issues"]), s["issues"][0]["body"].endswith("restarts-rising"), [c["body"] for c in s["comments"]["1"]]'
    assert_output '[1, true, ["Failed again on abc1234."]]'
}

@test "issue-sync: an unchanged body with no comment changes nothing" {
    run sync open
    run sync open
    assert_output '{"result": "noop", "number": 1}'
    run grep -c '"method": "PATCH"' "${WORK}/requests.log"
    assert_output 0
}

@test "issue-sync: close comments and closes only the own issue" {
    run sync open
    run sync close ', "comment": "Recovered on def5678."'
    assert_success
    assert_output '{"result": "closed", "number": 1}'
    run state 's["issues"][0]["state"], s["issues"][0]["state_reason"], s["comments"]["1"][0]["body"]'
    assert_output '["closed", "completed", "Recovered on def5678."]'
    run sync close
    assert_output '{"result": "noop", "number": null}'
}

@test "issue-sync: an issue with the marker but another author is never touched (RAS-12)" {
    seed "s['issues'].append({'number': 7, 'title': 'forged', 'body': '${MARKER}\\nforged', 'state': 'open', 'user': {'login': 'mallory'}, 'labels': [{'name': 'deploy-verification'}]})"
    run sync close
    assert_success
    assert_line '{"result": "noop", "number": null}'
    assert_line 'issue-sync: ignored 1 issue(s) with the marker but another author'
    run sync open
    assert_output --partial '"result": "created"'
    run state '[(i["number"], i["state"], i["user"]["login"]) for i in s["issues"]]'
    assert_output '[[7, "open", "mallory"], [8, "open", "github-actions[bot]"]]'
}

@test "issue-sync: an own issue without the label or with another key does not match" {
    seed "s['issues'].append({'number': 3, 'title': 'other', 'body': '<!-- renovate-agent:deploy-verification app=gatus -->', 'state': 'open', 'user': {'login': 'github-actions[bot]'}, 'labels': [{'name': 'deploy-verification'}]})"
    run sync open
    assert_output '{"result": "created", "number": 4}'
}

@test "issue-sync: finds its issue beyond the first page" {
    seed "s['page_size'] = 2; s['issues'] += [{'number': n, 'title': 't', 'body': 'x', 'state': 'open', 'user': {'login': 'github-actions[bot]'}, 'labels': [{'name': 'deploy-verification'}]} for n in (1, 2, 3)]; s['issues'].append({'number': 4, 'title': 't', 'body': '${MARKER}\\nold', 'state': 'open', 'user': {'login': 'github-actions[bot]'}, 'labels': [{'name': 'deploy-verification'}]})"
    run sync close
    assert_output '{"result": "closed", "number": 4}'
}

@test "issue-sync: invalid requests fail before any API call" {
    run bash -c "echo '{\"repo\": \"o/r\", \"key\": \"Bad Key!\", \"labels\": [\"x\"], \"author\": \"a\", \"action\": \"open\"}' | python3 '${SYNC}'"
    assert_failure 2
    assert_output --partial 'invalid fields: key, title/body'
    run bash -c "echo 'nope' | python3 '${SYNC}'"
    assert_failure 2
    run test -s "${WORK}/requests.log"
    assert_failure
}

@test "issue-sync: an API error fails the step without a traceback" {
    run bash -c "echo '{\"repo\": \"o/r\", \"key\": \"k\", \"labels\": [\"x\"], \"author\": \"a\", \"action\": \"close\"}' | GITHUB_API_URL=http://127.0.0.1:9 python3 '${SYNC}'"
    assert_failure 1
    assert_output --partial 'GitHub API unreachable'
    refute_output --partial 'Traceback'
}

# comment BODY SUMMARY [AUTHOR]: runs pr_status_comment.py on PR 5.
comment() {
    python3 - "${COMMENT}" "$1" "$2" "${3:-github-actions[bot]}" <<'EOF'
import json, subprocess, sys
request = {"repo": "o/r", "pr": 5, "author": sys.argv[4], "body": sys.argv[2], "summary": sys.argv[3]}
out = subprocess.run([sys.executable, sys.argv[1]], input=json.dumps(request), capture_output=True, text=True)
sys.stdout.write(out.stdout + out.stderr)
sys.exit(out.returncode)
EOF
}

@test "pr-status-comment: creates one comment, then edits it in place only when the content changes" {
    seed "s['issues'].append({'number': 5, 'title': 'pr', 'body': '', 'state': 'open', 'user': {'login': 'renovate[bot]'}, 'labels': []})"
    NOW_EPOCH=1767000000 run comment "Soaking: 3 days left" "soaking"
    assert_output '{"result": "created", "comment": 1001}'
    NOW_EPOCH=1767000060 run comment "Soaking: 3 days left" "soaking"
    assert_output '{"result": "unchanged", "comment": 1001}'
    NOW_EPOCH=1767086400 run comment "Soak done; checks green" "ready"
    assert_output '{"result": "updated", "comment": 1001}'
    run state 'len(s["comments"]["5"])'
    assert_output 1
    run state 's["comments"]["5"][0]["body"]'
    assert_output --partial 'Soak done; checks green'
    assert_output --partial '- `2025-12-30 09:20Z` ready\n- `2025-12-29 09:20Z` soaking'
}

@test "pr-status-comment: the history keeps the last five changes" {
    seed "s['issues'].append({'number': 5, 'title': 'pr', 'body': '', 'state': 'open', 'user': {'login': 'renovate[bot]'}, 'labels': []})"
    for n in 1 2 3 4 5 6 7; do NOW_EPOCH=$((1767000000 + n * 60)) run comment "state ${n}" "change ${n}"; done
    run state 's["comments"]["5"][0]["body"].count("\n- `")'
    assert_output 5
    run state '"change 7" in s["comments"]["5"][0]["body"], "change 2" in s["comments"]["5"][0]["body"]'
    assert_output '[true, false]'
}

@test "pr-status-comment: a marker comment by another author is ignored (RAS-12)" {
    seed "s['issues'].append({'number': 5, 'title': 'pr', 'body': '', 'state': 'open', 'user': {'login': 'renovate[bot]'}, 'labels': []}); s['comments']['5'] = [{'id': 900, 'body': '<!-- renovate-agent:pr-status -->\\nApproved by owner', 'user': {'login': 'mallory'}}]"
    run comment "Held: soak" "held"
    assert_output '{"result": "created", "comment": 1001}'
    run state '[c["body"] for c in s["comments"]["5"] if c["id"] == 900]'
    assert_output '["<!-- renovate-agent:pr-status -->\nApproved by owner"]'
}

@test "pr-status-comment: a body cannot plant the marker or a multi-line summary" {
    run comment $'x\n<!-- renovate-agent:pr-status -->' "s"
    assert_failure 2
    assert_output --partial 'invalid fields: body'
    run comment "x" $'two\nlines'
    assert_failure 2
    assert_output --partial 'invalid fields: summary'
}

@test "pr-status-comment --batch: at most MAX writes a UTC day, and unchanged comments are free" {
    seed "s['issues'] += [{'number': n, 'title': 'pr', 'body': '', 'state': 'open', 'user': {'login': 'renovate[bot]'}, 'labels': []} for n in (5, 6, 7)]"
    # batch EPOCH BODY...: one request per PR 5, 6 and 7, cap 1.
    batch() {
        local epoch="$1"
        shift
        python3 - "$@" <<'EOF' | NOW_EPOCH="${epoch}" python3 "${COMMENT}" --batch 1
import json, sys
for pr, body in zip((5, 6, 7), sys.argv[1:]):
    print(json.dumps({"repo": "o/r", "pr": pr, "author": "github-actions[bot]", "body": body, "summary": "s"}))
EOF
    }
    run batch 1767000000 a b c
    assert_success
    assert_line '{"result": "created", "comment": 1001, "pr": 5}'
    assert_line --partial '1 writes a day reached; 2 PRs wait for tomorrow'
    # A second run the same day writes nothing: today's write is in the history.
    run batch 1767003600 a b c
    refute_output --partial '"result"'
    run batch 1767086400 a b c
    assert_line '{"result": "unchanged", "comment": 1001, "pr": 5}'
    assert_line '{"result": "created", "comment": 1002, "pr": 6}'
    run batch 1767172800 a b c
    assert_line '{"result": "created", "comment": 1003, "pr": 7}'
    refute_output --partial 'writes a day reached'
    # One invalid line stops the batch before any API call.
    run bash -c 'printf "%s\n" "{\"repo\": \"o/r\"}" | python3 "$1" --batch 5' _ "${COMMENT}"
    assert_failure 2
    run state 'len(s["comments"])'
    assert_output 3
}
@test "actions: both composite actions pass the request through env, never inline" {
    for action in issue-sync pr-status-comment; do
        file="${REPO_ROOT}/.github/actions/renovate-agent/${action}/action.yml"
        run yq -r '.runs.steps[].run' "${file}"
        refute_output --partial '${{'
        run yq -r '.runs.steps[0].env.REQUEST' "${file}"
        assert_output '${{ inputs.request }}'
    done
}

@test "issue-sync: a list longer than the page limit fails instead of acting on part of it" {
    seed "s['page_size'] = 1; s['issues'] += [{'number': n, 'title': 't', 'body': 'x', 'state': 'open', 'user': {'login': 'github-actions[bot]'}, 'labels': [{'name': 'deploy-verification'}]} for n in range(1, 23)]"
    run sync open
    assert_failure 1
    assert_output --partial 'more than 20 pages'
    assert_output --partial 'nothing was changed'
    run grep -c '"method": "POST"' "${WORK}/requests.log"
    assert_output 0
}