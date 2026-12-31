#!/usr/bin/env bats
# Tests for scripts/storage-report.sh. zpool, zfs, docker, du and sudo are
# stubs that print fixture data and log their argv; nothing touches a pool.

bats_require_minimum_version 1.5.0

GIB=1073741824
TAB=$'\t'

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    [ -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ] || bash "${REPO_ROOT}/tests/setup_libs.sh"
    load "${REPO_ROOT}/tests/libs/bats-support/load"
    load "${REPO_ROOT}/tests/libs/bats-assert/load"

    SCRIPT="${REPO_ROOT}/scripts/storage-report.sh"
    BIN="${BATS_TEST_TMPDIR}/bin"
    export MOCK_DIR="${BATS_TEST_TMPDIR}/mock" MOCK_CALLS="${BATS_TEST_TMPDIR}/calls"
    export STATE="${BATS_TEST_TMPDIR}/state/report.tsv" TZ=UTC
    mkdir -p "${BIN}" "${MOCK_DIR}"
    : >"${MOCK_CALLS}"

    # shellcheck disable=SC2016 # expanded by the mock
    write_mock zpool 'cat "${MOCK_DIR}/pools.tsv"'
    # shellcheck disable=SC2016 # expanded by the mock
    write_mock zfs '[ -z "${MOCK_ZFS_FAIL:-}" ] || { echo "cannot open pool" >&2; exit 1; }
case " $* " in
*" snapshot "*) cat "${MOCK_DIR}/snapshots.tsv" ;;
*) cat "${MOCK_DIR}/datasets.tsv" ;;
esac'
    write_mock docker 'printf "TYPE            TOTAL     ACTIVE    SIZE      RECLAIMABLE\nImages          40        35        12.5GB    2.1GB (16%%)\n"'
    # shellcheck disable=SC2016 # expanded by the mock
    write_mock du 'cat "${MOCK_DIR}/du.tsv"
[ -z "${MOCK_DU_FAIL:-}" ] || { echo "du: cannot read directory: Permission denied" >&2; exit 1; }'
    # shellcheck disable=SC2016 # expanded by the mock
    write_mock sudo 'exec "$@"'
    # Journal logging is on by default; log.sh calls this stub instead of logger.
    export JOURNAL="${BATS_TEST_TMPDIR}/journal" LOG_JOURNAL=always LOG_LOGGER_COMMAND="${BIN}/fake-logger"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"${JOURNAL}"\n' >"${BIN}/fake-logger"
    chmod +x "${BIN}/fake-logger"
    PATH="${BIN}:${PATH}"

    write_fixtures
}

write_mock() {
    # shellcheck disable=SC2016 # expanded by the mock
    printf '#!/usr/bin/env bash\nprintf "%s %%s\\n" "$*" >>"${MOCK_CALLS}"\n%s\n' "$1" "$2" >"${BIN}/$1"
    chmod +x "${BIN}/$1"
}

g() { echo $(($1 * GIB)); }

# Prints a zfs list row: name type used avail usedds usedsnap usedchild
# usedrefreserv mounted mountpoint. Sizes are in GiB; USED is their sum.
dataset() {
    local name="$1" type="$2" ds="$3" snap="$4" child="$5" refresv="$6" mounted="$7" mp="$8"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "${name}" "${type}" \
        "$(g $((ds + snap + child + refresv)))" "$(g 400)" "$(g "${ds}")" "$(g "${snap}")" \
        "$(g "${child}")" "$(g "${refresv}")" "${mounted}" "${mp}"
}

pools() {
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        archive-pool "$(g 3700)" "$(g "$1")" "$(g "$2")" 12 87 ONLINE \
        vm-pool "$(g 1860)" "$(g 627)" "$(g 1233)" - 33 ONLINE >"${MOCK_DIR}/pools.tsv"
}

