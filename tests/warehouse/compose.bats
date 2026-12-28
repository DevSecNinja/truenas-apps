#!/usr/bin/env bats
# Offline checks of services/warehouse: hardening, network isolation, role
# bootstrap and backup invariants. Reads tracked files only; no daemon.

setup_file() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    COMPOSE="${REPO_ROOT}/services/warehouse/compose.yaml"
    ROLES_SQL="${REPO_ROOT}/services/warehouse/config/initdb/10-warehouse-roles.sql"
    export REPO_ROOT COMPOSE ROLES_SQL
    command -v yq >/dev/null
}

q() {
    yq -r "$1" "${COMPOSE}"
}

@test "every container is hardened" {
    local service
    for service in $(q '.services | keys | .[]'); do
        [ "$(q ".services.\"${service}\".security_opt[0]")" = "no-new-privileges=true" ]
        [ "$(q ".services.\"${service}\".cap_drop | join(\",\")")" = "ALL" ]
        [ "$(q ".services.\"${service}\".mem_limit")" != "null" ]
        [ "$(q ".services.\"${service}\".pids_limit")" != "null" ]
    done
}

@test "every container except the scratch-image exporter is health-checked" {
    local service
    for service in $(q '.services | keys | .[]'); do
        if [ "${service}" = "warehouse-db-exporter" ]; then
            [ "$(q ".services.\"${service}\".healthcheck.disable")" = "true" ]
            continue
        fi
        [ "$(q ".services.\"${service}\".healthcheck.test | length")" -gt 0 ]
    done
}

@test "only the s6 backup sidecar has a writable root filesystem" {
    [ "$(q '[.services[] | select(.read_only != true)] | length')" = "1" ]
    [ "$(q '.services."warehouse-db-backup".read_only')" = "false" ]
}

@test "every image has a registry prefix and a digest" {
    local image
    while IFS= read -r image; do
        [[ "${image}" =~ ^[a-z0-9.-]+\.[a-z]+/[^@]+:[^@]+@sha256:[0-9a-f]{64}$ ]] || {
            echo "unpinned image: ${image}"
            return 1
        }
    done < <(q '.services[].image')
}

@test "the database is reachable only on the internal backend network" {
    [ "$(q '.networks | keys | join(",")')" = "warehouse-backend" ]
    [ "$(q '.networks."warehouse-backend".external')" = "true" ]
    # _bootstrap owns the network so Alloy can deploy before the warehouse exists.
    [ "$(yq -r '.networks."warehouse-backend".internal' "${REPO_ROOT}/services/_bootstrap/compose.yaml")" = "true" ]
    [ "$(yq -r '.networks."warehouse-backend".enable_ipv6' "${REPO_ROOT}/services/_bootstrap/compose.yaml")" = "false" ]
    [ "$(q '[.services[] | select(.ports != null)] | length')" = "0" ]
    [ "$(q '[.services[].labels[]? | select(test("^traefik\\."))] | length')" = "0" ]
    [ "$(q '.services."warehouse-init".network_mode')" = "none" ]
}

@test "the database runs as the image identity with the role hook mounted read-only" {
    [ "$(q '.services."warehouse-db".user')" = "70:70" ]
    [ "$(q '.services."warehouse-db".environment.POSTGRES_USER')" = "postgres" ]
    [ "$(q '.services."warehouse-db".environment.POSTGRES_DB')" = "warehouse" ]
    grep -qx './config/initdb/10-warehouse-roles.sql:/docker-entrypoint-initdb.d/10-warehouse-roles.sql:ro' \
        <<<"$(q '.services."warehouse-db".volumes[]')"
    grep -q -- '-U warehouse -d warehouse' <<<"$(q '.services."warehouse-db".healthcheck.test[1]')"
}

@test "the superuser is local-only and every TCP login uses SCRAM" {
    local hba="${REPO_ROOT}/services/warehouse/config/postgres/pg_hba.conf"
    [ "$(q '.services."warehouse-db".command | join(" ")')" = "postgres -c hba_file=/etc/postgresql/pg_hba.conf" ]
    grep -qx './config/postgres/pg_hba.conf:/etc/postgresql/pg_hba.conf:ro' <<<"$(q '.services."warehouse-db".volumes[]')"
    # Only the rule lines, in order: the reject must precede the SCRAM allow.
    [ "$(grep -Ev '^\s*(#|$)' "${hba}" | tr -s ' ' | paste -sd '|')" = \
        "local all all trust|host all postgres all reject|host all all all scram-sha-256" ]
    # DCCD recreates the database when the HBA file changes.
    grep -qx 'config.watch=config/postgres' <<<"$(q '.services."warehouse-db".labels[]')"
    grep -qxF 'config.sha256=${CONFIG_HASH:-}' <<<"$(q '.services."warehouse-db".labels[]')"
}

