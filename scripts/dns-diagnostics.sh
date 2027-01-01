#!/bin/bash
# dns-diagnostics.sh - read-only health report for the AdGuard, Unbound and
# Redis DNS stack in services/adguard.
#
# Run it on the host that runs the stack when DNS misbehaves and paste the
# whole output into the issue or chat:
#   bash /mnt/vm-pool/apps/scripts/dns-diagnostics.sh [options] [name ...]
#
# It changes nothing: every check is a DNS query, a docker inspect, exec or
# logs read, or an AdGuard API GET. Expected values (images, Unbound tuning,
# the Redis cap and internal A records) come from the tracked config, so the
# checks follow Renovate bumps and config changes without edits here.
#
# Secret hygiene: sudo logs the argv and environment of child processes (see
# docs/INFRASTRUCTURE.md), so nothing secret is exported or put on argv. The
# Redis password goes from docker inspect into an unexported variable and
# reaches redis-cli on stdin. The local domain comes from DOMAINNAME or the
# decrypted services/adguard/.env and is printed as <DOMAINNAME> unless -S is
# given.

# Never trace or auto-export: the Redis password passes through shell variables.
set +xa
set -uo pipefail

usage() {
    cat <<'EOF'
Usage: dns-diagnostics.sh [-d apps_dir] [-i nas_ip] [-p resolver] [-S] [name ...]

Read-only diagnostics for AdGuard, Unbound and Redis. Exits 0 when no check
fails, 1 when one does and 2 on usage errors.

  -d DIR   Repository checkout (default: the checkout holding this script)
  -i IP    Address AdGuard listens on (default: source address of the default route)
  -p IP    Public resolver for the outside view (default: 1.1.1.1)
  -S       Show the local domain instead of <DOMAINNAME>
  -h       Show this help

Each extra name is looked up through AdGuard, Unbound and the public resolver,
with AdGuard's filtering verdict. A name without a dot gets .<DOMAINNAME>.
EOF
}

# unset drops exports inherited from the caller before the first child process,
# so the Redis password loaded later never reaches a child's environment.
unset REDIS_PW escaped

APPS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NAS_IP=""
NAS_IP_SOURCE=""
PUBLIC_DNS="1.1.1.1"
PUBLIC_OK=0
ADGUARD_UP=0
SHOW_DOMAIN=0
LOOKUPS=()
DOMAINNAME="${DOMAINNAME:-}"
DOMAIN_SOURCE="environment"
[ -n "${DOMAINNAME}" ] || DOMAIN_SOURCE=""
UNBOUND_IP=""
PROBE_IMAGE=""
PROBE_QUEUE=""
REDIS_PW=""
DOCKER=(docker)
SUDO=()
PASS_COUNT=0
FAIL_COUNT=0
WARN_COUNT=0
LONG_RUNNING=(adguard adguard-unbound adguard-redis)
ONE_SHOT=(adguard-unbound-init adguard-unbound-flush adguard-init)
UNBOUND_CONTROL=(unbound-control -c /usr/local/unbound/conf.d/remote-control.conf)
UNBOUND_OPTIONS=(prefetch prefetch-key serve-expired serve-expired-ttl serve-expired-client-timeout
    msg-cache-size rrset-cache-size key-cache-size neg-cache-size)
declare -A ENV_IPS=() Q_RCODE=() Q_FLAGS=() Q_MS=() Q_A=() Q_ERR=()
declare -A C_STATE=() C_HEALTH=() C_CODE=() C_RESTARTS=() C_OOM=() C_IMAGE=()

# Runs inside the Unbound image, which has sh and drill but no coreutils. Reads
# "id server port name type flags" lines and prints each query's drill output
# between markers that parse_drill understands.
# shellcheck disable=SC2016 # expanded by the container's shell
PROBE_SCRIPT='while read -r id srv port name type flags; do
[ "${flags}" = - ] && flags=
echo "@@@ ${id}"
drill ${flags} -p "${port}" "@${srv}" "${name}" "${type}" 2>&1
echo "@@@rc $?"
done'

pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf 'PASS  %s\n' "$*"
}
fail() {
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL  %s\n' "$*"
}
warn() {
    WARN_COUNT=$((WARN_COUNT + 1))
    printf 'WARN  %s\n' "$*"
}
info() { printf 'INFO  %s\n' "$*"; }
detail() { printf '      %s\n' "$*"; }
section() { printf '\n== %s\n' "$*"; }

is_ipv4() {
    [[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
    local octet
    for octet in "${BASH_REMATCH[@]:1}"; do
        [ "$((10#${octet}))" -le 255 ] || return 1
    done
}

# Runs a command with a time limit when coreutils timeout is available.
bounded() {
    local secs="$1"
    shift
    if command -v timeout >/dev/null 2>&1; then
        timeout "${secs}" "$@"
    else
        "$@"
    fi
}

dk() {
    local secs="$1"
    shift
    bounded "${secs}" "${DOCKER[@]}" "$@"
}

# Prints a value as bytes. Unbound reads k/m/g as powers of 1024; Redis reads
# k/m/g as powers of 1000 and kb/mb/gb as powers of 1024. Other values pass
# through unchanged.
to_bytes() {
    local value="${1,,}" style="${2:-unbound}" base=1024 unit num
    case "${value}" in
    *[0-9][kmg]b)
        unit="${value: -2:1}"
        num="${value%??}"
        ;;
    *[0-9][kmg])
        unit="${value: -1}"
        num="${value%?}"
        [ "${style}" != redis ] || base=1000
        ;;
    *)
        printf '%s\n' "$1"
        return 0
        ;;
    esac
    case "${num}" in
    '' | *[!0-9]*)
        printf '%s\n' "$1"
        return 0
        ;;
    *) ;;
    esac
    case "${unit}" in
    k) printf '%s\n' "$((num * base))" ;;
    m) printf '%s\n' "$((num * base * base))" ;;
    *) printf '%s\n' "$((num * base * base * base))" ;;
    esac
}