write_fixtures() {
    pools 3239 461
    {
        dataset archive-pool filesystem 1 0 1979 0 yes /mnt/archive-pool
        dataset archive-pool/timemachine filesystem 900 355 0 0 yes /mnt/archive-pool/timemachine
        dataset archive-pool/archives filesystem 420 3 0 0 yes /mnt/archive-pool/archives
        dataset archive-pool/replication/apps filesystem 100 200 0 0 no /mnt/archive-pool/replication/apps
        dataset vm-pool filesystem 1 0 135 0 yes /mnt/vm-pool
        dataset vm-pool/vms/win volume 20 0 0 80 - -
        dataset vm-pool/apps/services filesystem 0 0 5 0 yes /mnt/vm-pool/apps/services
        dataset vm-pool/apps/services/immich filesystem 4 1 0 0 yes /mnt/vm-pool/apps/services/immich
        dataset vm-pool/ix-apps/docker filesystem 30 0 0 0 yes /mnt/.ix-apps/docker
    } >"${MOCK_DIR}/datasets.tsv"
    printf '%s\t%s\t%s\t%s\n' \
        archive-pool/replication/apps@auto-2026-01-01 "$(g 50)" "$(g 100)" 1767225600 \
        archive-pool/replication/apps@auto-2026-12-01 "$(g 10)" "$(g 100)" 1796083200 \
        archive-pool/replication/apps@auto-2026-06-01 "$(g 30)" "$(g 100)" 1780272000 \
        archive-pool/timemachine@manual-1 "$(g 120)" "$(g 800)" 1770000000 \
        vm-pool/apps/services/immich@auto-1 "$(g 1)" "$(g 4)" 1790000000 >"${MOCK_DIR}/snapshots.tsv"
    printf '%s\t%s\n' \
        "$(g 2)" /mnt/vm-pool/apps/services/gatus \
        "$(g 5)" /mnt/vm-pool/apps/services \
        "$(g 3)" /mnt/vm-pool/apps/services/vector >"${MOCK_DIR}/du.tsv"
}

report() {
    run bash "${SCRIPT}" --state "${STATE}" "$@"
}

# Prints the lines of section $1 up to (not including) the next section.
section_of() {
    awk -v s="== $1" 'index($0, s) == 1 { on = 1; next } on && /^== / { exit } on' <<<"${output}"
}

@test "storage-report: -h prints usage and bad arguments exit 2" {
    run bash "${SCRIPT}" -h
    assert_success
    assert_output --partial "Usage: storage-report.sh"

    local args
    for args in "-x" "-n 0" "-n abc" "-t 101" "--since x" "--du-depth 0" "-p bad;pool" "--du ${BATS_TEST_TMPDIR}/missing" "-n"; do
        # shellcheck disable=SC2086 # split the argument list on purpose
        run bash "${SCRIPT}" ${args}
        assert_failure 2
    done
    run grep -cE '^(zpool|zfs|docker|du) ' "${MOCK_CALLS}"
    assert_output 0

    report -n 02 --since 08 --no-docker
    assert_success
    assert_output --partial "Datasets and zvols by USED (top 2,"
}

@test "storage-report: pools and datasets in human units, sorted by USED and limited by --top" {
    report -n 3
    assert_success
    assert_output --regexp "archive-pool +3\.61 TiB +3\.16 TiB +461\.0 GiB +12% +87%  ONLINE"
    assert_output --regexp "vm-pool +1\.82 TiB +627\.0 GiB +1\.20 TiB +- +33%  ONLINE"
    assert_output --partial "8 filesystems (1 not mounted), 1 zvols"
    assert_output --regexp "1\.23 TiB +900\.0 GiB +355\.0 GiB +0 +0 +400\.0 GiB fs   yes +archive-pool/timemachine"

    local names
    names="$(section_of "2. " | awk 'NF > 2 && $(NF - 1) ~ /^(yes|no|-)$/ { print $NF }')"
    assert_equal "${names}" $'archive-pool\narchive-pool/timemachine\narchive-pool/archives'
}

@test "storage-report: unmounted datasets, zvols and own usage are reported" {
    report
    assert_success
    assert_output --regexp "300\.0 GiB +100\.0 GiB +200\.0 GiB .* fs   no +archive-pool/replication/apps"
    assert_output --regexp "100\.0 GiB +20\.0 GiB +0 +0 +80\.0 GiB +400\.0 GiB vol  - +vm-pool/vms/win"
    local own
    own="$(section_of "2b. " | awk '$NF != "NAME" { print $NF }' | head -n 4)"
    assert_equal "${own}" $'archive-pool/timemachine\narchive-pool/archives\narchive-pool/replication/apps\nvm-pool/vms/win'
}

