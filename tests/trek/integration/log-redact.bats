#!/usr/bin/env bats
# Offline: TREK's log redaction (services/trek/config/log-redact.sed) and the
# compose command that pipes the app through it. A stub stands in for node; no
# image, daemon or production data. Needs GNU sed, setsid and ps.
# shellcheck disable=SC2016

load '../helpers/common'

setup() {
	trek_setup
	REDACT_SED="${TREK_REPO_ROOT}/services/trek/config/log-redact.sed"
	STUB_BIN="${BATS_TEST_TMPDIR}/bin"
	mkdir -p "${STUB_BIN}"
}

teardown() {
	# A pipeline the SIGTERM test spawned must never outlive it, even when an
	# assertion fails before the test signals it.
	if [ -n "${SPAWNED_PGID:-}" ]; then
		kill -KILL -- "-${SPAWNED_PGID}" 2>/dev/null || true
		wait "${SPAWNED_PGID}" 2>/dev/null || true
	fi
	trek_teardown
}

redact() {
	run sed -u -E -f "${REDACT_SED}" <<<"$1"
	assert_success
}

# The compose command script, reading the tracked sed file from the repository.
trek_command_script() {
	local script
	script="$(yq -r '.services.trek.command[2]' "${TREK_COMPOSE}")" || return 1
	printf '%s\n' "${script//\/etc\/trek-log-redact.sed/${REDACT_SED}}"
}

# write_node_stub BODY: a fake node on PATH that runs BODY with bash.
write_node_stub() {
	printf '#!/usr/bin/env bash\n%s\n' "$1" >"${STUB_BIN}/node"
	chmod +x "${STUB_BIN}/node"
}

@test "log redaction: path tokens become [REDACTED] and the rest of the line is kept" {
	redact $'\e[33m[WARN]\e[0m 2026-12-30T21:00:00.000Z [http 1b9d2c3e] GET /api/auth/invite/0123456789abcdef0123456789abcdef 429 3ms ip=192.0.2.10'
	assert_output $'\e[33m[WARN]\e[0m 2026-12-30T21:00:00.000Z [http 1b9d2c3e] GET /api/auth/invite/[REDACTED] 429 3ms ip=192.0.2.10'

	redact '[WARN] 2026-12-30T21:00:00.000Z GET /api/feed/trip/4f6c2a1e-9b8d-4c3a-8f7e-0a1b2c3d4e5f.ics 404 2ms ip=192.0.2.10'
	assert_output '[WARN] 2026-12-30T21:00:00.000Z GET /api/feed/trip/[REDACTED].ics 404 2ms ip=192.0.2.10'

	redact 'GET /api/shared/Ab-Cd_Ef0123456789GhIjKlMnOpQrStUv/place-photo/12/bytes 404 4ms ip=192.0.2.10'
	assert_output 'GET /api/shared/[REDACTED]/place-photo/12/bytes 404 4ms ip=192.0.2.10'

	redact 'POST /api/doc-sync/Ab-Cd_Ef0123456789GhIjKlMnOpQrStUv/0123456789abcdef0123456789abcdef 500 9ms ip=192.0.2.10'
	assert_output 'POST /api/doc-sync/[REDACTED]/[REDACTED] 500 9ms ip=192.0.2.10'

	# TREK logs the raw path, so a percent-encoded octet must not split a token.
	redact 'GET /api/auth/invite/0123456789abcde%660123456789abcdef 404 2ms ip=192.0.2.10'
	assert_output 'GET /api/auth/invite/[REDACTED] 404 2ms ip=192.0.2.10'
	redact 'GET /api/shared/%41%42%43%44%45%46%47%48%49%4A%4B%4C%4D%4E%4F%50%51%52%53%54%55%56%57%58%59%5A%61%62%63%64%65%66 404 2ms ip=x'
	assert_output 'GET /api/shared/[REDACTED] 404 2ms ip=x'

	# Punctuation after a token must not shield it.
	redact 'GET /api/auth/invite/0123456789abcdef0123456789abcdef;extra 404 2ms ip=x'
	assert_output 'GET /api/auth/invite/[REDACTED];extra 404 2ms ip=x'
	redact 'link (https://trek.example.invalid/api/shared/Ab-Cd_Ef0123456789GhIjKlMnOpQrStUv) failed'
	assert_output 'link (https://trek.example.invalid/api/shared/[REDACTED]) failed'
	redact 'GET /api/feed/user/4f6c2a1e-9b8d-4c3a-8f7e-0a1b2c3d4e5f.ics~,x 404 2ms ip=x'
	assert_output 'GET /api/feed/user/[REDACTED].ics~,x 404 2ms ip=x'
}