# Prints none, zero, loopback, private (RFC 1918, CGNAT, link-local) or public.
classify_ip() {
    local ip="$1" a b rest
    IFS=. read -r a b rest <<<"${ip}"
    if ! is_ipv4 "${ip}"; then
        echo none
        return 0
    fi
    case "${a}.${b}" in
    0.0) [ "${ip}" = 0.0.0.0 ] && echo zero || echo public ;;
    127.*) echo loopback ;;
    10.* | 192.168 | 169.254) echo private ;;
    172.*) if [ "${b}" -ge 16 ] && [ "${b}" -le 31 ]; then echo private; else echo public; fi ;;
    100.*) if [ "${b}" -ge 64 ] && [ "${b}" -le 127 ]; then echo private; else echo public; fi ;;
    *) echo public ;;
    esac
}

# Replaces the local domain with <DOMAINNAME>, case-insensitively, so pasted
# output does not reveal it.
mask_output() {
    if [ "${SHOW_DOMAIN}" -eq 1 ] || [ -z "${DOMAINNAME}" ]; then
        cat
        return 0
    fi
    awk -v d="${DOMAINNAME,,}" '{
        s = $0; out = ""
        while ((i = index(tolower(s), d)) > 0) {
            out = out substr(s, 1, i - 1) "<DOMAINNAME>"
            s = substr(s, i + length(d))
        }
        print out s
        fflush()
    }'
}

# Masks the domain in a line before cutting it to $2 characters, so a cut
# through the domain cannot leave an unmasked prefix.
clip() {
    local text
    text="$(mask_output <<<"$1")"
    printf '%s' "${text:0:$2}"
}

# Turns PROBE_SCRIPT output into "id|rcode|flags|ms|A and AAAA values|error".
parse_drill() {
    awk '
        function flush() {
            if (id != "") printf "%s|%s|%s|%s|%s|%s\n", id, rcode, flags, ms, ans, err
            id = ""
        }
        /^@@@ / { flush(); id = $2; rcode = flags = ms = ans = err = sect = ""; next }
        /^@@@rc / { if (rcode == "" && err == "") err = "drill exit " $2; flush(); next }
        id == "" { next }
        /^;; ->>HEADER<<-/ { if (match($0, /rcode: [A-Z]+/)) rcode = substr($0, RSTART + 7, RLENGTH - 7); next }
        /^;; flags:/ { f = $0; sub(/^;; flags: */, "", f); sub(/ *;.*$/, "", f); flags = f; next }
        /^;; ANSWER SECTION:/ { sect = "answer"; next }
        /^;; Query time:/ { ms = $4; next }
        /^;;/ { sect = ""; next }
        /^Error/ || /^\*\*\*/ { e = $0; gsub(/\|/, "/", e); err = e; next }
        sect == "answer" && ($4 == "A" || $4 == "AAAA") { ans = (ans == "" ? $5 : ans " " $5) }
        END { flush() }
    '
}

queue() {
    PROBE_QUEUE+="$1 $2 $3 $4 $5 ${6:--}"$'\n'
}

# Sends PROBE_QUEUE through a throwaway host-network container ("run", the
# LAN client's view) or through adguard-unbound ("exec", the resolver's view)
# and stores the results in the Q_* arrays.
run_probe() {
    local mode="$1" pending="${PROBE_QUEUE}" id rcode flags ms answers err
    local -a cmd
    PROBE_QUEUE=""
    [ -n "${pending}" ] || return 0
    if [ "${mode}" = exec ]; then
        cmd=(exec -i adguard-unbound /bin/sh -c "${PROBE_SCRIPT}")
    else
        cmd=(run --rm -i --network host --read-only --cap-drop ALL
            --security-opt no-new-privileges --memory 64m --pids-limit 50
            --pull never --entrypoint /bin/sh "${PROBE_IMAGE}" -c "${PROBE_SCRIPT}")
    fi
    local out rc line
    out="$(dk 180 "${cmd[@]}" <<<"${pending}" 2>&1)"
    rc=$?
    while IFS='|' read -r id rcode flags ms answers err; do
        [ -n "${id}" ] || continue
        Q_RCODE["${id}"]="${rcode}"
        Q_FLAGS["${id}"]="${flags}"
        Q_MS["${id}"]="${ms}"
        Q_A["${id}"]="${answers}"
        Q_ERR["${id}"]="${err}"
    done < <(parse_drill <<<"${out}")
    # Docker errors (missing image, container not running) print before any
    # marker; attach them to every query that got no result.
    line="$(awk '/^@@@ / { exit } NF { print; exit }' <<<"${out}")"
    while read -r id _; do
        [ -z "${id}" ] || [ -n "${Q_RCODE[${id}]:-}${Q_ERR[${id}]:-}" ] ||
            Q_ERR["${id}"]="docker exit ${rc}: $(clip "${line}" 160)"
    done <<<"${pending}"
}

q_desc() {
    local id="$1"
    if [ -n "${Q_RCODE[${id}]:-}" ]; then
        printf '%s %s (%s ms)' "${Q_RCODE[${id}]}" "${Q_A[${id}]:--}" "${Q_MS[${id}]:-?}"
    else
        printf 'no reply: %s' "${Q_ERR[${id}]:-no result}"
    fi
}

# Prints the first A or AAAA answer of a query, or nothing.
q_first() {
    local answers="${Q_A[$1]:-}"
    printf '%s' "${answers%% *}"
}

# True when query names and log lines could reveal the domain: it is unknown,
# so mask_output cannot hide it, and -S was not given.
names_hidden() {
    [ "${SHOW_DOMAIN}" -eq 0 ] && [ -z "${DOMAINNAME}" ]
}

q_has() {
    local id="$1" want="$2" answer
    for answer in ${Q_A[${id}]:-}; do
        [ "${answer}" != "${want}" ] || return 0
    done
    return 1
}

