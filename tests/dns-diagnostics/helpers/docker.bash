#!/usr/bin/env bash
# Mock docker CLI for tests/dns-diagnostics. Logs every argv to MOCK_CALLS and
# answers the inspect, exec, run and logs calls dns-diagnostics.sh makes.
# Toggles: MOCK_UNHEALTHY=<container>, MOCK_CACHE_STUCK=1,
# MOCK_REDIS_POLICY=<policy>, MOCK_WRONG_NAME=<fqdn>, MOCK_NO_DNSSEC=1,
# MOCK_LEAK_NAME=<fqdn> (public private answer), MOCK_OLD_DIGEST=<container>,
# MOCK_PROBE_FAIL=1 (docker run fails), MOCK_LOGS_FAIL=1,
# MOCK_STATS1_FAIL=1 (first unbound-control stats read fails).

set -uo pipefail
printf 'docker %s\n' "$*" >>"${MOCK_CALLS}"
[ -z "${REDIS_PW:-}" ] || printf 'env REDIS_PW=%s\n' "${REDIS_PW}" >>"${MOCK_CALLS}"
[ -z "${escaped:-}" ] || printf 'env escaped=%s\n' "${escaped}" >>"${MOCK_CALLS}"

answer() {
  local id="$1" srv="$2" port="$3" name="$4" type="$5" flags="$6"
  local rcode=NOERROR rflags="qr rd ra" record="" lower="${name,,}" first
  if [ "${port}" = 5335 ] && [ "${srv}" != 127.0.0.1 ]; then
    rcode=REFUSED
  elif [ "${name}" = . ]; then
    record=". 518400 IN NS a.root-servers.net."
  elif [ "${lower}" = dnssec-failed.org ] && [ -z "${MOCK_NO_DNSSEC:-}" ]; then
    rcode=SERVFAIL
  elif [ "${lower}" = doubleclick.net ]; then
    record="${name}. 10 IN A 0.0.0.0"
  elif [[ "${lower}" == *.plex.direct ]]; then
    first="${lower%%.*}"
    record="${name}. 60 IN A ${first//-/.}"
  elif [[ "${lower}" == healthcheck.* ]]; then
    record="${name}. 3600 IN A 127.0.0.1"
  elif [[ "${lower}" == dnsdiag-nx-* ]]; then
    rcode=NXDOMAIN
  elif [[ "${lower}" == *."${MOCK_DOMAIN}" ]]; then
    if [ "${srv}" = 1.1.1.1 ] && [ "${lower}" = "${MOCK_LEAK_NAME:-}" ]; then
      record="${name}. 60 IN A 203.0.113.5
${name}. 60 IN A 10.1.2.3"
    elif [ "${srv}" = 1.1.1.1 ]; then
      rcode=NXDOMAIN
    elif [ "${type}" = A ] && [ "${lower}" = "${MOCK_WRONG_NAME:-}" ]; then
      record="${name}. 3600 IN A 10.9.9.9"
    elif [ "${type}" = A ]; then
      record="${name}. 3600 IN A 192.168.1.30"
    fi
  elif [ "${type}" = A ]; then
    record="${name}. 60 IN A 93.184.215.14"
  fi
  [ "${flags}" != -D ] || [ -n "${MOCK_NO_DNSSEC:-}" ] || rflags="${rflags} ad"
  printf '@@@ %s\n' "${id}"
  printf ';; ->>HEADER<<- opcode: QUERY, rcode: %s, id: 1\n' "${rcode}"
  printf ';; flags: %s ; QUERY: 1, ANSWER: 0, AUTHORITY: 0, ADDITIONAL: 0\n' "${rflags}"
  printf ';; QUESTION SECTION:\n;; %s.\tIN\t%s\n\n;; ANSWER SECTION:\n' "${name}" "${type}"
  [ -z "${record}" ] || printf '%s\n' "${record// /$'\t'}"
  printf '\n;; AUTHORITY SECTION:\n\n;; Query time: 3 msec\n;; SERVER: %s\n@@@rc 0\n' "${srv}"
}

probe() {
  local id srv port name type flags
  while read -r id srv port name type flags; do
    answer "${id}" "${srv}" "${port}" "${name}" "${type}" "${flags}"
  done
}

