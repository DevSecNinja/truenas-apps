#!/bin/bash
# storage-report.sh - read-only report of where ZFS pool space goes.
#
# Run it on svlnas when a pool keeps filling up and paste the whole output
# into the issue or chat:
#   bash /mnt/vm-pool/apps/scripts/storage-report.sh [options]
#
# It changes nothing on the pools or in Docker: it only runs zpool list,
# zfs list, docker system df and (with --du) du. Cleanup ideas are printed as
# SUGGESTED commands that never run. Scratch files go to a temporary directory
# that is removed on exit. --growth keeps one small TSV state file
# (default ~/.local/state/truenas-apps/storage-report.tsv) so the next run can
# show what grew since then. Unless --no-log is given, a key=value summary also
# goes to the system journal (tag storage-report) through lib/log.sh, so Vector
# ships it to VictoriaLogs.
#
# zpool, zfs, docker and du run through sudo unless the script runs as root.
# Dependencies on the TrueNAS host: bash 4.2+, zpool, zfs, awk, sort, and
# optionally docker and GNU du.

set -uo pipefail

usage() {
    cat <<'EOF'
Usage: storage-report.sh [-n N] [-t PCT] [-p ROOT] [--du PATH] [--du-depth N]
                         [--no-docker] [-g] [--since DAYS] [--state FILE]
                         [--no-log]

Read-only report of ZFS pool, dataset, snapshot and Docker space usage.
Exits 0 when every section ran, 1 when a zpool/zfs/du read failed and 2 on
usage errors.

  -n, --top N        Rows per table (default: 15)
  -t, --snap-pct PCT Flag datasets whose snapshots hold more than PCT% of the
                     dataset's own usage and at least 1 GiB (default: 25)
  -p, --pool ROOT    Only report this pool or dataset subtree
      --du PATH      Also list the biggest directories under PATH (du -x, one
                     filesystem only, so child datasets are skipped)
      --du-depth N   Depth of the --du listing (default: 2); du still reads
                     the whole tree below PATH
      --no-docker    Skip the Docker section
  -g, --growth       Compare with an earlier run saved in the state file and
                     save this run (the only file this script keeps)
      --since DAYS   With --growth, compare with the newest run at least DAYS
                     old (default: 0, the previous run); implies --growth
      --state FILE   State file for --growth
                     (default: ~/.local/state/truenas-apps/storage-report.tsv)
      --no-log       Do not write the summary to the system journal. By
                     default the script also logs key=value lines (sizes in
                     bytes) with tag storage-report: one per pool, one per
                     top-N dataset by USED and one summary line. Vector ships
                     them to VictoriaLogs (identifier storage-report)
  -h, --help         Show this help
EOF
}

_STORAGE_REPORT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TAB=$'\t'
TOP_N=15
SNAP_PCT=25
SNAP_MIN_BYTES=1073741824
ROOT=""
DU_PATH=""
DU_DEPTH=2
SHOW_DOCKER=1
GROWTH=0
LOG_SUMMARY=1
SINCE_DAYS=0
STATE_FILE="${XDG_STATE_HOME:-${HOME:-/tmp}/.local/state}/truenas-apps/storage-report.tsv"
STATE_KEEP_DAYS=400
SUDO=()
FAILURES=0
POOLS_OK=0
DATASETS_OK=0
SNAPS_OK=0
DOCKER_STATUS="skipped"
NOW=0
WORK=""
JOURNAL_LOGGER=""
JOURNAL_SENT=0

# Shared awk helpers: binary-unit sizes (GiB/TiB) and signed deltas. Numbers
# are printed with %.0f, never %d, so mawk handles byte counts above 2^31.
AWK_LIB='
function human(b,   s) {
    if (b == "" || b == "-") return "-"
    b += 0
    if (b == 0) return "0"
    s = ""
    if (b < 0) { s = "-"; b = -b }
    if (b >= 1099511627776) return sprintf("%s%.2f TiB", s, b / 1099511627776)
    if (b >= 1073741824) return sprintf("%s%.1f GiB", s, b / 1073741824)
    if (b >= 1048576) return sprintf("%s%.1f MiB", s, b / 1048576)
    if (b >= 1024) return sprintf("%s%.1f KiB", s, b / 1024)
    return sprintf("%s%.0f B", s, b)
}
function signed(b) {
    b += 0
    if (b > 0) return "+" human(b)
    if (b == 0) return "0"
    return human(b)
}
'

section() { printf '\n== %s\n' "$*"; }
note() { printf '  %s\n' "$*"; }
# Errors go to stderr so a cron job that hides stdout still reports them.
error() {
    FAILURES=$((FAILURES + 1))
    printf 'ERROR %s\n' "$*" >&2
}

# At most nine digits, so later shell arithmetic cannot overflow.
is_uint() { [[ "${1:-}" =~ ^[0-9]{1,9}$ ]]; }