# Prints the first value of a key in one service of the AdGuard compose file.
# A single awk pass: an early-exiting reader behind a pipe would SIGPIPE the
# writer and fail under pipefail.
compose_field() {
    awk -v svc="  $1:" -v key="$2:" '
        $0 == svc { on = 1; next }
        on && (/^  [A-Za-z0-9_-]+:/ || /^[^ ]/) { exit }
        on && $1 == key { print $2; exit }
    ' "${APPS_DIR}/services/adguard/compose.yaml"
}

compose_image() {
    compose_field "$1" image
}

# Prints the adguard-redis command value that follows a "- "--flag"" entry.
compose_redis_arg() {
    awk -v flag="\"$1\"" '
        $0 == "  adguard-redis:" { on = 1; next }
        on && (/^  [A-Za-z0-9_-]+:/ || /^[^ ]/) { exit }
        on && $1 == "-" && $2 == flag { getline; v = $2; gsub(/"/, "", v); print v; exit }
    ' "${APPS_DIR}/services/adguard/compose.yaml"
}

overrides_opt() {
    awk -v key="$1:" '$1 == key { print $2; exit }' \
        "${APPS_DIR}/services/adguard/config/unbound/conf.d/server-overrides.conf"
}

# Prints the fallback_dns upstreams from the tracked AdGuardHome.yaml.
adguard_fallback_dns() {
    awk '/^  fallback_dns:/ { on = 1; next } on && /^    - / { print $2; next } on { exit }' \
        "${APPS_DIR}/services/adguard/config/conf/AdGuardHome.yaml"
}

# Prints the host of an upstream address without scheme, port or path, so
# https://9.9.9.9/dns-query and https://9.9.9.9:443/dns-query compare equal.
upstream_host() {
    local host="${1#*://}"
    host="${host%%/*}"
    printf '%s' "${host%:*}"
}

# Prints "label|IP_VAR" for every "<label>.${DOMAINNAME} A ${IP_VAR}" record.
a_records() {
    sed -nE 's/^[[:space:]]*local-data: "([A-Za-z0-9_-]+)\.\$\{DOMAINNAME\}\.? A \$\{(IP_[A-Za-z0-9_]+)\}".*/\1|\2/p' \
        "${APPS_DIR}/services/adguard/config/unbound/conf.d/a-records.conf"
}

# Reads DOMAINNAME (unless already set) and IP_* from the decrypted
# services/adguard/.env into unexported variables. Other keys, including
# secrets, are skipped. Falls back to sudo when the file is root-owned.
load_adguard_env() {
    local file="${APPS_DIR}/services/adguard/.env" line key value env_domain=""
    local -a reader=(cat -- "${file}")
    [ -f "${file}" ] || return 1
    [ -r "${file}" ] || reader=("${SUDO[@]}" cat -- "${file}")
    while IFS= read -r line || [ -n "${line}" ]; do
        line="${line%$'\r'}"
        key="${line%%=*}"
        [ "${key}" != "${line}" ] || continue
        value="${line#*=}"
        case "${value}" in
        \"*\" | \'*\') [ "${#value}" -lt 2 ] || value="${value:1:${#value}-2}" ;;
        *) ;;
        esac
        case "${key}" in
        DOMAINNAME) env_domain="${value}" ;;
        IP_*) ENV_IPS["${key}"]="${value}" ;;
        *) ;;
        esac
    done < <(bounded 30 "${reader[@]}" 2>/dev/null)
    if [ -z "${DOMAINNAME}" ] && [ -n "${env_domain}" ]; then
        DOMAINNAME="${env_domain}"
        DOMAIN_SOURCE="services/adguard/.env"
    fi
}

# Picks the address LAN clients query: -i, else the source address of the
# default route, else the first global address outside container bridges.
detect_nas_ip() {
    local candidate=""
    if [ -n "${NAS_IP}" ]; then
        NAS_IP_SOURCE="-i"
        return 0
    fi
    candidate="$(ip -4 route get 1.1.1.1 2>/dev/null |
        awk '{ for (i = 1; i < NF; i++) if ($i == "src") { print $(i + 1); exit } }')"
    if is_ipv4 "${candidate}"; then
        NAS_IP="${candidate}"
        NAS_IP_SOURCE="default route"
        return 0
    fi
    candidate="$(ip -4 -o addr show scope global 2>/dev/null |
        awk '$2 !~ /^(docker|br-|veth|virbr|incus|lxc|cni|podman|tailscale|wg)/ { sub(/\/.*/, "", $4); print $4; exit }')"
    if is_ipv4 "${candidate}"; then
        NAS_IP="${candidate}"
        NAS_IP_SOURCE="first global interface"
        return 0
    fi
    NAS_IP_SOURCE="not detected, pass -i"
    return 1
}

parse_args() {
    local opt
    OPTIND=1
    while getopts ":d:i:p:Sh" opt; do
        case "${opt}" in
        d) APPS_DIR="${OPTARG%/}" ;;
        i) NAS_IP="${OPTARG}" ;;
        p) PUBLIC_DNS="${OPTARG}" ;;
        S) SHOW_DOMAIN=1 ;;
        h)
            usage
            return 3
            ;;
        :)
            echo "ERROR: -${OPTARG} needs a value." >&2
            return 2
            ;;
        *)
            echo "ERROR: unknown option -${OPTARG}." >&2
            usage >&2
            return 2
            ;;
        esac
    done
    shift $((OPTIND - 1))
    LOOKUPS=("$@")
    if [ -n "${NAS_IP}" ] && ! is_ipv4 "${NAS_IP}"; then
        echo "ERROR: -i needs an IPv4 address." >&2
        return 2
    fi
    if ! is_ipv4 "${PUBLIC_DNS}"; then
        echo "ERROR: -p needs an IPv4 address." >&2
        return 2
    fi
    if [ ! -f "${APPS_DIR}/services/adguard/compose.yaml" ]; then
        echo "ERROR: ${APPS_DIR} has no services/adguard/compose.yaml; pass -d." >&2
        return 2
    fi
}

