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

@test "the database is reachable only through the internal networks" {
    local bootstrap="${REPO_ROOT}/services/_bootstrap/compose.yaml"
    [ "$(q '.networks | keys | join(",")')" = "warehouse-backend,warehouse-frontend" ]
    [ "$(q '.networks."warehouse-backend".external')" = "true" ]
    [ "$(q '.networks."warehouse-frontend".external')" = "true" ]
    # _bootstrap owns both so Alloy and Traefik can deploy before the warehouse.
    [ "$(yq -r '.networks."warehouse-backend".internal' "${bootstrap}")" = "true" ]
    [ "$(yq -r '.networks."warehouse-frontend".internal' "${bootstrap}")" = "true" ]
    [ "$(yq -r '.networks."warehouse-frontend".ipam.config[0].subnet' "${bootstrap}")" = "172.30.100.64/29" ]
    [ "$(q '[.services[] | select(.ports != null)] | length')" = "0" ]
    # Only the database joins the frontend, and only it carries Traefik labels.
    [ "$(q '[.services | to_entries[] | select(.value.networks[]? == "warehouse-frontend") | .key] | join(",")')" = "warehouse-db" ]
    [ "$(q '[.services | to_entries[] | select(.value.labels[]? | test("^traefik\\.")) | .key] | unique | join(",")')" = "warehouse-db" ]
    [ "$(q '.services."warehouse-init".network_mode')" = "none" ]
}

@test "the workstation route is an mTLS TCP router on the postgres entrypoint" {
    local labels rules="${REPO_ROOT}/services/traefik/config/rules/warehouse.yml"
    local traefik="${REPO_ROOT}/services/traefik"
    labels="$(q '.services."warehouse-db".labels[]')"
    grep -qx 'traefik.tcp.routers.warehouse-pg-rtr.rule=HostSNI(`warehouse.${DOMAINNAME}`)' <<<"${labels}"
    grep -qx 'traefik.tcp.routers.warehouse-pg-rtr.entrypoints=postgres' <<<"${labels}"
    grep -qx 'traefik.tcp.routers.warehouse-pg-rtr.tls=true' <<<"${labels}"
    grep -qx 'traefik.tcp.routers.warehouse-pg-rtr.tls.options=mtls-warehouse@file' <<<"${labels}"
    grep -qx 'traefik.tcp.routers.warehouse-pg-rtr.middlewares=warehouse-pg-ipallowlist@file' <<<"${labels}"
    grep -qx 'traefik.docker.network=warehouse-frontend' <<<"${labels}"
    if grep -q 'passthrough' <<<"${labels}"; then
        echo "passthrough would bypass the client-certificate gate"
        return 1
    fi
    [ "$(yq -r '.tls.options."mtls-warehouse".clientAuth.clientAuthType' "${rules}")" = "RequireAndVerifyClientCert" ]
    [ "$(yq -r '.tls.options."mtls-warehouse".clientAuth.caFiles | join(",")' "${rules}")" = "/certs/warehouse-client-ca.crt" ]
    [ "$(yq -r '.tls.options."mtls-warehouse".alpnProtocols | join(",")' "${rules}")" = "postgresql" ]
    [ "$(yq -r '.tcp.middlewares."warehouse-pg-ipallowlist".ipAllowList.sourceRange | join(",")' "${rules}")" = "192.168.2.0/24" ]
    # HTTP routers without entrypoints also join :5432; the entrypoint denies them.
    [ "$(yq -r '.entryPoints.postgres.address' "${traefik}/config/traefik.yml")" = ":5432" ]
    [ "$(yq -r '.entryPoints.postgres.http.middlewares | join(",")' "${traefik}/config/traefik.yml")" = "postgres-entrypoint-deny-http@file" ]
    [ "$(yq -r '.http.middlewares."postgres-entrypoint-deny-http".ipAllowList.sourceRange | join(",")' "${rules}")" = "192.0.2.1/32" ]
    yq -r '.services.traefik.volumes[]' "${traefik}/compose.yaml" | grep -qx './config/certs:/certs:ro'
    [ "$(yq -r '.services.traefik.networks."warehouse-frontend".ipv4_address' "${traefik}/compose.yaml")" = "172.30.100.70" ]
    yq -r '.services.traefik.ports[]' "${traefik}/compose.yaml" | grep -qx '${HOST_POSTGRES_PORT:-5432}:5432'
    if yq -r '.services.traefik.ports[]' "${traefik}/compose.svlazext.yaml" | grep -q 5432; then
        echo "svlazext must not publish the warehouse route"
        return 1
    fi
}

