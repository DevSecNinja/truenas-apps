#!/usr/bin/env bash
# Content-silent SOPS dotenv validation for the pre-commit hook and Lint
# workflow. Trivy skips *.sops.* files, so this rejects plaintext and malformed
# ciphertext without decrypting the files.
set -euo pipefail

# --staged validates the index blobs instead of the working copies, so a
# partially staged plaintext file cannot pass because its working copy is
# already encrypted.
staged=false
if [[ "${1:-}" == --staged ]]; then
    staged=true
    shift
fi

if (($# == 0)); then
    printf '%s\n' 'ERROR: provide at least one encrypted dotenv file' >&2
    exit 1
fi

staged_dir=""
if [[ "${staged}" == true ]]; then
    staged_dir="$(mktemp -d)"
    trap 'rm -rf "${staged_dir}"' EXIT
fi

enc_re='^ENC\[AES256_GCM,data:(([A-Za-z0-9+/]{4})+([A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?|[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=),iv:[A-Za-z0-9+/]{43}=,tag:[A-Za-z0-9+/]{22}==,type:(str|int|float|bool|time|comment|bytes)\]$'
key_re='^[A-Za-z_][A-Za-z0-9_.]*$'
version_re='^[0-9]+\.[0-9]+\.[0-9]+$'
timestamp_re='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})$'
base64_re='^([A-Za-z0-9+/]{4})+([A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$'
meta_re='^sops_(version|mac|lastmodified|unencrypted_suffix|encrypted_suffix|unencrypted_regex|encrypted_regex|unencrypted_comment_regex|encrypted_comment_regex|mac_only_encrypted|shamir_threshold)$'
provider_re='^sops_(age|pgp|kms|gcp_kms|hckms|azure_kv|hc_vault)__list_[0-9]+__map_([a-z_]+)$'
group_provider_re='^sops_key_groups__list_[0-9]+__map_(age|pgp|kms|gcp_kms|hckms|azure_kv|hc_vault)__list_[0-9]+__map_([a-z_]+)$'
# SOPS keeps KMS encryption-context names verbatim (for example project-name).
context_re='^sops_kms__list_[0-9]+__map_context__map_[A-Za-z0-9_.:/@+-]+$'
group_context_re='^sops_key_groups__list_[0-9]+__map_kms__list_[0-9]+__map_context__map_[A-Za-z0-9_.:/@+-]+$'
declare -A provider_fields=() provider_objects=()

# Trivy skips SOPS files, so free-form metadata gets a content-silent bound:
# printable, short, no assignment, and no token-like alphanumeric run.
free_form_ok() {
    local value="$1" max="$2"
    ((${#value} <= max)) &&
        [[ "${value}" =~ ^[[:graph:]]*$ && "${value}" != *=* &&
            ! "${value}" =~ [A-Za-z0-9]{24} ]]
}

valid_provider_field() {
    local field="$1" value="$2"
    case "${field}" in
    age:recipient) [[ "${value}" =~ ^age1([a-z0-9]+1)?[02-9ac-hj-np-z]{58,}$ ]] ;;
    pgp:fp) [[ "${value}" =~ ^([A-Fa-f0-9]{16}|[A-Fa-f0-9]{40}|[A-Fa-f0-9]{64})$ ]] ;;
    *:created_at) [[ "${value}" =~ ${timestamp_re} ]] ;;
    kms:arn) [[ "${value}" =~ ^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:(key|alias)/[A-Za-z0-9/_-]+$ ]] ;;
    kms:role) [[ -z "${value}" || "${value}" =~ ^arn:aws[a-z-]*:iam::[0-9]{12}:role/[A-Za-z0-9+,.@/_-]+$ ]] ;;
    kms:aws_profile | kms:context) free_form_ok "${value}" 128 ;;
    gcp_kms:resource_id) [[ "${value}" =~ ^projects/[A-Za-z0-9_.-]+/locations/[A-Za-z0-9_-]+/keyRings/[A-Za-z0-9_-]+/cryptoKeys/[A-Za-z0-9_-]+$ ]] ;;
    hckms:key_id) [[ "${value}" =~ ^[A-Za-z0-9_-]+:[A-Fa-f0-9-]{36}$ ]] ;;
    azure_kv:vault_url) [[ "${value}" =~ ^https://[A-Za-z0-9.-]+/?$ ]] ;;
    azure_kv:name) [[ "${value}" =~ ^[A-Za-z0-9-]{1,127}$ ]] ;;
    azure_kv:version) [[ "${value}" =~ ^[A-Za-z0-9]{0,64}$ ]] ;;
    hc_vault:vault_address) [[ "${value}" =~ ^https?://[A-Za-z0-9.-]+(:[0-9]{1,5})?/?$ ]] ;;
    hc_vault:engine_path | hc_vault:key_name) [[ "${value}" =~ ^[A-Za-z0-9_./-]{1,128}$ ]] && free_form_ok "${value}" 128 ;;
    *) return 1 ;;
    esac
}

