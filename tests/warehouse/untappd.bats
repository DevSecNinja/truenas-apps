#!/usr/bin/env bats
# Offline checks of the Untappd loader source: its contract with the export
# and the privacy rules for comments, photos and tagged friends. Reads tracked
# files only; the e2e suite exercises the views against PostgreSQL.

setup_file() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    SOURCE="${REPO_ROOT}/services/warehouse/config/loader/sources/untappd"
    MART="${REPO_ROOT}/services/warehouse/config/loader/mart"
    FIXTURES="${REPO_ROOT}/tests/warehouse/fixtures"
    export REPO_ROOT SOURCE MART FIXTURES
    command -v jq >/dev/null
}

conf() {
    sed -n "s/^$1=//p" "${SOURCE}/source.conf"
}

# SQL without -- comments.
code() {
    sed 's/--.*$//' "$@"
}

@test "the source reads a full JSON array snapshot keyed by checkin_id" {
    [ "$(conf FORMAT)" = "json" ]
    [ "$(conf FILE_GLOB)" = "*.json" ]
    [ "$(conf SNAPSHOT)" = "full" ]
    [ "$(conf RECORDS_PATH)" = 'strict $[*]' ]
    [ "$(conf KEY_EXPR)" = "q.rec ->> 'checkin_id'" ]
}

@test "typed views expose tagged friends only as a count and no comment or photo URL" {
    local file
    for file in "${SOURCE}"/views/*.sql "${MART}"/*.sql; do
        [ "$(basename "${file}")" != "50_private.sql" ] || continue
        if code "${file}" | grep "'tagged_friends'" | grep -vq "cardinality(untappd.list(p.r -> 'tagged_friends')) AS tagged_friend_count"; then
            echo "tagged_friends used outside the count in ${file}"
            return 1
        fi
        if code "${file}" | grep "'comment'" | grep -vq "IS NOT NULL AS has_comment"; then
            echo "comment exposed in ${file}"
            return 1
        fi
        if code "${file}" | grep "'photo_url'" | grep -vq "IS NOT NULL AS has_photo"; then
            echo "photo_url exposed in ${file}"
            return 1
        fi
    done
    if code "${SOURCE}/views/50_private.sql" | grep -q 'tagged_friends'; then
        echo "tagged friends exposed in the private view"
        return 1
    fi
    grep -q '^CREATE VIEW untappd.checkin_private AS$' "${SOURCE}/views/50_private.sql"
}

@test "assertions avoid private views, which dw_loader cannot read" {
    if code "${SOURCE}/assert.sql" "${SOURCE}/summary.sql" | grep -q '_private'; then
        echo "assert.sql or summary.sql reads a private view"
        return 1
    fi
}

@test "the synthetic fixtures share one history in three shapes" {
    local fixture
    for fixture in legacy iso fallback; do
        [ "$(jq -r 'map(.checkin_id | tostring) | join(",")' "${FIXTURES}/untappd-${fixture}-export.json")" = \
            "1000001,1000002,1000003,1000004,1000005" ]
    done
    # Legacy: strings and comma lists. ISO era: numbers, arrays, offsets and
    # extra keys. Fallback: ISO UTC with nulls for what it cannot see.
    [ "$(jq -r '.[0].created_at' "${FIXTURES}/untappd-legacy-export.json")" = "2025-01-15 19:30:00" ]
    [ "$(jq -r '.[0].created_at' "${FIXTURES}/untappd-iso-export.json")" = "2025-01-15T20:30:00+01:00" ]
    [ "$(jq -r '.[0].tagged_friends | type' "${FIXTURES}/untappd-iso-export.json")" = "array" ]
    [ "$(jq -r '.[0] | has("venue_id") and has("timezone_offset")' "${FIXTURES}/untappd-iso-export.json")" = "true" ]
    [ "$(jq -r '.[0].created_at' "${FIXTURES}/untappd-fallback-export.json")" = "2025-01-15T19:30:00+00:00" ]
    [ "$(jq -r 'map(.beer_type, .venue_name, .global_weighted_rating_score) | unique | tostring' \
        "${FIXTURES}/untappd-fallback-export.json")" = "[null]" ]
    # Synthetic only: no real hosts.
    if cat "${FIXTURES}"/untappd-*-export.json | grep -Eo 'https://[^/"]+' | grep -vq '\.invalid$'; then
        echo "a fixture URL is not under .invalid"
        return 1
    fi
}
