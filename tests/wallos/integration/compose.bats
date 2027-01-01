#!/usr/bin/env bats
# Offline checks of the tracked Wallos stack: Compose model, init with
# synthetic secrets and stubbed commands, and the scheduler in start.sh.
# No daemon, network or secret store.
# shellcheck disable=SC2016

setup_file() {
	command -v yq >/dev/null || {
		printf 'Required tool missing: yq\n' >&2
		return 1
	}
}

setup() {
	load '../../libs/bats-support/load'
	load '../../libs/bats-assert/load'

	REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../../.." && pwd)"
	COMPOSE="${REPO_ROOT}/services/wallos/compose.yaml"
	CONFIG="${REPO_ROOT}/services/wallos/config"
	START_SH="${CONFIG}/wallos/start.sh"
	CRONTAB="${REPO_ROOT}/tests/wallos/fixtures/cronjobs-v6.3.1"
	TEST_ROOT="$(mktemp -d "${BATS_TMPDIR}/wallos-test.XXXXXX")"
}

teardown() {
	rm -rf -- "${TEST_ROOT}"
}

assert_compose_value() {
	run yq -r "${1}" "${COMPOSE}"
	assert_success
	assert_output "${2}"
}

# Runs a start.sh function in bash after sourcing the script without its
# main program. The image runs it with BusyBox ash.
start_fn() {
	run bash -c 'WALLOS_START_SOURCE_ONLY=1 . "$1" && crontab="$2" && shift 2 && "$@"' \
		_ "${START_SH}" "${CRONTAB}" "$@"
}

# Runs the init command with synthetic secrets; NAME=value arguments override
# them. mkdir, chown and chmod are stubs that only record their arguments.
run_init() {
	local command name
	command="$(yq -r '.services."wallos-init".command[2]' "${COMPOSE}")"
	mkdir -p "${TEST_ROOT}/bin"
	for name in mkdir chown chmod; do
		printf '#!/bin/sh\nprintf "%%s %%s\\n" "${0##*/}" "$*" >>"%s/calls"\n' "${TEST_ROOT}" >"${TEST_ROOT}/bin/${name}"
		chmod +x "${TEST_ROOT}/bin/${name}"
	done
	run env -i PATH="${TEST_ROOT}/bin:${PATH}" \
		DOMAINNAME=synthetic-wallos.invalid \
		WALLOS_OIDC_CLIENT_ID=synthetic-client-id \
		WALLOS_OIDC_CLIENT_SECRET=synthetic-client-secret \
		DB_ENC_PASSPHRASE=synthetic-passphrase \
		"$@" sh -ec "${command//\$\$/\$}"
}