redis() {
  local line policy="${MOCK_REDIS_POLICY:-allkeys-lru}" escaped="${MOCK_REDIS_PW//\\/\\\\}"
  escaped="${escaped//\"/\\\"}"
  IFS= read -r line
  if [ "${line}" != "AUTH \"${escaped}\"" ]; then
    echo "WRONGPASS invalid username-password pair or user is disabled."
    return 0
  fi
  printf 'OK\r\nmaxmemory\r\n%s\r\nmaxmemory-policy\r\n%s\r\n' "$(<"${MOCK_DIR}/redis-maxmemory")" "${policy}"
  printf '# Memory\r\nused_memory_human:2.08M\r\nused_memory_peak_human:3.00M\r\n'
  printf '# Stats\r\nevicted_keys:0\r\nkeyspace_hits:5\r\nkeyspace_misses:1\r\n@@dbsize\r\n42\r\n'
}

unbound_stats() {
  printf 'total.num.queries=100\ntotal.num.cachehits=%s\ntotal.num.cachemiss=3\n' "$1"
}

api() {
  case "$1" in
  */control/status) echo '{"version":"v0.107.80","running":true,"protection_enabled":true}' ;;
  */control/stats)
    echo '{"num_dns_queries":100,"num_blocked_filtering":10,"avg_processing_time":0.012,"time_units":"hours",
            "top_upstreams_responses":[{"172.30.53.2:5335":90},{"192.168.1.1:53":5},{"https://9.9.9.9:443/dns-query":2}],
            "top_upstreams_avg_time":[{"172.30.53.2:5335":0.01}]}'
    ;;
  *'reason=FilteredBlackList&reason=FilteredBlockedService'*) echo '{"data":[{"question":{"name":"doubleclick.net"}}]}' ;;
  */control/querylog*)
    echo '{"data":[{"status":"NOERROR","elapsedMs":"1.2","question":{"name":"a.example.org"},"time":"t2"},
            {"status":"SERVFAIL","elapsedMs":"1500","question":{"name":"broken.example.org"},"time":"t1"}]}'
    ;;
  */control/filtering/check_host*) echo '{"reason":"FilteredBlackList","rules":[{"text":"||doubleclick.net^"}]}' ;;
  *) return 1 ;;
  esac
}

inspect() {
  local format="$3" name state health image
  shift 3
  case "${format}" in
  *.Config.Cmd*) printf '%s\n' redis-server --save '' --requirepass "${MOCK_REDIS_PW}" ;;
  *.State.Health.Log*) printf '@@entry\nmock health check failed\n' ;;
  *)
    for name in "$@"; do
      [ -f "${MOCK_DIR}/image-${name}" ] || continue
      state=running
      health=healthy
      case "${name}" in
      *-init | *-flush)
        state=exited
        health=""
        ;;
      *) [ "${name}" != "${MOCK_UNHEALTHY:-}" ] || health=unhealthy ;;
      esac
      image="$(<"${MOCK_DIR}/image-${name}")"
      [ "${name}" != "${MOCK_OLD_DIGEST:-}" ] || image="${image%@*}@sha256:0000000000000000000000000000000000000000000000000000000000000000"
      printf '/%s|%s|%s|0|0|false|%s\n' "${name}" "${state}" "${health}" "${image}"
    done
    ;;
  esac
}

case "$1" in
inspect) inspect "$@" ;;
run)
  if [ -n "${MOCK_PROBE_FAIL:-}" ]; then
    echo "Error: unable to find image" >&2
    exit 125
  fi
  probe
  ;;
logs)
  if [ -n "${MOCK_LOGS_FAIL:-}" ]; then
    echo "Error response from daemon: mock timeout" >&2
    exit 1
  fi
  printf 'info: start of service\n[error] mock upstream timeout\n'
  # The domain crosses the 200-character cut, so masking must come first.
  printf '[error] %s plex.%s\n' "$(printf 'x%.0s' {1..182})" "${MOCK_DOMAIN}"
  ;;
exec)
  case "$2:$3" in
  -i:adguard-unbound) probe ;;
  -i:adguard-redis) redis ;;
  adguard-unbound:/bin/sh)
    shift 7
    for opt in "$@"; do
      printf '@@opt %s %s\n' "${opt}" "$(awk -v o="${opt}" '$1 == o { print $2 }' "${MOCK_DIR}/unbound-options")"
    done
    printf '@@status\nversion: 1.26.2\nuptime: 90061 seconds\n@@stats\n'
    if [ -n "${MOCK_STATS1_FAIL:-}" ]; then
      echo 'error: could not SSL_read'
    else
      unbound_stats 10
    fi
    ;;
  adguard-unbound:unbound-control)
    if [ -n "${MOCK_CACHE_STUCK:-}" ]; then unbound_stats 10; else unbound_stats 12; fi
    ;;
  adguard:wget) api "${*: -1}" ;;
  *) exit 1 ;;
  esac
  ;;
*) exit 1 ;;
esac
