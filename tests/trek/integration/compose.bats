#!/usr/bin/env bats
# Offline tracked configuration and synthetic env rendering only; no production secrets or daemon.
# shellcheck disable=SC2016

load '../helpers/common'

setup_file() {
	trek_setup_file || return 1
	yq --version || return 1
	command -v node || return 1
	# Same provider fallback as tests/pocket-id/config.bats; config only, no daemon.
	TREK_COMPOSE_SUBCOMMAND=""
	if TREK_COMPOSE_CLI="$(command -v docker-cli-plugin-docker-compose)" &&
		"${TREK_COMPOSE_CLI}" version >/dev/null 2>&1; then
		:
	elif TREK_COMPOSE_CLI="$(command -v docker-compose)" &&
		"${TREK_COMPOSE_CLI}" version >/dev/null 2>&1; then
		:
	elif TREK_COMPOSE_CLI="$(command -v docker)" &&
		"${TREK_COMPOSE_CLI}" compose version >/dev/null 2>&1; then
		TREK_COMPOSE_SUBCOMMAND=compose
	else
		printf 'Required working Compose provider missing: docker-cli-plugin-docker-compose, docker-compose or docker compose\n' >&2
		return 1
	fi
	export TREK_COMPOSE_CLI TREK_COMPOSE_SUBCOMMAND
	TREK_INIT_COMMAND="$(yq -r '.services."trek-init".command[2]' \
		"${TREK_REPO_ROOT}/services/trek/compose.yaml")" || return 1
	TREK_IDENTITY_COMMAND="$(yq -r '.services."trek-db-backup".environment.CONTAINER_INIT_PRE_COMMAND' \
		"${TREK_REPO_ROOT}/services/trek/compose.yaml")" || return 1
	export TREK_INIT_COMMAND TREK_IDENTITY_COMMAND
}

setup() {
	trek_setup
	# These stubs validate exact arguments but NEVER touch /data or /etc/group.
	trek_mock mkdir chown chmod grep id addgroup adduser
}

teardown() {
	trek_teardown
}

# Copy only tracked compose/timezone files, write a synthetic .env, and render
# it for real from that isolated copy. Extra NAME=value arguments emulate
# variables exported in the operator's shell.
render_trek_compose() {
	local app_directory="${TEST_ROOT}/services/trek"
	local shared_directory="${TEST_ROOT}/services/shared/env"
	mkdir -p "${app_directory}" "${shared_directory}"
	cp -- "${TREK_COMPOSE}" "${app_directory}/compose.yaml"
	cp -- "${TREK_REPO_ROOT}/services/shared/env/tz.env" "${shared_directory}/tz.env"
	touch "${app_directory}/.env"
	# Existing yq dotenv writer: all fixture values are synthetic and distinct.
	yq -i -p=yaml -o=props '{
		"DOMAINNAME": "synthetic-trek.invalid",
		"ENCRYPTION_KEY": "0000000000000000000000000000000000000000000000000000000000000000",
		"OIDC_CLIENT_ID": "synthetic-trek-client-id",
		"OIDC_CLIENT_SECRET": "synthetic-trek-client-secret",
		"JWT_SECRET": "synthetic-trek-jwt-secret",
		"DB_ENC_PASSPHRASE": "synthetic-trek-gpg-passphrase"
	}' "${app_directory}/.env" || return 1
	TREK_FIXTURE="$(yq -p=props -o=json '.' "${app_directory}/.env")" || return 1
	TREK_TIMEZONE="$(yq -p=props -o=yaml -r '.TZ' "${shared_directory}/tz.env")" || return 1
	# No inherited credentials, COMPOSE_* selection, production directory or daemon.
	cd "${app_directory}" || return 1
	run env -i PATH="${ORIGINAL_PATH}" HOME="${TEST_ROOT}" TMPDIR="${WORK_ROOT}" \
		LC_ALL=C COMPOSE_DISABLE_ENV_FILE=true "$@" "${TREK_COMPOSE_CLI}" \
		${TREK_COMPOSE_SUBCOMMAND:+"${TREK_COMPOSE_SUBCOMMAND}"} \
		--ansi never --progress quiet \
		--project-directory "${app_directory}" \
		--project-name "trek-boundary-${BATS_TEST_NUMBER}-$$" \
		--env-file "${app_directory}/.env" \
		-f "${app_directory}/compose.yaml" config --format json
}

@test "compose: all three services deploy by default without a profile gate" {
	assert_compose_value '.services | keys | sort | join(",")' 'trek,trek-db-backup,trek-init'
	assert_compose_value '[.services[] | select(has("profiles"))] | length' '0'
}

