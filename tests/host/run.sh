#!/bin/bash
# By-hand host tests: run one scenario on the real server, isolated from
# production, and print a short summary to paste back into chat. dccd.sh never
# discovers anything under tests/. See tests/README.md ("Host tests").
#
#   sudo bash tests/host/run.sh list                 scenarios and leftovers
#   sudo bash tests/host/run.sh plan <scenario>      dry run: preflight, no changes
#   sudo bash tests/host/run.sh run <scenario> --yes [--zfs <parent>] [--keep]
#   sudo bash tests/host/run.sh clean [--yes]        remove leftovers (lists without --yes)
#   bash tests/host/run.sh check                     static isolation check (CI runs it too)
#
# A scenario is tests/host/<name>/scenario.sh (exit 0 = pass). It names its host
# tools on a "# requires:" line, prints "hosttest-step <name> PASS|FAIL" and
# "hosttest-image <ref>" lines for the summary, and gets only PATH, HOME and
# HOSTTEST_RUN_ID, HOSTTEST_PREFIX, HOSTTEST_LABEL, HOSTTEST_SCRATCH and
# HOSTTEST_REPO_ROOT. Every Docker object it creates must carry the
# HOSTTEST_PREFIX name and the HOSTTEST_LABEL label.
#
# Exit codes: 0 pass, 1 fail, 2 refused.

set -euo pipefail

HOST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${HOST_DIR}/../.." && pwd)"
LABEL_KEY="io.github.devsecninja.hosttest"
ZFS_MARK="org.devsecninja:hosttest-parent"
ZFS_PROP="org.devsecninja:hosttest"
RUN_ID_RE='^[0-9]{8}T[0-9]{6}Z-[0-9a-f]{4}$'
TIMEOUT="${HOSTTEST_TIMEOUT:-20m}"
TMP_BASE="${HOSTTEST_TMP:-/tmp}"
SCRATCH_MARKER=".hosttest-run"

SCENARIO=""
RUN_ID=""
SCRATCH=""
DATASET=""
LOG=""
ZFS_PARENT=""
YES=0
KEEP=0
START=0
SCENARIO_RC=1
SCENARIO_PID=""
TAIL_PID=""

refuse() {
    echo "hosttest: refused: $*" >&2
    exit 2
}

usage() {
    sed -n '6,10s/^# \{0,1\}//p' "${BASH_SOURCE[0]}" >&2
    exit 2
}

# check — reject anything in a scenario that could reach production.
check() {
    local -a patterns=(
        '(traefik|dccd)\.[a-z0-9.-]+"?[[:space:]]*[=:]'
        '^[[:space:]]*ports:|--publish|(^|[[:space:]])-p[[:space:]]+[0-9]'
        '(--net(work)?[= ]+|network_mode:[[:space:]]*)"?host'
        '--privileged|privileged:[[:space:]]*true'
        'docker\.sock'
        '/mnt/'
        '(^|[^a-z_])sops([^a-z_]|$)|SOPS_AGE'
    )
    local -a files hits=()
    local pattern
    mapfile -t files < <(find "${HOST_DIR}" -mindepth 2 -type f \
        \( -name '*.sh' -o -name 'compose*.yaml' -o -name 'compose*.yml' \) | sort)
    [ "${#files[@]}" -gt 0 ] || return 0
    for pattern in "${patterns[@]}"; do
        mapfile -t -O "${#hits[@]}" hits < <(grep -HnE -- "${pattern}" "${files[@]}" || true)
    done
    if [ "${#hits[@]}" -gt 0 ]; then
        echo "hosttest: isolation check failed:" >&2
        printf '  %s\n' "${hits[@]}" >&2
        return 1
    fi
    echo "hosttest: isolation check passed (${#files[@]} files)"
}

