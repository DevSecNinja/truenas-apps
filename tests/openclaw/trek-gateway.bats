#!/usr/bin/env bats
# Static checks for OpenClaw's read-only TREK MCP hop through the Internal API
# gateway (services/openclaw/README.md, TREK Access (Read-Only)). Tracked files
# only; the end-to-end run is described in that README.
# shellcheck disable=SC2016

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
    bash "${REPO_ROOT}/tests/setup_libs.sh"
  fi
  load "${REPO_ROOT}/tests/libs/bats-support/load"
  load "${REPO_ROOT}/tests/libs/bats-assert/load"
  TREK="${REPO_ROOT}/services/trek/compose.yaml"
  OPENCLAW="${REPO_ROOT}/services/openclaw/compose.yaml"
  PKG="${REPO_ROOT}/services/openclaw/trek-mcp"
}

@test "the TREK router for OpenClaw allows only the token and MCP calls from api-openclaw" {
  local prefix='traefik.http.routers.trek-api-openclaw.'
  run yq -r ".services.trek.labels[] | select(test(\"^${prefix}rule=\"))" "${TREK}"
  assert_success
  assert_output "${prefix}rule=Host(\`trek.internal-api\`) && ClientIP(\`172.30.100.40/29\`) && ((Method(\`POST\`) && Path(\`/oauth/token\`)) || ((Method(\`POST\`) || Method(\`DELETE\`)) && Path(\`/mcp\`)))"
  run yq -r ".services.trek.labels[] | select(test(\"^${prefix}(entrypoints|middlewares|service|observability)\"))" "${TREK}"
  assert_output "${prefix}entrypoints=internal-api
${prefix}middlewares=chain-internal-api-trek@file
${prefix}service=trek
${prefix}observability.accesslogs=true
${prefix}observability.metrics=true"
}

@test "only the Karakeep and TREK routers are pinned to the api-openclaw subnet" {
  local f routers=""
  for f in "${REPO_ROOT}"/services/*/compose*.yaml; do
    routers+="$(yq -r '.services[].labels[]? | select(tag == "!!str") | select(test("^traefik\.http\.routers\.[^.]+\.rule=.*ClientIP\(`172\.30\.100\.40/29`\)")) | sub("^traefik\.http\.routers\.([^.]+)\..*$"; "${1}")' "${f}")"$'\n'
  done
  run bash -c 'grep -v "^$" | sort -u' <<<"${routers}"
  assert_output 'karakeep-api-openclaw
trek-api-openclaw'
}

@test "the TREK bridge package pins mcp-remote exactly and installs without scripts" {
  run jq -r '.dependencies | keys | join(",")' "${PKG}/package.json"
  assert_output 'mcp-remote'
  run jq -c '[.optionalDependencies, .peerDependencies | length]' "${PKG}/package.json"
  assert_output '[0,0]'
  # Renovate bumps the pin, so compare the lockfile with the manifest, not a literal.
  # Compact JSON keeps the quotes and escapes, so run cannot strip a trailing newline.
  run jq -c '.dependencies["mcp-remote"]' "${PKG}/package.json"
  assert_output --regexp '^"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)"$'
  local pinned="${output}"
  run jq -c '.packages[""].dependencies["mcp-remote"]' "${PKG}/package-lock.json"
  assert_output "${pinned}"
  run jq -c '.packages["node_modules/mcp-remote"].version' "${PKG}/package-lock.json"
  assert_output "${pinned}"
  run jq -r '[.packages | to_entries[] | select(.key != "") | select((.value.integrity // "") | startswith("sha512-") | not) | .key] | join(",")' \
    "${PKG}/package-lock.json"
  assert_output ''
  run grep -x 'ignore-scripts=true' "${PKG}/.npmrc"
  assert_success
}

@test "the token helper asks only for read scopes on the internal token endpoint" {
  run grep -E '^const (TOKEN_URL|SCOPES) = ' "${PKG}/trek-token.mjs"
  assert_output 'const TOKEN_URL = "http://trek.internal-api:8446/oauth/token";
const SCOPES = ["trips:read", "reservations:read", "geo:read"];'
  run grep -F 'JSON.stringify({ Authorization: `Bearer ${token}` })' "${PKG}/trek-token.mjs"
  assert_success
  run grep -E 'console\.' "${PKG}/trek-token.mjs"
  assert_failure
}

@test "the installer installs the TREK bridge from the read-only tracked package" {
  run yq -r '.services."openclaw-mcp-install".volumes | join(",")' "${OPENCLAW}"
  assert_output './karakeep-mcp:/src/karakeep-mcp:ro,./trek-mcp:/src/trek-mcp:ro,./mcp:/mcp'
  run yq -r '.services."openclaw-mcp-install".command[0]' "${OPENCLAW}"
  assert_output --partial 'install karakeep Karakeep node_modules/@karakeep/mcp/dist/index.js || rc=1'
  assert_output --partial 'install trek TREK node_modules/mcp-remote/dist/proxy.js trek-token.mjs || rc=1'
  assert_output --partial 'timeout 55 npm ci --omit=dev --ignore-scripts --no-audit --no-fund'
  run yq -r '.services.openclaw.volumes[] | select(test("/opt/openclaw-mcp"))' "${OPENCLAW}"
  assert_output './mcp:/opt/openclaw-mcp:ro'
}

@test "the gateway gets the TREK client only as optional variables and restarts on bridge changes" {
  run yq -r '.services.openclaw.environment[] | select(test("^TREK_"))' "${OPENCLAW}"
  assert_output 'TREK_CLIENT_ID=${TREK_CLIENT_ID:-}
TREK_CLIENT_SECRET=${TREK_CLIENT_SECRET:-}'
  run yq -r '.services.openclaw.labels[] | select(test("^config\\.watch="))' "${OPENCLAW}"
  assert_output 'config.watch=config,config-check,karakeep-mcp,trek-mcp'
}