@test "compose: no candidate service publishes ports or uses host networking" {
	assert_compose_value \
		'[.services[] | select(has("ports") or (.network_mode == "host"))] | length' '0'
	assert_compose_value '.services."trek-init".network_mode' none
	assert_compose_value '.services."trek-db-backup".network_mode' none
}

@test "compose: the app joins its candidate network and the external api-trek consumer network" {
	assert_compose_value '.services.trek.networks | join(",")' trek-frontend,api-trek
	assert_compose_value '.networks | keys | sort | join(",")' api-trek,trek-frontend
	assert_compose_value '.networks."trek-frontend".name' trek-frontend
	assert_compose_value '.networks."trek-frontend".driver' bridge
	assert_compose_value '.networks."trek-frontend".external // false' false
	assert_compose_value '.networks."api-trek" | [.name, .external] | join(",")' 'api-trek,true'
}

@test "compose: the strict outbound guard allows internal addresses for the Dawarich hop" {
	assert_compose_value '.services.trek.environment.ALLOW_INTERNAL_NETWORK' true
	assert_compose_value '.services.trek.environment | has("ALLOW_LINK_LOCAL_IPS")' false
}

@test "compose: upstream hosted services are off without a supplied services key" {
	assert_compose_value '.services.trek.environment.TREK_SERVICES' off
	assert_compose_value '.services.trek.environment | has("TREK_SERVICES_KEY")' false
}

@test "compose: native OIDC-only uses Pocket ID at id.DOMAINNAME without credential defaults" {
	assert_compose_value '.services.trek.environment.OIDC_ISSUER' 'https://id.${DOMAINNAME}'
	assert_compose_value '.services.trek.environment.OIDC_ONLY' true
	assert_compose_value '.services.trek.environment.OIDC_CLIENT_ID' '${OIDC_CLIENT_ID:-}'
	assert_compose_value '.services.trek.environment.OIDC_CLIENT_SECRET' '${OIDC_CLIENT_SECRET:-}'
	assert_compose_value '.services.trek.environment.OIDC_SCOPE' 'openid email profile'
	assert_compose_value '.services.trek.environment.OIDC_USERNAME_CLAIM' preferred_username
	assert_compose_value '.services.trek.environment.APP_URL' 'https://trek.${DOMAINNAME}'
	assert_compose_value '.services.trek.environment.ALLOWED_ORIGINS' 'https://trek.${DOMAINNAME}'
}

@test "compose: browsers and other clients reach TREK only through Forward Auth" {
	assert_compose_value '.services.trek.labels[] |
    select(test("^traefik.http.routers.trek-rtr.middlewares="))' \
		'traefik.http.routers.trek-rtr.middlewares=chain-auth-trek@file'
	run yq -r '.http.middlewares."chain-auth-trek".chain.middlewares | join(",")' \
		"${TREK_REPO_ROOT}/services/traefik/config/rules/middlewares-chains.yml"
	assert_success
	assert_output 'middlewares-encoded-characters-trek,middlewares-strip-identity-headers,middlewares-rate-limit,middlewares-trek-secure-headers,middlewares-forward-auth'
	# Only the registration deny, internal monitoring and internal API routers skip it.
	assert_compose_value '[.services.trek.labels[] |
    select(test("^traefik.http.routers.[^.]+.middlewares=")) |
    select(test("chain-auth-trek@file|trek-deny-all|^traefik.http.routers.trek-monitor.|chain-internal-api-trek@file") | not)] |
    length' '0'
}
@test "compose: the TREK header chain keeps the app CSP and the shared protections" {
	local rules="${TREK_REPO_ROOT}/services/traefik/config/rules"
	run yq -r '.http.middlewares."chain-auth-trek".chain.middlewares | join(",")' \
		"${rules}/middlewares-chains.yml"
	assert_success
	assert_output 'middlewares-encoded-characters-trek,middlewares-strip-identity-headers,middlewares-rate-limit,middlewares-trek-secure-headers,middlewares-forward-auth'
	# No CSP override: TREK's helmet policy lists the map hosts it needs.
	local headers='.http.middlewares."middlewares-trek-secure-headers".headers'
	run yq -r "${headers} | has(\"contentSecurityPolicy\")" "${rules}/middlewares.yml"
	assert_output 'false'
	run yq -r "${headers}.customResponseHeaders | keys | .[]" "${rules}/middlewares.yml"
	assert_success
	refute_output --regexp '(^|[[:space:]])[Cc]ontent-[Ss]ecurity-[Pp]olicy'
	run yq -r "${headers}.customFrameOptionsValue" "${rules}/middlewares.yml"
	assert_output 'DENY'
	run yq -r "${headers}.contentTypeNosniff" "${rules}/middlewares.yml"
	assert_output 'true'
	run yq -r "${headers}.stsSeconds" "${rules}/middlewares.yml"
	assert_output '63072000'
	run yq -r "${headers}.forceSTSHeader" "${rules}/middlewares.yml"
	assert_output 'true'
	run yq -r "${headers}.permissionsPolicy" "${rules}/middlewares.yml"
	assert_output 'camera=(), geolocation=(self), microphone=(), payment=(), usb=()'
}

