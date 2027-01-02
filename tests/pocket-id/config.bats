#!/usr/bin/env bats
# Offline source/model checks only: no daemon, pulls, secret files or lifecycle claims.

bats_require_minimum_version 1.5.0

load 'helpers/common'

setup_file() {
  pocket_require_helpers || return
  local tool
  for tool in yq jq; do
    command -v "${tool}" || return 1
  done
  if docker-cli-plugin-docker-compose version >/dev/null 2>&1; then
    export POCKET_COMPOSE_PROVIDER=docker-cli-plugin-docker-compose
  elif docker-compose version >/dev/null 2>&1; then
    export POCKET_COMPOSE_PROVIDER=docker-compose
  elif docker compose version >/dev/null 2>&1; then
    export POCKET_COMPOSE_PROVIDER=docker
  else
    printf 'Required working Compose provider missing: docker-cli-plugin-docker-compose, docker-compose or docker compose\n' >&2
    return 1
  fi
}

setup() {
  pocket_load_helpers
  # Keep real yq/jq/Compose; do not install the backup guard's PATH mocks.
  POCKET_CONFIG_TMPDIR="$(mktemp -d "${BATS_TMPDIR}/dccd-test.XXXXXX")"
  POCKET_COMPOSE_FILE="${POCKET_REPO_ROOT}/services/pocket-id/compose.yaml"
  TRAEFIK_COMPOSE_FILE="${POCKET_REPO_ROOT}/services/traefik/compose.yaml"
  cd "${POCKET_CONFIG_TMPDIR}" || return
}

teardown() {
  if [[ -n "${POCKET_CONFIG_TMPDIR:-}" ]]; then
    local result=0
    assert_dir_not_exists "${POCKET_CONFIG_TMPDIR}/data" || result=1
    assert_dir_not_exists "${POCKET_CONFIG_TMPDIR}/backups" || result=1
    assert_dir_not_exists "${POCKET_CONFIG_TMPDIR}/services/pocket-id/data" || result=1
    assert_dir_not_exists "${POCKET_CONFIG_TMPDIR}/services/pocket-id/backups" || result=1
    assert_file_not_exists "${POCKET_CONFIG_TMPDIR}/.env" || result=1
    rm -rf -- "${POCKET_CONFIG_TMPDIR}"
    return "${result}"
  fi
}

pocket_compose_config() {
  local format="$1"
  shift
  local -a compose_command=("${POCKET_COMPOSE_PROVIDER}") config_args=()
  local project_directory="${POCKET_CONFIG_TMPDIR}" env_file=/dev/null
  local -a env_resolution_args=(--no-env-resolution)
  local -a interpolation_env=(
    DOMAINNAME=example.invalid
    ENCRYPTION_KEY=testtesttesttest
    DB_ENC_PASSPHRASE=synthetic-test-passphrase
  )
  if [[ "${POCKET_COMPOSE_PROVIDER}" == docker ]]; then
    compose_command+=(compose)
  fi
  case "${format}" in
  services) config_args=(--services) ;;
  json) config_args=(--format json) ;;
  json-with-env)
    config_args=(--format json)
    project_directory="${POCKET_CONFIG_TMPDIR}/services/pocket-id"
    env_file="${project_directory}/.env"
    env_resolution_args=()
    interpolation_env=()
    ;;
  *) return 1 ;;
  esac
  # Render the actual files, including native !override semantics. No model
  # rewriting: by default, --no-env-resolution leaves env_file entries unread.
  # json-with-env instead resolves only the isolated synthetic fixture files.
  # env -i also removes inherited COMPOSE_PROFILES and production credentials.
  env -i PATH="${PATH}" HOME="${POCKET_CONFIG_TMPDIR}" TMPDIR="${POCKET_CONFIG_TMPDIR}" \
    LC_ALL=C COMPOSE_DISABLE_ENV_FILE=true \
    "${interpolation_env[@]}" "${compose_command[@]}" \
    --project-directory "${project_directory}" \
    --project-name "pocket-id-config-${BATS_TEST_NUMBER}-$$" \
    --env-file "${env_file}" "$@" config "${env_resolution_args[@]}" "${config_args[@]}"
}

