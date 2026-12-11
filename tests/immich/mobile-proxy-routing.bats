#!/usr/bin/env bats

setup_file() {
  # Render only tracked inputs. Never load a deployed .env or contact a daemon.
  local src="${BATS_TEST_DIRNAME}/../../services/immich"
  mkdir -p "${BATS_FILE_TMPDIR}/immich/config" "${BATS_FILE_TMPDIR}/shared/env"
  cp "${src}/compose.yaml" "${BATS_FILE_TMPDIR}/immich/"
  cp "${src}"/config/hwaccel.*.yml "${BATS_FILE_TMPDIR}/immich/config/"
  touch "${BATS_FILE_TMPDIR}/shared/env/tz.env"
}

setup() {
  BATS_LIB_PATH="${BATS_TEST_DIRNAME}/../libs"
  bats_load_library bats-support
  bats_load_library bats-assert
  cd "${BATS_FILE_TMPDIR}/immich"
  token=synthetic-fixture-for-mobile-routing-only
  mobile=traefik.http.routers.immich-mobile-rtr
  callback=traefik.http.routers.immich-mobile-callback
}

render() {
  local json
  json="$(env -i "PATH=${PATH}" "HOME=${BATS_TEST_TMPDIR}" DOMAINNAME=example.invalid "$@" \
    docker-cli-plugin-docker-compose -p test-immich -f compose.yaml config --format json)" || return 1
  labels="$(jq -ce '.services["immich-server"].labels' <<<"${json}")"
  init_env="$(jq -ce '.services["immich-init"].environment' <<<"${json}")"
}

expect_gate() {
  local h="$1" t="$2" predicates
  predicates="$(printf 'Host(`photos-mobile.example.invalid`) && Header(`%s`, `%s`) && !Header(`%s`, `DISABLED`)' "${h}" "${t:-DISABLED}" "${h}")"
  run jq -e --arg r "${mobile}" --arg h "${h}" --arg rule "${predicates}" '
    .[$r+".rule"] == $rule and .[$r+".entrypoints"] == "https" and .[$r+".service"] == "immich" and
    .[$r+".middlewares"] == "immich-mobile-strip,chain-no-auth-immich@file" and
    .["traefik.http.middlewares.immich-mobile-strip.headers.customrequestheaders."+$h] == ""' <<<"${labels}"
  assert_success
  run jq -e --arg h "${h}" --arg t "${t}" '.IMMICH_MOBILE_PROXY_HEADER == $h and .IMMICH_MOBILE_PROXY_TOKEN == $t' <<<"${init_env}"
  assert_success
}

@test "missing token renders contradictory predicates; a configured token uses the same name for matching and stripping" {
  render
  expect_gate X-Immich-Proxy-Token ''
  render "IMMICH_MOBILE_PROXY_TOKEN=${token}" IMMICH_MOBILE_PROXY_HEADER=X-Immich-Proxy-9-Sync
  expect_gate X-Immich-Proxy-9-Sync "${token}"
}

@test "only the registered HTTPS GET callback redirects to the app without an upstream" {
  render "IMMICH_MOBILE_PROXY_TOKEN=${token}"
  # Compose re-escapes literal dollars when serializing its reusable config.
  run jq -e --arg c "${callback}" --arg m "${mobile}" '
    .[$c+".rule"] == "Host(`photos-mobile.example.invalid`) && Method(`GET`) && Path(`/api/oauth/mobile-redirect`)" and
    .[$c+".entrypoints"] == "https" and .[$c+".service"] == "noop@internal" and
    (.[$c+".priority"]|tonumber) > (.[$m+".priority"]|tonumber) and
    .[$c+".middlewares"] == "chain-no-auth-immich@file,immich-mobile-redirect" and
    .["traefik.http.middlewares.immich-mobile-redirect.redirectregex.replacement"] == "app.immich:///oauth-callback$${1}"' <<<"${labels}"
  assert_success
  local regex query='?code=test%2B%2F&state=a+b&scope=x&scope=y'
  regex="$(jq -er '.["traefik.http.middlewares.immich-mobile-redirect.redirectregex.regex"]' <<<"${labels}")"
  [[ "https://photos-mobile.example.invalid/api/oauth/mobile-redirect${query}" =~ ${regex} ]]
  assert_equal "${BASH_REMATCH[1]}" "${query}"
}