@test "compose: the public Trek hostname router disables query-bearing access logs" {
	local label key
	for label in \
		'traefik.http.routers.trek-rtr.rule=Host(`trek.${DOMAINNAME}`)' \
		'traefik.http.routers.trek-rtr.entrypoints=https' \
		'traefik.http.routers.trek-rtr.service=trek' \
		'traefik.http.routers.trek-rtr.observability.accesslogs=false'; do
		key="${label%%=*}"
		assert_compose_value ".services.trek.labels[] | select((split(\"=\") | .[0]) == \"${key}\")" "${label}"
	done
}

@test "compose: app container logs are discarded so path tokens never reach Vector" {
	assert_compose_value '.services.trek.logging.driver' none
}

@test "compose: native registration is denied ahead of the public router" {
	local label key rule pattern path
	rule='traefik.http.routers.trek-register-deny.rule=Host(`trek.${DOMAINNAME}`) && PathRegexp(`(?i)^/api/auth/register/*$`)'
	for label in \
		"${rule}" \
		'traefik.http.routers.trek-register-deny.entrypoints=https' \
		'traefik.http.routers.trek-register-deny.priority=200' \
		'traefik.http.routers.trek-register-deny.middlewares=trek-deny-all' \
		'traefik.http.routers.trek-register-deny.service=trek' \
		'traefik.http.middlewares.trek-deny-all.ipallowlist.sourcerange=192.0.2.1/32'; do
		key="${label%%=*}"
		assert_compose_value ".services.trek.labels[] | select((split(\"=\") | .[0]) == \"${key}\")" "${label}"
	done
	pattern="${rule##*PathRegexp(\`}"
	pattern="${pattern%\`)}"
	for path in /api/auth/register /api/auth/register/ /API/Auth/Register; do
		run perl -e 'exit($ARGV[1] =~ /$ARGV[0]/ ? 0 : 1)' -- "${pattern}" "${path}"
		assert_success
	done
	for path in /api/auth/login /api/auth/registered /api/auth/invite/x /api/auth/oidc/callback; do
		run perl -e 'exit($ARGV[1] =~ /$ARGV[0]/ ? 0 : 1)' -- "${pattern}" "${path}"
		assert_failure
	done
}

@test "compose: Gatus checks only the internal readiness router without following redirects" {
	local label key
	for label in \
		'traefik.http.routers.trek-monitor.rule=Host(`trek.${DOMAINNAME}`) && Path(`/api/health/ready`) && Method(`GET`)' \
		'traefik.http.routers.trek-monitor.entrypoints=monitoring' \
		'traefik.http.routers.trek-monitor.middlewares=chain-no-auth@file' \
		'traefik.http.routers.trek-monitor.service=trek' \
		'traefik.http.services.trek.loadbalancer.server.port=3000' \
		'gatus.url=http://172.30.100.6:8444/api/health/ready' \
		'gatus.headers.Host=trek.${DOMAINNAME}' \
		'gatus.client={"ignore-redirect": true}' \
		'gatus.conditions=["[STATUS] == 200", "[RESPONSE_TIME] < 1000"]'; do
		key="${label%%=*}"
		assert_compose_value ".services.trek.labels[] | select((split(\"=\") | .[0]) == \"${key}\")" "${label}"
	done
}

@test "compose: privilege and resource limits retain only the explicit backup writable-root exception" {
	local service
	for service in trek trek-init trek-db-backup; do
		assert_compose_value ".services.\"${service}\".security_opt | join(\",\")" no-new-privileges=true
		assert_compose_value ".services.\"${service}\".cap_drop | join(\",\")" ALL
		assert_compose_value ".services.\"${service}\".privileged // false" false
		assert_compose_value ".services.\"${service}\".pids_limit" 100
	done
	assert_compose_value '.services.trek.read_only' true
	assert_compose_value '.services."trek-init".read_only' true
	# No fallback: absent read_only must not silently count as this reviewed exception.
	assert_compose_value '.services."trek-db-backup".read_only' false
	assert_compose_value '.services.trek.cap_add // [] | length' 0
	assert_compose_value '.services."trek-init".cap_add | sort | join(",")' 'CHOWN,DAC_OVERRIDE,FOWNER'
	assert_compose_value '.services."trek-db-backup".cap_add | sort | join(",")' \
		'CHOWN,DAC_OVERRIDE,FOWNER,KILL,SETGID,SETUID'
	assert_compose_value '.services.trek.mem_limit' '${MEM_LIMIT:-1024m}'
	assert_compose_value '.services."trek-init".mem_limit' 64m
	assert_compose_value '.services."trek-db-backup".mem_limit' '${BACKUP_MEM_LIMIT:-512m}'
}