valid_age_armor() {
    local value="$1" payload line index
    local -a lines=()
    [[ "${value}" == '-----BEGIN AGE ENCRYPTED FILE-----\n'*'\n-----END AGE ENCRYPTED FILE-----\n' ]] || return 1
    payload="${value#'-----BEGIN AGE ENCRYPTED FILE-----\n'}"
    payload="${payload%'\n-----END AGE ENCRYPTED FILE-----\n'}"
    payload="${payload//\\n/$'\n'}"
    mapfile -t lines <<<"${payload}"
    payload=""
    for ((index = 0; index < ${#lines[@]}; index++)); do
        line="${lines[index]}"
        [[ "${line}" =~ ^[A-Za-z0-9+/]+={0,2}$ && ${#line} -le 64 ]] || return 1
        if ((index < ${#lines[@]} - 1)); then
            ((${#line} == 64)) || return 1
        fi
        payload+="${line}"
    done
    [[ "${payload}" =~ ${base64_re} ]]
}

valid_pgp_armor() {
    local value="$1" payload line checksum=false in_body=false
    local -a lines=()
    [[ "${value}" == '-----BEGIN PGP MESSAGE-----\n'*'\n-----END PGP MESSAGE-----\n' ]] || return 1
    payload="${value#'-----BEGIN PGP MESSAGE-----\n'}"
    payload="${payload%'\n-----END PGP MESSAGE-----\n'}"
    payload="${payload//\\n/$'\n'}"
    mapfile -t lines <<<"${payload}"
    payload=""
    for line in "${lines[@]}"; do
        if [[ "${in_body}" == false ]]; then
            # Armor headers are free text that Trivy does not scan; SOPS output has none.
            [[ -z "${line}" ]] || return 1
            in_body=true
        elif [[ "${line}" == =* ]]; then
            [[ "${line}" =~ ^=[A-Za-z0-9+/]{4}$ && "${checksum}" == false ]] || return 1
            checksum=true
        else
            [[ "${checksum}" == false && "${line}" =~ ^[A-Za-z0-9+/]+={0,2}$ && ${#line} -le 76 ]] || return 1
            payload+="${line}"
        fi
    done
    [[ "${in_body}" == true && "${payload}" =~ ${base64_re} ]]
}

for file in "$@"; do
    provider_fields=()
    provider_objects=()
    source="${file}"
    if [[ "${staged}" == true ]]; then
        source="${staged_dir}/blob"
        if ! git show ":${file}" >"${source}" 2>/dev/null; then
            printf 'ERROR: %s is not in the index\n' "${file}" >&2
            exit 1
        fi
    fi
    if [[ ! -f "${source}" ]] ||
        ! grep -q '^sops_mac=' "${source}" ||
        ! grep -q '^sops_version=' "${source}" ||
        ! grep -q '^sops_lastmodified=' "${source}"; then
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
        if [[ "${line}" != *=* ]] || [[ ! "${key}" =~ ${key_re} &&
            ! "${key}" =~ ${context_re} && ! "${key}" =~ ${group_context_re} ]]; then
            printf 'ERROR: %s line %d is not a dotenv assignment\n' "${file}" "${line_number}" >&2
            exit 1
        fi
        case "${key}" in
        sops_mac)
            if [[ ! "${value}" =~ ${enc_re} ]]; then
                printf 'ERROR: %s line %d (%s) has an invalid encrypted value\n' "${file}" "${line_number}" "${key}" >&2
                exit 1
            fi
            continue
            ;;
        sops_version)
            if [[ ! "${value}" =~ ${version_re} ]]; then
                printf 'ERROR: %s line %d (%s) has invalid metadata\n' "${file}" "${line_number}" "${key}" >&2
                exit 1
            fi
            continue
            ;;
        sops_lastmodified)
            if [[ ! "${value}" =~ ${timestamp_re} ]]; then
                printf 'ERROR: %s line %d (%s) has invalid metadata\n' "${file}" "${line_number}" "${key}" >&2
                exit 1
            fi
            continue
            ;;
        sops_mac_only_encrypted)
            if [[ "${value}" != true && "${value}" != false ]]; then
                printf 'ERROR: %s line %d (%s) has invalid metadata\n' "${file}" "${line_number}" "${key}" >&2
                exit 1
            fi
            continue
            ;;
        sops_shamir_threshold)
            if [[ ! "${value}" =~ ^[1-9][0-9]*$ ]]; then
                printf 'ERROR: %s line %d (%s) has invalid metadata\n' "${file}" "${line_number}" "${key}" >&2
                exit 1
            fi
            continue
            ;;
        *)
            ;;
        esac
        if [[ "${key}" =~ ${meta_re} ]]; then
            case "${key}" in
            sops_unencrypted_suffix | sops_encrypted_suffix)
                [[ "${value}" =~ ^[A-Za-z0-9_.-]{1,64}$ ]] && free_form_ok "${value}" 64
                ;;
            *) [[ -n "${value}" ]] && free_form_ok "${value}" 256 ;;
            esac || {
                printf 'ERROR: %s line %d (%s) has invalid metadata\n' "${file}" "${line_number}" "${key}" >&2
                exit 1
            }
            continue
        fi

        provider=""
        field=""
        if [[ "${key}" =~ ${context_re} || "${key}" =~ ${group_context_re} ]]; then
            provider=kms
            field=context
        elif [[ "${key}" =~ ${provider_re} || "${key}" =~ ${group_provider_re} ]]; then
            provider="${BASH_REMATCH[1]}"
            field="${BASH_REMATCH[2]}"
        elif [[ "${key}" == sops_* ]]; then
            printf 'ERROR: %s line %d (%s) is an unsupported SOPS metadata key\n' "${file}" "${line_number}" "${key}" >&2
            exit 1
        fi

        if [[ -n "${provider}" ]]; then
            case "${provider}:${field}" in
            age:enc | age:recipient | pgp:enc | pgp:fp | pgp:created_at | \
                kms:enc | kms:arn | kms:role | kms:created_at | kms:aws_profile | kms:context | \
                gcp_kms:enc | gcp_kms:resource_id | gcp_kms:created_at | \
                hckms:enc | hckms:key_id | hckms:created_at | \
                azure_kv:enc | azure_kv:vault_url | azure_kv:name | azure_kv:version | azure_kv:created_at | \
                hc_vault:enc | hc_vault:vault_address | hc_vault:engine_path | hc_vault:key_name | hc_vault:created_at)
                ;;
            *)
                printf 'ERROR: %s line %d (%s) is an unsupported SOPS metadata key\n' "${file}" "${line_number}" "${key}" >&2
                exit 1
                ;;
            esac
            if [[ -z "${value}" && "${field}" != aws_profile && "${field}" != role && "${field}" != context ]]; then
                printf 'ERROR: %s line %d (%s) has empty SOPS metadata\n' "${file}" "${line_number}" "${key}" >&2
                exit 1
            fi
            if [[ "${field}" == context ]]; then
                object="${key%__map_context__map_*}"
            else
                object="${key%__map_*}"
            fi
            provider_objects["${object}"]="${provider}"
            provider_fields["${object}:${field}"]=1
            if [[ "${field}" != enc ]]; then
                valid_provider_field "${provider}:${field}" "${value}" ||
                    {
                        printf 'ERROR: %s line %d (%s) has invalid SOPS metadata\n' "${file}" "${line_number}" "${key}" >&2
                        exit 1
                    }
            fi
            if [[ "${field}" == enc ]]; then
                case "${provider}" in
                age)
                    valid_age_armor "${value}" ||
                        {
                            printf 'ERROR: %s line %d (%s) has invalid provider ciphertext\n' "${file}" "${line_number}" "${key}" >&2
                            exit 1
                        }
                    ;;
                pgp)
                    valid_pgp_armor "${value}" ||
                        {
                            printf 'ERROR: %s line %d (%s) has invalid provider ciphertext\n' "${file}" "${line_number}" "${key}" >&2
                            exit 1
                        }
                    ;;
                kms | gcp_kms | hckms)
                    [[ "${value}" =~ ${base64_re} ]] ||
                        {
                            printf 'ERROR: %s line %d (%s) has invalid provider ciphertext\n' "${file}" "${line_number}" "${key}" >&2
                            exit 1
                        }
                    ;;
                azure_kv)
                    [[ "${value}" =~ ^[A-Za-z0-9_-]+$ ]] ||
                        {
                            printf 'ERROR: %s line %d (%s) has invalid provider ciphertext\n' "${file}" "${line_number}" "${key}" >&2
                            exit 1
                        }
                    ;;
                hc_vault)
                    [[ "${value}" =~ ^vault:v[0-9]+:[A-Za-z0-9+/=]+$ ]] ||
                        {
                            printf 'ERROR: %s line %d (%s) has invalid provider ciphertext\n' "${file}" "${line_number}" "${key}" >&2
                            exit 1
                        }
                    ;;
                *)
                    printf 'ERROR: %s line %d (%s) has invalid provider ciphertext\n' "${file}" "${line_number}" "${key}" >&2
                    exit 1
                    ;;
                esac
            fi
            continue
        fi
        if [[ -z "${value}" || "${value}" =~ ${enc_re} ]]; then
            continue
        fi
        printf 'ERROR: %s line %d (%s) has an unencrypted value\n' "${file}" "${line_number}" "${key}" >&2
        exit 1
    done <"${source}"
    if ((${#provider_objects[@]} == 0)); then
        printf 'ERROR: %s has no SOPS key metadata\n' "${file}" >&2
        exit 1
    fi
    for object in "${!provider_objects[@]}"; do
        provider="${provider_objects["${object}"]}"
        case "${provider}" in
        age) required_fields=(enc recipient) ;;
        pgp) required_fields=(enc fp created_at) ;;
        kms) required_fields=(enc arn created_at) ;;
        gcp_kms) required_fields=(enc resource_id created_at) ;;
        hckms) required_fields=(enc key_id created_at) ;;
        azure_kv) required_fields=(enc vault_url name created_at) ;;
        hc_vault) required_fields=(enc vault_address engine_path key_name created_at) ;;
        *)
            printf 'ERROR: %s has unsupported SOPS provider metadata\n' "${file}" >&2
            exit 1
            ;;
        esac
        for field in "${required_fields[@]}"; do
            if [[ -z "${provider_fields["${object}:${field}"]+x}" ]]; then
                printf 'ERROR: %s has incomplete SOPS %s metadata\n' "${file}" "${provider}" >&2
                exit 1
            fi
        done
    done
done
