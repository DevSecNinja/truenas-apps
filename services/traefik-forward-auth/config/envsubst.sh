#!/bin/sh
# Substitutes dollar-brace VAR placeholders in the config.yaml template with values
# from the container environment (sourced from secret.sops.env at deploy time).
# Called by the traefik-forward-auth-init service before the main container starts.
#
# Variables are discovered automatically — adding a new placeholder to a template
# only requires adding the corresponding value to secret.sops.env.
set -eu

# TFA_CONFIG_TEMPLATE selects the template file in the templates dir (per-server
# override in compose.<server>.yaml). The output is always config.yaml in the output dir.
# TFA_TEMPLATES_DIR and TFA_OUTPUT_DIR default to the container mounts; they exist for tests.
templates_dir="${TFA_TEMPLATES_DIR:-/templates}"
output_dir="${TFA_OUTPUT_DIR:-/output}"
template="${templates_dir}/${TFA_CONFIG_TEMPLATE:-config.yaml}"
output="${output_dir}/config.yaml"
if [ ! -f "${template}" ]; then
    echo "ERROR: config template not found: ${template}"
    exit 1
fi

cp "${template}" "${output}"
# shellcheck disable=SC2312  # grep/sort exit codes are intentionally unmasked; empty output is handled
grep -oE '\$\{[A-Z_][A-Z0-9_]*\}' "${template}" | sort -u | while read -r pattern; do
    name="${pattern#\$\{}"
    name="${name%\}}"
    val=$(printenv "${name}" 2>/dev/null) || continue
    # Escape the characters that are special in a sed replacement (backslash, ampersand and the | delimiter)
    # shellcheck disable=SC2312
    esc=$(printf '%s' "${val}" | sed -e 's/[\\&|]/\\&/g')
    sed -i "s|${pattern}|${esc}|g" "${output}"
done

# Verify no unresolved placeholders remain — catches missing secret.sops.env entries
# before traefik-forward-auth starts with a broken config. Fails the init container loudly.
# shellcheck disable=SC2312
unresolved=$(grep -onE '\$\{[A-Z_][A-Z0-9_]*\}' "${output}" 2>/dev/null || true)
if [ -n "${unresolved}" ]; then
    echo "ERROR: unresolved placeholders in config.yaml:"
    echo "${unresolved}"
    exit 1
fi