@test "compose: app persistence is restricted to data and uploads with a bounded nonexecutable tmpfs" {
	assert_compose_value '.services.trek.user' '3134:3134'
	assert_compose_value '.services.trek.volumes | sort | join(",")' \
		'./data/app:/app/data,./data/uploads:/app/uploads'
	assert_compose_value '.services.trek.tmpfs | join(",")' '/tmp:noexec,nosuid,size=128m'
	# The only mounted verifier configuration stays read-only, even with a writable backup root.
	assert_compose_value '.services."trek-db-backup".volumes[] |
    select(test(":/trek-config(:|$)"))' './config:/trek-config:ro'
}

@test "compose: every candidate retains an enabled bounded healthcheck against its actual dependency" {
	local service
	for service in trek trek-init trek-db-backup; do
		assert_compose_value ".services.\"${service}\".healthcheck.disable // false" false
		assert_compose_value ".services.\"${service}\".healthcheck.timeout" 5s
	done
	assert_compose_value '.services."trek-init".healthcheck.test | join(",")' 'CMD,test,-d,/data/app'
	assert_compose_value '.services."trek-db-backup".healthcheck.test | join(",")' \
		'CMD,test,-r,/trek-data/travel.db'
	assert_compose_value '.services.trek.healthcheck.test[0:3] | join(",")' 'CMD,node,-e'
	assert_compose_value '.services.trek.healthcheck.test[3]' \
		"require('http').get('http://127.0.0.1:3000/api/health/ready', r=>{r.resume();process.exit(r.statusCode===200?0:1)}) .on('error',()=>process.exit(1))"
	assert_compose_value '.services."trek-init".healthcheck.interval' 10s
	assert_compose_value '.services."trek-init".healthcheck.retries' 3
	assert_compose_value '.services."trek-db-backup".healthcheck.interval' 15s
	assert_compose_value '.services."trek-db-backup".healthcheck.retries' 3
	assert_compose_value '.services."trek-db-backup".healthcheck.start_period' 30s
	assert_compose_value '.services."trek-db-backup".healthcheck.start_interval' 1s
	assert_compose_value '.services.trek.healthcheck.interval' 15s
	assert_compose_value '.services.trek.healthcheck.retries' 5
	assert_compose_value '.services.trek.healthcheck.start_period' 60s
}

@test "compose: app identity is exactly 3134 and startup waits for the fail-closed init" {
	assert_compose_value '.services.trek.user' '3134:3134'
	assert_compose_value '.services.trek.depends_on."trek-init".condition' service_completed_successfully
	assert_compose_value '.services."trek-db-backup".depends_on.trek.condition' service_healthy
	assert_compose_value '.services."trek-init".command[0:2] | join(",")' 'sh,-ec'
}

@test "compose: backup invokes the verifier with required encryption and a read-only source" {
	assert_compose_value '.services."trek-db-backup".command | join(",")' 'bash,/trek-config/backup.sh'
	assert_compose_value '.services."trek-db-backup".environment.DEFAULT_ENCRYPT' TRUE
	assert_compose_value '.services."trek-db-backup".environment.DEFAULT_ENCRYPT_PASSPHRASE' '${DB_ENC_PASSPHRASE:-}'
	assert_compose_value '.services."trek-db-backup".environment.DEFAULT_CHECKSUM' SHA1
	assert_compose_value '.services."trek-db-backup".environment.DEFAULT_COMPRESSION' ZSTD
	# v4 would prune before verification; backup.sh owns retention instead.
	assert_compose_value '.services."trek-db-backup".environment | has("DEFAULT_CLEANUP_TIME")' false
	assert_compose_value '.services."trek-db-backup".environment.MODE' MANUAL
	assert_compose_value '.services."trek-db-backup".environment.CONTAINER_ENABLE_SCHEDULING' FALSE
	assert_compose_value '.services."trek-db-backup".environment.DBBACKUP_USER' trekbackup
	assert_compose_value '.services."trek-db-backup".environment.DBBACKUP_GROUP' trekbackup
	assert_compose_value '.services."trek-db-backup".environment.DB01_HOST' /trek-data/travel.db
	assert_compose_value '.services."trek-db-backup".volumes | sort | join(",")' \
		'./backups/db-backup:/backup,./config:/trek-config:ro,./data/app:/trek-data:ro'
}