@test "the role hook keeps the owner and exporter non-superuser and closes PUBLIC access" {
    grep -qxF '\set ON_ERROR_STOP on' "${ROLES_SQL}"
    grep -qx 'CREATE ROLE warehouse LOGIN NOSUPERUSER NOCREATEDB CREATEROLE NOREPLICATION NOBYPASSRLS' "${ROLES_SQL}"
    grep -qx 'CREATE ROLE dw_exporter LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS' "${ROLES_SQL}"
    grep -qx 'GRANT pg_monitor TO dw_exporter;' "${ROLES_SQL}"
    grep -qx 'ALTER ROLE dw_exporter SET default_transaction_read_only = on;' "${ROLES_SQL}"
    grep -qx 'ALTER DATABASE warehouse OWNER TO warehouse;' "${ROLES_SQL}"
    grep -qx 'REVOKE ALL ON DATABASE warehouse FROM PUBLIC;' "${ROLES_SQL}"
    # Passwords come only from the environment, never from the file.
    if grep -Eiq "PASSWORD +'" "${ROLES_SQL}"; then
        echo "literal password in role hook"
        return 1
    fi
}

@test "the exporter connects as the monitoring role, not the owner" {
    grep -q '^postgresql://dw_exporter:\${DW_EXPORTER_PASSWORD:-}@warehouse-db:5432/warehouse?' \
        <<<"$(q '.services."warehouse-db-exporter".environment.DATA_SOURCE_NAME')"
}

@test "the database backup sidecar matches the DCCD freshness contract" {
    local env='.services."warehouse-db-backup".environment'
    [ "$(q '.services."warehouse-db-backup".container_name')" = "warehouse-db-backup" ]
    [ "$(q '.services."warehouse-db-backup".labels | join(",")')" = "dccd.backup-jobs=01" ]
    [ "$(q "${env}.MODE")" = "MANUAL" ]
    [ "$(q "${env}.MANUAL_RUN_FOREVER")" = "FALSE" ]
    [ "$(q "${env}.DEFAULT_ENCRYPT")" = "TRUE" ]
    [ "$(q "${env}.DEFAULT_COMPRESSION")" = "ZSTD" ]
    [ "$(q "${env}.DEFAULT_CHECKSUM")" = "SHA1" ]
    [ "$(q "${env}.DEFAULT_CLEANUP_TIME")" = "2880" ]
    [ "$(q "${env}.DB01_TYPE")" = "pgsql" ]
    [ "$(q "${env}.DB01_NAME")" = "warehouse" ]
    [ "$(q '.services."warehouse-db-backup".volumes | join(",")')" = "./backups/db-backup:/backup" ]
    grep -q 'adduser -D -H -u 3139 -G warehousebackup warehousebackup' <<<"$(q "${env}.CONTAINER_INIT_PRE_COMMAND")"
}

@test "the backup identity matches the provisioning registry" {
    local registry="${REPO_ROOT}/truenas-apps.json"
    [ "$(yq -r '.apps.warehouse.account_id' "${registry}")" = "3139" ]
    [ "$(yq -r '.apps.warehouse.account_name' "${registry}")" = "svc-app-warehouse" ]
    [ "$(yq -r '[.apps[] | select(.account_id == 3139)] | length' "${registry}")" = "1" ]
}

@test "the init container validates every interpolated secret" {
    local init variable
    init="$(q '.services."warehouse-init".command[2]')"
    while IFS= read -r variable; do
        case "${variable}" in
            *_MEM_LIMIT | CONFIG_HASH) continue ;;
        esac
        grep -qw -- "${variable}" <<<"${init}" || {
            echo "not validated by warehouse-init: ${variable}"
            return 1
        }
    # $${...} is a literal for the container shell, not Compose interpolation.
    done < <(grep -oE '(^|[^$])\$\{[A-Z0-9_]+' "${COMPOSE}" | sed 's/.*\${//' | sort -u)
}

@test "init only takes ownership of the runtime data path" {
    local init
    init="$(q '.services."warehouse-init".command[2]')"
    if grep -q 'config' <<<"${init}"; then
        echo "warehouse-init must not touch git-tracked config"
        return 1
    fi
    [ "$(q '.services."warehouse-init".volumes | join(",")')" = "./data:/data" ]
}