@test "log redaction: query strings, bearer credentials and TREK token formats" {
	redact 'OIDC callback failed for https://trek.example.invalid/api/auth/oidc/callback?code=abc&state=def'
	assert_output 'OIDC callback failed for https://trek.example.invalid/api/auth/oidc/callback?[REDACTED]'

	redact 'upstream said: Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.e30.sig rejected'
	assert_output 'upstream said: Authorization: Bearer [REDACTED] rejected'

	redact 'token trek_0123456789abcdef0123456789abcdef0123456789abcdef and trekoa_00112233445566778899aabbccddeeff'
	assert_output 'token trek_[REDACTED] and trekoa_[REDACTED]'
}

@test "log redaction: ordinary paths, asset names and stack frames are unchanged" {
	local line
	for line in \
		'[WARN] 2026-12-30T21:00:00.000Z [http 1b9d2c3e] GET /api/trips/42/places/7 404 5ms ip=192.0.2.10' \
		'GET /assets/index-DkF3a9Bx.js 404 1ms ip=192.0.2.10' \
		'    at Layer.handle [as handle_request] (/app/server/node_modules/express/lib/router/layer.js:95:5)' \
		'    at async NestApplication.callInitHook (/app/node_modules/@nestjs/core/nest-application-context.js:245:13)' \
		'[INFO] 2026-12-30T21:00:00.000Z Server listening on port 3000' \
		'Is this a question? yes'; do
		redact "${line}"
		assert_output "${line}"
	done
}

@test "compose: the app pipes its output through the tracked script, mounted read-only" {
	assert_compose_value '.services.trek.command[0:2] | join(",")' 'bash,-c'
	assert_compose_value '.services.trek.volumes[] | select(test("log-redact"))' \
		'./config/log-redact.sed:/etc/trek-log-redact.sed:ro'
	run trek_command_script
	assert_success
	assert_line 'set -o pipefail'
	assert_line --partial 'exec sed -u -E -f '
	# dccd recreates the app when the startup-loaded rules change.
	assert_compose_value '.services.trek.labels[] | select(test("^config.sha256="))' 'config.sha256=${CONFIG_HASH:-}'
	assert_compose_value '[.services[].labels[]? | select(test("^config.watch="))] | join(",")' 'config.watch=config'
}

@test "pipeline: output is redacted and node's exit status becomes the container's" {
	local script
	script="$(trek_command_script)"
	write_node_stub 'echo "[WARN] GET /api/auth/invite/0123456789abcdef0123456789abcdef 429 1ms ip=x" >&2; exit 3'

	run env PATH="${STUB_BIN}:${PATH}" bash -c "${script}"
	assert_failure 3
	assert_output '[WARN] GET /api/auth/invite/[REDACTED] 429 1ms ip=x'
}

@test "pipeline: SIGTERM to the process group lets node finish and sed flush its last lines" {
	local script out pid rc=0 i
	script="$(trek_command_script)"
	out="${BATS_TEST_TMPDIR}/out"
	# Like TREK: handle SIGTERM, log while shutting down, then exit 0. The stub's
	# stderr is discarded only to hide its own sleep's job report.
	write_node_stub 'exec 2>/dev/null
trap '\''sleep 0.3; echo "GET /api/auth/invite/0123456789abcdef0123456789abcdef 429 1ms ip=x"; echo "shutdown complete"; exit 0'\'' TERM
echo ready
while :; do sleep 0.1; done'

	# dumb-init runs its child in a new session and signals that process group.
	# No inherited Bats descriptors, so a stray pipeline cannot hold the suite open.
	PATH="${STUB_BIN}:${PATH}" setsid bash -c "${script}" >"${out}" 2>&1 </dev/null 3>&- &
	pid=$!
	SPAWNED_PGID="${pid}"
	for i in $(seq 50); do
		grep -qs '^ready$' "${out}" && break
		sleep 0.1
	done
	assert_file_contains "${out}" '^ready$'
	assert_equal "$(ps -o pgid= -p "${pid}" | tr -d ' ')" "${pid}"

	kill -TERM -- "-${pid}"
	# Deadline: the shutdown must finish within 10 seconds.
	for i in $(seq 100); do
		kill -0 "${pid}" 2>/dev/null || break
		sleep 0.1
	done
	run kill -0 "${pid}"
	assert_failure
	wait "${pid}" || rc=$?
	SPAWNED_PGID=
	assert_equal "${rc}" 0
	run cat "${out}"
	assert_output "$(printf '%s\n' ready 'GET /api/auth/invite/[REDACTED] 429 1ms ip=x' 'shutdown complete')"
}

@test "pipeline: node killed by a signal still fails the container" {
	local script
	script="$(trek_command_script)"
	write_node_stub 'echo "about to crash"; kill -KILL $$'

	run env PATH="${STUB_BIN}:${PATH}" bash -c "${script}"
	assert_failure 137
	# bash adds its own job report ("Killed" and the command line) after the
	# redacted output; it carries no log content.
	assert_line --index 0 'about to crash'
	assert_line --partial 'Killed'
}