@test "compose: rendered backup receives only its explicit encryption secret, not the app env file" {
	render_trek_compose
	assert_success
	local document="${output}"
	run node -e '
		const assert = require("node:assert/strict");
		const fixture = JSON.parse(process.argv[1]);
		const { services } = JSON.parse(require("node:fs").readFileSync(0, "utf8"));
		// Init checks the same interpolated values the app and backup receive,
		// and nothing else from .env (no unrelated JWT key).
		const init = services["trek-init"].environment;
		for (const key of ["DOMAINNAME", "ENCRYPTION_KEY", "DB_ENC_PASSPHRASE", "OIDC_CLIENT_ID", "OIDC_CLIENT_SECRET"]) {
			assert.equal(init[key], fixture[key], `init must check ${key}`);
		}
		assert.equal(Object.hasOwn(init, "JWT_SECRET"), false, "init must not load the whole .env");
		const app = services.trek.environment;
		assert.equal(app.ENCRYPTION_KEY, fixture.ENCRYPTION_KEY);
		assert.equal(app.OIDC_CLIENT_SECRET, fixture.OIDC_CLIENT_SECRET);
		assert.equal(app.APP_URL, `https://trek.${fixture.DOMAINNAME}`);
		const backup = services["trek-db-backup"].environment;
		assert.equal(backup.TZ, process.argv[2]);
		assert.equal(backup.DEFAULT_ENCRYPT, "TRUE");
		assert.equal(backup.DEFAULT_ENCRYPT_PASSPHRASE, fixture.DB_ENC_PASSPHRASE);
		const { DEFAULT_ENCRYPT_PASSPHRASE, ...otherEnvironment } = backup;
		const remainder = JSON.stringify(otherEnvironment);
		for (const [key, value] of Object.entries(fixture)) {
			assert.equal(Object.hasOwn(backup, key), false, `backup must not inherit ${key}`);
			assert.equal(remainder.includes(value), false, `backup must not leak ${key} under another name`);
		}
		console.log("true");
	' "${TREK_FIXTURE}" "${TREK_TIMEZONE}" <<<"${document}"
	assert_success
	assert_output true
	assert_dir_not_exists "${TEST_ROOT}/services/trek/data"
	assert_dir_not_exists "${TEST_ROOT}/services/trek/backups"
}

@test "compose: a shell-exported placeholder reaches init exactly as it reaches the app" {
	render_trek_compose OIDC_CLIENT_SECRET=CHANGE_ME
	assert_success
	run node -e '
		const { services } = JSON.parse(require("node:fs").readFileSync(0, "utf8"));
		console.log(services["trek-init"].environment.OIDC_CLIENT_SECRET,
			services.trek.environment.OIDC_CLIENT_SECRET);
	' <<<"${output}"
	assert_success
	assert_output 'CHANGE_ME CHANGE_ME'
	run_trek_init OIDC_CLIENT_SECRET CHANGE_ME
	assert_failure 1
	assert_output 'ERROR: TREK requires a populated OIDC_CLIENT_SECRET'
	assert_init_untouched
}

@test "compose_renovate: every Trek image update including digests requires ungrouped manual review" {
	# Reuse the built-in Node VM precedent in compatibility/compatibility.test.mjs.
	# Local JSON5 policy only, not remote preset resolution or schema validation.
	run node -e '
		const assert = require("node:assert/strict");
		const source = require("node:fs").readFileSync(process.argv[1], "utf8");
		const config = JSON.parse(JSON.stringify(require("node:vm").runInNewContext(
			`(${source})`, {},
			{ timeout: 1000, contextCodeGeneration: { strings: false, wasm: false } }
		)));
		const rules = config.packageRules;
		const matches = rules.filter(rule =>
			rule.matchFileNames?.includes("services/trek/compose.yaml"));
		assert.equal(matches.length, 1, "expected exactly one Trek review rule");
		const rule = matches[0];
		assert.deepEqual(rule.matchFileNames, ["services/trek/compose.yaml"]);
		assert.deepEqual(rule.matchDatasources, ["docker"]);
		assert.equal(Object.hasOwn(rule, "matchUpdateTypes"), false, "digest updates must also require review");
		assert.deepEqual(Object.keys(rule).filter(key => key.startsWith("match")).sort(),
			["matchDatasources", "matchFileNames"], "must cover app, init and backup without additional selectors");
		assert.equal(rule.automerge, false, "every image update needs manual review");
		assert.equal(rule.groupName, null, "image updates must not inherit grouping");
		assert.equal(rules.indexOf(rule), rules.length - 1, "keep Trek review last to prevent local overrides");
		console.log("true");
	' "${TREK_REPO_ROOT}/renovate.json5"
	assert_success
	assert_output true
}