section_header() {
    local rev
    rev="$(git -C "${APPS_DIR}" rev-parse --short HEAD 2>/dev/null)" || rev="unknown"
    printf 'DNS diagnostics for services/adguard\n'
    detail "host:     ${HOSTNAME%%.*}"
    detail "time:     $(date '+%Y-%m-%d %H:%M:%S %Z')"
    detail "checkout: ${APPS_DIR} @ ${rev}"
    detail "NAS IP:   ${NAS_IP:-unknown} (${NAS_IP_SOURCE})"
    detail "domain:   ${DOMAINNAME:-unknown} (${DOMAIN_SOURCE:-not found})"
    detail "public:   ${PUBLIC_DNS}"
}

short_image() {
    local ref="${1%@*}"
    printf '%s' "${ref##*/}"
}

section_containers() {
    local name state health code restarts oom image expected
    section "1. Containers and images"
    while IFS='|' read -r name state health code restarts oom image; do
        name="${name#/}"
        [ -n "${name}" ] || continue
        C_STATE["${name}"]="${state}"
        C_HEALTH["${name}"]="${health}"
        C_CODE["${name}"]="${code}"
        C_RESTARTS["${name}"]="${restarts}"
        C_OOM["${name}"]="${oom}"
        C_IMAGE["${name}"]="${image}"
    done < <(dk 30 inspect --format \
        '{{.Name}}|{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{end}}|{{.State.ExitCode}}|{{.RestartCount}}|{{.State.OOMKilled}}|{{.Config.Image}}' \
        "${LONG_RUNNING[@]}" "${ONE_SHOT[@]}" 2>/dev/null)

    for name in "${LONG_RUNNING[@]}"; do
        if [ -z "${C_STATE[${name}]:-}" ]; then
            fail "${name} not found"
            continue
        fi
        health="${C_HEALTH[${name}]:-${C_STATE[${name}]}}"
        [ "${C_STATE[${name}]}" = running ] || health="${C_STATE[${name}]}"
        if [ "${health}" = healthy ]; then
            pass "${name} healthy"
        else
            fail "${name} is ${health}"
            dk 20 inspect --format '{{if .State.Health}}{{range .State.Health.Log}}@@entry{{println}}{{.Output}}{{println}}{{end}}{{end}}' \
                "${name}" 2>/dev/null | awk '/^@@entry$/ { buf = ""; next } NF { buf = buf $0 "\n" } END { printf "%s", buf }' |
                tail -n 3 | while IFS= read -r line; do detail "last health check: $(clip "${line}" 160)"; done
        fi
        [ "${C_RESTARTS[${name}]:-0}" -eq 0 ] || warn "${name} restarted ${C_RESTARTS[${name}]} time(s)"
        [ "${C_OOM[${name}]:-false}" != true ] || warn "${name} was OOM-killed"
        expected="$(compose_image "${name}")"
        if [ "${C_IMAGE[${name}]}" = "${expected}" ]; then
            info "${name} runs $(short_image "${C_IMAGE[${name}]}") (matches compose.yaml)"
        else
            warn "${name} runs $(short_image "${C_IMAGE[${name}]}"), compose.yaml has $(short_image "${expected}") (deploy pending?)"
        fi
    done
    for name in "${ONE_SHOT[@]}"; do
        case "${C_STATE[${name}]:-missing}:${C_CODE[${name}]:-}" in
        exited:0) pass "${name} completed" ;;
        exited:*) fail "${name} exited ${C_CODE[${name}]}" ;;
        missing:*) info "${name} not present" ;;
        *) info "${name} is ${C_STATE[${name}]}" ;;
        esac
    done
    PROBE_IMAGE="${C_IMAGE["adguard-unbound"]:-$(compose_image adguard-unbound)}"
}

running() { [ "${C_STATE[$1]:-}" = running ]; }

section_adguard() {
    local plex
    section "2. Resolution through AdGuard (${NAS_IP:-unknown}:53)"
    plex="${NAS_IP//./-}.0123456789abcdef0123456789abcdef.plex.direct"
    if [ -n "${NAS_IP}" ]; then
        queue a_example "${NAS_IP}" 53 example.com A
        queue a_block "${NAS_IP}" 53 doubleclick.net A
        queue a_plex "${NAS_IP}" 53 "${plex}" A
        queue a_bogus "${NAS_IP}" 53 dnssec-failed.org A
    else
        fail "NAS IP not detected; rerun with -i <address AdGuard listens on>"
    fi
    queue a_refused "${UNBOUND_IP}" 5335 example.com A
    queue p_example "${PUBLIC_DNS}" 53 example.com A
    run_probe run

    [ -z "${Q_RCODE[a_example]:-}" ] || ADGUARD_UP=1
    if [ -n "${NAS_IP}" ]; then
        if [ "${Q_RCODE[a_example]:-}" = NOERROR ] && [ -n "${Q_A[a_example]:-}" ]; then
            pass "example.com via AdGuard: $(q_desc a_example)"
        else
            fail "example.com via AdGuard: $(q_desc a_example)"
        fi
        info "doubleclick.net via AdGuard: $(q_desc a_block) (0.0.0.0 or no answer = blocked)"
        if q_has a_plex "${NAS_IP}"; then
            pass "plex.direct returns the private address ${NAS_IP}"
        else
            fail "plex.direct gives no private answer: $(q_desc a_plex)"
        fi
        case "${Q_RCODE[a_bogus]:-}" in
        SERVFAIL) pass "dnssec-failed.org is SERVFAIL via AdGuard (DNSSEC enforced)" ;;
        NOERROR) fail "dnssec-failed.org resolved via AdGuard: DNSSEC validation is off ($(q_desc a_bogus))" ;;
        *) warn "dnssec-failed.org via AdGuard: $(q_desc a_bogus)" ;;
        esac
    fi
    if [ "${Q_RCODE[a_refused]:-}" = REFUSED ]; then
        pass "Unbound ${UNBOUND_IP}:5335 refuses clients other than AdGuard"
    else
        fail "Unbound ${UNBOUND_IP}:5335 did not refuse a non-AdGuard client: $(q_desc a_refused)"
    fi
    if [ "${Q_RCODE[p_example]:-}" = NOERROR ]; then
        PUBLIC_OK=1
        pass "host reaches public resolver ${PUBLIC_DNS}: $(q_desc p_example)"
    else
        warn "host cannot query public resolver ${PUBLIC_DNS}: $(q_desc p_example)"
    fi
}