@test "storage-report: snapshot totals, per-dataset ages and the largest snapshots" {
    report
    assert_success
    assert_output --partial "5 snapshots; snapshots hold 559.0 GiB in total"
    assert_output --regexp "200\.0 GiB +67% +3 2026-01-01 00:00 +2026-12-01 00:00 +FLAG archive-pool/replication/apps"
    assert_output --regexp "1\.0 GiB +20% +1 .* - +vm-pool/apps/services/immich"
    local largest
    largest="$(section_of "3b. " | awk '$NF ~ /@/ { print $NF }')"
    assert_equal "${largest}" "$(printf '%s\n' archive-pool/timemachine@manual-1 \
        archive-pool/replication/apps@auto-2026-01-01 archive-pool/replication/apps@auto-2026-06-01 \
        archive-pool/replication/apps@auto-2026-12-01 vm-pool/apps/services/immich@auto-1)"
}

@test "storage-report: flags snapshot-heavy datasets with dry-run suggestions only" {
    report
    assert_success
    assert_output --partial "WARN  archive-pool/replication/apps: snapshots hold 200.0 GiB (67% of its own usage) in 3 snapshots"
    assert_output --partial "sudo zfs destroy -nv archive-pool/replication/apps@auto-2026-01-01%auto-2026-12-01"
    assert_output --partial "WARN  archive-pool/timemachine:"
    assert_output --partial "sudo zfs destroy -nv archive-pool/timemachine@manual-1"$'\n'
    refute_output --partial "WARN  vm-pool/apps/services/immich"
    refute_output --partial "WARN  archive-pool/archives"

    report -t 10
    assert_output --partial "WARN  vm-pool/apps/services/immich"

    report -t 70
    refute_output --partial "WARN  archive-pool/replication/apps"
}

@test "storage-report: an empty snapshot list still reports snapshot usage per dataset" {
    : >"${MOCK_DIR}/snapshots.tsv"
    report
    assert_success
    assert_output --partial "0 snapshots; snapshots hold 559.0 GiB in total"
    assert_output --regexp "200\.0 GiB +67% +0 - +- +FLAG archive-pool/replication/apps"
    assert_output --partial "sudo zfs list -t snapshot -d 1 -o name,used,refer,creation -s creation archive-pool/replication/apps"
    refute_output --partial "zfs destroy"
}

@test "storage-report: Docker section prints docker system df and --no-docker skips it" {
    report
    assert_success
    assert_output --partial "Images          40        35        12.5GB    2.1GB (16%)"
    assert_output --partial "dclean-images"
    run grep -c '^docker system df$' "${MOCK_CALLS}"
    assert_output 1

    : >"${MOCK_CALLS}"
    report --no-docker
    assert_success
    assert_output --partial "Skipped (--no-docker)."
    run grep -c 'docker' "${MOCK_CALLS}"
    assert_output 0
}

@test "storage-report: --du lists the biggest directories on one filesystem" {
    report
    refute_output --partial "== 5."
    run grep -c 'du ' "${MOCK_CALLS}"
    assert_output 0

    report -n 2 --du "${BATS_TEST_TMPDIR}" --du-depth 3
    assert_success
    local rows
    rows="$(section_of "5. " | awk '$NF ~ /^\// { print $NF }')"
    assert_equal "${rows}" $'/mnt/vm-pool/apps/services\n/mnt/vm-pool/apps/services/vector'
    refute_output --partial "du -x skips them"
    run grep '^du ' "${MOCK_CALLS}"
    assert_output "du -x -B1 -d 3 -- ${BATS_TEST_TMPDIR}"
}

@test "storage-report: --du notes child datasets that du -x skips" {
    mkdir -p "${BATS_TEST_TMPDIR}/services"
    dataset x/services/immich filesystem 1 0 0 0 yes "${BATS_TEST_TMPDIR}/services/immich" >>"${MOCK_DIR}/datasets.tsv"
    dataset x/services/old filesystem 1 0 0 0 no "${BATS_TEST_TMPDIR}/services/old" >>"${MOCK_DIR}/datasets.tsv"
    report --du "${BATS_TEST_TMPDIR}/services/"
    assert_success
    assert_output --partial "1 dataset(s) are mounted below this path; du -x skips them."
}

@test "storage-report: a partial du scan keeps its listing but counts as an error" {
    export MOCK_DU_FAIL=1
    report --du "${BATS_TEST_TMPDIR}"
    assert_failure 1
    assert_output --partial "du could not read some paths; sizes below may be low: du: cannot read directory"
    assert_output --regexp "5\.0 GiB  /mnt/vm-pool/apps/services"
    assert_output --partial "Result: 1 error(s)"
}