@test "trek_init: populated dummy inputs reach exact 3134 ownership and private permissions" {
	run_trek_init
	assert_success
	assert_output ""
	assert_called mkdir
	assert_called chown
	assert_called chmod-recursive
	assert_called chmod-data-root
}

@test "trek_init: malformed ENCRYPTION_KEY values fail before touching runtime paths" {
	local zeros63 value
	zeros63="$(printf '0%.0s' {1..63})"
	run_trek_init ENCRYPTION_KEY "g${zeros63}"
	assert_failure 1
	assert_output 'ERROR: TREK ENCRYPTION_KEY must be hexadecimal'
	assert_init_untouched
	for value in "${zeros63}" "${zeros63}00"; do
		run_trek_init ENCRYPTION_KEY "${value}"
		assert_failure 1
		assert_output 'ERROR: TREK ENCRYPTION_KEY must contain exactly 32 bytes'
		assert_init_untouched
	done
}

@test "trek_init: missing OIDC client ID fails before touching runtime paths" {
	run_trek_init OIDC_CLIENT_ID
	assert_failure 1
	assert_output 'ERROR: TREK requires a populated OIDC_CLIENT_ID'
	assert_init_untouched
}

@test "trek_init: missing OIDC client secret fails before touching runtime paths" {
	run_trek_init OIDC_CLIENT_SECRET
	assert_failure 1
	assert_output 'ERROR: TREK requires a populated OIDC_CLIENT_SECRET'
	assert_init_untouched
}

@test "trek_init: empty or placeholder OIDC client inputs fail closed" {
	local name value
	for name in OIDC_CLIENT_ID OIDC_CLIENT_SECRET; do
		for value in '' GENERATE CHANGE_ME; do
			run_trek_init "${name}" "${value}"
			assert_failure 1
			assert_output "ERROR: TREK requires a populated ${name}"
			assert_init_untouched
		done
	done
}

@test "trek_init: missing domain or encryption inputs also fail before filesystem changes" {
	local name
	for name in DOMAINNAME ENCRYPTION_KEY DB_ENC_PASSPHRASE; do
		run_trek_init "${name}"
		assert_failure 1
		assert_output "ERROR: TREK requires a populated ${name}"
		assert_init_untouched
	done
}

@test "backup_identity: accepts an existing exact 3134 user and group without recreating them" {
	run_backup_identity true 3134 3134
	assert_success
	assert_output ""
	assert_called id
	assert_not_called addgroup
	assert_not_called adduser
}

@test "backup_identity: creates a missing user and group with exactly 3134" {
	run_backup_identity false 3134 3134
	assert_success
	assert_output ""
	assert_called addgroup
	assert_called adduser
}

@test "backup_identity: rejects either a mismatched UID or a mismatched GID" {
	run_backup_identity true 3133 3134
	assert_failure 1
	assert_output 'ERROR: Invalid TREK backup identity'
	run_backup_identity true 3134 3133
	assert_failure 1
	assert_output 'ERROR: Invalid TREK backup identity'
}

@test "compose_activation: shared Traefik attaches the external trek-frontend network" {
	local traefik="${TREK_REPO_ROOT}/services/traefik/compose.yaml"
	run yq -r '.services.traefik.networks | has("trek-frontend")' "${traefik}"
	assert_success
	assert_output true
	run yq -r '.networks."trek-frontend" | [.name, .external] | join(",")' "${traefik}"
	assert_success
	assert_output 'trek-frontend,true'
	assert_file_not_exists "${TREK_REPO_ROOT}/services/traefik/compose.trek.yaml"
}