parse_args() {
    while [ "$#" -gt 0 ]; do
        case "$1" in
        -h | --help)
            usage
            return 3
            ;;
        -n | --top | -t | --snap-pct | -p | --pool | --du | --du-depth | --since | --state)
            if [ "$#" -lt 2 ]; then
                echo "ERROR: $1 needs a value." >&2
                return 2
            fi
            case "$1" in
            -n | --top) TOP_N="$2" ;;
            -t | --snap-pct) SNAP_PCT="$2" ;;
            -p | --pool) ROOT="$2" ;;
            --du) DU_PATH="$2" ;;
            --du-depth) DU_DEPTH="$2" ;;
            --since)
                SINCE_DAYS="$2"
                GROWTH=1
                ;;
            --state) STATE_FILE="$2" ;;
            *) ;;
            esac
            shift 2
            ;;
        --no-docker)
            SHOW_DOCKER=0
            shift
            ;;
        -g | --growth)
            GROWTH=1
            shift
            ;;
        --no-log)
            LOG_SUMMARY=0
            shift
            ;;
        *)
            echo "ERROR: unknown argument: $1" >&2
            usage >&2
            return 2
            ;;
        esac
    done

    if ! is_uint "${TOP_N}" || [ "${TOP_N}" -lt 1 ]; then
        echo "ERROR: --top needs a positive whole number." >&2
        return 2
    fi
    if ! is_uint "${SNAP_PCT}" || [ "${SNAP_PCT}" -gt 100 ]; then
        echo "ERROR: --snap-pct needs a whole number from 0 to 100." >&2
        return 2
    fi
    if ! is_uint "${DU_DEPTH}" || [ "${DU_DEPTH}" -lt 1 ]; then
        echo "ERROR: --du-depth needs a positive whole number." >&2
        return 2
    fi
    if ! is_uint "${SINCE_DAYS}"; then
        echo "ERROR: --since needs a whole number of days." >&2
        return 2
    fi
    # Base 10, so a leading zero (08) is not read as octal.
    TOP_N=$((10#${TOP_N}))
    SNAP_PCT=$((10#${SNAP_PCT}))
    DU_DEPTH=$((10#${DU_DEPTH}))
    SINCE_DAYS=$((10#${SINCE_DAYS}))
    if [ -n "${ROOT}" ] && ! [[ "${ROOT}" =~ ^[A-Za-z0-9][A-Za-z0-9_.:/\ -]*$ ]]; then
        echo "ERROR: --pool needs a pool or dataset name such as archive-pool." >&2
        return 2
    fi
    if [ -z "${STATE_FILE}" ] || [ -d "${STATE_FILE}" ]; then
        echo "ERROR: --state needs a file name, not a directory." >&2
        return 2
    fi
    return 0
}

priv() { "${SUDO[@]}" "$@"; }

# Reads pools, datasets and snapshots into TSV files under WORK.
collect() {
    local -a zpool_args=() zfs_root=()
    if [ -n "${ROOT}" ]; then
        zpool_args=("${ROOT%%/*}")
        zfs_root=(-r "${ROOT}")
    fi
    if priv zpool list -Hp -o name,size,alloc,free,frag,cap,health "${zpool_args[@]}" >"${WORK}/pools.tsv" 2>"${WORK}/err"; then
        POOLS_OK=1
    else
        error "zpool list failed: $(head -n 1 "${WORK}/err")"
        : >"${WORK}/pools.tsv"
    fi
    # Columns 1-10 drive the tables; 11-16 (refer, refreservation, volsize,
    # quota, refquota, reservation) drive the reservation views and the journal.
    if priv zfs list -Hp -t filesystem,volume \
        -o name,type,used,avail,usedds,usedsnap,usedchild,usedrefreserv,mounted,mountpoint,refer,refreservation,volsize,quota,refquota,reservation \
        "${zfs_root[@]}" >"${WORK}/datasets.tsv" 2>"${WORK}/err"; then
        DATASETS_OK=1
    else
        error "zfs list of datasets failed: $(head -n 1 "${WORK}/err")"
        : >"${WORK}/datasets.tsv"
    fi
    if priv zfs list -Hp -t snapshot -o name,used,refer,creation \
        "${zfs_root[@]}" >"${WORK}/snapshots.tsv" 2>"${WORK}/err"; then
        SNAPS_OK=1
    else
        error "zfs list of snapshots failed: $(head -n 1 "${WORK}/err")"
        : >"${WORK}/snapshots.tsv"
    fi
}

section_pools() {
    section "1. Pools (zpool list)"
    if [ ! -s "${WORK}/pools.tsv" ]; then
        note "No pools reported."
        return
    fi
    awk -F '\t' "${AWK_LIB}"'
        BEGIN { printf "  %-20s %10s %10s %10s %5s %5s  %s\n", "POOL", "SIZE", "ALLOC", "FREE", "FRAG", "CAP", "HEALTH" }
        {
            frag = ($5 == "-" ? "-" : $5 "%")
            printf "  %-20s %10s %10s %10s %5s %5s  %s\n", $1, human($2), human($3), human($4), frag, $6 "%", $7
        }' "${WORK}/pools.tsv"
    note "zpool sizes are raw (parity included for RAIDZ); zfs USED/AVAIL below are usable space."

    section "1b. Reserved but unused (zpool FREE minus the pool's dataset AVAIL)"
    awk -F '\t' -v pools="${WORK}/pools.tsv" "${AWK_LIB}"'
        FILENAME == pools { free[$1] = $4; order[++n] = $1; next }
        {
            p = $1
            i = index(p, "/")
            if (i) p = substr(p, 1, i - 1)
            if ($1 == p) avail[p] = $4
            refsum[p] += $8
        }
        END {
            fmt = "  %-20s %10s %10s %10s %10s %10s\n"
            printf fmt, "POOL", "ZPOOL FREE", "AVAIL", "GAP", "REFRESV", "OTHER"
            for (k = 1; k <= n; k++) {
                p = order[k]
                if (!(p in avail)) { printf "  %-20s needs the pool root dataset, which this scope leaves out\n", p; continue }
                gap = free[p] - avail[p]
                printf fmt, p, human(free[p]), human(avail[p]), human(gap), human(refsum[p]), human(gap - refsum[p])
            }
        }' "${WORK}/pools.tsv" "${WORK}/datasets.tsv"
    note "GAP is free pool space that datasets cannot use. REFRESV is the part held by refreservations"
    note "that no data uses yet (usedbyrefreservation, mostly zvols; see 2c). OTHER is mostly the pool's"
    note "slop reserve (1/32 of the pool, at most 128 GiB on OpenZFS 2.1 and later), unused reservation="
    note "holds and, on RAIDZ, parity."
}

section_datasets() {
    section "2. Datasets and zvols by USED (top ${TOP_N}, children included)"
    if [ ! -s "${WORK}/datasets.tsv" ]; then
        note "No datasets reported."
        return
    fi
    awk -F '\t' '
        $2 == "volume" { vols++; next }
        { fs++; if ($9 != "yes") unmounted++ }
        END { printf "  %d filesystems (%d not mounted), %d zvols\n", fs, unmounted, vols }' "${WORK}/datasets.tsv"
    local header='  %10s %10s %10s %10s %10s %10s %-4s %-7s %s\n'
    # shellcheck disable=SC2059 # header is a fixed format string
    printf "${header}" USED DATA SNAPS CHILDREN REFRESV AVAIL TYPE MOUNTED NAME
    sort -t "${TAB}" -k3,3nr "${WORK}/datasets.tsv" |
        awk -F '\t' -v n="${TOP_N}" -v fmt="${header}" "${AWK_LIB}"'
            NR <= n {
                type = ($2 == "volume" ? "vol" : "fs")
                printf fmt, human($3), human($5), human($6), human($7), human($8), human($4), type, $9, $1
            }'

    section "2b. Datasets by own usage (top ${TOP_N}, data + snapshots + refreservation, children excluded)"
    header='  %10s %10s %10s %10s %s\n'
    # shellcheck disable=SC2059 # header is a fixed format string
    printf "${header}" OWN DATA SNAPS REFRESV NAME
    awk -F '\t' -v OFS='\t' '{ printf "%.0f\t%s\n", $5 + $6 + $8, $0 }' "${WORK}/datasets.tsv" |
        sort -t "${TAB}" -k1,1nr |
        awk -F '\t' -v n="${TOP_N}" -v fmt="${header}" "${AWK_LIB}"'
            NR <= n { printf fmt, human($1), human($6), human($7), human($9), $2 }'

    section "2c. zvols by unused refreservation (top ${TOP_N})"
    header='  %10s %10s %10s %10s %10s %10s %s\n'
    if ! awk -F '\t' '$2 == "volume" { found = 1 } END { exit !found }' "${WORK}/datasets.tsv"; then
        note "No zvols."
        return
    fi
    # shellcheck disable=SC2059 # header is a fixed format string
    printf "${header}" VOLSIZE REFRESV UNUSED DATA SNAPS REFER NAME
    awk -F '\t' '$2 == "volume"' "${WORK}/datasets.tsv" |
        sort -t "${TAB}" -k8,8nr |
        awk -F '\t' -v n="${TOP_N}" -v fmt="${header}" "${AWK_LIB}"'
            NR <= n { printf fmt, human($13), human($12), human($8), human($5), human($6), human($11), $1 }
            { count++; unused += $8 }
            END { printf "  %d zvol(s); their refreservations hold %s that no data uses yet.\n", count, human(unused) }'
    note "UNUSED is usedbyrefreservation: space kept free for the zvol, so the rest of the pool cannot use it."
    note "On a replication target nothing writes to the zvol, so the reservation only blocks space."
    note "SUGGESTED (not run; only for a copy nothing writes to, and a replication task that sends"
    note "properties may set it again): sudo zfs set refreservation=none POOL/PATH/TO/ZVOL"
}

section_snapshots() {
    section "3. Snapshots"
    if [ ! -s "${WORK}/datasets.tsv" ]; then
        note "No datasets reported."
        return
    fi
    # One row per dataset with snapshot usage or snapshots:
    # usedsnap, human, share%, count, oldest epoch, newest epoch, oldest, newest, flag, name
    awk -F '\t' -v pct="${SNAP_PCT}" -v min="${SNAP_MIN_BYTES}" -v total_file="${WORK}/snap-total" \
        -v snaps="${WORK}/snapshots.tsv" "${AWK_LIB}"'
        FILENAME == snaps {
            at = index($1, "@")
            if (at == 0) next
            ds = substr($1, 1, at - 1)
            snap = substr($1, at + 1)
            count[ds]++
            total++
            if (!(ds in oldest) || $4 + 0 < oldest[ds] + 0) { oldest[ds] = $4; oldest_name[ds] = snap }
            if (!(ds in newest) || $4 + 0 >= newest[ds] + 0) { newest[ds] = $4; newest_name[ds] = snap }
            next
        }
        {
            snapused += $6
            if ($6 + 0 == 0 && !($1 in count)) next
            own = $5 + $6 + $8
            share = (own > 0 ? 100 * $6 / own : 0)
            flag = (share > pct + 0 && $6 + 0 >= min + 0) ? "FLAG" : "-"
            printf "%.0f\t%s\t%.0f\t%d\t%s\t%s\t%s\t%s\t%s\t%s\n", $6, human($6), share, count[$1] + 0, \
                ($1 in oldest ? oldest[$1] : "-"), ($1 in newest ? newest[$1] : "-"), \
                ($1 in oldest_name ? oldest_name[$1] : "-"), ($1 in newest_name ? newest_name[$1] : "-"), flag, $1
        }
        END { printf "%.0f\t%s\n", total, human(snapused) > total_file }
    ' "${WORK}/snapshots.tsv" "${WORK}/datasets.tsv" |
        sort -t "${TAB}" -k1,1nr >"${WORK}/snap-datasets.tsv"

    local total_count="" total_used=""
    [ ! -s "${WORK}/snap-total" ] || IFS="${TAB}" read -r total_count total_used <"${WORK}/snap-total"
    if [ "${SNAPS_OK}" -eq 1 ]; then
        note "${total_count:-0} snapshots; snapshots hold ${total_used:--} in total (sum of usedbysnapshots)."
    else
        note "Snapshots hold ${total_used:--} in total (sum of usedbysnapshots); the snapshot list failed,"
        note "so counts, dates and the largest snapshots are missing."
    fi

    section "3a. Snapshot usage per dataset (top ${TOP_N})"
    local header='  %10s %6s %6s %-16s %-16s %-4s %s\n'
    # shellcheck disable=SC2059 # header is a fixed format string
    printf "${header}" SNAPUSED SHARE COUNT OLDEST NEWEST FLAG DATASET
    local size share count old new old_name new_name flag name old_s new_s rows=0
    while IFS="${TAB}" read -r _ size share count old new old_name new_name flag name; do
        [ -n "${name}" ] || continue
        rows=$((rows + 1))
        [ "${rows}" -le "${TOP_N}" ] || break
        old_s="-"
        new_s="-"
        [ "${old}" = "-" ] || printf -v old_s '%(%Y-%m-%d %H:%M)T' "${old}"
        [ "${new}" = "-" ] || printf -v new_s '%(%Y-%m-%d %H:%M)T' "${new}"
        # shellcheck disable=SC2059 # header is a fixed format string
        printf "${header}" "${size}" "${share}%" "${count}" "${old_s}" "${new_s}" "${flag}" "${name}"
    done <"${WORK}/snap-datasets.tsv"
    [ "${rows}" -gt 0 ] || note "No dataset has snapshots."
    note "SHARE is snapshot usage as a percentage of the dataset's own usage (children excluded)."

    section "3b. Largest snapshots (top ${TOP_N})"
    header='  %10s %10s %-16s %s\n'
    # shellcheck disable=SC2059 # header is a fixed format string
    printf "${header}" USED REFER CREATED SNAPSHOT
    rows=0
    local used refer created
    while IFS="${TAB}" read -r name used refer created; do
        [ -n "${name}" ] || continue
        rows=$((rows + 1))
        [ "${rows}" -le "${TOP_N}" ] || break
        printf -v new_s '%(%Y-%m-%d %H:%M)T' "${created}"
        # shellcheck disable=SC2059 # header is a fixed format string
        printf "${header}" "${used}" "${refer}" "${new_s}" "${name}"
    done < <(sort -t "${TAB}" -k2,2nr "${WORK}/snapshots.tsv" |
        awk -F '\t' -v n="${TOP_N}" -v OFS='\t' "${AWK_LIB}"'NR <= n { print $1, human($2), human($3), $4 }')
    [ "${rows}" -gt 0 ] || note "No snapshots."
    note "A snapshot's USED counts only blocks no other snapshot shares, so destroying a range can free"
    note "much more than the sum of these values. Use the dry run below to see the real figure."

    section "3c. Datasets where snapshots hold more than ${SNAP_PCT}% of their own usage (and at least 1 GiB)"
    local flagged=0
    while IFS="${TAB}" read -r _ size share count old new old_name new_name flag name; do
        [ "${flag}" = "FLAG" ] || continue
        flagged=$((flagged + 1))
        printf 'WARN  %s: snapshots hold %s (%s%% of its own usage) in %s snapshots\n' "${name}" "${size}" "${share}" "${count}"
        local range="${old_name}%${new_name}" quoted
        [ "${old_name}" != "${new_name}" ] || range="${old_name}"
        printf -v quoted '%q' "${name}"
        note "SUGGESTED (not run; review first, -n is a dry run that destroys nothing):"
        note "  sudo zfs list -t snapshot -d 1 -o name,used,refer,creation -s creation ${quoted}"
        [ "${count}" -gt 0 ] || continue
        printf -v quoted '%q' "${name}@${range}"
        note "  sudo zfs destroy -nv ${quoted}"
    done <"${WORK}/snap-datasets.tsv"
    if [ "${flagged}" -eq 0 ]; then
        note "None."
    else
        note "Prefer shortening retention in the TrueNAS Periodic Snapshot or Replication task that"
        note "creates these snapshots over destroying them by hand."
    fi
}

section_docker() {
    section "4. Docker (docker system df)"
    if [ "${SHOW_DOCKER}" -eq 0 ]; then
        note "Skipped (--no-docker)."
        return
    fi
    if ! command -v docker >/dev/null 2>&1; then
        DOCKER_STATUS="missing"
        note "docker not found; skipped."
        return
    fi
    local out
    # A Docker failure is not a storage error, but it goes to stderr so a cron
    # job that hides stdout still reports it, and to the journal summary.
    if ! out="$(priv docker system df 2>&1)"; then
        DOCKER_STATUS="failed"
        printf 'WARN  docker system df failed: %s\n' "${out%%$'\n'*}" >&2
        return
    fi
    DOCKER_STATUS="ok"
    printf '%s\n' "${out}" | sed 's/^/  /'
    note "RECLAIMABLE is what unused images, stopped containers, unused volumes and build cache hold."
    note "SUGGESTED (not run; each asks before removing): dclean-images, dclean-volumes, dclean-stopped"
}

section_du() {
    section "5. Biggest directories under ${DU_PATH} (du -x, depth ${DU_DEPTH}, top ${TOP_N})"
    if ! command -v du >/dev/null 2>&1; then
        error "du not found."
        return
    fi
    # ZFS mountpoints are absolute, so compare them with an absolute path.
    local path="${DU_PATH}" children
    [[ "${path}" == /* ]] || path="${PWD%/}/${path}"
    path="${path%/}"
    [ -n "${path}" ] || path="/"
    children="$(awk -F '\t' -v d="${path}" -v p="${path%/}/" '
        $9 == "yes" && $10 != d && substr($10, 1, length(p)) == p { n++ } END { print n + 0 }' "${WORK}/datasets.tsv")"
    # -H follows PATH itself when it is a symlink; links inside stay unfollowed.
    if ! priv du -x -H -B1 -d "${DU_DEPTH}" -- "${path}" >"${WORK}/du.tsv" 2>"${WORK}/err"; then
        if [ ! -s "${WORK}/du.tsv" ]; then
            error "du failed: $(head -n 1 "${WORK}/err")"
            return
        fi
        note "du could not read some paths; sizes below may be low: $(head -n 1 "${WORK}/err")"
        error "du exited with an error; the listing below is incomplete."
    fi
    sort -t "${TAB}" -k1,1nr "${WORK}/du.tsv" |
        awk -F '\t' -v n="${TOP_N}" "${AWK_LIB}"'NR <= n { printf "  %10s  %s\n", human($1), $2 }'
    note "Sizes are on-disk usage after compression."
    if [ "${children}" -gt 0 ]; then
        note "${children} dataset(s) are mounted below this path; du -x skips them. See section 2 for their usage."
    fi
}

# Saves this run and prints per-pool and per-dataset changes since a baseline run.
section_growth() {
    local root_key="${ROOT:--}" cutoff=$((NOW - SINCE_DAYS * 86400)) base="" label
    section "6. Growth (--growth)"
    if [ "${POOLS_OK}" -ne 1 ] || [ "${DATASETS_OK}" -ne 1 ]; then
        note "Skipped: the zpool or zfs dataset read failed, so this run is neither compared nor saved."
        return
    fi
    if [ -e "${STATE_FILE}" ] && [ ! -r "${STATE_FILE}" ]; then
        error "cannot read the state file ${STATE_FILE}."
        return
    fi

    awk -F '\t' -v OFS='\t' -v e="${NOW}" -v r="${root_key}" '
        FILENAME ~ /pools.tsv$/ { print e, r, "P", $1, $3, $4; next }
        { print e, r, "D", $1, $5, $6, $8, $7 }' "${WORK}/pools.tsv" "${WORK}/datasets.tsv" >"${WORK}/current.tsv"

    if [ -r "${STATE_FILE}" ]; then
        base="$(awk -F '\t' -v r="${root_key}" -v c="${cutoff}" -v now="${NOW}" '
            $2 == r && $1 + 0 < now + 0 {
                e = $1 + 0
                if (e <= c + 0 && (best == "" || e > best + 0)) best = e
                if (oldest == "" || e < oldest + 0) oldest = e
            }
            END { if (best == "") best = oldest; print best }' "${STATE_FILE}")"
    fi

    if [ -z "${base}" ]; then
        note "No earlier run for this scope in ${STATE_FILE}."
    else
        printf -v label '%(%Y-%m-%d %H:%M)T' "${base}"
        note "Compared with the run from ${label} ($(((NOW - base) / 86400)) days ago)."
        if [ "${SINCE_DAYS}" -gt 0 ] && [ "${base}" -gt "${cutoff}" ]; then
            note "No run is ${SINCE_DAYS} days old yet; using the oldest saved run."
        fi
        awk -F '\t' -v OFS='\t' -v b="${base}" -v r="${root_key}" -v ds_file="${WORK}/growth-raw" "${AWK_LIB}"'
            NR == FNR {
                if ($1 != b || $2 != r) next
                if ($3 == "P") { palloc[$4] = $5; pfree[$4] = $6 }
                else { bds[$4] = $5; bsnap[$4] = $6; bref[$4] = $7 }
                next
            }
            $3 == "P" {
                if ($4 in palloc) printf "  %-20s %12s %12s\n", $4, signed($5 - palloc[$4]), signed($6 - pfree[$4])
                next
            }
            {
                own = $5 + $6 + $7
                if ($4 in bds) {
                    d_own = own - (bds[$4] + bsnap[$4] + bref[$4]); d_ds = $5 - bds[$4]; d_snap = $6 - bsnap[$4]; st = ""
                    seen[$4] = 1
                } else {
                    d_own = own; d_ds = $5; d_snap = $6; st = " (new)"
                }
                if (d_own == 0 && d_ds == 0 && d_snap == 0 && st == "") next
                printf "%.0f\t%s\t%s\t%s\t%s\n", (d_own < 0 ? -d_own : d_own), signed(d_own), signed(d_ds), signed(d_snap), $4 st > ds_file
            }
            END {
                for (ds in bds) {
                    if (ds in seen) continue
                    own = bds[ds] + bsnap[ds] + bref[ds]
                    printf "%.0f\t%s\t%s\t%s\t%s\n", own, signed(-own), signed(-bds[ds]), signed(-bsnap[ds]), ds " (gone)" > ds_file
                }
            }' "${STATE_FILE}" "${WORK}/current.tsv" >"${WORK}/growth-pools"
        if [ -s "${WORK}/growth-pools" ]; then
            printf '  %-20s %12s %12s\n' POOL ALLOC FREE
            cat "${WORK}/growth-pools"
        fi
        if [ -s "${WORK}/growth-raw" ]; then
            printf '  %12s %12s %12s  %s\n' OWN DATA SNAPS DATASET
            sort -t "${TAB}" -k1,1nr "${WORK}/growth-raw" |
                awk -F '\t' -v n="${TOP_N}" 'NR <= n { printf "  %12s %12s %12s  %s\n", $2, $3, $4, $5 }'
            note "Datasets sorted by the size of the change in own usage (top ${TOP_N})."
        else
            note "No dataset changed."
        fi
    fi

    local dir tmp keep=$((NOW - STATE_KEEP_DAYS * 86400))
    dir="$(dirname -- "${STATE_FILE}")"
    if ! (umask 077 && mkdir -p -- "${dir}") || ! tmp="$(mktemp "${STATE_FILE}.XXXXXX")"; then
        error "cannot write the state file ${STATE_FILE}."
        return
    fi
    if [ -s "${STATE_FILE}" ] && ! awk -F '\t' -v k="${keep}" '$1 + 0 >= k + 0' "${STATE_FILE}" >"${tmp}"; then
        rm -f -- "${tmp}"
        error "cannot read the state file ${STATE_FILE}; it was left unchanged."
        return
    fi
    if ! cat "${WORK}/current.tsv" >>"${tmp}" || ! mv -fT -- "${tmp}" "${STATE_FILE}"; then
        rm -f -- "${tmp}"
        error "cannot write the state file ${STATE_FILE}; it was left unchanged."
        return
    fi
    note "Saved this run to ${STATE_FILE}; run again later with --growth to see what grew."
}

run_report() {
    local when
    printf -v when '%(%Y-%m-%d %H:%M %Z)T' "${NOW}"
    printf 'Storage report for %s at %s%s\n' "${HOSTNAME:-unknown host}" "${when}" "${ROOT:+ (scope: ${ROOT})}"
    printf 'Read-only: nothing is destroyed, pruned or changed. SUGGESTED commands are never run.\n'
    collect
    section_pools
    section_datasets
    section_snapshots
    section_docker
    [ -z "${DU_PATH}" ] || section_du
    [ "${GROWTH}" -eq 0 ] || section_growth
    [ "${LOG_SUMMARY}" -eq 0 ] || write_journal
    printf '\nResult: %d error(s)\n' "${FAILURES}"
    [ "${FAILURES}" -eq 0 ]
}

# Writes the machine-readable summary to the journal through scripts/lib/log.sh
# (logger -t storage-report), as dccd does. Without a logger or journal it
# warns once on stderr and the report carries on.
write_journal() {
    # shellcheck source=lib/log.sh disable=SC1091
    if ! . "${_STORAGE_REPORT_DIR}/lib/log.sh"; then
        echo "WARN  journal logging skipped: cannot load ${_STORAGE_REPORT_DIR}/lib/log.sh." >&2
        return
    fi
    # log.sh discards the logger's exit status, so it calls journal_send, which
    # records whether the real logger accepted the line.
    JOURNAL_LOGGER="${LOG_LOGGER_COMMAND:-logger}"
    # shellcheck disable=SC2034 # read by log.sh
    LOG_TAG="storage-report" LOG_TO_STDIO=0 LOG_JOURNAL="${LOG_JOURNAL:-auto}" LOG_LEVEL=INFO LOG_FORMAT=text LOG_FILE=""
    # shellcheck disable=SC2034 # read by log.sh
    LOG_LOGGER_COMMAND=journal_send
    if ! command -v "${JOURNAL_LOGGER}" >/dev/null 2>&1 || ! _log_journal_available; then
        echo "WARN  journal logging skipped: logger or the journal socket is not available (use --no-log to silence this)." >&2
        return
    fi

    # Fields are never empty: read collapses consecutive tabs. "-" means unknown.
    local lines=0 failed=0 kind name a b c d e f g h
    local -a extra
    while IFS="${TAB}" read -r kind name a b c d e f g h; do
        extra=()
        JOURNAL_SENT=0
        case "${kind}" in
        P)
            [ "${g}" = "-" ] || extra=("avail=${g}" "usedbyrefreservation=${h}")
            log_kv event=pool "pool=${name}" "size=${a}" "alloc=${b}" "free=${c}" "frag=${d}" "cap=${e}" "health=${f}" "${extra[@]}"
            ;;
        Z)
            log_kv event=zvol "dataset=${name}" "used=${a}" "referenced=${b}" "volsize=${c}" "refreservation=${d}" \
                "usedbyrefreservation=${e}" "usedbydataset=${f}" "usedbysnapshots=${g}"
            ;;
        L)
            log_kv event=dataset_limits "dataset=${name}" "type=${a}" "quota=${b}" "refquota=${c}" "reservation=${d}" \
                "refreservation=${e}" "used=${f}" "avail=${g}"
            ;;
        D)
            [ "${h}" = "-" ] || extra=("snapshots=${h}")
            log_kv event=dataset "dataset=${name}" "type=${a}" "used=${b}" "avail=${c}" "usedbydataset=${d}" \
                "usedbysnapshots=${e}" "usedbychildren=${f}" "usedbyrefreservation=${g}" "${extra[@]}"
            ;;
        B)
            [ "${a}" = "-" ] || extra=("snapshots=${a}" "oldest=${c}" "newest=${d}")
            log_kv event=snapshots_by_dataset "dataset=${name}" "usedbysnapshots=${b}" "${extra[@]}"
            ;;
        N)
            log_kv event=snapshot "dataset=${name}" "snapshot=${a}" "used=${b}" "referenced=${c}" "creation=${d}"
            ;;
        S)
            [ "${d}" = "-" ] || extra=("snapshots=${d}")
            log_kv event=summary "scope=${name}" "pools=${a}" "datasets=${b}" "zvols=${c}" "${extra[@]}" \
                "usedbysnapshots=${e}" "errors=${FAILURES}" "docker=${DOCKER_STATUS}"
            ;;
        *) continue ;;
        esac
        if [ "${JOURNAL_SENT}" -eq 1 ]; then
            lines=$((lines + 1))
        else
            failed=$((failed + 1))
        fi
    done < <(journal_rows)
    printf '\nJournal: wrote %d line(s) with tag storage-report.\n' "${lines}"
    if [ "${failed}" -gt 0 ]; then
        echo "WARN  journal logging failed for ${failed} line(s); logger could not send them." >&2
    fi
}

# Prints one TAB-separated row per journal line, in the order they are logged:
# P pools, Z every zvol, L datasets with a quota or reservation, D the top-N
# datasets by USED, B snapshot totals per dataset, N the top-N snapshots and
# S the summary. Sizes are bytes and dates epoch seconds; "-" means unknown.
journal_rows() {
    local datasets="${WORK}/datasets.tsv" snapshots="${WORK}/snapshots.tsv" pools="${WORK}/pools.tsv"
    awk -F '\t' -v OFS='\t' -v pools="${pools}" '
        FILENAME == pools { row[++n] = $0; next }
        {
            p = $1
            i = index(p, "/")
            if (i) p = substr(p, 1, i - 1)
            if ($1 == p) avail[p] = $4
            refsum[p] += $8
        }
        END {
            for (k = 1; k <= n; k++) {
                split(row[k], f, "\t")
                if (f[1] in avail) a = avail[f[1]]; else a = "-"
                if (f[1] in avail) r = sprintf("%.0f", refsum[f[1]]); else r = "-"
                print "P", f[1], f[2], f[3], f[4], f[5], f[6], f[7], a, r
            }
        }' "${pools}" "${datasets}"
    awk -F '\t' -v OFS='\t' '
        function bytes(v) { return (v == "" || v == "-" || v == "none") ? 0 : v }
        $2 == "volume" { print "Z", $1, $3, $11, $13, bytes($12), $8, $5, $6; next }
        bytes($14) + bytes($15) + bytes($16) + bytes($12) > 0 {
            print "L", $1, $2, bytes($14), bytes($15), bytes($16), bytes($12), $3, $4
        }' "${datasets}"
    sort -t "${TAB}" -k3,3nr "${datasets}" |
        awk -F '\t' -v OFS='\t' -v n="${TOP_N}" -v snaps="${snapshots}" -v have_snaps="${SNAPS_OK}" '
            FILENAME == snaps { at = index($1, "@"); if (at) count[substr($1, 1, at - 1)]++; next }
            ++rows <= n { print "D", $1, $2, $3, $4, $5, $6, $7, $8, (have_snaps == 1 ? count[$1] + 0 : "-") }
        ' "${snapshots}" -
    awk -F '\t' -v OFS='\t' -v snaps="${snapshots}" -v have_snaps="${SNAPS_OK}" '
        FILENAME == snaps {
            at = index($1, "@")
            if (at == 0) next
            ds = substr($1, 1, at - 1)
            count[ds]++
            if (!(ds in oldest) || $4 + 0 < oldest[ds] + 0) oldest[ds] = $4
            if (!(ds in newest) || $4 + 0 > newest[ds] + 0) newest[ds] = $4
            next
        }
        $6 + 0 > 0 || ($1 in count) {
            if (have_snaps == 1) print "B", $1, count[$1] + 0, $6, ($1 in oldest ? oldest[$1] : "-"), ($1 in newest ? newest[$1] : "-")
            else print "B", $1, "-", $6, "-", "-"
        }' "${snapshots}" "${datasets}" | sort -t "${TAB}" -k4,4nr
    sort -t "${TAB}" -k2,2nr "${snapshots}" |
        awk -F '\t' -v OFS='\t' -v n="${TOP_N}" '
            ++rows <= n { at = index($1, "@"); print "N", substr($1, 1, at - 1), substr($1, at + 1), $2, $3, $4 }'
    awk -F '\t' -v scope="${ROOT:-all}" -v have_snaps="${SNAPS_OK}" -v pools="${pools}" -v snaps="${snapshots}" '
        FILENAME == pools { p++; next }
        FILENAME == snaps { s++; next }
        { d++; if ($2 == "volume") z++; snapused += $6 }
        END { printf "S\t%s\t%d\t%d\t%d\t%s\t%.0f\n", scope, p, d, z, (have_snaps == 1 ? s + 0 : "-"), snapused }
    ' "${pools}" "${snapshots}" "${datasets}"
}

journal_send() {
    if "${JOURNAL_LOGGER}" "$@"; then
        JOURNAL_SENT=1
    else
        return 1
    fi
}

main() {
    local rc=0
    parse_args "$@" || rc=$?
    [ "${rc}" -ne 3 ] || return 0
    [ "${rc}" -eq 0 ] || return "${rc}"
    # zfs and zpool live in /usr/sbin, which a non-root PATH may lack.
    PATH="${PATH}:/usr/sbin:/sbin"
    if ! command -v zfs >/dev/null 2>&1 || ! command -v zpool >/dev/null 2>&1; then
        echo "ERROR: zfs and zpool not found; run this on the TrueNAS host." >&2
        return 2
    fi
    if [ "${EUID}" -ne 0 ]; then
        SUDO=(sudo)
    fi
    if [ -n "${DU_PATH}" ] && [ ! -d "${DU_PATH}" ] && ! priv test -d "${DU_PATH}"; then
        echo "ERROR: --du needs an existing directory: ${DU_PATH}" >&2
        return 2
    fi
    printf -v NOW '%(%s)T' -1
    WORK="$(mktemp -d)" || return 1
    trap 'rm -rf -- "${WORK}"' EXIT
    run_report
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
