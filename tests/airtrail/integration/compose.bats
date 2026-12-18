#!/usr/bin/env bats
# Offline tracked configuration and synthetic init/identity runs only; no
# production secrets, network or daemon.
# shellcheck disable=SC2016

load '../helpers/common'

setup_file() {
	airtrail_setup_file || return 1
	AIRTRAIL_INIT_COMMAND="$(yq -r '.services."airtrail-init".command[2]' "${AIRTRAIL_COMPOSE}")" || return 1
	AIRTRAIL_IDENTITY_COMMAND="$(yq -r '.services."airtrail-db-backup".environment.CONTAINER_INIT_PRE_COMMAND' \
		"${AIRTRAIL_COMPOSE}")" || return 1
	export AIRTRAIL_INIT_COMMAND AIRTRAIL_IDENTITY_COMMAND
}

setup() {
	airtrail_setup
}

teardown() {
	airtrail_teardown
}

@test "compose: every service blocks privilege escalation with bounded memory and pids" {
	local service pids mem nnp checked=0
	# A bare ${VAR} without a size default would render an unbounded container.
	local mem_re='^([0-9]+[kmg]|[$][{][A-Z_]+:-[0-9]+[kmg][}])$'
	while read -r service pids mem nnp; do
		checked=$((checked + 1))
		if [[ "${nnp}" != 1 ]]; then
			fail "${service}: security_opt must contain no-new-privileges=true exactly once"
		fi
		if [[ ! "${mem}" =~ ${mem_re} ]]; then
			fail "${service}: mem_limit '${mem}' must be a size or a variable with a size default"
		fi
		if [[ ! "${pids}" =~ ^[0-9]+$ ]] || ((pids > 100)); then
			fail "${service}: pids_limit '${pids}' must be set and at most 100"
		fi
	done < <(yq -r '.services | to_entries[] | [.key,
		((.value.pids_limit // "unset") | tostring),
		((.value.mem_limit // "unset") | tostring),
		((.value.security_opt // []) | map(select(. == "no-new-privileges=true")) | length | tostring)] | join(" ")' \
		"${AIRTRAIL_COMPOSE}")
	# Non-vacuous: all seven containers were checked.
	assert_equal "${checked}" 7
}

@test "compose: read-only roots and dropped capabilities cover all but the documented root exceptions" {
	# pgautoupgrade and the s6-overlay backup start as root with a writable root;
	# Postgres keeps its default capabilities for the gosu transition.
	assert_compose_value '[.services | to_entries[] | select(.value.read_only != true) | .key] | sort | join(",")' \
		'airtrail-db-backup,airtrail-db-upgrade'
	assert_compose_value '[.services | to_entries[] | select(((.value.cap_drop // []) | join(",")) != "ALL") | .key] | sort | join(",")' \
		'airtrail-db,airtrail-db-backup,airtrail-db-upgrade'
	assert_compose_value '[.services | to_entries[] | select(.value | has("cap_add")) | .key] | join(",")' airtrail-init
	assert_compose_value '.services."airtrail-init".cap_add | sort | join(",")' CHOWN,DAC_OVERRIDE,FOWNER
	assert_compose_value '[.services | to_entries[] | select((.value | has("ports")) or (.value.network_mode == "host") or (.value.privileged == true)) | .key] | length' 0
}

@test "compose: every image is registry-prefixed, tagged and digest-pinned" {
	local service image checked=0
	local image_re='^[a-z0-9-]+([.][a-z0-9-]+)+/[a-z0-9._/-]+:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}$'
	while read -r service image; do
		checked=$((checked + 1))
		if [[ ! "${image}" =~ ${image_re} ]]; then
			fail "${service}: image '${image}' must be <registry>/<name>:<tag>@sha256:<digest>"
		fi
	done < <(yq -r '.services | to_entries[] | .key + " " + (.value.image // "unset")' "${AIRTRAIL_COMPOSE}")
	assert_equal "${checked}" 7
}

@test "compose: the app runs as 3140 without capabilities and writes only to uploads" {
	assert_compose_value '.services.airtrail.user' '3140:3140'
	assert_compose_value '.services.airtrail | has("cap_add")' false
	assert_compose_value '.services.airtrail.tmpfs | join(",")' /tmp
	assert_compose_value '.services.airtrail.environment.HOME' /tmp
	assert_compose_value '.services.airtrail.volumes | join(",")' './data/uploads:/app/uploads'
	assert_compose_value '.services.airtrail.environment.UPLOAD_LOCATION' /app/uploads
	# Uploads are chowned by init before the app starts.
	assert_compose_value '.services.airtrail.depends_on."airtrail-init".condition' service_completed_successfully
}

@test "airtrail_init: synthetic secrets lead to one recursive 3140 chown and chmod of /uploads only" {
	# Only the uploads directory is mounted: init never sees ./config.
	assert_compose_value '.services."airtrail-init".volumes | join(",")' './data/uploads:/uploads'
	assert_compose_value '.services."airtrail-init".network_mode' none
	run_airtrail_init
	assert_success
	assert_output ""
	assert_mock_calls chown '-R 3140:3140 /uploads'
	assert_mock_calls chmod '-R u=rwX,g=rwX,o= /uploads'
}

@test "airtrail_init: an empty, CHANGE_ME or GENERATE secret fails before touching uploads" {
	local name value
	for name in DOMAINNAME AIRTRAIL_DB_PASSWORD AIRTRAIL_OAUTH_CLIENT_ID AIRTRAIL_OAUTH_CLIENT_SECRET DB_ENC_PASSPHRASE; do
		for value in '' CHANGE_ME GENERATE; do
			run_airtrail_init "${name}=${value}"
			assert_failure 1
			assert_output 'ERROR: AirTrail secrets contain an empty, CHANGE_ME or GENERATE value'
			assert_not_called chown
			assert_not_called chmod
		done
	done
}

@test "airtrail_init: a DB password that is not alphanumeric fails before touching uploads" {
	local value
	for value in 'synthetic-password' 'synthetic@password' 'synthetic/password' 'synthetic password'; do
		run_airtrail_init "AIRTRAIL_DB_PASSWORD=${value}"
		assert_failure 1
		assert_output 'ERROR: AIRTRAIL_DB_PASSWORD must be alphanumeric (it is embedded in DB_URL)'
		assert_not_called chown
		assert_not_called chmod
	done
}

@test "compose: the egress proxy mounts its tracked config read-only and is recreated when it changes" {
	assert_compose_value '.services."airtrail-egress-proxy".volumes | join(",")' \
		'./config/squid/squid.conf:/etc/squid/squid.conf:ro'
	assert_compose_value '[.services[] | (.volumes // []) | .[] | select(test("^[.]/config") and (test(":ro$") | not))] | length' 0
	assert_compose_value '.services."airtrail-egress-proxy".command | join(" ")' '-N -f /etc/squid/squid.conf'
	assert_label airtrail-egress-proxy config.watch ./config/squid
}

@test "compose: only the egress proxy reaches the outbound bridge; every other network is internal" {
	assert_compose_value '.networks | keys | sort | join(",")' \
		'airtrail-backend,airtrail-egress,airtrail-frontend,airtrail-proxy-out'
	assert_compose_value '[.networks | to_entries[] | select(.value.internal == true) | .key] | sort | join(",")' \
		'airtrail-backend,airtrail-egress,airtrail-frontend'
	# Fixed names: Traefik and Alloy reference these as external networks.
	assert_compose_value '[.networks | to_entries[] | select(.key != .value.name) | .key] | length' 0
	assert_compose_value '[.services | to_entries[] | select(((.value.networks // []) | map(select(. == "airtrail-proxy-out")) | length) != 0) | .key] | join(",")' \
		airtrail-egress-proxy
	assert_compose_value '[.services | to_entries[] | select(((.value.networks // []) | map(select(. == "airtrail-egress")) | length) != 0) | .key] | sort | join(",")' \
		'airtrail,airtrail-egress-proxy'
	assert_compose_value '.services.airtrail.networks | join(",")' 'airtrail-frontend,airtrail-backend,airtrail-egress'
	assert_compose_value '[.services | to_entries[] | select(.value.network_mode == "none") | .key] | sort | join(",")' \
		'airtrail-db-upgrade,airtrail-init'
}

@test "compose: app egress uses the allowlist proxy and bypasses it only for local hops and the issuer" {
	assert_compose_value '.services.airtrail.environment.NODE_USE_ENV_PROXY' 1
	assert_compose_value '.services.airtrail.environment.HTTP_PROXY' http://airtrail-egress-proxy:3128
	assert_compose_value '.services.airtrail.environment.HTTPS_PROXY' http://airtrail-egress-proxy:3128
	run grep -xE 'http_port[[:space:]]+3128' "${AIRTRAIL_SQUID_CONF}"
	assert_success
	run yq -r '.services.airtrail.environment.NO_PROXY | split(",") | .[]' "${AIRTRAIL_COMPOSE}"
	assert_success
	assert_line 'id.${DOMAINNAME}'
	# No wildcard, domain-suffix or proxy entry that would widen the bypass.
	refute_line --regexp '^[[:space:]]*([*.]|airtrail-egress-proxy)'
}

@test "compose_routing: the browser router requires Forward Auth on https and only four routers exist" {
	assert_label airtrail traefik.docker.network airtrail-frontend
	assert_label airtrail traefik.http.routers.airtrail-rtr.rule 'Host(`airtrail.${DOMAINNAME}`)'
	assert_label airtrail traefik.http.routers.airtrail-rtr.entrypoints https
	assert_label airtrail traefik.http.routers.airtrail-rtr.middlewares chain-auth-airtrail@file
	assert_label airtrail traefik.http.routers.airtrail-rtr.service airtrail-svc
	assert_label airtrail traefik.http.services.airtrail-svc.loadbalancer.server.port 3000
	run yq -r '[.services[] | (.labels // []) | .[] | select(test("^traefik[.]http[.]routers[.]")) |
		capture("^traefik[.]http[.]routers[.](?P<r>[^.]+)[.]").r] | unique | sort | join(",")' "${AIRTRAIL_COMPOSE}"
	assert_success
	assert_output 'airtrail-api-trek,airtrail-mcp-rtr,airtrail-monitor,airtrail-rtr'
}

@test "compose_routing: the MCP router needs the exact path, the SOPS header secret and its length guard" {
	local rule methods
	rule='Host(`airtrail.${DOMAINNAME}`) && Path(`/api/mcp`) && Header(`X-Airtrail-Mcp-Token`, `${AIRTRAIL_MCP_PROXY_TOKEN}`) && HeaderRegexp(`X-Airtrail-Mcp-Token`, `^[0-9a-f]{128}$`) && (Method(`POST`) || Method(`GET`))'
	assert_label airtrail traefik.http.routers.airtrail-mcp-rtr.rule "${rule}"
	# Only the method group may use ||; anything else could bypass the secret.
	methods='(Method(`POST`) || Method(`GET`))'
	[[ "${rule//"${methods}"/}" != *'||'* ]]
	assert_label airtrail traefik.http.routers.airtrail-mcp-rtr.entrypoints https
	assert_label airtrail traefik.http.routers.airtrail-mcp-rtr.priority 110
	assert_label airtrail traefik.http.routers.airtrail-mcp-rtr.service airtrail-svc
	assert_label airtrail traefik.http.routers.airtrail-mcp-rtr.observability.accesslogs true
	assert_label airtrail traefik.http.routers.airtrail-mcp-rtr.observability.metrics true
}

@test "compose_routing: the MCP router is LAN/VPN-gated, strips its secret and passes the API key through" {
	assert_label airtrail traefik.http.routers.airtrail-mcp-rtr.middlewares 'chain-no-auth-mobile@file,airtrail-mcp-strip'
	run yq -r '.services.airtrail.labels[] | select(test("^traefik[.]http[.]middlewares[.]airtrail-mcp-strip[.]"))' \
		"${AIRTRAIL_COMPOSE}"
	assert_success
	assert_output 'traefik.http.middlewares.airtrail-mcp-strip.headers.customrequestheaders.X-Airtrail-Mcp-Token='
	# AirTrail's inner gate is the API key in Authorization; no chain may drop it.
	run grep -nEi 'Authorization' "${AIRTRAIL_REPO_ROOT}/services/traefik/config/rules/middlewares-chains.yml" \
		"${AIRTRAIL_REPO_ROOT}/services/traefik/config/rules/middlewares.yml"
	assert_failure 1
	run yq -r '.http.middlewares."chain-no-auth-mobile".chain.middlewares | join(",")' \
		"${AIRTRAIL_REPO_ROOT}/services/traefik/config/rules/middlewares-chains.yml"
	assert_success
	assert_output 'middlewares-encoded-characters,mobile-ipallowlist,middlewares-strip-identity-headers,middlewares-rate-limit,middlewares-secure-headers'
}

@test "compose_routing: the MCP header secret is SOPS-encrypted" {
	run grep -cE '^AIRTRAIL_MCP_PROXY_TOKEN=ENC\[AES256_GCM,data:[^]]+\]$' \
		"${AIRTRAIL_REPO_ROOT}/services/airtrail/secret.sops.env"
	assert_success
	assert_output 1
}

@test "compose_routing: the browser chain swaps in AirTrail's headers and keeps every other shared step" {
	local rules="${AIRTRAIL_REPO_ROOT}/services/traefik/config/rules"
	run yq -r '.http.middlewares["chain-auth-airtrail"].chain.middlewares | join(",")' "${rules}/middlewares-chains.yml"
	assert_success
	# The loose limit: a cold load fetches more than 50 chunks in parallel (#1454).
	assert_output 'middlewares-encoded-characters,middlewares-strip-identity-headers,middlewares-rate-limit-loose,middlewares-airtrail-secure-headers,middlewares-forward-auth'
	# Identical to the shared headers apart from the CSP and the
	# Permissions-Policy, which uses the standard syntax browsers accept.
	run yq -o=json -I=0 '.http.middlewares["middlewares-airtrail-secure-headers"].headers | del(.customResponseHeaders["Content-Security-Policy"]) | del(.permissionsPolicy)' "${rules}/middlewares.yml"
	assert_success
	local airtrail="${output}"
	run yq -o=json -I=0 '.http.middlewares["middlewares-secure-headers"].headers | del(.customResponseHeaders["Content-Security-Policy"]) | del(.permissionsPolicy)' "${rules}/middlewares.yml"
	assert_success
	assert_equal "${airtrail}" "${output}"
	run yq -r '.http.middlewares["middlewares-airtrail-secure-headers"].headers.permissionsPolicy' "${rules}/middlewares.yml"
	assert_output 'camera=(), geolocation=(self), microphone=(), payment=(), usb=()'
}

@test "compose_routing: the AirTrail CSP opens only the globe's tile hosts and same-origin workers" {
	run yq -r '.http.middlewares["middlewares-airtrail-secure-headers"].headers.customResponseHeaders["Content-Security-Policy"]' \
		"${AIRTRAIL_REPO_ROOT}/services/traefik/config/rules/middlewares.yml"
	assert_success
	assert_output "default-src 'self'; script-src 'self' 'unsafe-inline' 'unsafe-eval'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob: https:; font-src 'self' data:; connect-src 'self' https://tiles.openfreemap.org https://services.arcgisonline.com https://api.rainviewer.com https://tilecache.rainviewer.com; worker-src 'self'; frame-ancestors 'none'"
}

@test "compose_routing: the monitor router serves exactly GET /api/ping and Gatus expects pong" {
	assert_label airtrail traefik.http.routers.airtrail-monitor.rule \
		'Host(`airtrail.${DOMAINNAME}`) && Path(`/api/ping`) && Method(`GET`)'
	assert_label airtrail traefik.http.routers.airtrail-monitor.entrypoints monitoring
	assert_label airtrail traefik.http.routers.airtrail-monitor.middlewares chain-no-auth@file
	assert_label airtrail traefik.http.routers.airtrail-monitor.service airtrail-svc
	assert_label airtrail gatus.url http://172.30.100.6:8444/api/ping
	assert_label airtrail gatus.headers.Host 'airtrail.${DOMAINNAME}'
	assert_label airtrail gatus.conditions '["[STATUS] == 200", "[BODY] == pong", "[RESPONSE_TIME] < 1000"]'
}

@test "compose_routing: the TREK gateway router is GET-only on three read paths from api-trek" {
	local rule pattern path
	rule='Host(`airtrail.internal-api`) && ClientIP(`172.30.100.32/29`) && Method(`GET`) && (Path(`/api/v1`) || Path(`/api/v1/flights`) || PathRegexp(`^/api/v1/flights/[0-9]+$`))'
	assert_label airtrail traefik.http.routers.airtrail-api-trek.rule "${rule}"
	assert_label airtrail traefik.http.routers.airtrail-api-trek.entrypoints internal-api
	assert_label airtrail traefik.http.routers.airtrail-api-trek.middlewares chain-internal-api-airtrail@file
	assert_label airtrail traefik.http.routers.airtrail-api-trek.service airtrail-svc
	assert_label airtrail traefik.http.routers.airtrail-api-trek.observability.accesslogs true
	assert_label airtrail traefik.http.routers.airtrail-api-trek.observability.metrics true
	# ClientIP pins the api-trek consumer subnet that _bootstrap owns.
	run yq -r '.networks."api-trek".ipam.config[0].subnet' "${AIRTRAIL_REPO_ROOT}/services/_bootstrap/compose.yaml"
	assert_success
	assert_output 172.30.100.32/29
	pattern="${rule##*PathRegexp(\`}"
	pattern="${pattern%%\`)*}"
	for path in /api/v1/flights/1 /api/v1/flights/1234567; do
		run perl -e 'exit($ARGV[1] =~ /$ARGV[0]/ ? 0 : 1)' -- "${pattern}" "${path}"
		assert_success
	done
	for path in /api/v1/flights/ /api/v1/flights/1/track /api/v1/flights/export /api/v1/flights/1x /x/api/v1/flights/1; do
		run perl -e 'exit($ARGV[1] =~ /$ARGV[0]/ ? 0 : 1)' -- "${pattern}" "${path}"
		assert_failure
	done
}

@test "compose_activation: Traefik joins airtrail-frontend as the issuer and api-trek as the gateway host" {
	local traefik="${AIRTRAIL_REPO_ROOT}/services/traefik/compose.yaml"
	run yq -o=json -I=0 '.services.traefik.networks."airtrail-frontend"' "${traefik}"
	assert_success
	assert_output '{"aliases":["id.${DOMAINNAME}"]}'
	run yq -r '.networks."airtrail-frontend" | [.name, .external] | join(",")' "${traefik}"
	assert_output 'airtrail-frontend,true'
	run yq -r '.services.traefik.networks."api-trek".aliases[] | select(. == "airtrail.internal-api")' "${traefik}"
	assert_output airtrail.internal-api
	run yq -r '.http.middlewares."chain-internal-api-airtrail".chain.middlewares | join(",")' \
		"${AIRTRAIL_REPO_ROOT}/services/traefik/config/rules/middlewares-chains.yml"
	assert_success
	assert_output 'middlewares-encoded-characters,middlewares-strip-identity-headers,middlewares-rate-limit'
}

@test "egress_proxy: the only domain allowlist names exactly the seven AirTrail data hosts" {
	run awk '$1 == "acl" && $3 ~ /^(dstdomain|dstdom_regex|url_regex|urlpath_regex|ssl::server_name|ssl::server_name_regex)$/ { print $2, $3 }' \
		"${AIRTRAIL_SQUID_CONF}"
	assert_success
	run env LC_ALL=C sort -u <<<"${output}"
	assert_output 'airtrail_sites dstdomain'
	run awk '$1 == "acl" && $2 == "airtrail_sites" { for (i = 4; i <= NF; i++) print $i }' "${AIRTRAIL_SQUID_CONF}"
	assert_success
	run env LC_ALL=C sort <<<"${output}"
	assert_output 'api.adsbdb.com
api.github.com
aviationweather.gov
codeload.github.com
davidmegginson.github.io
raw.githubusercontent.com
tiles.openfreemap.org'
}

@test "egress_proxy: only refused requests are logged, without paths or queries" {
	run awk '$1 == "access_log"' "${AIRTRAIL_SQUID_CONF}"
	assert_success
	# !localhost keeps the healthcheck's expected 403 (every 15 s) out of the log.
	assert_output 'access_log stdio:/dev/stdout logformat=airtrail_denied denied_by_proxy !localhost'
	run grep -xE 'acl[[:space:]]+denied_by_proxy[[:space:]]+squid_error[[:space:]]+ERR_ACCESS_DENIED' "${AIRTRAIL_SQUID_CONF}"
	assert_success
	# The exact format: method, domain, port and client only. Any other field,
	# such as the URL (%ru), path (%>rp) or Referer header, could carry a query.
	run awk '$1 == "logformat" && $2 == "airtrail_denied"' "${AIRTRAIL_SQUID_CONF}"
	assert_success
	assert_output 'logformat airtrail_denied DENIED %rm %>rd:%>rP from %>a'
}

@test "egress_proxy: private, special-use and non-web destinations are denied before the only allow" {
	local range
	run awk '$1 == "http_access"' "${AIRTRAIL_SQUID_CONF}"
	assert_success
	assert_output 'http_access deny manager
http_access deny !web_ports
http_access deny CONNECT !tls_ports
http_access deny !airtrail_sites
http_access deny !eligible_destination
http_access deny forbidden_destination
http_access allow all'
	run grep -E '^acl[[:space:]]+(web_ports|tls_ports)[[:space:]]' "${AIRTRAIL_SQUID_CONF}"
	assert_output 'acl web_ports port 80 443
acl tls_ports port 443'
	run awk '$1 == "acl" && $2 == "eligible_destination" { for (i = 4; i <= NF; i++) print $i }' "${AIRTRAIL_SQUID_CONF}"
	assert_output '1.0.0.0-223.255.255.255
2000::/3'
	run awk '$1 == "acl" && $2 == "forbidden_destination" && $3 == "dst" { for (i = 4; i <= NF; i++) print $i }' "${AIRTRAIL_SQUID_CONF}"
	assert_success
	for range in 0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 2001:db8::/32; do
		assert_line "${range}"
	done
}

@test "compose: db-backup runs once as airtrailbackup and writes encrypted ZSTD dumps to backups/db-backup" {
	local backup_env='.services."airtrail-db-backup".environment'
	# The nfrastack v4 image ignores USER_DBBACKUP/GROUP_DBBACKUP (#1382); a
	# legacy name here would only look like an identity.
	assert_compose_value "[${backup_env} | keys | .[] | select(test(\"DBBACKUP\"))] | sort | join(\",\")" \
		DBBACKUP_GROUP,DBBACKUP_USER
	assert_compose_value "${backup_env}.DBBACKUP_USER" airtrailbackup
	assert_compose_value "${backup_env}.DBBACKUP_GROUP" airtrailbackup
	assert_compose_value "${backup_env}.MODE" MANUAL
	assert_compose_value "${backup_env}.MANUAL_RUN_FOREVER" FALSE
	assert_compose_value "${backup_env}.DEFAULT_COMPRESSION" ZSTD
	assert_compose_value "${backup_env}.DEFAULT_CHECKSUM" SHA1
	assert_compose_value "${backup_env}.DEFAULT_ENCRYPT" TRUE
	assert_compose_value "${backup_env}.DEFAULT_ENCRYPT_PASSPHRASE" '${DB_ENC_PASSPHRASE}'
	assert_compose_value "${backup_env}.DEFAULT_CLEANUP_TIME" 2880
	assert_compose_value '.services."airtrail-db-backup".volumes | join(",")' './backups/db-backup:/backup'
}

@test "backup_identity: accepts an existing exact 3140 user and group without recreating them" {
	run_backup_identity true 3140 3140
	assert_success
	assert_output ""
	assert_mock_calls id 'airtrailbackup
-u airtrailbackup
-g airtrailbackup'
	assert_not_called addgroup
	assert_not_called adduser
}

@test "backup_identity: creates a missing group and user with exactly 3140" {
	run_backup_identity false 3140 3140
	assert_success
	assert_output ""
	assert_mock_calls addgroup '-g 3140 airtrailbackup'
	assert_mock_calls adduser '-D -H -u 3140 -G airtrailbackup airtrailbackup'
}

@test "backup_identity: rejects either a mismatched UID or a mismatched GID" {
	run_backup_identity true 3139 3140
	assert_failure 1
	assert_output 'ERROR: Invalid AirTrail backup identity'
	run_backup_identity true 3140 3139
	assert_failure 1
	assert_output 'ERROR: Invalid AirTrail backup identity'
}

@test "compose_activation: the TrueNAS registry reserves 3140 for AirTrail alone" {
	local registry="${AIRTRAIL_REPO_ROOT}/truenas-apps.json"
	run yq -o=json -I=0 '.apps.airtrail' "${registry}"
	assert_success
	assert_output '{"account_name":"svc-app-airtrail","account_id":3140,"admin_group_member":false}'
	run yq -r '[.apps[] | select(.account_id == 3140)] | length' "${registry}"
	assert_success
	assert_output 1
}

@test "compose_activation: Alloy scrapes the AirTrail exporter over airtrail-backend on svlnas only" {
	local alloy="${AIRTRAIL_REPO_ROOT}/services/alloy"
	run awk '$0 == "prometheus.scrape \"postgres_airtrail\" {" { found = 1 } found { print } found && $0 == "}" { exit }' \
		"${alloy}/config/config.alloy"
	assert_success
	assert_line --regexp '__address__[[:space:]]*=[[:space:]]*"airtrail-db-exporter:9187"'
	assert_line --regexp 'forward_to[[:space:]]*=[[:space:]]*\[prometheus\.relabel\.postgres_airtrail\.receiver\]'
	run awk '$0 == "prometheus.relabel \"postgres_airtrail\" {" { found = 1 } found { print } found && $0 == "}" { exit }' \
		"${alloy}/config/config.alloy"
	assert_success
	assert_line --regexp 'replacement[[:space:]]*=[[:space:]]*"postgres_airtrail"'
	# The exporter keeps its default :9187 listener and sits only on the backend.
	assert_compose_value '[.services."airtrail-db-exporter".command[] | select(test("listen-address"))] | length' 0
	assert_compose_value '.services."airtrail-db-exporter".networks | join(",")' airtrail-backend
	run yq -r '.services.alloy.networks[] | select(. == "airtrail-backend")' "${alloy}/compose.yaml"
	assert_output airtrail-backend
	run yq -r '.networks."airtrail-backend" | [.name, .external] | join(",")' "${alloy}/compose.yaml"
	assert_output 'airtrail-backend,true'
	# svlazext has no AirTrail stack; a merged list would require the missing network.
	run yq -r '.services.alloy.networks | tag' "${alloy}/compose.svlazext.yaml"
	assert_output '!override'
	run yq -r '[.services.alloy.networks[] | select(test("^airtrail-"))] | length' "${alloy}/compose.svlazext.yaml"
	assert_output 0
}

@test "compose_activation: Unbound resolves only airtrail.DOMAINNAME to svlnas" {
	run grep -hiE '(^|[^a-z0-9])airtrail([^a-z0-9]|$)' \
		"${AIRTRAIL_REPO_ROOT}/services/adguard/config/unbound/conf.d/a-records.conf"
	assert_success
	assert_output '    local-data: "airtrail.${DOMAINNAME} A ${IP_SVLNAS}"'
}

@test "compose_renovate: every AirTrail image update including digests requires ungrouped manual review" {
	# Same local JSON5 policy check as the Trek rule; not remote preset resolution.
	run node -e '
		const assert = require("node:assert/strict");
		const source = require("node:fs").readFileSync(process.argv[1], "utf8");
		const config = JSON.parse(JSON.stringify(require("node:vm").runInNewContext(
			`(${source})`, {},
			{ timeout: 1000, contextCodeGeneration: { strings: false, wasm: false } }
		)));
		const rules = config.packageRules;
		const matches = rules.filter(rule =>
			rule.matchFileNames?.includes("services/airtrail/compose.yaml"));
		assert.equal(matches.length, 1, "expected exactly one AirTrail review rule");
		const rule = matches[0];
		assert.deepEqual(rule.matchFileNames, ["services/airtrail/compose.yaml"]);
		assert.deepEqual(rule.matchDatasources, ["docker"]);
		assert.equal(Object.hasOwn(rule, "matchUpdateTypes"), false, "digest updates must also require review");
		assert.deepEqual(Object.keys(rule).filter(key => key.startsWith("match")).sort(),
			["matchDatasources", "matchFileNames"], "must cover every AirTrail image without additional selectors");
		assert.equal(rule.automerge, false, "every image update needs manual review");
		assert.equal(rule.groupName, null, "image updates must not inherit grouping");
		const later = rules.slice(rules.indexOf(rule) + 1);
		assert.equal(later.some(r => r.automerge === true), false, "no later rule may re-enable automerge");
		console.log("true");
	' "${AIRTRAIL_REPO_ROOT}/renovate.json5"
	assert_success
	assert_output true
}