@test "compose_activation: the api-trek network is internal, pinned and shared only with Traefik" {
	local bootstrap="${TREK_REPO_ROOT}/services/_bootstrap/compose.yaml"
	local traefik="${TREK_REPO_ROOT}/services/traefik/compose.yaml"
	run yq -o=json -I=0 '.networks."api-trek"' "${bootstrap}"
	assert_success
	assert_output '{"name":"api-trek","driver":"bridge","internal":true,"enable_ipv6":false,"ipam":{"config":[{"subnet":"172.30.100.32/29","ip_range":"172.30.100.32/30"}]}}'
	run yq -r '.services."arr-egress-init".networks | has("api-trek")' "${bootstrap}"
	assert_output true
	run yq -o=json -I=0 '.services.traefik.networks."api-trek"' "${traefik}"
	assert_output '{"ipv4_address":"172.30.100.38","aliases":["dawarich.internal-api","airtrail.internal-api","immich.internal-api"]}'
	run yq -r '.networks."api-trek" | [.name, .external] | join(",")' "${traefik}"
	assert_output 'api-trek,true'
	run grep -rlE '^[[:space:]]+- api-trek([[:space:]]|$)|^[[:space:]]+api-trek:[[:space:]]*$' \
		--include='compose*.yaml' "${TREK_REPO_ROOT}/services"
	assert_success
	run sort <<<"${output}"
	assert_output "${TREK_REPO_ROOT}/services/_bootstrap/compose.yaml
${TREK_REPO_ROOT}/services/traefik/compose.yaml
${TREK_REPO_ROOT}/services/trek/compose.yaml"
}

@test "compose_activation: the unpublished internal-api entrypoint admits exactly the api-* consumer subnets" {
	local config="${TREK_REPO_ROOT}/services/traefik/config"
	run yq -o=json -I=0 '.entryPoints."internal-api"' "${config}/traefik.yml"
	assert_success
	assert_output '{"address":":8446","http":{"middlewares":["internal-api-ipallowlist@file"],"encodedCharacters":{"allowEncodedSlash":false,"allowEncodedBackSlash":false,"allowEncodedNullCharacter":false,"allowEncodedSemicolon":false,"allowEncodedPercent":false,"allowEncodedQuestionMark":false,"allowEncodedHash":false}}}'
	# Routers without explicit entrypoints must not attach to :8446.
	run yq -r '.entryPoints | to_entries | map(select(.value.asDefault == true) | .key) | join(",")' \
		"${config}/traefik.yml"
	assert_output http,https,monitoring,metrics
	# The allowlist is the union of every _bootstrap api-<consumer> subnet,
	# each inside the reserved 172.30.100.32/27 block.
	run yq -r '.http.middlewares."internal-api-ipallowlist".ipAllowList.sourceRange | sort | join(",")' \
		"${config}/rules/middlewares.yml"
	local allowlist="${output}"
	run yq -r '.networks | to_entries | map(select(.key | test("^api-")) | .value.ipam.config[0].subnet) | sort | join(",")' \
		"${TREK_REPO_ROOT}/services/_bootstrap/compose.yaml"
	assert_output "${allowlist}"
	assert_output --regexp '^172\.30\.100\.(32|40|48|56)/29(,172\.30\.100\.(32|40|48|56)/29)*$'
	run yq -r '.services.traefik.ports[] | select(test("8446"))' \
		"${TREK_REPO_ROOT}/services/traefik/compose.yaml"
	assert_output ""
}

@test "compose_activation: every api-* consumer network is IPv4-only" {
	# ClientIP matchers list IPv4 subnets. With IPv6 enabled, a client that
	# prefers the AAAA answer (Dawarich's Ruby client) arrives from an fdd0::
	# address and every router returns 404.
	run yq -r '.networks | to_entries | map(select(.key | test("^api-"))) | map(.key + "=" + (.value.enable_ipv6 | tostring)) | join(",")' \
		"${TREK_REPO_ROOT}/services/_bootstrap/compose.yaml"
	assert_success
	assert_output --regexp '^api-[a-z-]+=false(,api-[a-z-]+=false)*$'
	refute_output --partial '=true'
	refute_output --partial '=null'
}

@test "compose_activation: Traefik access logs keep only safe request headers" {
	run yq -o=json -I=0 '.accessLog.fields.headers' "${TREK_REPO_ROOT}/services/traefik/config/traefik.yml"
	assert_success
	assert_output '{"names":{"User-Agent":"keep","Authorization":"drop","Content-Type":"keep"}}'
	run yq -r '.entryPoints."internal-api".observability // "default"' \
		"${TREK_REPO_ROOT}/services/traefik/config/traefik.yml"
	assert_output default
}

