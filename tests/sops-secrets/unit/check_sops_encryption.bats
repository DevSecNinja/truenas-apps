#!/usr/bin/env bats
# Structural hook contract: synthetic files, real grep, no SOPS execution.

load '../../libs/bats-support/load'
load '../../libs/bats-assert/load'
load '../../libs/bats-file/load'

setup_file() {
	command -v grep || return 1
}

setup() {
	CHECK_SCRIPT="${BATS_TEST_DIRNAME}/../../../scripts/check-sops-encryption.sh"
	TEST_ROOT="$(mktemp -d "${BATS_TMPDIR}/dccd-test.XXXXXX")"
	MARKED="${TEST_ROOT}/marked.env"
	SPACED="${TEST_ROOT}/second marked.env"
	UNMARKED="${TEST_ROOT}/unmarked file.env"
	assert_file_exists "${CHECK_SCRIPT}"
	printf '%s\n' '#ENC[AES256_GCM,data:Y29tbWVudA==,iv:eA==,tag:eA==,type:comment]' \
		'FIRST=ENC[AES256_GCM,data:bW9jaw==,iv:bW9jaw==,tag:bW9jaw==,type:str]' \
		'OPTIONAL=' \
		'' \
		'#' \
		'sops_age__list_0__map_enc=-----BEGIN AGE ENCRYPTED FILE-----\\nbW9jaw==\\n-----END AGE ENCRYPTED FILE-----\\n' \
		'sops_age__list_0__map_recipient=age1example' \
		'sops_lastmodified=2026-01-01T00:00:00Z' \
		'sops_mac=ENC[AES256_GCM,data:bW9jaw==,iv:bW9jaw==,tag:bW9jaw==,type:str]' \
		'sops_version=3.13.3' >"${MARKED}"
	cp -- "${MARKED}" "${SPACED}"
	printf '%s\n' 'NOTE=synthetic-content-must-not-appear' \
		'not_sops_mac=synthetic-not-a-line-prefix' >"${UNMARKED}"
}

write_with_line() {
	local target="$1" line="$2"
	{
		printf '%s\n' "${line}"
		cat -- "${MARKED}"
	} >"${target}"
}

teardown() {
	rm -rf -- "${TEST_ROOT}"
}

@test "check_sops_encryption: accepts multiple marked files including a spaced path" {
	assert_file_exists "${MARKED}"
	assert_file_exists "${SPACED}"
	run bash "${CHECK_SCRIPT}" "${MARKED}" "${SPACED}"
	assert_success
	assert_output ""
}

@test "check_sops_encryption: missing line-start marker fails without printing file content" {
	assert_file_exists "${UNMARKED}"
	run bash "${CHECK_SCRIPT}" "${UNMARKED}"
	assert_failure 1
	assert_output "ERROR: ${UNMARKED} is not SOPS-encrypted"
	refute_output --partial 'synthetic-content-must-not-appear'
	refute_output --partial 'synthetic-not-a-line-prefix'
}

@test "check_sops_encryption: a later invalid file fails after valid marked files" {
	run bash "${CHECK_SCRIPT}" "${MARKED}" "${SPACED}" "${UNMARKED}"
	assert_failure 1
	assert_output "ERROR: ${UNMARKED} is not SOPS-encrypted"
	refute_output --partial 'synthetic-content-must-not-appear'
}

@test "check_sops_encryption: absent files and no arguments fail closed" {
	local missing="${TEST_ROOT}/absent file.env"
	assert_file_not_exists "${missing}"
	run bash "${CHECK_SCRIPT}" "${missing}"
	assert_failure 1
	assert_line "ERROR: ${missing} is not SOPS-encrypted"

	run bash "${CHECK_SCRIPT}"
	assert_failure 1
	assert_output 'ERROR: provide at least one encrypted dotenv file'
}

@test "check_sops_encryption: plaintext beside valid metadata fails without printing the value" {
	local leaked="${TEST_ROOT}/secret.svlazext.sops.env"
	write_with_line "${leaked}" 'API_TOKEN=synthetic-plaintext-must-not-appear'
	run bash "${CHECK_SCRIPT}" "${MARKED}" "${leaked}"
	assert_failure 1
	assert_output "ERROR: ${leaked} line 1 (API_TOKEN) has an unencrypted value"
	refute_output --partial 'synthetic-plaintext-must-not-appear'
}

@test "check_sops_encryption: partial ENC prefixes and CRLF plaintext are rejected" {
	local leaked="${TEST_ROOT}/partial.env" line
	for line in 'TOKEN=ENC[AES256_GCM,unterminated' 'TOKEN=xENC[AES256_GCM,data:x]' $'TOKEN=plain\r'; do
		write_with_line "${leaked}" "${line}"
		run bash "${CHECK_SCRIPT}" "${leaked}"
		assert_failure 1
		assert_output "ERROR: ${leaked} line 1 (TOKEN) has an unencrypted value"
	done
}

@test "check_sops_encryption: non-assignment lines and missing version fail closed" {
	local broken="${TEST_ROOT}/broken.env"
	write_with_line "${broken}" 'export TOKEN=synthetic-plaintext-must-not-appear'
	run bash "${CHECK_SCRIPT}" "${broken}"
	assert_failure 1
	assert_output "ERROR: ${broken} line 1 is not a dotenv assignment"
	refute_output --partial 'synthetic-plaintext-must-not-appear'

	grep -v '^sops_version=' "${MARKED}" >"${broken}"
	run bash "${CHECK_SCRIPT}" "${broken}"
	assert_failure 1
	assert_output "ERROR: ${broken} is not SOPS-encrypted"
}

@test "check_sops_encryption: plaintext comments fail without printing their text" {
	local leaked="${TEST_ROOT}/comment.env" line
	for line in '# API_TOKEN=synthetic-plaintext-must-not-appear' '#synthetic-plaintext-must-not-appear'; do
		write_with_line "${leaked}" "${line}"
		run bash "${CHECK_SCRIPT}" "${leaked}"
		assert_failure 1
		assert_output "ERROR: ${leaked} line 1 has an unencrypted comment"
		refute_output --partial 'synthetic-plaintext-must-not-appear'
	done
}

@test "check_sops_encryption: unrecognized sops_ keys must hold encrypted values" {
	local leaked="${TEST_ROOT}/meta.env"
	write_with_line "${leaked}" 'sops_backup_password=synthetic-plaintext-must-not-appear'
	run bash "${CHECK_SCRIPT}" "${leaked}"
	assert_failure 1
	assert_output "ERROR: ${leaked} line 1 (sops_backup_password) has an unencrypted value"
	refute_output --partial 'synthetic-plaintext-must-not-appear'
}