@test "vmagent joins the network but scrapes nothing until the first deployment" {
    local vmagent="${REPO_ROOT}/services/vmagent"
    grep -qx 'warehouse-backend' < <(yq -r '.services.vmagent.networks | keys | .[]' "${vmagent}/compose.yaml")
    [ "$(yq -r '.networks."warehouse-backend".external' "${vmagent}/compose.yaml")" = "true" ]
    # Re-add postgres_warehouse (warehouse-db-exporter:9187) with the first
    # deployment and flip this check; see the README's rollout. A failed query
    # prints nothing, so require success and an explicit count of zero.
    run yq -r '[.scrape_configs[] | select(.job_name == "postgres_warehouse")] | length' "${vmagent}/config/scrape.yml"
    [ "${status}" -eq 0 ]
    [ "${output}" = "0" ]
    # Alloy no longer joins the warehouse network on any host.
    if grep -qx 'warehouse-backend' < <(yq -r '.services.alloy.networks[]' "${REPO_ROOT}/services/alloy/compose.yaml"); then
        echo "Alloy must not join warehouse-backend"
        return 1
    fi
}

@test "the loader is a hardened one-shot on the backend network" {
    local svc='.services."warehouse-load"'
    [ "$(q "${svc}.image")" = "$(q '.services."warehouse-db".image')" ]
    [ "$(q "${svc}.user")" = "3139:3139" ]
    [ "$(q "${svc}.read_only")" = "true" ]
    [ "$(q "${svc}.restart")" = "no" ]
    [ "$(q "${svc}.networks | join(\",\")")" = "warehouse-backend" ]
    [ "$(q "${svc}.depends_on.\"warehouse-db\".condition")" = "service_healthy" ]
    q "${svc}.labels[]" | grep -qx 'dccd.backup=oneshot'
    q "${svc}.labels[]" | grep -qxF "config.sha256=\${CONFIG_HASH:-}"
    # The owner and loader passwords only; never the superuser or backup key.
    [ "$(q "${svc}.environment | keys | map(select(test(\"PASSWORD|PASSPHRASE\"))) | sort | join(\",\")")" = \
        "DW_LOADER_PASSWORD,WAREHOUSE_DB_PASSWORD" ]
}

@test "the loader mounts its config and the SMB inbox read-only and never creates the inbox" {
    local svc='.services."warehouse-load"'
    q "${svc}.volumes[]" | grep -qx './config/loader:/loader:ro'
    [ "$(q "${svc}.volumes[] | select(type == \"!!map\") | .source")" = "/mnt/vm-pool/warehouse-inbox" ]
    [ "$(q "${svc}.volumes[] | select(type == \"!!map\") | .target")" = "/inbox" ]
    [ "$(q "${svc}.volumes[] | select(type == \"!!map\") | .read_only")" = "true" ]
    [ "$(q "${svc}.volumes[] | select(type == \"!!map\") | .bind.create_host_path")" = "false" ]
}

@test "migrations are numbered and leave transaction control to the loader" {
    local migration
    for migration in "${REPO_ROOT}"/services/warehouse/config/loader/sql/migrations/*.sql; do
        [[ "$(basename "${migration}")" =~ ^[0-9]{4}_[a-z0-9_]+\.sql$ ]]
        if grep -Eiq '^[[:space:]]*(BEGIN|COMMIT|ROLLBACK)[[:space:]]*;' "${migration}"; then
            echo "transaction control in ${migration}"
            return 1
        fi
    done
}

@test "load errors never echo record values" {
    local loader="${REPO_ROOT}/services/warehouse/config/loader"
    # File content and name reach the server only as \copy payloads, never as
    # SQL text, and the read stops one byte past the size limit.
    grep -qF "\\copy load_doc FROM PROGRAM 'head -c \"\$LOAD_READ_BYTES\" -- \"\$LOAD_FILE\" 2>/dev/null | base64 -w 0'" "${loader}/sql/load.sql"
    grep -qF "\\copy load_meta FROM PROGRAM 'printf %s \"\$LOAD_FILE_NAME\" | base64 -w 0'" "${loader}/sql/load.sql"
    if grep -q ":'file_name'" "${loader}/sql/load.sql"; then
        echo "load.sql must not interpolate the file name"
        return 1
    fi
    grep -qF '{ head -c "$((MAX_FILE_BYTES + 1))" | sha256sum; } 2>/dev/null <"${file}"' "${loader}/load.sh"
    # The loader password reaches the server as \copy data, never in SQL text.
    grep -qF "\\copy loader_secret FROM PROGRAM 'printenv DW_LOADER_PASSWORD'" "${loader}/sql/roles.sql"
    if grep -Eq "getenv|:'loader_password'" "${loader}/sql/roles.sql"; then
        echo "roles.sql must not interpolate the loader password"
        return 1
    fi
    if grep -v '^[[:space:]]*--' "${loader}/sql/meta.sql" | grep -q 'SQLERRM'; then
        echo "meta.sql must not re-raise SQLERRM"
        return 1
    fi
    grep -q "RAISE EXCEPTION 'failed while % (SQLSTATE %)', v_stage, SQLSTATE" "${loader}/sql/meta.sql"
    grep -q 'VERBOSITY=terse' "${loader}/load.sh"
    grep -q 'SHOW_CONTEXT=never' "${loader}/load.sh"
}

@test "private views stay with a role that no login inherits" {
    local roles="${REPO_ROOT}/services/warehouse/config/loader/sql/roles.sql"
    if grep -Eq 'GRANT dw_read_private TO' "${roles}"; then
        echo "dw_read_private must not be granted by default"
        return 1
    fi
    grep -qx 'GRANT dw_read_typed TO dw_mcp;' "${roles}"
    grep -qx 'GRANT dw_read_mart TO dw_bi;' "${roles}"
    # Other layers own the reader logins; the loader never alters or drops them.
    if grep -Eiq '(ALTER|DROP) ROLE[^;]*(dw_mcp|dw_bi)' "${roles}"; then
        echo "roles.sql must not alter or drop dw_mcp or dw_bi"
        return 1
    fi
    # Passwords come only from the environment.
    if grep -Eiq "PASSWORD +'" "${roles}"; then
        echo "literal password in roles.sql"
        return 1
    fi
}
@test "the TripIt account profile is dropped before landing" {
    local loader="${REPO_ROOT}/services/warehouse/config/loader"
    grep -qx 'DROP_KEYS=additionalData' "${loader}/sources/tripit/source.conf"
    grep -qF 'q.rec - $3 AS record' "${loader}/sql/meta.sql"
    grep -qF "encode(sha256(convert_to((q.rec - \$3)::text, 'UTF8')), 'hex')" "${loader}/sql/meta.sql"
    grep -qF 'WHERE r.record ?| s.drop_keys;' "${loader}/sql/assert.sql"
}
@test "the backup waits for the loader in Compose and when started on its own" {
    [ "$(q '.services."warehouse-db-backup".depends_on."warehouse-load".condition')" = "service_completed_successfully" ]
    # `up --wait` must see the one-shot healthy before it exits.
    [ "$(q '.services."warehouse-db-backup".healthcheck.start_interval')" = "1s" ]
    local key
    key="$(sed -n 's/^LOCK_KEY=//p' "${REPO_ROOT}/services/warehouse/config/loader/load.sh")"
    [[ "${key}" =~ ^[0-9]+$ ]]
    q '.services."warehouse-db-backup".environment.CONTAINER_INIT_PRE_COMMAND' |
        grep -qF "SELECT pg_try_advisory_lock(${key}) AND pg_advisory_unlock(${key})"
}
@test "the backup gate script keeps each command on one line after YAML folding" {
    # A folded scalar keeps the line break next to a more-indented line, so a
    # wrapped command would run its options or redirect as a separate command.
    local script
    script="$(q '.services."warehouse-db-backup".environment.CONTAINER_INIT_PRE_COMMAND')"
    if grep -nE '^[[:space:]]*(-|>|2>)' <<<"${script}"; then
        return 1
    fi
    grep -qE 'psql -X -h "\$\$\{DB01_HOST\}" -U "\$\$\{DB01_USER\}" -d "\$\$\{DB01_NAME\}" -tAc' <<<"${script}"
}
@test "source schema names are quoted in generated DDL" {
    local loader="${REPO_ROOT}/services/warehouse/config/loader/load.sh"
    grep -qF "printf 'DROP SCHEMA IF EXISTS \"%s\" CASCADE;\n'" "${loader}"
    grep -qF "printf 'CREATE SCHEMA \"%s\";\n'" "${loader}"
}
@test "the view rebuild applies its grants in the same transaction, after the roles" {
    local loader="${REPO_ROOT}/services/warehouse/config/loader/load.sh" roles_line rebuild_line
    grep -qF "printf '\\\\i %s\\nCOMMIT;\\n' \"\${LOADER_DIR}/sql/grants.sql\"" "${loader}"
    roles_line="$(sed -n '/^main()/,/^}/{/sql\/roles\.sql/=}' "${loader}")"
    rebuild_line="$(sed -n '/^main()/,/^}/{/^ *rebuild_views$/=}' "${loader}")"
    [ -n "${roles_line}" ] && [ -n "${rebuild_line}" ]
    [ "${roles_line}" -lt "${rebuild_line}" ]
    if grep -vE '^[[:space:]]*--' "${REPO_ROOT}/services/warehouse/config/loader/sql/roles.sql" |
        grep -E 'raw_current|SCHEMA mart|ON FUNCTION|ALL FUNCTIONS'; then
        return 1
    fi
}