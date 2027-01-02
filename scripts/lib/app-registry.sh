#!/bin/bash

# Reads the optional extra_accounts of one truenas-apps.json app entry into the
# parallel arrays EXTRA_ACCOUNT_NAMES and EXTRA_ACCOUNT_IDS. An extra account
# is a second service account inside an app stack, for a container that must
# not share the app's own UID (for example a collector next to a gateway).
# The caller defines fail(), which must exit.
#   load_extra_accounts <app> <app config JSON> <primary name> <primary ID>
load_extra_accounts() {
    local app="$1"
    local app_config="$2"
    local seen_names=" $3 "
    local seen_ids=" $4 "
    local rows
    local name
    local id

    EXTRA_ACCOUNT_NAMES=()
    EXTRA_ACCOUNT_IDS=()

    if ! rows="$(
        jq -r '
            (.extra_accounts // [])
            | if type == "array" then .[] else error("not an array") end
            | if type == "object"
                and (keys - ["account_id", "account_name"]) == []
                and (.account_name | type) == "string"
                and (.account_id | type) == "number"
                and (.account_id | floor) == .account_id
              then [.account_name, (.account_id | tostring)] | @tsv
              else error("invalid entry") end
        ' <<<"${app_config}" 2>/dev/null
    )"; then
        fail "Invalid extra_accounts for ${app}: expected a list of {account_name, account_id}"
    fi

    while IFS=$'\t' read -r name id; do
        [ -n "${name}" ] || continue
        [[ "${name}" =~ ^svc-app-[a-z][a-z0-9-]*$ ]] ||
            fail "Invalid extra account name for ${app}: ${name}"
        if [[ ! "${id}" =~ ^[0-9]+$ ]] || ((id < 3100 || id > 3199)); then
            fail "Invalid extra account ID for ${app}: expected a value from 3100 to 3199"
        fi
        [[ "${seen_names}" != *" ${name} "* ]] ||
            fail "Duplicate account name for ${app}: ${name}"
        [[ "${seen_ids}" != *" ${id} "* ]] ||
            fail "Duplicate account ID for ${app}: ${id}"
        seen_names+="${name} "
        seen_ids+="${id} "
        EXTRA_ACCOUNT_NAMES+=("${name}")
        EXTRA_ACCOUNT_IDS+=("${id}")
    done <<<"${rows}"
}