@test "config: default selection includes exactly three services with init and healthy backup ordering" {
  run --separate-stderr pocket_compose_config services -f "${POCKET_COMPOSE_FILE}"
  assert_success
  local selected="${output}"

  run --separate-stderr pocket_compose_config json -f "${POCKET_COMPOSE_FILE}"
  assert_success
  local document="${output}"

  run jq -c '.services | keys' <<<"${document}"
  assert_success
  assert_output '["pocket-id","pocket-id-db-backup","pocket-id-init"]'

  run jq -e --arg selected "${selected}" '
    ((.services | keys) == ($selected | split("\n") | sort)) and
    (.services | all(.[]; (.profiles // []) == [])) and
    ((.services | with_entries(
      .value = ((.value.depends_on // {}) | with_entries(.value = .value.condition))
    )) == {
      "pocket-id-init": {},
      "pocket-id": {"pocket-id-init": "service_completed_successfully"},
      "pocket-id-db-backup": {"pocket-id": "service_healthy"}
    }) and
    (.services["pocket-id"].healthcheck.test == ["CMD", "/app/pocket-id", "healthcheck"]) and
    (.services["pocket-id"].healthcheck.disable != true) and
    (.services["pocket-id-init"].restart == "no")
  ' <<<"${document}"
  assert_success
  assert_output "true"
}

@test "config: source has no profile gates and an unrelated profile still selects the whole stack" {
  run yq -o=json '.services' "${POCKET_COMPOSE_FILE}"
  assert_success
  local source="${output}"
  run jq -e 'all(.[]; has("profiles") | not)' <<<"${source}"
  assert_success
  assert_output "true"

  run --separate-stderr pocket_compose_config services --profile surveillance -f "${POCKET_COMPOSE_FILE}"
  assert_success
  local selected="${output}"
  run jq -Rsc 'split("\n") | map(select(length > 0)) | sort' <<<"${selected}"
  assert_success
  assert_output '["pocket-id","pocket-id-db-backup","pocket-id-init"]'
}

@test "config: app uses registry UID 3133 with private persistence and no published ports" {
  assert_dir_exists "${POCKET_REPO_ROOT}/services/pocket-id"
  assert_file_exists "${POCKET_COMPOSE_FILE}"
  run --separate-stderr pocket_compose_config json -f "${POCKET_COMPOSE_FILE}"
  assert_success
  local document="${output}"
  run jq -e --arg root "${POCKET_CONFIG_TMPDIR}" \
    --slurpfile registry "${POCKET_REPO_ROOT}/truenas-apps.json" '
    $registry[0].apps["pocket-id"] as $account |
    ($account == {
      "account_name": "svc-app-pocket-id", "account_id": 3133, "admin_group_member": false
    }) and
    (.services["pocket-id"].user == "\($account.account_id):\($account.account_id)") and
    (.services | all(.[]; ((.ports // []) | length) == 0)) and
    (.services["pocket-id"].read_only == true) and
    ((.services["pocket-id"].networks | keys) == ["pocket-id-frontend"]) and
    (.services["pocket-id-init"].network_mode == "none") and
    (.services["pocket-id-init"].read_only == true) and
    ((.services["pocket-id"].volumes | map({
      type, source, target, read_only: (.read_only // false)
    })) == [{
      "type": "bind", "source": ($root + "/data"), "target": "/app/data", "read_only": false
    }]) and
    ((.services["pocket-id-init"].volumes | map({type, source, target})) == [{
      "type": "bind", "source": ($root + "/data"), "target": "/data"
    }]) and
    (.services["pocket-id"].environment.DB_CONNECTION_STRING == "/app/data/pocket-id.db") and
    (.services["pocket-id"].environment.FILE_BACKEND == "database")
  ' <<<"${document}"
  assert_success
  assert_output "true"
}

@test "config: backup retains the bounded guard, dccd job label and read-only source and config" {
  run --separate-stderr pocket_compose_config json -f "${POCKET_COMPOSE_FILE}"
  assert_success
  local document="${output}"
  run jq -e --arg root "${POCKET_CONFIG_TMPDIR}" '
    .services["pocket-id-db-backup"] |
    (.command == [
      "timeout", "--signal=TERM", "--kill-after=10s", "180s", "bash", "/config/verify-backup.sh"
    ]) and
    (.labels["dccd.backup-jobs"] == "01") and
    (.network_mode == "none") and (.restart == "no") and
    (.environment.MODE == "MANUAL") and
    (.environment.MANUAL_RUN_FOREVER == "FALSE") and
    (.environment.CONTAINER_ENABLE_SCHEDULING == "FALSE") and
    (.environment.DBBACKUP_USER == "pocketbackup") and
    (.environment.DBBACKUP_GROUP == "pocketbackup") and
    (.environment.DB01_HOST == "/pocket-id-data/pocket-id.db") and
    (.environment.DEFAULT_ENCRYPT == "TRUE") and
    (.environment.DEFAULT_ENCRYPT_PASSPHRASE == "synthetic-test-passphrase") and
    ((.volumes | map({
      type, source, target, read_only: (.read_only // false)
    }) | sort_by(.target)) == [
      {"type": "bind", "source": ($root + "/backups/db-backup"), "target": "/backup", "read_only": false},
      {"type": "bind", "source": ($root + "/config/verify-backup.sh"), "target": "/config/verify-backup.sh", "read_only": true},
      {"type": "bind", "source": ($root + "/data"), "target": "/pocket-id-data", "read_only": true}
    ])
  ' <<<"${document}"
  assert_success
  assert_output "true"
}

@test "config: app Docker and OTEL logging are disabled without disabling backup receipt logging" {
  run --separate-stderr pocket_compose_config json -f "${POCKET_COMPOSE_FILE}"
  assert_success
  local document="${output}"
  run jq -e '
    (.services["pocket-id"].logging.driver == "none") and
    (.services["pocket-id"].environment.OTEL_LOGS_EXPORTER == "none") and
    (.services["pocket-id"].environment.OTEL_TRACES_EXPORTER == "none") and
    (.services["pocket-id-db-backup"].logging.driver != "none")
  ' <<<"${document}"
  assert_success
  assert_output "true"
}

@test "config: every router matching the Pocket ID hostname disables access logs" {
  run --separate-stderr pocket_compose_config json -f "${POCKET_COMPOSE_FILE}"
  assert_success
  local document="${output}"
  run jq -e '
    .services["pocket-id"].labels as $labels |
    [
      $labels | to_entries[] |
      select(.key | test("^traefik\\.http\\.routers\\.[^.]+\\.rule$")) |
      select(.value | contains("Host(`id.example.invalid`)")) |
      .key | capture("^traefik\\.http\\.routers\\.(?<name>[^.]+)\\.rule$").name
    ] as $routers |
    (($routers | sort) == ["pocket-id-monitor", "pocket-id-rtr"]) and
    all($routers[];
      ($labels["traefik.http.routers.\(.).service"] == "pocket-id") and
      ($labels["traefik.http.routers.\(.).observability.accesslogs"] == "false")) and
    ($labels["traefik.http.routers.pocket-id-rtr.rule"] == "Host(`id.example.invalid`)") and
    ($labels["traefik.http.routers.pocket-id-monitor.rule"] == "Host(`id.example.invalid`) && Path(`/healthz`) && Method(`GET`)") and
    ($labels["traefik.http.routers.pocket-id-monitor.entrypoints"] == "monitoring") and
    ($labels["traefik.http.routers.pocket-id-monitor.middlewares"] == "chain-no-auth@file")
  ' <<<"${document}"
  assert_success
  assert_output "true"
}

@test "config: the Pocket ID chain uses the loose rate limit without Forward Auth" {
  # A cold /login load preloads 62 chunks; the default burst of 50 returned 429
  # on /api/application-configuration ("A critical error occurred"). No Forward
  # Auth: Pocket ID login and recovery must not depend on another provider.
  run yq -r '.http.middlewares["chain-no-auth-pocket-id"].chain.middlewares | join(",")' \
    "${POCKET_REPO_ROOT}/services/traefik/config/rules/middlewares-chains.yml"
  assert_success
  assert_output "middlewares-encoded-characters,middlewares-strip-identity-headers,middlewares-rate-limit-loose,middlewares-secure-headers"
}

@test "config: full env resolution keeps app secrets out of backup while retaining explicit backup settings" {
  local app_directory="${POCKET_CONFIG_TMPDIR}/services/pocket-id"
  local shared_directory="${POCKET_CONFIG_TMPDIR}/services/shared/env"
  mkdir -p "${app_directory}" "${shared_directory}"
  # Copy only Compose, never a checkout .env or shared env file. Config rendering
  # needs no database, backup directory, mounted script, daemon or image.
  cp -- "${POCKET_COMPOSE_FILE}" "${app_directory}/compose.yaml"
  assert_file_exists "${app_directory}/compose.yaml"
  touch "${app_directory}/.env" "${shared_directory}/tz.env"
  # Use the existing yq writer to create dotenv-compatible properties in place.
  run yq -i -p=yaml -o=props '{
    "DOMAINNAME": "example.invalid",
    "ENCRYPTION_KEY": "testtesttesttest",
    "DB_ENC_PASSPHRASE": "synthetic-test-passphrase"
  }' "${app_directory}/.env"
  assert_success
  run yq -i -p=yaml -o=props '{"TZ": "Etc/UTC"}' "${shared_directory}/tz.env"
  assert_success
  assert_file_exists "${app_directory}/.env"
  assert_file_exists "${shared_directory}/tz.env"

  run yq -p=props -o=json '.' "${app_directory}/.env"
  assert_success
  local fixture="${output}"
  run jq -e '. == {
    "DOMAINNAME": "example.invalid",
    "ENCRYPTION_KEY": "testtesttesttest",
    "DB_ENC_PASSPHRASE": "synthetic-test-passphrase"
  }' <<<"${fixture}"
  assert_success
  assert_output "true"

  # Unlike the source-only helper mode, this loads service env_file entries and
  # supplies interpolation solely from the synthetic .env, not shell variables.
  run --separate-stderr pocket_compose_config json-with-env -f "${app_directory}/compose.yaml"
  assert_success
  local document="${output}"
  run jq -e --argjson fixture "${fixture}" '
    (.services["pocket-id"].environment.ENCRYPTION_KEY == $fixture.ENCRYPTION_KEY) and
    (.services["pocket-id"].environment.APP_URL == ("https://id." + $fixture.DOMAINNAME))
  ' <<<"${document}"
  assert_success
  assert_output "true"

  run jq -e '
    .services["pocket-id-db-backup"].environment |
    (has("ENCRYPTION_KEY") | not) and
    (has("DOMAINNAME") | not) and
    (has("DB_ENC_PASSPHRASE") | not)
  ' <<<"${document}"
  assert_success
  assert_output "true"

  run jq -e --argjson fixture "${fixture}" '
    .services["pocket-id-db-backup"].environment | {
      TZ, MODE, MANUAL_RUN_FOREVER, CONTAINER_ENABLE_SCHEDULING,
      DBBACKUP_USER, DBBACKUP_GROUP, DB01_TYPE, DB01_HOST,
      DEFAULT_ENCRYPT, DEFAULT_ENCRYPT_PASSPHRASE,
      DEFAULT_COMPRESSION, DEFAULT_CHECKSUM, DEFAULT_CLEANUP_TIME
    } == {
      "TZ": "Etc/UTC",
      "MODE": "MANUAL",
      "MANUAL_RUN_FOREVER": "FALSE",
      "CONTAINER_ENABLE_SCHEDULING": "FALSE",
      "DBBACKUP_USER": "pocketbackup",
      "DBBACKUP_GROUP": "pocketbackup",
      "DB01_TYPE": "sqlite3",
      "DB01_HOST": "/pocket-id-data/pocket-id.db",
      "DEFAULT_ENCRYPT": "TRUE",
      "DEFAULT_ENCRYPT_PASSPHRASE": $fixture.DB_ENC_PASSPHRASE,
      "DEFAULT_COMPRESSION": "ZSTD",
      "DEFAULT_CHECKSUM": "SHA1",
      "DEFAULT_CLEANUP_TIME": "2880"
    }
  ' <<<"${document}"
  assert_success
  assert_output "true"
}

@test "config: DNS has exactly one id domain record pointing at the NAS variable" {
  # Unbound repeats local-data keys, so parse records rather than treating this
  # configuration as YAML (which would discard duplicate keys).
  run awk -F '"' '
    /^[[:space:]]*local-data:[[:space:]]*"/ {
      split($2, record, /[[:space:]]+/)
      if (record[1] == "id.${DOMAINNAME}") print $2
    }
  ' "${POCKET_REPO_ROOT}/services/adguard/config/unbound/conf.d/a-records.conf"
  assert_success
  assert_output 'id.${DOMAINNAME} A ${IP_SVLNAS}'
}

@test "config: active Traefik joins the app bridge and the ID router avoids an authentication loop" {
  run --separate-stderr pocket_compose_config json -f "${TRAEFIK_COMPOSE_FILE}"
  assert_success
  local traefik="${output}"
  run jq -e '
    (.services.traefik.networks | has("pocket-id-frontend")) and
    (.networks["pocket-id-frontend"].name == "pocket-id-frontend") and
    (.networks["pocket-id-frontend"].external == true)
  ' <<<"${traefik}"
  assert_success
  assert_output "true"

  run --separate-stderr pocket_compose_config json -f "${POCKET_COMPOSE_FILE}"
  assert_success
  local document="${output}"
  run jq -e '
    (.networks["pocket-id-frontend"].name == "pocket-id-frontend") and
    (.networks["pocket-id-frontend"].driver == "bridge") and
    (.networks["pocket-id-frontend"].external != true) and
    (.services["pocket-id"].environment.APP_URL == "https://id.example.invalid") and
    (.services["pocket-id"].labels | {
      enabled: .["traefik.enable"],
      network: .["traefik.docker.network"],
      rule: .["traefik.http.routers.pocket-id-rtr.rule"],
      entrypoints: .["traefik.http.routers.pocket-id-rtr.entrypoints"],
      middlewares: .["traefik.http.routers.pocket-id-rtr.middlewares"],
      service: .["traefik.http.routers.pocket-id-rtr.service"],
      port: .["traefik.http.services.pocket-id.loadbalancer.server.port"]
    } == {
      "enabled": "true",
      "network": "pocket-id-frontend",
      "rule": "Host(`id.example.invalid`)",
      "entrypoints": "https",
      "middlewares": "chain-no-auth-pocket-id@file",
      "service": "pocket-id",
      "port": "1411"
    })
  ' <<<"${document}"
  assert_success
  assert_output "true"
}

@test "config: svlazext override excludes the Pocket network and the inert fragment is absent" {
  assert_file_not_exists "${POCKET_REPO_ROOT}/services/traefik/compose.pocket-id.yaml"
  run --separate-stderr pocket_compose_config json -f "${TRAEFIK_COMPOSE_FILE}" \
    -f "${POCKET_REPO_ROOT}/services/traefik/compose.svlazext.yaml"
  assert_success
  local document="${output}"
  # An unused top-level network is harmless; the service attachment is the gate.
  run jq -e '
    .services.traefik.networks |
    (has("traefik-backend")) and (has("adguard-frontend")) and
    (has("pocket-id-frontend") | not)
  ' <<<"${document}"
  assert_success
  assert_output "true"
}

@test "config: Pocket ID trusts X-Forwarded-For only from Traefik's static frontend address" {
  local ip subnet ip_range
  ip="$(yq -r '.services.traefik.networks["pocket-id-frontend"].ipv4_address' "${TRAEFIK_COMPOSE_FILE}")"
  subnet="$(yq -r '.networks["pocket-id-frontend"].ipam.config[0].subnet' "${POCKET_COMPOSE_FILE}")"
  ip_range="$(yq -r '.networks["pocket-id-frontend"].ipam.config[0].ip_range' "${POCKET_COMPOSE_FILE}")"
  # "true" would trust every peer (0.0.0.0/0, ::/0).
  assert_equal "$(yq -r '.services["pocket-id"].environment.TRUST_PROXY' "${POCKET_COMPOSE_FILE}")" "${ip}"
  # Inside the pinned subnet, outside Docker's dynamic range.
  run python3 -c 'import ipaddress, sys
ip, net, dyn = ipaddress.ip_address(sys.argv[1]), ipaddress.ip_network(sys.argv[2]), ipaddress.ip_network(sys.argv[3])
sys.exit(0 if ip in net and ip not in dyn and ip != net.broadcast_address and dyn.subnet_of(net) else 1)' "${ip}" "${subnet}" "${ip_range}"
  assert_success
}
