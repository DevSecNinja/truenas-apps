#!/usr/bin/env bats
# Static checks for OpenClaw's read-only Karakeep hop through the Internal API
# gateway (docs/ARCHITECTURE.md, Internal API gateway). Tracked files only.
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
  KARAKEEP="${REPO_ROOT}/services/karakeep/compose.yaml"
  OPENCLAW="${REPO_ROOT}/services/openclaw/compose.yaml"
  RULES="${REPO_ROOT}/services/traefik/config/rules"
}

@test "api-openclaw is an internal /29 consumer network created by _bootstrap" {
  run yq -o=json -I=0 '.networks."api-openclaw"' "${BOOTSTRAP}"
  assert_success
  assert_output '{"name":"api-openclaw","driver":"bridge","internal":true,"enable_ipv6":false,"ipam":{"config":[{"subnet":"172.30.100.40/29","ip_range":"172.30.100.40/30"}]}}'
  run yq -r '.services."arr-egress-init".networks | has("api-openclaw")' "${BOOTSTRAP}"
  assert_output true
}

@test "only OpenClaw and Traefik join api-openclaw, and Traefik carries the Karakeep and TREK aliases" {
  run yq -o=json -I=0 '.services.traefik.networks."api-openclaw"' "${TRAEFIK}"
  assert_output '{"ipv4_address":"172.30.100.46","aliases":["karakeep.internal-api","trek.internal-api"]}'
  run yq -r '.networks."api-openclaw" | [.name, .external] | join(",")' "${TRAEFIK}"
  assert_output 'api-openclaw,true'
  run yq -r '.services.openclaw.networks | join(",")' "${OPENCLAW}"
  assert_output 'openclaw-frontend,openclaw-home-assistant,api-openclaw'
  run yq -r '.networks."api-openclaw" | [.name, .external] | join(",")' "${OPENCLAW}"
  assert_output 'api-openclaw,true'
  run grep -rlE '^[[:space:]]+- api-openclaw([[:space:]]|$)|^[[:space:]]+api-openclaw:[[:space:]]*$' \
    --include='compose*.yaml' "${REPO_ROOT}/services"
  assert_success
  run sort <<<"${output}"
  assert_output "${REPO_ROOT}/services/_bootstrap/compose.yaml
${REPO_ROOT}/services/openclaw/compose.yaml
${REPO_ROOT}/services/traefik/compose.yaml"
}

@test "the retired direct openclaw-karakeep network is gone" {
  run grep -rl 'openclaw-karakeep[^-]' --include='compose*.yaml' "${REPO_ROOT}/services"
  assert_failure
  run yq -r '.services.karakeep.networks | join(",")' "${KARAKEEP}"
  assert_output 'karakeep-frontend,karakeep-backend,karakeep-browser'
}

@test "the internal-api allowlist is exactly the union of the api-* consumer subnets" {
  run yq -r '.http.middlewares."internal-api-ipallowlist".ipAllowList.sourceRange | sort | join(",")' \
    "${RULES}/middlewares.yml"
  assert_success
  local allowlist="${output}"
  run yq -r '.networks | to_entries | map(select(.key | test("^api-")) | .value.ipam.config[0].subnet) | sort | join(",")' \
    "${BOOTSTRAP}"
  assert_output "${allowlist}"
  assert_output --partial '172.30.100.40/29'
}

@test "the Karakeep router for OpenClaw is GET-only on the two MCP read paths from api-openclaw" {
  local prefix='traefik.http.routers.karakeep-api-openclaw.'
  run yq -r ".services.karakeep.labels[] | select(test(\"^${prefix}rule=\"))" "${KARAKEEP}"
  assert_success
  assert_output "${prefix}rule=Host(\`karakeep.internal-api\`) && ClientIP(\`172.30.100.40/29\`) && Method(\`GET\`) && (Path(\`/api/v1/bookmarks/search\`) || (PathRegexp(\`^/api/v1/bookmarks/[a-z0-9]+\$\`) && !Path(\`/api/v1/bookmarks/check-url\`)))"
  run yq -r ".services.karakeep.labels[] | select(test(\"^${prefix}(entrypoints|middlewares|service|observability)\"))" "${KARAKEEP}"
  assert_output "${prefix}entrypoints=internal-api
${prefix}middlewares=chain-internal-api-karakeep@file
${prefix}service=karakeep-svc
${prefix}observability.accesslogs=true
${prefix}observability.metrics=true"
  run yq -r '.http.middlewares."chain-internal-api-karakeep".chain.middlewares | join(",")' \
    "${RULES}/middlewares-chains.yml"
  assert_output 'middlewares-encoded-characters,middlewares-strip-identity-headers,middlewares-rate-limit,middlewares-secure-headers'
}