stat_value() {
    awk -F= -v k="$1" '$1 == k { print $2; exit }'
}

format_uptime() {
    local s="${1%%.*}"
    case "${s}" in
    '' | *[!0-9]*) printf '%s' "$1" ;;
    *) printf '%dd %dh %dm' "$((s / 86400))" "$((s % 86400 / 3600))" "$((s % 3600 / 60))" ;;
    esac
}

section_unbound() {
    local out opts status before after opt live repo mismatches=0 roots=0 key value queries hits
    section "3. Unbound"
    if ! running adguard-unbound; then
        fail "adguard-unbound is not running; skipping"
        return 0
    fi
    # shellcheck disable=SC2016 # expanded by the container's shell
    out="$(dk 60 exec adguard-unbound /bin/sh -c 'uc="$1"; shift
        for o in "$@"; do echo "@@opt ${o} $(${uc} get_option "${o}" 2>&1)"; done
        echo "@@status"; ${uc} status 2>&1; echo "@@stats"; ${uc} stats_noreset 2>&1' \
        sh "${UNBOUND_CONTROL[*]}" "${UNBOUND_OPTIONS[@]}" 2>&1)"
    opts="$(sed -n 's/^@@opt //p' <<<"${out}")"
    status="$(sed -n '/^@@status$/,/^@@stats$/p' <<<"${out}")"
    before="$(sed -n '/^@@stats$/,$p' <<<"${out}" | stat_value total.num.cachehits)"
    info "Unbound $(awk '$1 == "version:" { print $2 }' <<<"${status}"), up $(format_uptime "$(awk '$1 == "uptime:" { print $2 }' <<<"${status}")")"

    for opt in "${UNBOUND_OPTIONS[@]}"; do
        live="$(awk -v o="${opt}" '$1 == o { $1 = ""; sub(/^ /, ""); print; exit }' <<<"${opts}")"
        repo="$(overrides_opt "${opt}")"
        detail "$(printf '%-30s live %-12s repo %s' "${opt}" "${live:-?}" "${repo:-default}")"
        [ -n "${repo}" ] || continue
        if [ "${live}" != "$(to_bytes "${repo}" unbound)" ]; then
            mismatches=$((mismatches + 1))
            fail "${opt} is '${live}', server-overrides.conf sets ${repo}"
        fi
    done
    [ "${mismatches}" -gt 0 ] || pass "live tuning matches server-overrides.conf (prefetch, serve-expired, cache sizes)"

    queue u_root_a 198.41.0.4 53 . NS
    queue u_root_k 193.0.14.129 53 . NS
    queue u_root_tcp 198.41.0.4 53 . SOA -t
    queue u_signed 127.0.0.1 5335 example.com A -D
    queue u_bogus 127.0.0.1 5335 dnssec-failed.org A
    queue u_cache1 127.0.0.1 5335 example.net A
    queue u_cache2 127.0.0.1 5335 example.net A
    run_probe exec

    for key in u_root_a u_root_k; do
        [ "${Q_RCODE[${key}]:-}" != NOERROR ] || roots=$((roots + 1))
    done
    case "${roots}" in
    2) pass "root servers reachable from Unbound (a: ${Q_MS[u_root_a]} ms, k: ${Q_MS[u_root_k]} ms)" ;;
    1) warn "one root server unreachable: a $(q_desc u_root_a); k $(q_desc u_root_k)" ;;
    *) fail "root servers unreachable from Unbound: $(q_desc u_root_a)" ;;
    esac
    if [ "${Q_RCODE[u_root_tcp]:-}" = NOERROR ]; then
        pass "DNS over TCP to a root server works (${Q_MS[u_root_tcp]} ms)"
    else
        warn "DNS over TCP to a root server failed (large answers may break): $(q_desc u_root_tcp)"
    fi
    if [ "${Q_RCODE[u_signed]:-}" = NOERROR ] && [[ " ${Q_FLAGS[u_signed]:-} " == *" ad "* ]]; then
        pass "DNSSEC: example.com validates (ad flag)"
    else
        fail "DNSSEC: example.com not validated: $(q_desc u_signed), flags '${Q_FLAGS[u_signed]:-}'"
    fi
    if [ "${Q_RCODE[u_bogus]:-}" = SERVFAIL ]; then
        pass "DNSSEC: dnssec-failed.org is SERVFAIL"
    else
        fail "DNSSEC: dnssec-failed.org was not rejected: $(q_desc u_bogus)"
    fi

    out="$(dk 30 exec adguard-unbound "${UNBOUND_CONTROL[@]}" stats_noreset 2>&1)"
    after="$(stat_value total.num.cachehits <<<"${out}")"
    if ! [[ "${before}" =~ ^[0-9]+$ && "${after}" =~ ^[0-9]+$ ]]; then
        fail "cache hits could not be read (${before:-?} -> ${after:-?})"
    elif [ "${after}" -gt "${before}" ]; then
        pass "cache hits increase (${before} -> ${after})"
    else
        fail "cache hits did not increase (${before} -> ${after})"
    fi
    queries="$(stat_value total.num.queries <<<"${out}")"
    hits="$(stat_value total.num.cachehits <<<"${out}")"
    [ "${queries:-0}" -le 0 ] 2>/dev/null || info "cache hit rate $((${hits:-0} * 100 / queries))% of ${queries} queries since start"
    for key in total.num.cachemiss total.num.prefetch total.num.expired total.requestlist.exceeded \
        total.recursion.time.avg total.recursion.time.median num.answer.rcode.SERVFAIL mem.cache.message mem.cache.rrset; do
        value="$(stat_value "${key}" <<<"${out}")"
        [ -z "${value}" ] || detail "${key}=${value}"
    done
}

