#!/usr/bin/env bats
# Static checks for OpenClaw's read-only Outline MCP hop through the Internal
# API gateway (docs/ARCHITECTURE.md, Internal API gateway). Tracked files only.
# shellcheck disable=SC2016

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
    bash "${REPO_ROOT}/tests/setup_libs.sh"
  fi
  load "${REPO_ROOT}/tests/libs/bats-support/load"
  load "${REPO_ROOT}/tests/libs/bats-assert/load"
  BOOTSTRAP="${REPO_ROOT}/services/_bootstrap/compose.yaml"
  TRAEFIK="${REPO_ROOT}/services/traefik/compose.yaml"
  OUTLINE="${REPO_ROOT}/services/outline/compose.yaml"
  OPENCLAW="${REPO_ROOT}/services/openclaw/compose.yaml"
  RULES="${REPO_ROOT}/services/traefik/config/rules"
}

@test "the Outline router for OpenClaw is POST-only on exactly /mcp from api-openclaw" {
  local prefix='traefik.http.routers.outline-api-openclaw.'
  run yq -r '.networks."api-openclaw".ipam.config[0].subnet' "${BOOTSTRAP}"
  assert_output '172.30.100.40/29'
  run yq -r ".services.outline.labels[] | select(test(\"^${prefix}rule=\"))" "${OUTLINE}"
  assert_success
  assert_output "${prefix}rule=Host(\`outline.internal-api\`) && ClientIP(\`172.30.100.40/29\`) && Method(\`POST\`) && Path(\`/mcp\`)"
  run yq -r ".services.outline.labels[] | select(test(\"^${prefix}(entrypoints|middlewares|service|observability)\"))" "${OUTLINE}"
  assert_output "${prefix}entrypoints=internal-api
${prefix}middlewares=chain-internal-api-outline@file,outline-internal-api-host
${prefix}service=outline-svc
${prefix}observability.accesslogs=true
${prefix}observability.metrics=true"
}

@test "no other Outline router is served on the internal-api entrypoint" {
  run yq -r '.services.outline.labels[] | select(test("^traefik\.http\.routers\.[^.]+\.entrypoints=internal-api$"))' "${OUTLINE}"
  assert_output 'traefik.http.routers.outline-api-openclaw.entrypoints=internal-api'
}

@test "the Outline chain sets X-Forwarded-Proto https and the Host is rewritten to the public name" {
  run yq -r '.http.middlewares."chain-internal-api-outline".chain.middlewares | join(",")' \
    "${RULES}/middlewares-chains.yml"
  assert_output 'middlewares-encoded-characters,middlewares-strip-identity-headers,middlewares-rate-limit,middlewares-secure-headers'
  run yq -r '.http.middlewares."middlewares-secure-headers".headers.customRequestHeaders."X-Forwarded-Proto"' \
    "${RULES}/middlewares.yml"
  assert_output 'https'
  run yq -r '.services.outline.labels[] | select(test("^traefik\.http\.middlewares\.outline-internal-api-host\."))' "${OUTLINE}"
  assert_output 'traefik.http.middlewares.outline-internal-api-host.headers.customrequestheaders.Host=docs.${DOMAINNAME}
traefik.http.middlewares.outline-internal-api-host.headers.customrequestheaders.X-Forwarded-Host=docs.${DOMAINNAME}'
}

@test "Traefik answers outline.internal-api only on api-openclaw and Outline stays off that network" {
  run yq -r '[.services.traefik.networks | to_entries[] | select((.value.aliases // []) | contains(["outline.internal-api"])) | .key] | join(",")' \
    "${TRAEFIK}"
  assert_output 'api-openclaw'
  run yq -r '.services.outline.networks | join(",")' "${OUTLINE}"
  assert_output 'outline-frontend,outline-backend'
}

@test "OpenClaw receives the optional Outline API key only by reference" {
  run yq -r '.services.openclaw.environment[] | select(test("^OUTLINE_API_KEY="))' "${OPENCLAW}"
  assert_output 'OUTLINE_API_KEY=${OUTLINE_API_KEY:-}'
}