@test "storage-report: logs key=value lines to the journal by default and --no-log skips them" {
    report -n 2 --no-log
    assert_success
    [ ! -e "${JOURNAL}" ]
    refute_output --partial "Journal:"

    report -n 2
    assert_success
    assert_output --partial "Journal: wrote 5 line(s) with tag storage-report."
    refute_output --partial "event="
    run cat "${JOURNAL}"
    assert_line --index 0 "-t storage-report -p user.info -- INFO event=pool pool=archive-pool size=$(g 3700) alloc=$(g 3239) free=$(g 461) frag=12 cap=87 health=ONLINE"
    assert_line --index 1 "-t storage-report -p user.info -- INFO event=pool pool=vm-pool size=$(g 1860) alloc=$(g 627) free=$(g 1233) frag=- cap=33 health=ONLINE"
    assert_line --index 2 "-t storage-report -p user.info -- INFO event=dataset dataset=archive-pool type=filesystem used=$(g 1980) avail=$(g 400) usedbydataset=$(g 1) usedbysnapshots=0 usedbychildren=$(g 1979) usedbyrefreservation=0 snapshots=0"
    assert_line --index 3 "-t storage-report -p user.info -- INFO event=dataset dataset=archive-pool/timemachine type=filesystem used=$(g 1255) avail=$(g 400) usedbydataset=$(g 900) usedbysnapshots=$(g 355) usedbychildren=0 usedbyrefreservation=0 snapshots=1"
    assert_line --index 4 "-t storage-report -p user.info -- INFO event=summary scope=all pools=2 datasets=9 snapshots=5 usedbysnapshots=$(g 559) errors=0"
    [ "${#lines[@]}" -eq 5 ]
}

@test "storage-report: journal lines report errors and leave out unknown snapshot counts" {
    printf '#!/usr/bin/env bash\ncase " $* " in *" snapshot "*) exit 1 ;; esac\nexec "%s/zfs-real" "$@"\n' "${BIN}" >"${BIN}/zfs-wrap"
    mv "${BIN}/zfs" "${BIN}/zfs-real"
    mv "${BIN}/zfs-wrap" "${BIN}/zfs"
    chmod +x "${BIN}/zfs"

    report -n 1 -p archive-pool
    assert_failure 1
    run cat "${JOURNAL}"
    assert_line --partial "event=dataset dataset=archive-pool type=filesystem"
    refute_line --regexp " snapshots="
    assert_line --partial "event=summary scope=archive-pool pools=2 datasets=9 usedbysnapshots=$(g 559) errors=1"
}

@test "storage-report: without a logger it warns once and the report still succeeds" {
    export LOG_LOGGER_COMMAND="${BATS_TEST_TMPDIR}/missing-logger"
    report
    assert_success
    assert_output --partial "Result: 0 error(s)"
    run grep -c "journal logging skipped: logger or the journal socket is not available" <<<"${output}"
    assert_output 1
    [ ! -e "${JOURNAL}" ]
}
@test "storage-report: runs only read commands, through sudo when not root" {
    report -g --du "${BATS_TEST_TMPDIR}" -p archive-pool/replication
    assert_success
    run grep -vE '^(sudo )?(zpool list -Hp |zfs list -Hp |docker system df$|du -x -B1 )' "${MOCK_CALLS}"
    assert_output ""
    run grep -c '^zpool list -Hp -o name,size,alloc,free,frag,cap,health archive-pool$' "${MOCK_CALLS}"
    assert_output 1
    run grep -cxF -e 'zfs list -Hp -t filesystem,volume -o name,type,used,avail,usedds,usedsnap,usedchild,usedrefreserv,mounted,mountpoint -r archive-pool/replication' \
        -e 'zfs list -Hp -t snapshot -o name,used,refer,creation -r archive-pool/replication' "${MOCK_CALLS}"
    assert_output 2
    if [ "$(id -u)" -ne 0 ]; then
        run grep -cE '^sudo (zpool|zfs|docker|du) ' "${MOCK_CALLS}"
        assert_output 5
    fi
}

@test "storage-report: a failed zfs read is an error on stderr and exits 1" {
    export MOCK_ZFS_FAIL=1
    run --separate-stderr bash "${SCRIPT}" --state "${STATE}"
    assert_failure 1
    assert_output --partial "Result: 2 error(s)"
    refute_output --partial "ERROR"
    assert_equal "$(grep -c '^ERROR zfs list of .* failed: cannot open pool$' <<<"${stderr}")" 2
}

