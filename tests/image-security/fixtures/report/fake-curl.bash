#!/bin/bash
# Fake curl: serves the KEV and EPSS fixtures by URL and records each request.
url="${*: -1}"
printf '%s\n' "${url}" >>"${FAKE_CURL_LOG:-/dev/null}"
case "${url}" in
*known_exploited*)
  [[ "${FAKE_CURL_FAIL:-}" == *kev* ]] && exit 22
  cat "${FAKE_CURL_FIXTURES}/kev.json"
  ;;
*epss*)
  [[ "${FAKE_CURL_FAIL:-}" == *epss* ]] && exit 22
  cat "${FAKE_CURL_FIXTURES}/epss.json"
  ;;
*) exit 6 ;;
esac
