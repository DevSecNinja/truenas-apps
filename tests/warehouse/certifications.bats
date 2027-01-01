#!/usr/bin/env bats
# Offline checks of the certifications loader source: its contract with the
# certification-records data.json, the evidence-path privacy rule and the
# synthetic fixture. Reads tracked files only; the e2e suite exercises the
# views against PostgreSQL.

setup_file() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    LOADER="${REPO_ROOT}/services/warehouse/config/loader"
    SOURCE="${LOADER}/sources/certifications"
    FIXTURE="${REPO_ROOT}/tests/warehouse/fixtures/certifications-synthetic-data.json"
    export REPO_ROOT LOADER SOURCE FIXTURE
    command -v jq >/dev/null
}

conf() {
    sed -n "s/^$1=//p" "${SOURCE}/source.conf"
}

# SQL without -- comments.
code() {
    sed 's/--.*$//' "$@"
}

@test "the source lands the whole data.json as one full snapshot and drops evidence paths at any depth" {
    [ "$(conf FORMAT)" = "json" ]
    [ "$(conf FILE_GLOB)" = "*.json" ]
    [ "$(conf SNAPSHOT)" = "full" ]
    [ "$(conf KEY_EXPR)" = "'data.json'" ]
    [ "$(conf DROP_KEYS_ANY_DEPTH)" = "evidenceFilePath" ]
    [ -z "$(conf DROP_KEYS)" ]
    local array
    for array in certifications exams trainings courses; do
        conf RECORDS_PATH | grep -qF "@.${array}.type() == \"array\""
    done
}

@test "no view, assertion or summary reads an evidence path" {
    local file
    for file in "${SOURCE}"/views/*.sql "${SOURCE}"/assert.sql "${SOURCE}"/summary.sql "${LOADER}"/mart/*.sql; do
        if code "${file}" | grep -qi 'evidence'; then
            echo "evidence referenced in ${file}"
            return 1
        fi
    done
}

@test "the loader strips keys at any depth before hashing and checks that none landed" {
    grep -qF 'SET record = meta.strip_keys(l.record, v_source.drop_keys_any_depth);' "${LOADER}/sql/meta.sql"
    grep -qF "SET record_sha256 = encode(sha256(convert_to(l.record::text, 'UTF8')), 'hex');" "${LOADER}/sql/meta.sql"
    grep -qF 'AND meta.strip_keys(r.record, s.drop_keys_any_depth) <> r.record;' "${LOADER}/sql/assert.sql"
    grep -qF 'meta.strip_keys(jsonb, text[])' "${LOADER}/sql/grants.sql"
    grep -q 'ADD COLUMN drop_keys_any_depth' "${LOADER}"/sql/migrations/0003_*.sql
}

@test "the synthetic fixture has every array, the upstream required keys and example hosts only" {
    jq -e '
        (.certifications | length > 0) and (.exams | length > 0)
        and (.trainings | length > 0) and (.courses | length > 0)
        and all(.certifications[]; has("name") and has("organization") and has("evidenceFilePath")
            and has("date") and has("expires"))
        and all(.exams[]; has("name") and has("organization") and has("date"))
        and all(.trainings[]; has("name") and has("organization") and has("startDate")
            and has("endDate") and has("expires"))
        and all(.courses[]; has("name") and has("description") and has("organization")
            and has("date") and has("expires"))
    ' "${FIXTURE}" >/dev/null
    # Evidence paths are present, so the e2e suite proves they never land.
    [ "$(jq '[.. | objects | .evidenceFilePath? // empty | select(test("EVIDENCE-MARKER"))] | length' "${FIXTURE}")" -ge 4 ]
    if jq -r '.. | strings | select(test("^https?://"))' "${FIXTURE}" |
        grep -Ev '^https://[a-z.]*example\.com/'; then
        echo "non-example URL in the fixture"
        return 1
    fi
}
