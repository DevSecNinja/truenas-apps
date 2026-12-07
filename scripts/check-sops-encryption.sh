#!/usr/bin/env bash
# Structural, content-silent check for staged SOPS dotenv files. Trivy skips
# *.sops.* files, so this hook is what rejects plaintext values before commit.
set -euo pipefail

if (($# == 0)); then
    printf '%s\n' 'ERROR: provide at least one encrypted dotenv file' >&2
    exit 1
fi

enc_re='^ENC\[AES256_GCM,.*\]$'
key_re='^[A-Za-z_][A-Za-z0-9_.]*$'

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
        if [[ -z "${line}" || "${line}" == \#* ]]; then
            continue
        fi
        key="${line%%=*}"
        value="${line#*=}"
        if [[ "${line}" != *=* || ! "${key}" =~ ${key_re} ]]; then
            printf 'ERROR: %s line %d is not a dotenv assignment\n' "${file}" "${line_number}" >&2
            exit 1
        fi
        if [[ "${key}" == sops_* || -z "${value}" || "${value}" =~ ${enc_re} ]]; then
            continue
        fi
        printf 'ERROR: %s line %d (%s) has an unencrypted value\n' "${file}" "${line_number}" "${key}" >&2
        exit 1
    done <"${file}"
done
