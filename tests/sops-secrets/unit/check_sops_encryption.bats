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
	printf '%s\n' '#ENC[AES256_GCM,data:Y29tbWVudA==,iv:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=,tag:AAAAAAAAAAAAAAAAAAAAAA==,type:comment]' \
		'FIRST=ENC[AES256_GCM,data:bW9jaw==,iv:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=,tag:AAAAAAAAAAAAAAAAAAAAAA==,type:str]' \
		'OPTIONAL=' \
		'' \
		'#' \
		'sops_age__list_0__map_enc=-----BEGIN AGE ENCRYPTED FILE-----\nbW9jaw==\n-----END AGE ENCRYPTED FILE-----\n' \
		'sops_age__list_0__map_recipient=age1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq' \
		'sops_lastmodified=2026-01-01T00:00:00Z' \
		'sops_mac=ENC[AES256_GCM,data:bW9jaw==,iv:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=,tag:AAAAAAAAAAAAAAAAAAAAAA==,type:str]' \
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

write_with_lines() {
	local target="$1"
	shift
	{
		printf '%s\n' "$@"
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

@test "check_sops_encryption: --staged checks the index blob, not the working copy" {
	command -v git || skip "git is required"
	# Hooks export GIT_DIR/GIT_WORK_TREE/GIT_INDEX_FILE; never touch the real repository.
	unset "${!GIT_@}"
	export GIT_CEILING_DIRECTORIES="${TEST_ROOT}"
	local repo="${TEST_ROOT}/repo"
	git init --quiet "${repo}"
	cp -- "${UNMARKED}" "${repo}/secret.sops.env"
	git -C "${repo}" add secret.sops.env
	cp -- "${MARKED}" "${repo}/secret.sops.env"

	cd "${repo}"
	run bash "${CHECK_SCRIPT}" secret.sops.env
	assert_success
	run bash "${CHECK_SCRIPT}" --staged secret.sops.env
	assert_failure 1
	assert_output "ERROR: secret.sops.env is not SOPS-encrypted"
	refute_output --partial 'synthetic-content-must-not-appear'

	git add secret.sops.env
	run bash "${CHECK_SCRIPT}" --staged secret.sops.env
	assert_success
	assert_output ""
	run bash "${CHECK_SCRIPT}" --staged missing.sops.env
	assert_failure 1
	assert_output "ERROR: missing.sops.env is not in the index"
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
	for line in \
		'TOKEN=ENC[AES256_GCM,unterminated' \
		'TOKEN=xENC[AES256_GCM,data:x]' \
		'TOKEN=ENC[AES256_GCM,x plaintext [y]' \
		$'TOKEN=plain\r'; do
		write_with_line "${leaked}" "${line}"
		run bash "${CHECK_SCRIPT}" "${leaked}"
		assert_failure 1
		assert_output "ERROR: ${leaked} line 1 (TOKEN) has an unencrypted value"
	done
}

@test "check_sops_encryption: accepts one- and two-byte Base64 ciphertext" {
	local leaked="${TEST_ROOT}/short-ciphertext.env" data
	for data in 'YQ==' 'YWI='; do
		write_with_line "${leaked}" "TOKEN=ENC[AES256_GCM,data:${data},iv:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=,tag:AAAAAAAAAAAAAAAAAAAAAA==,type:str]"
		run bash "${CHECK_SCRIPT}" "${leaked}"
		assert_success
		assert_output ""
	done
}

@test "check_sops_encryption: malformed MAC ciphertext is rejected" {
	local leaked="${TEST_ROOT}/bad-mac.env"
	write_with_line "${leaked}" 'sops_mac=ENC[AES256_GCM,x plaintext [y]'
	run bash "${CHECK_SCRIPT}" "${leaked}"
	assert_failure 1
	assert_output "ERROR: ${leaked} line 1 (sops_mac) has an invalid encrypted value"
}

@test "check_sops_encryption: unsupported or incomplete provider metadata fails closed" {
	local leaked="${TEST_ROOT}/provider.env"
	write_with_line "${leaked}" 'sops_age__list_0__map_password=synthetic-plaintext-must-not-appear'
	run bash "${CHECK_SCRIPT}" "${leaked}"
	assert_failure 1
	assert_output "ERROR: ${leaked} line 1 (sops_age__list_0__map_password) is an unsupported SOPS metadata key"
	refute_output --partial 'synthetic-plaintext-must-not-appear'

	write_with_line "${leaked}" 'sops_age__list_1__map_enc=-----BEGIN AGE ENCRYPTED FILE-----\nYWdlLWVuY3J5cHRlZC1rZXk=\n-----END AGE ENCRYPTED FILE-----\n'
	run bash "${CHECK_SCRIPT}" "${leaked}"
	assert_failure 1
	assert_output "ERROR: ${leaked} has incomplete SOPS age metadata"
}

@test "check_sops_encryption: validates supported KMS metadata fields and context" {
	local kms="${TEST_ROOT}/kms.env"
	write_with_lines "${kms}" \
		'sops_kms__list_0__map_arn=arn:aws:kms:us-west-2:107501996527:key/612d5f0p-p1l3-45e6-aca6-a5b005693a48' \
		'sops_kms__list_0__map_created_at=2026-01-01T00:00:00Z' \
		'sops_kms__list_0__map_context__map_project=synthetic' \
		'sops_kms__list_0__map_enc=c29tZS1jaXBoZXI='
	run bash "${CHECK_SCRIPT}" "${kms}"
	assert_success
	assert_output ""
}

@test "check_sops_encryption: validates lowercase grouped KMS context fields" {
	local kms="${TEST_ROOT}/grouped-kms.env"
	write_with_lines "${kms}" \
		'sops_key_groups__list_0__map_kms__list_0__map_arn=arn:aws:kms:us-west-2:107501996527:key/612d5f0p-p1l3-45e6-aca6-a5b005693a48' \
		'sops_key_groups__list_0__map_kms__list_0__map_created_at=2026-01-01T00:00:00Z' \
		'sops_key_groups__list_0__map_kms__list_0__map_context__map_project=synthetic' \
		'sops_key_groups__list_0__map_kms__list_0__map_enc=c29tZS1jaXBoZXI='
	run bash "${CHECK_SCRIPT}" "${kms}"
	assert_success
	assert_output ""
}

@test "check_sops_encryption: accepts hyphenated KMS context names in direct and grouped metadata" {
	local kms="${TEST_ROOT}/hyphen-kms.env" prefix
	for prefix in sops_kms__list_0 sops_key_groups__list_0__map_kms__list_0; do
		write_with_lines "${kms}" \
			"${prefix}__map_arn=arn:aws:kms:us-west-2:107501996527:key/612d5f0p-p1l3-45e6-aca6-a5b005693a48" \
			"${prefix}__map_created_at=2026-01-01T00:00:00Z" \
			"${prefix}__map_context__map_project-name=synthetic" \
			"${prefix}__map_context__map_git-repo=truenas-apps" \
			"${prefix}__map_enc=c29tZS1jaXBoZXI="
		run bash "${CHECK_SCRIPT}" "${kms}"
		assert_success
		assert_output ""
	done
}

@test "check_sops_encryption: plaintext in fixed-format and free-form metadata fails silently" {
	local leaked="${TEST_ROOT}/metadata.env" line
	for line in \
		'sops_unencrypted_suffix=API_TOKEN=synthetic-plaintext' \
		'sops_encrypted_regex=syntheticplaintexttokenvalue123' \
		'sops_age__list_0__map_recipient=API_TOKEN=synthetic-plaintext' \
		'sops_age__list_0__map_recipient=age1synthetic-plaintext' \
		'sops_kms__list_0__map_context__map_project=API_TOKEN=synthetic-plaintext' \
		'sops_kms__list_0__map_context__map_project=syntheticplaintexttokenvalue123'; do
		write_with_line "${leaked}" "${line}"
		run bash "${CHECK_SCRIPT}" "${leaked}"
		assert_failure 1
		assert_output --regexp "^ERROR: ${leaked} line 1 \(${line%%=*}\) has invalid (SOPS )?metadata$"
		refute_output --partial 'synthetic-plaintext'
		refute_output --partial 'syntheticplaintexttoken'
	done

	write_with_line "${leaked}" 'sops_unencrypted_suffix=_unencrypted'
	run bash "${CHECK_SCRIPT}" "${leaked}"
	assert_success
	assert_output ""
}

@test "check_sops_encryption: rejects plaintext in Age and PGP armor bodies and headers" {
	local leaked="${TEST_ROOT}/bad-armor.env"
	write_with_lines "${leaked}" \
		'sops_age__list_1__map_enc=-----BEGIN AGE ENCRYPTED FILE-----\nAPI_TOKEN=synthetic-plaintext\n-----END AGE ENCRYPTED FILE-----\n' \
		'sops_age__list_1__map_recipient=age1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq'
	run bash "${CHECK_SCRIPT}" "${leaked}"
	assert_failure 1
	assert_output --partial 'has invalid provider ciphertext'
	refute_output --partial 'synthetic-plaintext'

	write_with_lines "${leaked}" \
		'sops_pgp__list_0__map_enc=-----BEGIN PGP MESSAGE-----\n\nAPI_TOKEN=synthetic-plaintext\n-----END PGP MESSAGE-----\n' \
		'sops_pgp__list_0__map_fp=0123456789abcdef0123456789abcdef01234567' \
		'sops_pgp__list_0__map_created_at=2026-01-01T00:00:00Z'
	run bash "${CHECK_SCRIPT}" "${leaked}"
	assert_failure 1
	assert_output --partial 'has invalid provider ciphertext'
	refute_output --partial 'synthetic-plaintext'

	write_with_lines "${leaked}" \
		'sops_pgp__list_0__map_enc=-----BEGIN PGP MESSAGE-----\nComment: API_TOKEN=synthetic-plaintext\n\nc3ludGhldGljLXBncC1jaXBoZXJ0ZXh0\n-----END PGP MESSAGE-----\n' \
		'sops_pgp__list_0__map_fp=0123456789abcdef0123456789abcdef01234567' \
		'sops_pgp__list_0__map_created_at=2026-01-01T00:00:00Z'
	run bash "${CHECK_SCRIPT}" "${leaked}"
	assert_failure 1
	assert_output --partial 'has invalid provider ciphertext'
	refute_output --partial 'synthetic-plaintext'

	write_with_lines "${leaked}" \
		'sops_pgp__list_0__map_enc=-----BEGIN PGP MESSAGE-----\n\nc3ludGhldGljLXBncC1jaXBoZXJ0ZXh0\n=AbCd\n-----END PGP MESSAGE-----\n' \
		'sops_pgp__list_0__map_fp=0123456789abcdef0123456789abcdef01234567' \
		'sops_pgp__list_0__map_created_at=2026-01-01T00:00:00Z'
	run bash "${CHECK_SCRIPT}" "${leaked}"
	assert_success
	assert_output ""
}

@test "check_sops_encryption: accepts Azure raw URL-safe ciphertext metadata" {
	local azure="${TEST_ROOT}/azure.env"
	write_with_lines "${azure}" \
		'sops_azure_kv__list_0__map_vault_url=https://vault.example.test' \
		'sops_azure_kv__list_0__map_name=key' \
		'sops_azure_kv__list_0__map_version=version' \
		'sops_azure_kv__list_0__map_created_at=2026-01-01T00:00:00Z' \
		'sops_azure_kv__list_0__map_enc=abc-_'
	run bash "${CHECK_SCRIPT}" "${azure}"
	assert_success
	assert_output ""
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
	assert_output "ERROR: ${leaked} line 1 (sops_backup_password) is an unsupported SOPS metadata key"
	refute_output --partial 'synthetic-plaintext-must-not-appear'
}
