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
    [ "$(q '.services."warehouse-db-backup".labels[]')" = "dccd.backup-jobs=01" ]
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
    done < <(grep -oE '\$\{[A-Z_]+' "${COMPOSE}" | cut -c3- | sort -u)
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

@test "vmagent scrapes the exporter on svlnas only" {
    local vmagent="${REPO_ROOT}/services/vmagent"
    grep -qx 'warehouse-backend' < <(yq -r '.services.vmagent.networks | keys | .[]' "${vmagent}/compose.yaml")
    [ "$(yq -r '.networks."warehouse-backend".external' "${vmagent}/compose.yaml")" = "true" ]
    [ "$(yq -r '.scrape_configs[] | select(.job_name == "postgres_warehouse") | .static_configs[0].targets[0]' "${vmagent}/config/scrape.yml")" = "warehouse-db-exporter:9187" ]
    # Alloy no longer joins the warehouse network on any host.
    if grep -qx 'warehouse-backend' < <(yq -r '.services.alloy.networks[]' "${REPO_ROOT}/services/alloy/compose.yaml"); then
        echo "Alloy must not join warehouse-backend"
        return 1
    fi
}