@test "compose_activation: the Dawarich router for TREK is GET-only on six read paths from api-trek" {
	local dawarich="${TREK_REPO_ROOT}/services/dawarich/compose.yaml"
	local prefix='traefik.http.routers.dawarich-api-trek.'
	run yq -r ".services.dawarich.labels[] | select(test(\"^${prefix}rule=\"))" "${dawarich}"
	assert_success
	assert_output "${prefix}rule=Host(\`dawarich.internal-api\`) && ClientIP(\`172.30.100.32/29\`) && Method(\`GET\`) && (Path(\`/api/v1/users/me\`) || Path(\`/api/v1/visits\`) || Path(\`/api/v1/tracks\`) || Path(\`/api/v1/points\`) || Path(\`/api/v1/countries/visited_cities\`) || Path(\`/api/v1/locations\`))"
	run yq -r ".services.dawarich.labels[] | select(test(\"^${prefix}(entrypoints|middlewares|service|observability)\"))" "${dawarich}"
	assert_output "${prefix}entrypoints=internal-api
${prefix}middlewares=chain-internal-api-dawarich@file,dawarich-internal-api-host
${prefix}service=dawarich
${prefix}observability.accesslogs=true
${prefix}observability.metrics=true"
	run yq -r '.services.dawarich.labels[] | select(test("^traefik.http.middlewares.dawarich-internal-api-host."))' "${dawarich}"
	assert_output 'traefik.http.middlewares.dawarich-internal-api-host.headers.customrequestheaders.Host=dawarich.${DOMAINNAME}
traefik.http.middlewares.dawarich-internal-api-host.headers.customrequestheaders.X-Forwarded-Host=dawarich.${DOMAINNAME}'
	run yq -r '.http.middlewares."chain-internal-api-dawarich".chain.middlewares | join(",")' \
		"${TREK_REPO_ROOT}/services/traefik/config/rules/middlewares-chains.yml"
	assert_output 'middlewares-encoded-characters,middlewares-strip-identity-headers,middlewares-rate-limit,middlewares-dawarich-secure-headers'
	run yq -r '.["x-dawarich-environment"].APPLICATION_HOSTS' "${dawarich}"
	assert_output 'dawarich.${DOMAINNAME}'
}

@test "compose_activation: the Immich router for TREK is read-only on TREK's exact paths from api-trek" {
	local immich="${TREK_REPO_ROOT}/services/immich/compose.yaml"
	local prefix='traefik.http.routers.immich-api-trek.'
	local uuid='[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
	run yq -r ".services.\"immich-server\".labels[] | select(test(\"^${prefix}rule=\"))" "${immich}"
	assert_success
	# GET reads plus POST metadata search; TREK's opt-in POST /api/assets upload is excluded.
	assert_output "${prefix}rule=Host(\`immich.internal-api\`) && ClientIP(\`172.30.100.32/29\`) && ((Method(\`GET\`) && (Path(\`/api/users/me\`) || Path(\`/api/timeline/buckets\`) || Path(\`/api/albums\`) || PathRegexp(\`^/api/albums/${uuid}\$\`) || PathRegexp(\`^/api/assets/${uuid}(/thumbnail|/original|/video/playback)?\$\`))) || (Method(\`POST\`) && Path(\`/api/search/metadata\`)))"
	run yq -r ".services.\"immich-server\".labels[] | select(test(\"^${prefix}(entrypoints|middlewares|service|observability)\"))" "${immich}"
	assert_output "${prefix}entrypoints=internal-api
${prefix}middlewares=chain-internal-api-immich@file
${prefix}service=immich
${prefix}observability.accesslogs=true
${prefix}observability.metrics=true"
	# Immich does not check Host, so no immich-internal-api-host rewrite exists.
	run yq -r '.services."immich-server".labels[] | select(test("^traefik.http.middlewares.immich-internal-api-host."))' "${immich}"
	assert_output ""
	run yq -r '.http.middlewares."chain-internal-api-immich".chain.middlewares | join(",")' \
		"${TREK_REPO_ROOT}/services/traefik/config/rules/middlewares-chains.yml"
	assert_output 'middlewares-encoded-characters,middlewares-strip-identity-headers,middlewares-rate-limit-loose,middlewares-immich-secure-headers'
}

@test "compose_activation: Unbound resolves only trek.DOMAINNAME to svlnas" {
	run grep -hiE '(^|[^a-z0-9])trek([^a-z0-9]|$)' \
		"${TREK_REPO_ROOT}/services/adguard/config/unbound/conf.d/a-records.conf"
	assert_success
	assert_output '    local-data: "trek.${DOMAINNAME} A ${IP_SVLNAS}"'
}

@test "compose_activation: TrueNAS registry enrolls the reserved TREK identity only" {
	run yq -o=json -I=0 '.apps.trek' "${TREK_REPO_ROOT}/truenas-apps.json"
	assert_success
	assert_output '{"account_name":"svc-app-trek","account_id":3134,"admin_group_member":false}'
	run yq -r '[.apps[] | select(.account_id == 3134)] | length' "${TREK_REPO_ROOT}/truenas-apps.json"
	assert_success
	assert_output 1
	run yq -r '.servers[].apps // [] | .[] | select(. == "trek")' "${TREK_REPO_ROOT}/servers.yaml"
	assert_success
	assert_output ""
}
