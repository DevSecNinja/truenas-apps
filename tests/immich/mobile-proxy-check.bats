#!/usr/bin/env bats

setup() {
  BATS_LIB_PATH="${BATS_TEST_DIRNAME}/../libs"
  bats_load_library bats-support
  bats_load_library bats-assert
  script="${BATS_TEST_DIRNAME}/../../services/immich/config/mobile-proxy-check.sh"
  token='aB0123456789._~+/=-aB0123456789Z'
}

check_proxy() {
  run env -i PATH=/usr/bin:/bin "$@" sh "${script}"
}

@test "an absent or empty proxy token disables mobile without blocking Immich startup" {
  check_proxy
  assert_success
  assert_output --partial 'mobile access is disabled'
  check_proxy IMMICH_MOBILE_PROXY_TOKEN=
  assert_success
  assert_output --partial 'mobile access is disabled'
}

@test "the minimum length token passes with either the default or a custom header" {
  check_proxy "IMMICH_MOBILE_PROXY_TOKEN=${token}"
  assert_success
  assert_output ''
  check_proxy "IMMICH_MOBILE_PROXY_TOKEN=${token}" IMMICH_MOBILE_PROXY_HEADER=X-Immich-Proxy-9-Sync
  assert_success
  assert_output ''
}

@test "reserved or malformed names fail even if the mobile token is absent" {
  for header in Authorization Cookie X-Forwarded-For X-Api-Key \
    X-Immich-Proxy- X-Immich-Proxy--Key X-Immich-Proxy-Key.1; do
    check_proxy "IMMICH_MOBILE_PROXY_HEADER=${header}"
    assert_failure
    assert_output --partial IMMICH_MOBILE_PROXY_HEADER
  done
}

@test "sentinels, short tokens and unsafe rule characters fail without disclosing the value" {
  for invalid in GENERATE CHANGE_ME "${token%?}" "${token}:" "${token} x" "${token}"'`' "${token}"$'\n'; do
    check_proxy "IMMICH_MOBILE_PROXY_TOKEN=${invalid}"
    assert_failure
    assert_output --partial IMMICH_MOBILE_PROXY_TOKEN
    refute_output --partial "${invalid}"
  done
}