@test "only public certificates are committed for Traefik mTLS" {
    local file
    for file in "${REPO_ROOT}"/services/traefik/config/certs/*; do
        [ -e "${file}" ] || continue
        if grep -q 'PRIVATE KEY' "${file}"; then
            echo "private key committed: ${file}"
            return 1
        fi
    done
}

@test "pg_hba admits dw_mcp only from Traefik and rejects the rest of the frontend" {
    local hba="${REPO_ROOT}/services/warehouse/config/pg_hba.conf" rules
    rules="$(grep -Ev '^[[:space:]]*(#|$)' "${hba}" | tr -s ' ')"
    q '.services."warehouse-db".volumes[]' | grep -qx './config/pg_hba.conf:/etc/postgresql/pg_hba.conf:ro'
    [ "$(q '.services."warehouse-db".command | join(" ")')" = "postgres -c hba_file=/etc/postgresql/pg_hba.conf" ]
    # A policy change must recreate the database (DCCD hashes the watched path).
    [ "$(grep -c 'config\.watch=' "${COMPOSE}")" = "1" ]
    q '.services."warehouse-db".labels[]' | grep -qx 'config.watch=config/pg_hba.conf'
    q '.services."warehouse-db".labels[]' | grep -qxF 'config.sha256=${CONFIG_HASH:-}'
    # First match wins: the order below is the policy.
    [ "$(grep -E 'dw_mcp|172\.30\.100\.' <<<"${rules}")" = "$(printf '%s\n' \
        'host warehouse dw_mcp 172.30.100.70/32 scram-sha-256' \
        'host all all 172.30.100.64/29 reject' \
        'host all dw_mcp all reject')" ]
    [ "$(tail -n 1 <<<"${rules}")" = "host all all all scram-sha-256" ]
    if grep -Eq '(^| )trust$' <<<"$(grep '^host' <<<"${rules}")"; then
        echo "no network rule may trust"
        return 1
    fi
}

@test "the role sync keeps dw_mcp read-only and runs before the deploy completes" {
    local sql="${REPO_ROOT}/services/warehouse/config/roles/20-dw-mcp.sql"
    grep -qxF '\set ON_ERROR_STOP on' "${sql}"
    grep -q "CREATE ROLE dw_mcp LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS" "${sql}"
    grep -qx 'ALTER ROLE dw_mcp SET default_transaction_read_only = on;' "${sql}"
    grep -qx "ALTER ROLE dw_mcp SET statement_timeout = '30s';" "${sql}"
    if grep -Eiq "PASSWORD +'|GRANT +(INSERT|UPDATE|DELETE|TRUNCATE|CREATE|ALL)" "${sql}"; then
        echo "literal password or write grant in role sync"
        return 1
    fi
    [ "$(q '.services."warehouse-db-roles".environment.PGUSER')" = "warehouse" ]
    [ "$(q '.services."warehouse-db-roles".volumes | join(",")')" = "./config/roles:/sql:ro" ]
    [ "$(q '.services."warehouse-db-roles".networks | join(",")')" = "warehouse-backend" ]
    [ "$(q '.services."warehouse-db-exporter".depends_on."warehouse-db-roles".condition')" = "service_completed_successfully" ]
}

@test "the database runs as the image identity with the role hook mounted read-only" {
    [ "$(q '.services."warehouse-db".user')" = "70:70" ]
    [ "$(q '.services."warehouse-db".environment.POSTGRES_USER')" = "postgres" ]
    [ "$(q '.services."warehouse-db".environment.POSTGRES_DB')" = "warehouse" ]
    q '.services."warehouse-db".volumes[]' |
        grep -qx './config/initdb/10-warehouse-roles.sql:/docker-entrypoint-initdb.d/10-warehouse-roles.sql:ro'
    q '.services."warehouse-db".healthcheck.test[1]' | grep -q -- '-U warehouse -d warehouse'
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
    q '.services."warehouse-db-exporter".environment.DATA_SOURCE_NAME' |
        grep -q '^postgresql://dw_exporter:\${DW_EXPORTER_PASSWORD:-}@warehouse-db:5432/warehouse?'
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
    q "${env}.CONTAINER_INIT_PRE_COMMAND" | grep -q 'adduser -D -H -u 3139 -G warehousebackup warehousebackup'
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

@test "Alloy scrapes the exporter on svlnas only" {
    local alloy="${REPO_ROOT}/services/alloy"
    yq -r '.services.alloy.networks[]' "${alloy}/compose.yaml" | grep -qx 'warehouse-backend'
    [ "$(yq -r '.networks."warehouse-backend".external' "${alloy}/compose.yaml")" = "true" ]
    if yq -r '.services.alloy.networks[]' "${alloy}/compose.svlazext.yaml" | grep -qx 'warehouse-backend'; then
        echo "svlazext has no warehouse-backend network"
        return 1
    fi
    grep -q '__address__ = "warehouse-db-exporter:9187"' "${alloy}/config/config.alloy"
    grep -q 'replacement  = "postgres_warehouse"' "${alloy}/config/config.alloy"
}