# Prints the Redis password from the running container's command into
# REDIS_PW. The value never reaches stdout, argv or the environment.
load_redis_password() {
    local line prev=""
    REDIS_PW=""
    while IFS= read -r line; do
        if [ "${prev}" = "--requirepass" ]; then
            REDIS_PW="${line}"
            break
        fi
        prev="${line}"
    done < <(dk 20 inspect --format '{{range .Config.Cmd}}{{println .}}{{end}}' adguard-redis 2>/dev/null)
}

section_redis() {
    local out want_mm want_policy mm policy
    section "4. Redis cache"
    if ! running adguard-redis; then
        fail "adguard-redis is not running; skipping"
        return 0
    fi
    load_redis_password
    # Encoded inside the stdin writer, which runs only builtins.
    out="$({
        if [ -n "${REDIS_PW}" ]; then
            escaped="${REDIS_PW//\\/\\\\}"
            escaped="${escaped//\"/\\\"}"
            printf 'AUTH "%s"\n' "${escaped}"
        fi
        printf '%s\n' 'CONFIG GET maxmemory' 'CONFIG GET maxmemory-policy' 'INFO memory' 'INFO stats' 'ECHO @@dbsize' 'DBSIZE'
    } | dk 30 exec -i adguard-redis redis-cli 2>&1)"
    REDIS_PW=""
    out="${out//$'\r'/}"
    if grep -Eq '^(WRONGPASS|NOAUTH|ERR|Could not connect)' <<<"${out}"; then
        fail "redis-cli: $(grep -Em1 '^(WRONGPASS|NOAUTH|ERR|Could not connect)' <<<"${out}" | cut -c1-120)"
        return 0
    fi
    want_mm="$(compose_redis_arg --maxmemory)"
    want_policy="$(compose_redis_arg --maxmemory-policy)"
    mm="$(awk 'prev == "maxmemory" { print; exit } { prev = $0 }' <<<"${out}")"
    policy="$(awk 'prev == "maxmemory-policy" { print; exit } { prev = $0 }' <<<"${out}")"
    if [ -n "${mm}" ] && [ "${mm}" = "$(to_bytes "${want_mm}" redis)" ]; then
        pass "maxmemory ${mm} bytes matches compose.yaml (${want_mm})"
    else
        fail "maxmemory is '${mm}', compose.yaml sets ${want_mm:-nothing}"
    fi
    if [ -n "${policy}" ] && [ "${policy}" = "${want_policy}" ]; then
        pass "maxmemory-policy ${policy}"
    else
        fail "maxmemory-policy is '${policy}', compose.yaml sets ${want_policy:-nothing}"
    fi
    detail "used $(awk -F: '$1 == "used_memory_human" { print $2 }' <<<"${out}") (peak $(awk -F: '$1 == "used_memory_peak_human" { print $2 }' <<<"${out}")), keys $(awk 'prev == "@@dbsize" { print; exit } { prev = $0 }' <<<"${out}")"
    detail "evicted_keys=$(awk -F: '$1 == "evicted_keys" { print $2 }' <<<"${out}") keyspace_hits=$(awk -F: '$1 == "keyspace_hits" { print $2 }' <<<"${out}") keyspace_misses=$(awk -F: '$1 == "keyspace_misses" { print $2 }' <<<"${out}")"
}