@test "compose: every service is pinned, bounded and blocks privilege escalation" {
	local service image pids mem nnp checked=0
	local image_re='^[a-z0-9-]+([.][a-z0-9-]+)+/[a-z0-9._/-]+:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}$'
	local mem_re='^([0-9]+[kmg]|[$][{][A-Z_]+:-[0-9]+[kmg][}])$'
	while read -r service image pids mem nnp; do
		checked=$((checked + 1))
		[[ "${image}" =~ ${image_re} ]] || fail "${service}: image '${image}' is not registry/name:tag@sha256"
		[[ "${mem}" =~ ${mem_re} ]] || fail "${service}: mem_limit '${mem}' has no size default"
		[[ "${pids}" =~ ^[0-9]+$ ]] && ((pids <= 100)) || fail "${service}: pids_limit '${pids}'"
		[ "${nnp}" = 1 ] || fail "${service}: no-new-privileges=true missing"
	done < <(yq -r '.services | to_entries[] | [.key, (.value.image // "unset"),
		((.value.pids_limit // "unset") | tostring), ((.value.mem_limit // "unset") | tostring),
		((.value.security_opt // []) | map(select(. == "no-new-privileges=true")) | length | tostring)] | join(" ")' \
		"${COMPOSE}")
	assert_equal "${checked}" 4
	# Only the s6-overlay backup keeps a writable root; nothing publishes ports.
	assert_compose_value '[.services | to_entries[] | select(.value.read_only != true) | .key] | join(",")' wallos-db-backup
	assert_compose_value '[.services | to_entries[] | select(((.value.cap_drop // []) | join(",")) != "ALL") | .key] | length' 0
	assert_compose_value '[.services | to_entries[] | select((.value | has("ports")) or .value.privileged == true) | .key] | length' 0
}

@test "compose: Wallos runs as 3145 without capabilities through the tracked start script" {
	assert_compose_value '.services.wallos.user' '3145:3145'
	assert_compose_value '.services.wallos | has("cap_add")' false
	assert_compose_value '.services.wallos.command | join(" ")' 'sh /wallos-config/start.sh'
	assert_compose_value '.services.wallos.volumes | join(",")' \
		'./data/db:/var/www/html/db,./data/logos:/var/www/html/images/uploads/logos,./config/wallos:/wallos-config:ro'
	assert_compose_value '.services.wallos.tmpfs | join(",")' \
		'/tmp:size=128m,mode=1777,/var/www/html/.tmp:size=128m,uid=3145,gid=3145,mode=0700'
	assert_compose_value '[.services[] | (.volumes // []) | .[] | select(test("^[.]/config") and (test(":ro$") | not))] | length' 0
	assert_compose_value '.services.wallos.depends_on."wallos-init".condition' service_completed_successfully
	assert_compose_value '.services.wallos.healthcheck.test | join(" ")' \
		'CMD curl -fsS -o /dev/null http://127.0.0.1:8080/health.php'
}

@test "compose: Pocket ID sign-in keys accounts on email and never creates one" {
	assert_compose_value '.services.wallos.environment.OIDC_ISSUER' 'https://id.${DOMAINNAME}'
	assert_compose_value '.services.wallos.environment.OIDC_REDIRECT_URL' 'https://wallos.${DOMAINNAME}/index.php'
	assert_compose_value '.services.wallos.environment.OIDC_LOGOUT_URL' 'https://id.${DOMAINNAME}/api/oidc/end-session'
	assert_compose_value '.services.wallos.environment.OIDC_USER_IDENTIFIER' email
	assert_compose_value '.services.wallos.environment.OIDC_AUTO_CREATE_USER' false
	assert_compose_value '.services.wallos.environment.OIDC_DISABLE_PASSWORD_LOGIN' true
	assert_compose_value '.services.wallos.environment.OIDC_REQUIRE_EMAIL_VERIFIED' true
	assert_compose_value '.services.wallos.environment.SSRF_ALLOWLIST' 'id.${DOMAINNAME}'
	assert_compose_value '.services.wallos.labels[] | select(test("routers.wallos-rtr.middlewares="))' \
		'traefik.http.routers.wallos-rtr.middlewares=chain-auth@file'
}

@test "compose: Wallos leaves only through the proxy, which alone reaches the outbound bridge" {
	assert_compose_value '[.networks | to_entries[] | select(.value.internal == true) | .key] | sort | join(",")' \
		'wallos-egress,wallos-frontend'
	assert_compose_value '[.networks | to_entries[] | select(.value.enable_ipv6 != false) | .key] | length' 0
	assert_compose_value '.services.wallos.networks | join(",")' 'wallos-frontend,wallos-egress'
	assert_compose_value '.services."wallos-egress-proxy".networks | join(",")' 'wallos-egress,wallos-proxy-out'
	assert_compose_value '[.services | to_entries[] | select(.value.network_mode == "none") | .key] | sort | join(",")' \
		'wallos-db-backup,wallos-init'
	# Wallos reads only the lowercase names; the issuer goes through Traefik.
	assert_compose_value '.services.wallos.environment.https_proxy' 'http://wallos-egress-proxy:3128'
	assert_compose_value '.services.wallos.environment.no_proxy' 'localhost,127.0.0.1,id.${DOMAINNAME}'
	assert_compose_value '.services.wallos.environment | has("HTTPS_PROXY") or has("HTTP_PROXY")' false
	run grep -E '^acl wallos_sites dstdomain ' "${CONFIG}/squid/squid.conf"
	assert_output $'acl wallos_sites dstdomain api.frankfurter.dev\nacl wallos_sites dstdomain cdn.jsdelivr.net raw.githubusercontent.com'
}

@test "compose: Traefik joins wallos-frontend with the Pocket ID alias" {
	run yq -r '.services.traefik.networks."wallos-frontend".aliases | join(",")' \
		"${REPO_ROOT}/services/traefik/compose.yaml"
	assert_success
	assert_output 'id.${DOMAINNAME}'
	run yq -r '.networks."wallos-frontend" | [.name, .external] | join(",")' "${REPO_ROOT}/services/traefik/compose.yaml"
	assert_output 'wallos-frontend,true'
}

@test "compose: the backup writes encrypted, checksummed one-shot dumps from a read-only source" {
	assert_compose_value '.services."wallos-db-backup".container_name' wallos-db-backup
	assert_compose_value '.services."wallos-db-backup".environment | [.MODE, .MANUAL_RUN_FOREVER, .DEFAULT_COMPRESSION,
		.DEFAULT_CHECKSUM, .DEFAULT_ENCRYPT, .DEFAULT_CLEANUP_TIME, .DB01_TYPE, .DB01_HOST] | join(",")' \
		'MANUAL,FALSE,ZSTD,SHA1,TRUE,2880,sqlite3,/wallos-data/wallos.db'
	assert_compose_value '.services."wallos-db-backup".environment.DEFAULT_ENCRYPT_PASSPHRASE' '${DB_ENC_PASSPHRASE:-}'
	assert_compose_value '.services."wallos-db-backup".volumes | join(",")' \
		'./data/db:/wallos-data:ro,./backups/db-backup:/backup'
	assert_compose_value '.services."wallos-db-backup".labels | join(",")' 'dccd.backup-jobs=01'
	assert_compose_value '.services."wallos-db-backup".environment.CONTAINER_INIT_PRE_COMMAND | (test("addgroup -g 3145 ") and test("adduser -D -H -u 3145 "))' true
}

@test "wallos-init: synthetic secrets create and chown only the runtime paths" {
	assert_compose_value '.services."wallos-init".volumes | join(",")' './data:/data'
	run_init
	assert_success
	run cat "${TEST_ROOT}/calls"
	assert_output $'mkdir -p /data/db /data/logos/avatars\nchown -R 3145:3145 /data/db /data/logos\nchmod -R u=rwX,g=rwX,o= /data/db /data/logos'
}

@test "wallos-init: an empty, CHANGE_ME or GENERATE secret stops before any change" {
	local name value
	for name in DOMAINNAME WALLOS_OIDC_CLIENT_ID WALLOS_OIDC_CLIENT_SECRET DB_ENC_PASSPHRASE; do
		for value in '' CHANGE_ME GENERATE; do
			run_init "${name}=${value}"
			assert_failure 1
			assert_output "ERROR: Wallos requires a populated ${name}"
			[ ! -e "${TEST_ROOT}/calls" ] || fail "${name}=${value} reached a filesystem change"
		done
	done
}

@test "nginx and PHP-FPM: upstream deny rules, port 8080, FastCGI on loopback only" {
	local conf="${CONFIG}/wallos/nginx.conf"
	run grep -cE '^\s*location (~\* \\\.\(db\|db-journal\|db-wal\|db-shm\|sqlite\|sqlite3\)\$|~\* images/uploads/logos/\.\*\\\.php\$|\^~ /db/|\^~ /\.tmp/|~\* \^/includes/\.\*\\\.php\$) \{' "${conf}"
	assert_output 5
	run grep -E '^\s*(listen|user|access_log|pid)\s' "${conf}"
	assert_output --regexp $'^\\s*pid\\s+/tmp/nginx.pid;\n\\s*access_log\\s+off;\n\\s*listen\\s+8080;$'
	run grep -c 'fastcgi_pass   127.0.0.1:9000;' "${conf}"
	assert_output 2
	# The body limit must fit nginx's buffer and PHP's copy on the 128m /tmp.
	run grep -E '^\s*client_max_body_size ' "${conf}"
	assert_output --regexp '^\s*client_max_body_size 48M;$'
	run grep -E '^listen' "${CONFIG}/wallos/php-fpm.conf"
	assert_output 'listen = 127.0.0.1:9000'
}

@test "start.sh: field_matches supports *, values, ranges, lists and steps" {
	local case value field low high expected
	for case in '5 * 0 59 0' '0 0 0 59 0' '7 1-9 0 59 0' '9 3,9 0 59 0' '4 */2 0 59 0' '5 */2 0 59 1' \
		'18 */6 0 23 0' '13 1-20/3 0 59 0' '14 1-20/3 0 59 1' '9 01-09 0 59 0' '8 08 0 59 0' '09 9 0 59 0' '45 30/15 0 59 0'; do
		read -r value field low high expected <<<"${case}"
		start_fn field_matches "${value}" "${field}" "${low}" "${high}"
		[ "${status}" -eq "${expected}" ] ||
			fail "field_matches ${value} '${field}' ${low} ${high}: status ${status}, expected ${expected}"
	done
	for case in 'mon' '@daily' '1-' '*/0' '60' '5/x' '?' 'L' '0,mon' '1,,2' '0,60'; do
		start_fn field_matches 0 "${case}" 0 59
		[ "${status}" -eq 2 ] || fail "'${case}' must be rejected at minute 0, got ${status}"
		start_fn field_matches 1 "${case}" 0 59
		[ "${status}" -eq 2 ] || fail "'${case}' must be rejected, got ${status}"
	done
}

@test "start.sh: schedule_due follows cron, including either-day matching" {
	# minute hour day month weekday, then now: minute hour day month weekday
	start_fn schedule_due 0 9 '*' '*' '*' 00 09 20 12 0
	assert_success
	start_fn schedule_due 0 9 '*' '*' '*' 01 09 20 12 0
	assert_failure 1
	start_fn schedule_due 30 1 '*' '*' 1 30 01 21 12 1
	assert_success
	start_fn schedule_due 30 1 '*' '*' 1 30 01 22 12 2
	assert_failure 1
	start_fn schedule_due 0 4 1 '*' '*' 00 04 01 01 4
	assert_success
	start_fn schedule_due 0 4 1 '*' 1 00 04 07 01 1
	assert_success
	start_fn schedule_due 0 4 1 '*' 1 00 04 07 01 3
	assert_failure 1
	start_fn schedule_due 0 4 L '*' '*' 00 04 07 01 3
	assert_failure 2
}

@test "start.sh: the Wallos v6.3.1 crontab validates and loses its log redirects" {
	start_fn each_job validate_job
	assert_success
	assert_line "wallos-start: scheduled '*/2 * * * *' sendverificationemails.php"
	assert_line "wallos-start: scheduled '0 4 1 * *' generaterecommendations.php monthly"
	assert_line 'wallos-start: skipping checkforupdates.php: it cannot reach api.github.com'
	assert_equal "$(grep -c '^wallos-start: scheduled ' <<<"${output}")" 10
	refute_output --partial /var/log/cron
}

@test "start.sh: a last line without a newline is still read" {
	printf '0 1 * * * timeout 300 /usr/local/bin/php /var/www/html/endpoints/cronjobs/updatenextpayment.php' \
		>"${TEST_ROOT}/cronjobs"
	CRONTAB="${TEST_ROOT}/cronjobs"
	start_fn each_job validate_job
	assert_success
	assert_output "wallos-start: scheduled '0 1 * * *' updatenextpayment.php"
}

@test "start.sh: an unexpected job or schedule stops the container" {
	local line
	for line in '0 1 * * * /bin/sh -c id' \
		'0 1 * * * timeout 300 /usr/local/bin/php /tmp/x.php' \
		'0 1 * * * timeout 300 /usr/local/bin/php /var/www/html/endpoints/cronjobs/a.php; id' \
		'@daily timeout 300 /usr/local/bin/php /var/www/html/endpoints/cronjobs/a.php' \
		'0 1 * * mon timeout 300 /usr/local/bin/php /var/www/html/endpoints/cronjobs/a.php'; do
		printf '%s\n' "${line}" >"${TEST_ROOT}/cronjobs"
		CRONTAB="${TEST_ROOT}/cronjobs"
		start_fn each_job validate_job
		assert_failure
		assert_output --partial 'wallos-start: '
	done
}

@test "start.sh: the setup token never reaches the log" {
	run grep -F 's#^\(Setup token for database restore:\).*#\1 [not logged; read db/setup_token.db]#' "${START_SH}"
	assert_success
	run sed 's#^\(Setup token for database restore:\).*#\1 [not logged; read db/setup_token.db]#' \
		<<<'Setup token for database restore: 0123456789abcdef'
	assert_output 'Setup token for database restore: [not logged; read db/setup_token.db]'
}
