#!/usr/bin/env bash
# Structural, content-silent check for SOPS dotenv files, run by the
# pre-commit hook and the Lint workflow. Trivy skips *.sops.* files, so this
# check is what rejects plaintext values.
set -euo pipefail

if (($# == 0)); then
    printf '%s\n' 'ERROR: provide at least one encrypted dotenv file' >&2
    exit 1
fi

enc_re='^ENC\[AES256_GCM,.*\]$'
key_re='^[A-Za-z_][A-Za-z0-9_.]*$'
# Only SOPS's own metadata keys may hold plaintext values.
meta_re='^sops_(version|mac|lastmodified|unencrypted_suffix|encrypted_suffix|unencrypted_regex|encrypted_regex|unencrypted_comment_regex|encrypted_comment_regex|mac_only_encrypted|shamir_threshold)$'
key_meta_re='^sops_(age|pgp|kms|gcp_kms|azure_kv|hc_vault|hcvault_transit)__list_[0-9]+__map_[a-z_]+$'

for file in "$@"; do
    if [[ ! -f "${file}" ]] ||
        ! grep -q '^sops_mac=ENC\[AES256_GCM,' "${file}" ||
        ! grep -q '^sops_version=' "${file}"; then
        printf 'ERROR: %s is not SOPS-encrypted\n' "${file}" >&2
        exit 1
    fi
    line_number=0
    while IFS= read -r line || [[ -n "${line}" ]]; do
        line_number=$((line_number + 1))
        line="${line%$'\r'}"
        if [[ -z "${line}" ]]; then
            continue
        fi
        if [[ "${line}" == \#* ]]; then
            if [[ "${line}" =~ ^#[[:space:]]*$ || "${line:1}" =~ ${enc_re} ]]; then
                continue
            fi
            printf 'ERROR: %s line %d has an unencrypted comment\n' "${file}" "${line_number}" >&2
            exit 1
        fi
        key="${line%%=*}"
        value="${line#*=}"
        if [[ "${line}" != *=* || ! "${key}" =~ ${key_re} ]]; then
            printf 'ERROR: %s line %d is not a dotenv assignment\n' "${file}" "${line_number}" >&2
            exit 1
        fi
        if [[ "${key}" =~ ${meta_re} || "${key}" =~ ${key_meta_re} ]]; then
            continue
        fi
        if [[ -z "${value}" || "${value}" =~ ${enc_re} ]]; then
            continue
        fi
        printf 'ERROR: %s line %d (%s) has an unencrypted value\n' "${file}" "${line_number}" "${key}" >&2
        exit 1
    done <"${file}"
done