# leftovers [run id] — one "kind<TAB>id" line per object from any (or one) run.
leftovers() {
    local filter="label=${LABEL_KEY}${1:+=$1}" dir id
    docker ps -aq --filter "${filter}" | sed 's/^/container\t/'
    docker network ls -q --filter "${filter}" | sed 's/^/network\t/'
    if command -v zfs >/dev/null; then
        zfs list -H -t filesystem -o name,"${ZFS_PROP}" |
            awk -F'\t' -v id="${1:-}" '$2 != "-" && (id == "" || $2 == id) { print "dataset\t" $1 }'
    fi
    # Scratch only when the runner provably made it: a full run id in the name,
    # owned by us, not a symlink, and holding a marker with that same run id.
    for dir in "${TMP_BASE}"/hosttest-*; do
        id="${dir##*/hosttest-}"
        [[ "${id}" =~ ${RUN_ID_RE} ]] || continue
        [ -z "${1:-}" ] || [ "${id}" = "$1" ] || continue
        if [ -L "${dir}" ] || [ ! -d "${dir}" ] || [ ! -O "${dir}" ] ||
            [ "$(cat "${dir}/${SCRATCH_MARKER}" 2>/dev/null)" != "${id}" ]; then
            continue
        fi
        printf 'scratch\t%s\n' "${dir}"
    done
}

# zfs_destroy <dataset> — only a hosttest-<run id> child whose property matches.
zfs_destroy() {
    local name="$1" id
    id="$(zfs get -H -o value "${ZFS_PROP}" "${name}")"
    if [[ ! "${id}" =~ ${RUN_ID_RE} ]] || [ "${name##*/}" != "hosttest-${id}" ]; then
        echo "hosttest: not destroying ${name}: it is not a host test dataset" >&2
        return 1
    fi
    zfs destroy -r "${name}"
}

# remove_leftovers [run id] [keep scratch]
remove_leftovers() {
    local kind id
    while IFS=$'\t' read -r kind id; do
        case "${kind}" in
        container) docker rm -fv "${id}" >/dev/null || true ;;
        network) docker network rm "${id}" >/dev/null || true ;;
        dataset) [ "${2:-0}" = 1 ] || zfs_destroy "${id}" || true ;;
        scratch) [ "${2:-0}" = 1 ] || rm -rf -- "${id}" ;;
        *) ;;
        esac
    done < <(leftovers "${1:-}")
}

# guard_checkout — never run from a checkout holding decrypted secrets (dccd's).
guard_checkout() {
    local found
    found="$(find "${REPO_ROOT}" -path "${REPO_ROOT}/.git" -prune -o \
        \( -name .env -o -name age.key -o -name .dccd.lock -o -name '.decrypted~*' \) -print -quit)"
    [ -z "${found}" ] || refuse "this checkout holds decrypted secrets (${found}); use a fresh clone (tests/README.md)"
}

guard_scenario() {
    [[ "${SCENARIO}" =~ ^[a-z0-9][a-z0-9-]*$ ]] || refuse "invalid scenario name '${SCENARIO}'"
    [ -f "${HOST_DIR}/${SCENARIO}/scenario.sh" ] || refuse "unknown scenario '${SCENARIO}' (see: run.sh list)"
}

guard_leftovers() {
    [ -z "$(leftovers)" ] || refuse "leftovers from an earlier run exist; see: run.sh clean"
}

# guard_docker — every phase (guards, scenario, cleanup) must reach the same
# daemon. The scenario gets a fresh HOME and no DOCKER_* variables, so only the
# local default daemon is consistent.
guard_docker() {
    local ctx
    [ -z "${DOCKER_HOST:-}${DOCKER_CONTEXT:-}" ] ||
        refuse "DOCKER_HOST or DOCKER_CONTEXT is set; host tests use the local default Docker daemon only"
    ctx="$(docker context show 2>/dev/null || echo default)"
    [ "${ctx:-default}" = default ] ||
        refuse "Docker context '${ctx}' is selected; host tests use the local default Docker daemon only"
}