section_domain() {
    local label var name i=0 expected first got rcode classes answer ok_count
    local -a names=() vars=() order=() nxdomain=() nodata=() public=()
    local -A total=() good=() sample=()
    section "5. Local domain (${DOMAINNAME:-unknown})"
    if [ -z "${DOMAINNAME}" ]; then
        warn "DOMAINNAME unknown: services/adguard/.env is missing or unreadable; set DOMAINNAME to check internal names"
        return 0
    fi
    while IFS='|' read -r label var; do
        names+=("${label,,}.${DOMAINNAME}")
        vars+=("${var}")
    done < <(a_records)
    [ "${#ENV_IPS[@]}" -gt 0 ] || warn "no IP_* values read from services/adguard/.env; only checking that names resolve to private addresses"

    if running adguard-unbound; then
        for i in "${!names[@]}"; do
            queue "u_${i}" 127.0.0.1 5335 "${names[${i}]}" A
        done
        run_probe exec
    else
        fail "adguard-unbound is not running; internal records checked through AdGuard only"
    fi
    for i in "${!names[@]}"; do
        var="${vars[${i}]}"
        if [ -z "${total[${var}]:-}" ]; then
            order+=("${var}")
            sample["${var}"]="${i}"
            total["${var}"]=0
            good["${var}"]=0
        fi
        total["${var}"]=$((total[${var}] + 1))
        expected="${ENV_IPS[${var}]:-}"
        got="u_${i}"
        if [ -n "${expected}" ] && q_has "${got}" "${expected}"; then
            good["${var}"]=$((good[${var}] + 1))
        elif [ -z "${expected}" ] && [ "$(classify_ip "$(q_first "${got}")")" = private ]; then
            good["${var}"]=$((good[${var}] + 1))
        elif running adguard-unbound; then
            fail "${names[${i}]} via Unbound: $(q_desc "${got}"), expected ${var}=${expected:-a private address}"
        fi
    done

    if [ "${ADGUARD_UP}" -ne 1 ]; then
        fail "AdGuard did not answer in section 2; internal names checked through Unbound only"
    else
        queue g_canary "${NAS_IP}" 53 "healthcheck.${DOMAINNAME}" A
        queue g_nx "${NAS_IP}" 53 "dnsdiag-nx-${RANDOM}${RANDOM}.${DOMAINNAME}" A
        [ "${#names[@]}" -eq 0 ] || queue g_https "${NAS_IP}" 53 "${names[0]}" TYPE65
        for var in "${order[@]}"; do
            queue "g_${sample[${var}]}" "${NAS_IP}" 53 "${names[${sample[${var}]}]}" A
        done
        run_probe run
        if q_has g_canary 127.0.0.1; then
            pass "healthcheck.${DOMAINNAME} canary via AdGuard: $(q_desc g_canary)"
        else
            fail "healthcheck.${DOMAINNAME} canary via AdGuard: $(q_desc g_canary)"
        fi
    fi
    for var in "${order[@]}"; do
        first="${sample[${var}]}"
        expected="${ENV_IPS[${var}]:-private}"
        ok_count="${good[${var}]}/${total[${var}]}"
        if [ "${ADGUARD_UP}" -eq 1 ] && ! { q_has "g_${first}" "${expected}" ||
            { [ "${expected}" = private ] && [ "$(classify_ip "$(q_first "g_${first}")")" = private ]; }; }; then
            fail "${names[${first}]} via AdGuard: $(q_desc "g_${first}"), expected ${var}=${expected}"
        elif running adguard-unbound && [ "${good[${var}]}" -ne "${total[${var}]}" ]; then
            continue
        elif running adguard-unbound && [ "${ADGUARD_UP}" -eq 1 ]; then
            pass "${var}=${expected}: ${ok_count} names via Unbound, ${names[${first}]} via AdGuard (${Q_MS[g_${first}]:-?} ms)"
        elif running adguard-unbound; then
            pass "${var}=${expected}: ${ok_count} names via Unbound"
        elif [ "${ADGUARD_UP}" -eq 1 ]; then
            pass "${var}=${expected}: ${names[${first}]} via AdGuard (${Q_MS[g_${first}]:-?} ms)"
        fi
    done
    if [ "${ADGUARD_UP}" -eq 1 ]; then
        if [ "${Q_RCODE[g_nx]:-}" = NXDOMAIN ]; then
            pass "unknown names under ${DOMAINNAME} return NXDOMAIN (static split-horizon zone)"
        else
            fail "unknown name under ${DOMAINNAME}: $(q_desc g_nx), expected NXDOMAIN"
        fi
        if [ "${#names[@]}" -gt 0 ] && [ "${Q_RCODE[g_https]:-}" = NOERROR ]; then
            pass "HTTPS (type 65) query for ${names[0]} returns NOERROR, not SERVFAIL"
        elif [ "${#names[@]}" -gt 0 ]; then
            fail "HTTPS (type 65) query for ${names[0]}: $(q_desc g_https), expected NOERROR"
        fi
    fi

    if [ "${PUBLIC_OK}" -ne 1 ]; then
        info "public view skipped: ${PUBLIC_DNS} is unreachable"
        return 0
    fi
    for i in "${!names[@]}"; do
        queue "p_${i}" "${PUBLIC_DNS}" 53 "${names[${i}]}" A
    done
    run_probe run
    for i in "${!names[@]}"; do
        rcode="${Q_RCODE[p_${i}]:-}"
        classes=" "
        for answer in ${Q_A[p_${i}]:-}; do
            classes+="$(classify_ip "${answer}") "
        done
        if [ "${rcode}" = NXDOMAIN ]; then
            nxdomain+=("${names[${i}]}")
        elif [ "${rcode}" != NOERROR ]; then
            info "${names[${i}]} via ${PUBLIC_DNS}: $(q_desc "p_${i}")"
        elif [[ "${classes}" == *" private "* || "${classes}" == *" loopback "* ]]; then
            warn "${names[${i}]} has a private address in public DNS (${Q_A[p_${i}]})"
        elif [[ "${classes}" == *" public "* ]]; then
            public+=("${names[${i}]%%.*}")
        else
            nodata+=("${names[${i}]}")
        fi
    done
    info "public view via ${PUBLIC_DNS}: ${#nxdomain[@]} NXDOMAIN, ${#nodata[@]} without an A record, ${#public[@]} with a public address"
    [ "${#public[@]}" -eq 0 ] || detail "public: ${public[*]}"
}