@test "storage-report: a logger that cannot send warns once and the report still succeeds" {
    printf '#!/usr/bin/env bash\nexit 1\n' >"${BIN}/fake-logger"
    report
    assert_success
    assert_output --partial "Journal: wrote 0 line(s) with tag storage-report."
    run grep -c "WARN  journal logging failed for 12 line(s); logger could not send them." <<<"${output}"
    assert_output 1
}

@test "storage-report: --growth neither compares nor saves a run whose zfs read failed" {
    mkdir -p "${STATE%/*}"
    printf '1\t-\tD\tarchive-pool/archives\t1\t0\t0\t0\n' >"${STATE}"
    export MOCK_ZFS_FAIL=1
    report -g
    assert_failure 1
    assert_output --partial "Skipped: the zpool or zfs dataset read failed"
    refute_output --partial "(gone)"
    assert_equal "$(cat "${STATE}")" $'1\t-\tD\tarchive-pool/archives\t1\t0\t0\t0'
}

@test "storage-report: --growth saves a baseline, then shows what changed" {
    report -g
    assert_success
    assert_output --partial "No earlier run for this scope"
    assert_output --partial "Saved this run to ${STATE}"
    [ -s "${STATE}" ]

    # Move the saved run a day back, then grow archives and its snapshots, add
    # a dataset and drop one.
    awk -F '\t' -v OFS='\t' '{ $1 = $1 - 86400; print }' "${STATE}" >"${STATE}.new"
    mv "${STATE}.new" "${STATE}"
    {
        grep -vE "^(archive-pool/archives|vm-pool/ix-apps/docker)${TAB}" "${MOCK_DIR}/datasets.tsv"
        dataset archive-pool/archives filesystem 430 5 0 0 yes /mnt/archive-pool/archives
        dataset archive-pool/new filesystem 2 0 0 0 yes /mnt/archive-pool/new
    } >"${MOCK_DIR}/datasets.new"
    mv "${MOCK_DIR}/datasets.new" "${MOCK_DIR}/datasets.tsv"
    pools 3251 449

    report --growth
    assert_success
    assert_output --partial "(1 days ago)"
    local growth
    growth="$(section_of "6. ")"
    assert_regex "${growth}" "archive-pool +\+12\.0 GiB +-12\.0 GiB"
    assert_regex "${growth}" "vm-pool +0 +0"
    assert_regex "$(awk '/ OWN +DATA +SNAPS/ { getline; print; exit }' <<<"${growth}")" "-30\.0 GiB +-30\.0 GiB +0  vm-pool/ix-apps/docker \(gone\)"
    assert_regex "${growth}" "\+12\.0 GiB +\+10\.0 GiB +\+2\.0 GiB  archive-pool/archives"
    assert_regex "${growth}" "\+2\.0 GiB +\+2\.0 GiB +0  archive-pool/new \(new\)"
    [[ "${growth}" != *timemachine* ]]
    [ "$(cut -f1 "${STATE}" | sort -u | wc -l)" -eq 2 ]
}

@test "storage-report: --since picks the newest run at least that old and keeps scopes apart" {
    local now saved
    now="$(date +%s)"
    mkdir -p "${STATE%/*}"
    saved="$(
        printf '%s\t-\tD\tarchive-pool/archives\t%s\t0\t0\t0\n' "$((now - 12 * 86400))" "$(g 390)"
        printf '%s\t-\tD\tarchive-pool/archives\t%s\t0\t0\t0\n' "$((now - 10 * 86400))" "$(g 400)"
        printf '%s\t-\tD\tarchive-pool/archives\t%s\t0\t0\t0\n' "$((now - 86400))" "$(g 419)"
        printf '%s\tvm-pool\tD\tarchive-pool/archives\t%s\t0\t0\t0\n' "$((now - 20 * 86400))" "$(g 1)"
    )"

    printf '%s\n' "${saved}" >"${STATE}"
    report --since 7
    assert_success
    assert_output --partial "(10 days ago)"
    assert_output --regexp "\+23\.0 GiB +\+20\.0 GiB +\+3\.0 GiB  archive-pool/archives"

    printf '%s\n' "${saved}" >"${STATE}"
    report -g
    assert_output --partial "(1 days ago)"
    assert_output --regexp "\+4\.0 GiB +\+1\.0 GiB +\+3\.0 GiB  archive-pool/archives"

    printf '%s\n' "${saved}" >"${STATE}"
    report --since 30
    assert_output --partial "No run is 30 days old yet; using the oldest saved run."
    assert_output --partial "(12 days ago)"
}