# preflight — print what is missing on the host; return 1 when anything is.
preflight() {
    local -a tools missing=()
    local tool
    read -ra tools <<<"docker timeout tail $(sed -n 's/^# requires: //p' "${HOST_DIR}/${SCENARIO}/scenario.sh")"
    for tool in "${tools[@]}"; do
        command -v "${tool}" >/dev/null || missing+=("${tool}")
    done
    docker info >/dev/null 2>&1 || missing+=("docker-daemon-access")
    if [ -n "${ZFS_PARENT}" ]; then
        [ "$(zfs get -H -o value "${ZFS_MARK}" "${ZFS_PARENT}" 2>/dev/null)" = on ] ||
            missing+=("zfs-parent-mark (zfs set ${ZFS_MARK}=on ${ZFS_PARENT})")
        [[ "$(zfs get -H -o value mountpoint "${ZFS_PARENT}" 2>/dev/null)" == /* ]] ||
            missing+=("zfs-parent-mountpoint (${ZFS_PARENT} needs an absolute mountpoint)")
    fi
    if [ "${#missing[@]}" -gt 0 ]; then
        echo "missing:  ${missing[*]}"
        return 1
    fi
}

host_facts() {
    local os="unknown OS" zfs_ver="" docker_ver
    [ ! -r /etc/version ] || os="TrueNAS $(</etc/version)"
    ! command -v zfs >/dev/null || zfs_ver=", $(zfs version 2>/dev/null | head -n 1)"
    docker_ver="$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo '?')"
    echo "host:     ${os}, kernel $(uname -r), docker ${docker_ver}${zfs_ver}"
}

make_scratch() {
    if [ -n "${ZFS_PARENT}" ]; then
        DATASET="${ZFS_PARENT}/hosttest-${RUN_ID}"
        zfs create -o "${ZFS_PROP}=${RUN_ID}" "${DATASET}"
        SCRATCH="$(zfs get -H -o value mountpoint "${DATASET}")"
        if [[ "${SCRATCH}" != /* ]] || [ "$(zfs get -H -o value mounted "${DATASET}")" != yes ]; then
            echo "hosttest: refused: ${DATASET} is not mounted at an absolute path (mountpoint ${SCRATCH})" >&2
            SCRATCH=""
            exit 2
        fi
    else
        SCRATCH="${TMP_BASE}/hosttest-${RUN_ID}"
        mkdir -m 700 "${SCRATCH}"
    fi
    echo "${RUN_ID}" >"${SCRATCH}/${SCRATCH_MARKER}"
    LOG="${SCRATCH}/run.log"
}

# finish — on every exit of `run`: remove this run's objects, then summarise.
finish() {
    local result=PASS tail_lines="" steps="" images="" left where
    trap - EXIT INT TERM
    [ "${SCENARIO_RC}" -eq 0 ] || result=FAIL
    [ "${SCENARIO_RC}" -ne 124 ] || result="FAIL (timeout after ${TIMEOUT})"
    [ "${SCENARIO_RC}" -ne 130 ] || result="FAIL (interrupted)"
    if [ -f "${LOG}" ]; then
        steps="$(sed -n 's/^hosttest-step \([^ ]*\) \(PASS\|FAIL\)$/\1 \2/p' "${LOG}" | paste -sd, - | sed 's/,/, /g')"
        images="$(sed -n 's/^hosttest-image //p' "${LOG}" | paste -sd' ' -)"
        [ "${result}" = PASS ] || tail_lines="$(tail -n 30 "${LOG}")"
    fi
    where="${SCRATCH:-not created}"
    [ -z "${DATASET}" ] || where="zfs ${DATASET} (acltype=$(zfs get -H -o value acltype "${DATASET}" 2>/dev/null))"
    remove_leftovers "${RUN_ID}" "${KEEP}"
    left="$(leftovers "${RUN_ID}")"
    [ "${KEEP}" = 0 ] || left="$(grep -v -e '^scratch' -e '^dataset' <<<"${left}" || true)"
    left="$(grep -c . <<<"${left}" || true)"
    echo
    echo "=== hosttest ${SCENARIO} ==="
    echo "run:      ${RUN_ID}   ref: $(git -C "${REPO_ROOT}" rev-parse HEAD 2>/dev/null || echo unknown)"
    host_facts
    echo "scratch:  ${where}$([ "${KEEP}" = 0 ] || echo ' (kept)')"
    echo "images:   ${images:-none reported}"
    echo "steps:    ${steps:-none reported}"
    echo "result:   ${result} ($(($(date +%s) - START))s)"
    echo "cleanup:  $([ "${left}" = 0 ] && echo ok || echo FAILED), ${left} leftovers"
    [ -z "${tail_lines}" ] || printf 'last 30 log lines:\n%s\n' "${tail_lines}"
    echo "=== end ==="
    if [ "${result}" != PASS ] || [ "${left}" != 0 ]; then
        exit 1
    fi
    exit 0
}

cmd_list() {
    local dir
    echo "scenarios:"
    for dir in "${HOST_DIR}"/*/; do
        [ ! -f "${dir}scenario.sh" ] || basename "${dir}" | sed 's/^/  /'
    done
    echo "leftovers:"
    leftovers | sed 's/^/  /'
}

cmd_check() {
    check
}

cmd_plan() {
    guard_scenario
    guard_checkout
    echo "plan:     ${SCENARIO} (dry run; nothing is created)"
    echo "scratch:  ${ZFS_PARENT:+zfs ${ZFS_PARENT}/}${ZFS_PARENT:-${TMP_BASE}/}hosttest-<run id>"
    echo "docker:   names hosttest-<run id>-*, label ${LABEL_KEY}=<run id>, internal network"
    echo "timeout:  ${TIMEOUT}"
    check
    guard_leftovers
    preflight
    echo "ready:    run.sh run ${SCENARIO} --yes${ZFS_PARENT:+ --zfs ${ZFS_PARENT}}"
}

cmd_run() {
    if [ "${YES}" != 1 ]; then
        cmd_plan
        echo "(dry run; add --yes to run)"
        return 0
    fi
    guard_scenario
    guard_checkout
    check >/dev/null || refuse "the isolation check failed (run.sh check)"
    guard_leftovers
    preflight || refuse "the host is missing what the scenario needs"
    RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)-$(od -An -N2 -tx1 /dev/urandom | tr -d ' \n')"
    START="$(date +%s)"
    trap finish EXIT
    trap interrupt INT TERM
    make_scratch
    : >"${LOG}"
    SCENARIO_RC=0
    # timeout runs the scenario in its own process group, so Ctrl-C never
    # reaches it directly; interrupt() forwards TERM through timeout instead.
    env -i PATH="${PATH}" HOME="${SCRATCH}" HOSTTEST_RUN_ID="${RUN_ID}" \
        HOSTTEST_PREFIX="hosttest-${RUN_ID}" HOSTTEST_LABEL="${LABEL_KEY}=${RUN_ID}" \
        HOSTTEST_SCRATCH="${SCRATCH}" HOSTTEST_REPO_ROOT="${REPO_ROOT}" \
        timeout -k 30s "${TIMEOUT}" bash "${HOST_DIR}/${SCENARIO}/scenario.sh" >"${LOG}" 2>&1 &
    SCENARIO_PID=$!
    tail -n +1 -f --pid="${SCENARIO_PID}" "${LOG}" &
    TAIL_PID=$!
    wait "${SCENARIO_PID}" || SCENARIO_RC=$?
    wait "${TAIL_PID}" || true
}

# interrupt — stop the scenario (and its Docker work) before cleaning up.
interrupt() {
    trap - INT TERM
    SCENARIO_RC=130
    if [ -n "${SCENARIO_PID}" ]; then
        kill -TERM "${SCENARIO_PID}" 2>/dev/null || true
        wait "${SCENARIO_PID}" 2>/dev/null || true
    fi
    [ -z "${TAIL_PID}" ] || wait "${TAIL_PID}" 2>/dev/null || true
    exit 130
}

cmd_clean() {
    local found
    found="$(leftovers)"
    if [ -z "${found}" ]; then
        echo "hosttest: no leftovers"
        return 0
    fi
    echo "${found}"
    if [ "${YES}" != 1 ]; then
        echo "(dry run; add --yes to remove these)"
        return 0
    fi
    remove_leftovers
    found="$(leftovers)"
    if [ -n "${found}" ]; then
        printf 'hosttest: could not remove:\n%s\n' "${found}" >&2
        return 1
    fi
    echo "hosttest: leftovers removed"
}

[ "$#" -gt 0 ] || usage
command="$1"
shift
case "${command}" in
plan | run)
    [ "$#" -gt 0 ] || usage
    SCENARIO="$1"
    shift
    ;;
list | clean | check) ;;
*) usage ;;
esac
while [ "$#" -gt 0 ]; do
    case "$1" in
    --yes) YES=1 ;;
    --keep) KEEP=1 ;;
    --zfs)
        [ "$#" -gt 1 ] || usage
        ZFS_PARENT="$2"
        shift
        ;;
    *) usage ;;
    esac
    shift
done
[ "${command}" = check ] || guard_docker
"cmd_${command}"