section_adguard_api() {
    local json upstream count ms fallbacks=" "
    section "6. AdGuard status, statistics and query log"
    if ! running adguard; then
        fail "adguard is not running; skipping"
        return 0
    fi
    if ! command -v jq >/dev/null 2>&1; then
        info "jq not installed; skipping the AdGuard API"
        return 0
    fi
    json="$(dk 20 exec adguard wget -qO- http://127.0.0.1:80/control/status 2>/dev/null)"
    if [ "$(jq -r '.running // false' <<<"${json}" 2>/dev/null)" != true ]; then
        fail "AdGuard API status: not running or unreachable"
        return 0
    fi
    info "AdGuard $(jq -r '.version' <<<"${json}")"
    if [ "$(jq -r '.protection_enabled' <<<"${json}")" = true ]; then
        pass "AdGuard protection enabled"
    else
        warn "AdGuard protection is disabled"
    fi
    for upstream in $(adguard_fallback_dns); do
        fallbacks+="$(upstream_host "${upstream}") "
    done
    json="$(dk 20 exec adguard wget -qO- http://127.0.0.1:80/control/stats 2>/dev/null)"
    jq -r '"stats: \(.num_dns_queries) queries, \(.num_blocked_filtering) blocked, avg \((.avg_processing_time // 0) * 1000 | floor) ms (\(.time_units))"' \
        <<<"${json}" 2>/dev/null | while IFS= read -r line; do info "${line}"; done
    while read -r upstream count ms; do
        if [ "${upstream#udp://}" = "${UNBOUND_IP}:5335" ]; then
            detail "upstream ${upstream} (Unbound): ${count} answers, avg ${ms} ms"
        elif [[ "${fallbacks}" == *" $(upstream_host "${upstream}") "* ]]; then
            warn "AdGuard used fallback ${upstream} for ${count} answers, avg ${ms} ms (Unbound did not answer)"
        else
            detail "upstream ${upstream}: ${count} answers, avg ${ms} ms (not Unbound or fallback_dns, e.g. local_ptr_upstreams)"
        fi
    done < <(jq -r '((.top_upstreams_avg_time // []) | add // {}) as $t | (.top_upstreams_responses // [])[] | to_entries[] |
        "\(.key) \(.value) \((($t[.key] // 0) * 1000) | floor)"' <<<"${json}" 2>/dev/null)
    json="$(dk 30 exec adguard wget -qO- 'http://127.0.0.1:80/control/querylog?limit=500' 2>/dev/null)"
    jq -r '[.data[]?] as $d | "query log: last \($d | length) queries since \($d[-1].time // "?"): \([$d[] | select(.status == "SERVFAIL")] | length) SERVFAIL, \([$d[] | select((.elapsedMs | tonumber? // 0) > 1000)] | length) slower than 1 s"' \
        <<<"${json}" 2>/dev/null | while IFS= read -r line; do info "${line}"; done
    if names_hidden; then
        info "query names hidden: the domain is unknown, so it cannot be masked (pass -S to show them)"
        return 0
    fi
    jq -r '[.data[]? | select(.status == "SERVFAIL") | .question.name] | group_by(.) | map([length, .[0]]) | sort_by(-.[0]) | .[:5][] | "SERVFAIL x\(.[0]) \(.[1])"' \
        <<<"${json}" 2>/dev/null | while IFS= read -r line; do detail "${line}"; done
    # AdGuard Home v1 deprecates response_status=blocked; these two reasons are
    # what it matched, and both v0.107 and v1 accept the reason filter.
    json="$(dk 30 exec adguard wget -qO- 'http://127.0.0.1:80/control/querylog?limit=10&reason=FilteredBlackList&reason=FilteredBlockedService' 2>/dev/null)"
    jq -r '[.data[]? | .question.name] | unique | join(" ")' <<<"${json}" 2>/dev/null |
        while IFS= read -r line; do [ -z "${line}" ] || detail "recently blocked: ${line}"; done
}

section_logs() {
    local name lines count rc
    section "7. Container log errors and warnings (last hour)"
    for name in "${LONG_RUNNING[@]}"; do
        running "${name}" || continue
        lines="$(dk 30 logs --since 1h "${name}" 2>&1)"
        rc=$?
        if [ "${rc}" -ne 0 ]; then
            lines="${lines%%$'\n'*}"
            warn "${name}: could not read logs (exit ${rc}): $(clip "${lines}" 160)"
            continue
        fi
        lines="$(grep -Ei 'error|fail|fatal|panic|warn|oom' <<<"${lines}")"
        if [ -z "${lines}" ]; then
            info "${name}: none"
            continue
        fi
        count="$(grep -c . <<<"${lines}")"
        if names_hidden; then
            info "${name}: ${count} line(s), hidden because the domain is unknown (pass -S to show them)"
            continue
        fi
        info "${name}: ${count} line(s), last 5:"
        tail -n 5 <<<"${lines}" | while IFS= read -r line; do detail "$(clip "${line}" 200)"; done
    done
}

section_lookups() {
    local name i json
    local -a names=()
    section "8. Lookups"
    for name in "${LOOKUPS[@]}"; do
        name="${name%.}"
        [[ "${name}" == *.* ]] || [ -z "${DOMAINNAME}" ] || name="${name}.${DOMAINNAME}"
        names+=("${name}")
    done
    for i in "${!names[@]}"; do
        [ -z "${NAS_IP}" ] || queue "l_a_${i}" "${NAS_IP}" 53 "${names[${i}]}" A
        [ -z "${NAS_IP}" ] || queue "l_aaaa_${i}" "${NAS_IP}" 53 "${names[${i}]}" AAAA
        queue "l_p_${i}" "${PUBLIC_DNS}" 53 "${names[${i}]}" A
    done
    run_probe run
    if running adguard-unbound; then
        for i in "${!names[@]}"; do
            queue "l_u_${i}" 127.0.0.1 5335 "${names[${i}]}" A
        done
        run_probe exec
    fi
    for i in "${!names[@]}"; do
        detail "${names[${i}]}"
        detail "  AdGuard A     $(q_desc "l_a_${i}")"
        detail "  AdGuard AAAA  $(q_desc "l_aaaa_${i}")"
        detail "  Unbound A     $(q_desc "l_u_${i}")"
        detail "  ${PUBLIC_DNS} A $(q_desc "l_p_${i}")"
        if running adguard && command -v jq >/dev/null 2>&1; then
            json="$(dk 20 exec adguard wget -qO- "http://127.0.0.1:80/control/filtering/check_host?name=${names[${i}]}" 2>/dev/null)"
            detail "  filtering     $(jq -r '[.reason // "?", ((.rules // [])[0].text // empty)] | join(" ")' <<<"${json}" 2>/dev/null)"
        fi
    done
}

run_report() {
    section_header
    section_containers
    section_adguard
    section_unbound
    section_redis
    section_domain
    section_adguard_api
    section_logs
    [ "${#LOOKUPS[@]}" -eq 0 ] || section_lookups
    printf '\nResult: %d passed, %d failed, %d warnings\n' "${PASS_COUNT}" "${FAIL_COUNT}" "${WARN_COUNT}"
    [ "${FAIL_COUNT}" -eq 0 ]
}

main() {
    local rc=0
    parse_args "$@" || rc=$?
    [ "${rc}" -ne 3 ] || return 0
    [ "${rc}" -eq 0 ] || return "${rc}"
    if [ "${EUID}" -ne 0 ]; then
        SUDO=(sudo)
        DOCKER=(sudo docker)
    fi
    if ! command -v docker >/dev/null 2>&1; then
        echo "ERROR: docker not found; run this on the host that runs services/adguard." >&2
        return 2
    fi
    UNBOUND_IP="$(compose_field adguard-unbound ipv4_address)"
    UNBOUND_IP="${UNBOUND_IP:-172.30.53.2}"
    load_adguard_env || true
    case "${DOMAINNAME}" in
    *[!A-Za-z0-9.-]*) DOMAINNAME="" ;;
    *) ;;
    esac
    detect_nas_ip || true
    run_report 2>&1 | mask_output
    return "${PIPESTATUS[0]}"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
