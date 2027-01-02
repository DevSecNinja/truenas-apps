#!/usr/bin/env bats
# Tests for scripts/truenas-health-report.sh. midclt, smartctl and sudo are
# stubs that print fixture JSON and log their argv; sysfs is a fake tree under
# the test directory. Nothing touches a real TrueNAS middleware or disk.

bats_require_minimum_version 1.5.0

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    [ -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ] || bash "${REPO_ROOT}/tests/setup_libs.sh"
    load "${REPO_ROOT}/tests/libs/bats-support/load"
    load "${REPO_ROOT}/tests/libs/bats-assert/load"

    SCRIPT="${REPO_ROOT}/scripts/truenas-health-report.sh"
    BIN="${BATS_TEST_TMPDIR}/bin"
    export MOCK_DIR="${BATS_TEST_TMPDIR}/mock" MOCK_CALLS="${BATS_TEST_TMPDIR}/calls"
    export TRUENAS_HEALTH_SYSFS="${BATS_TEST_TMPDIR}/sys" TRUENAS_HEALTH_JOBS_DIR="${BATS_TEST_TMPDIR}/jobs" TZ=UTC
    mkdir -p "${BIN}" "${MOCK_DIR}"
    : >"${MOCK_CALLS}"

    # TrueNAS cron runs jobs under sudo with "Defaults log_subcmds", and sudo
    # 1.9.12 to 1.9.17p1 refuses any child process with an argument of 4096
    # bytes or more (sudo GitHub issue #453). Every mock and jq do the same.
    # shellcheck disable=SC2016 # expanded by the mocks
    ARGV_GUARD='for a in "$@"; do [ "${#a}" -lt 4096 ] || { echo "sudo: argv string of ${#a} bytes" >&2; exit 126; }; done'
    printf '#!/usr/bin/env bash\n%s\nexec %q "$@"\n' "${ARGV_GUARD}" "$(command -v jq)" >"${BIN}/jq"
    chmod +x "${BIN}/jq"

    # shellcheck disable=SC2016 # expanded by the mock
    write_mock midclt '[ "$1" = call ] || exit 64
[ "${2}" != "${MOCK_FAIL_METHOD:-}" ] || { echo "Traceback: middleware error" >&2; exit 1; }
# Like the middleware, disk.query only joins pool names with extra.pools.
if [ "${2}" = disk.query ] && [[ "$*" != *"\"pools\":true"* ]]; then
    jq "map(.pool = null)" "${MOCK_DIR}/${2}.json"
else
    cat "${MOCK_DIR}/${2}.json"
fi'
    # shellcheck disable=SC2016 # expanded by the mock
    write_mock smartctl 'dev="${*: -1}"
cat "${MOCK_DIR}/smart-${dev##*/}.json" 2>/dev/null
exit "${MOCK_SMART_RC:-0}"'
    # shellcheck disable=SC2016 # expanded by the mock
    write_mock sudo 'exec "$@"'
    # Logs the job log reads; the real tail does the work.
    # shellcheck disable=SC2016 # expanded by the mock
    write_mock tail 'exec /usr/bin/tail "$@"'
    # Journal logging is on by default; log.sh calls this stub instead of logger.
    export JOURNAL="${BATS_TEST_TMPDIR}/journal" LOG_JOURNAL=always LOG_LOGGER_COMMAND="${BIN}/fake-logger"
    # shellcheck disable=SC2016 # expanded by the stub
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"${JOURNAL}"\n' >"${BIN}/fake-logger"
    chmod +x "${BIN}/fake-logger"
    PATH="${BIN}:${PATH}"

    NOW="$(date +%s)"
    write_fixtures
    write_sysfs
}

write_mock() {
    # shellcheck disable=SC2016 # expanded by the mock
    printf '#!/usr/bin/env bash\n%s\nprintf "%s %%s\\n" "$*" >>"${MOCK_CALLS}"\n%s\n' "${ARGV_GUARD}" "$1" "$2" >"${BIN}/$1"
    chmod +x "${BIN}/$1"
}

# A middleware datetime N hours ago, as midclt prints it.
# shellcheck disable=SC2016 # a literal $date key
ago() { printf '{"$date": %d}' "$(((NOW - $1 * 3600) * 1000))"; }

fixture() { cat >"${MOCK_DIR}/$1.json"; }

write_fixtures() {
    fixture system.info <<EOF
{"version": "25.10.1", "hostname": "svlnas", "uptime_seconds": 345600.52, "ecc_memory": true,
 "physmem": 68719476736, "license": null, "system_serial": "SERIAL-SECRET-1"}
EOF
    fixture alert.list <<EOF
[
 {"uuid": "a1", "klass": "SMARTFailedSelfTest", "level": "WARNING", "dismissed": false, "datetime": $(ago 30),
  "formatted": "sdb (SECRET-SERIAL) failed a SMART selftest on host.\${DOMAINNAME}", "args": {"serial": "SECRET-SERIAL"}},
 {"uuid": "a2", "klass": "VolumeStatus", "level": "CRITICAL", "dismissed": false, "datetime": $(ago 2),
  "formatted": "Pool archive-pool state is DEGRADED", "args": {"volume": "archive-pool"}},
 {"uuid": "a3", "klass": "HasUpdate", "level": "INFO", "dismissed": false, "datetime": $(ago 1), "formatted": "update"},
 {"uuid": "a4", "klass": "SSHLoginFailures", "level": "WARNING", "dismissed": true, "datetime": $(ago 50),
  "formatted": "Failed login from 203.0.113.9 as root"}
]
EOF
    fixture pool.scrub.query <<'EOF'
[{"id": 1, "pool": 1, "pool_name": "archive-pool", "threshold": 35, "enabled": true, "description": "", "schedule": {}},
 {"id": 2, "pool": 2, "pool_name": "vm-pool", "threshold": 30, "enabled": false, "description": "", "schedule": {}}]
EOF
    fixture pool.query <<EOF
[
 {"id": 1, "name": "archive-pool", "status": "DEGRADED", "healthy": false, "warning": false,
  "scan": {"function": "SCRUB", "state": "FINISHED", "start_time": $(ago 241), "end_time": $(ago 240), "errors": 0},
  "topology": {"data": [{"type": "MIRROR", "stats": {"read_errors": 0, "write_errors": 0, "checksum_errors": 1},
     "children": [{"type": "DISK", "stats": {"read_errors": 2, "write_errors": 1, "checksum_errors": 3}, "children": []},
                  {"type": "DISK", "stats": {"read_errors": 0, "write_errors": 0, "checksum_errors": 0}, "children": []}]}],
   "log": [], "cache": [], "spare": [], "special": [], "dedup": []}},
 {"id": 2, "name": "vm-pool", "status": "ONLINE", "healthy": true, "warning": false,
  "scan": {"function": "RESILVER", "state": "FINISHED", "end_time": $(ago 5), "errors": 0},
  "topology": {"data": [{"type": "DISK", "stats": {"read_errors": 0, "write_errors": 0, "checksum_errors": 0}, "children": []}]}}
]
EOF
    fixture boot.get_state <<EOF
{"name": "boot-pool", "status": "ONLINE", "healthy": true, "warning": false,
 "scan": {"function": "SCRUB", "state": "FINISHED", "end_time": $(ago 72), "errors": 0},
 "topology": {"data": [{"type": "DISK", "stats": {"read_errors": 0, "write_errors": 0, "checksum_errors": 0}, "children": []}]}}
EOF
    fixture disk.query <<'EOF'
[
 {"name": "sdb", "type": "HDD", "pool": "archive-pool", "bus": "ATA", "model": "WDC WD40EFRX-68N32N0", "serial": "WD-WCC7K1234ABCD", "passwd": "SED-SECRET"},
 {"name": "nvme0n1", "type": "SSD", "pool": "vm-pool", "bus": "NVME", "model": "Samsung SSD 980 PRO 2TB", "serial": "S6B0NX0T123456"},
 {"name": "sdc", "type": "HDD", "pool": "archive-pool", "bus": "ATA", "model": "WDC WD40EFRX", "serial": "WD-0000EFGH"},
 {"name": "../etc", "type": "HDD", "pool": null, "bus": "ATA", "model": "odd", "serial": null}
]
EOF
    fixture smart-sdb <<'EOF'
{"smartctl": {"exit_status": 64}, "device": {"name": "/dev/sdb", "protocol": "ATA"}, "serial_number": "WD-WCC7K1234ABCD",
 "smart_status": {"passed": true}, "power_on_time": {"hours": 31234}, "temperature": {"current": 34},
 "ata_smart_attributes": {"table": [
   {"id": 5, "name": "Reallocated_Sector_Ct", "raw": {"value": 8}},
   {"id": 4, "name": "Start_Stop_Count", "raw": {"value": 1016}},
   {"id": 12, "name": "Power_Cycle_Count", "raw": {"value": 34}},
   {"id": 187, "name": "Reported_Uncorrect", "raw": {"value": 0}},
   {"id": 193, "name": "Load_Cycle_Count", "raw": {"value": 32184}},
   {"id": 197, "name": "Current_Pending_Sector", "raw": {"value": 2}},
   {"id": 198, "name": "Offline_Uncorrectable", "raw": {"value": 0}},
   {"id": 199, "name": "UDMA_CRC_Error_Count", "raw": {"value": 1}}]},
 "ata_smart_self_test_log": {"standard": {"table": [
   {"type": {"string": "Extended offline"}, "status": {"passed": false}, "lifetime_hours": 31064},
   {"type": {"string": "Short offline"}, "status": {"passed": true}, "lifetime_hours": 30000}]}}}
EOF
    fixture smart-nvme0n1 <<'EOF'
{"smartctl": {"exit_status": 0}, "device": {"name": "/dev/nvme0n1", "protocol": "NVMe"},
 "smart_status": {"passed": true}, "power_on_time": {"hours": 9876}, "temperature": {"current": 52},
 "nvme_smart_health_information_log": {"critical_warning": 0, "percentage_used": 3, "available_spare": 100,
   "available_spare_threshold": 10, "media_errors": 0, "num_err_log_entries": 12, "unsafe_shutdowns": 7, "power_on_hours": 9876}}
EOF
    fixture smart-sdc <<'EOF'
{"smartctl": {"exit_status": 2, "messages": [{"string": "Device is in STANDBY mode, exit(2)", "severity": "information"}]},
 "device": {"name": "/dev/sdc", "protocol": "ATA"}}
EOF
    fixture cronjob.query <<'EOF'
[{"id": 1, "enabled": true, "description": "S.M.A.R.T. Test", "command": "midclt call disk.smart_test LONG '[\"*\"]'", "schedule": {}},
 {"id": 2, "enabled": false, "description": "S.M.A.R.T. Test: short", "command": "midclt call disk.smart_test SHORT '[\"*\"]'", "schedule": {}},
 {"id": 3, "enabled": true, "description": "dccd", "command": "PASSWORD=CRON-SECRET bash /mnt/vm-pool/apps/scripts/dccd.sh", "schedule": {}}]
EOF
    fixture pool.snapshottask.query <<EOF
[{"id": 1, "dataset": "vm-pool/apps", "enabled": true, "state": {"state": "FINISHED", "datetime": $(ago 2)}},
 {"id": 2, "dataset": "archive-pool/archives", "enabled": true, "state": {"state": "ERROR", "datetime": $(ago 30), "error": "cannot create snapshot 'archive-pool/archives@auto-1': dataset is busy"}},
 {"id": 3, "dataset": "vm-pool/new", "enabled": false, "state": {"state": "PENDING"}}]
EOF
    fixture replication.query <<EOF
[{"id": 7, "name": "apps to archive", "enabled": true, "encryption_key": "REPL-KEY-SECRET",
  "ssh_credentials": {"attributes": {"private_key": "-----BEGIN OPENSSH PRIVATE KEY----- SSH-KEY-SECRET"}},
  "state": {"state": "FINISHED", "datetime": $(ago 5), "last_snapshot": "vm-pool/apps@auto-1"}, "job": null},
 {"id": 8, "name": "vms offsite", "enabled": true, "encryption_key": "REPL-KEY2-SECRET",
  "state": {"state": "ERROR", "datetime": $(ago 3), "error": "ssh: connect to host backup.example.invalid port 22: Connection refused"},
  "job": {"id": 40080, "state": "FAILED", "error": "replication failed", "logs_path": "/var/log/jobs/40080.log",
          "logs_excerpt": "[2027/01/01 01:00:00] INFO [replication_task__task_8] start private_key=SSH-KEY-SECRET\n[2027/01/01 01:00:01] ERROR [replication_task__task_8] For task 'task_8' non-recoverable replication error ConnectionRefusedError(111)\n[2027/01/01 01:00:02] ERROR [replication_task__task_8] cannot read vm-pool/db/Medical Records/pg_dump.sql for docker run\n"}}]
EOF
    fixture cloudsync.query <<EOF
[{"id": 3, "description": "offsite B2", "enabled": true, "encryption_password": "CLOUD-PASS-SECRET",
  "credentials": {"provider": {"type": "B2", "account": "ACCOUNT-SECRET", "key": "B2-KEY-SECRET"}},
  "job": {"id": 40075, "state": "FAILED", "time_started": $(ago 33), "time_finished": $(ago 32),
          "error": "[EFAULT] Failed to sync: Get https://ACCOUNT-SECRET:B2-KEY-SECRET@api.example.invalid/b2?token=TOKEN-SECRET: 401",
          "logs_path": "/var/log/jobs/40075.log", "logs_excerpt": "LOG-SECRET start\nERROR : excerpt only\n"}}]
EOF
    fixture cloud_backup.query <<'EOF'
[{"id": 1, "description": "truecloud", "enabled": false, "password": "TRUECLOUD-SECRET",
  "job": {"id": 40001, "state": "FAILED", "error": "repository locked", "logs_excerpt": "Fatal: repository locked\n"}}]
EOF
    # The Cloud Sync job's log, as rclone writes it. TrueNAS keeps it in
    # /var/log/jobs/<job id>.log.
    mkdir -p "${TRUENAS_HEALTH_JOBS_DIR}"
    cat >"${TRUENAS_HEALTH_JOBS_DIR}/40075.log" <<'EOF'
2027/01/01 00:00:01 INFO  : Starting sync LOG-SECRET
2027/01/01 00:00:09 ERROR : Persoonlijke kluis: error reading source directory: couldn't list files: invalidRequest: invalidResourceId: ObjectHandle is Invalid
2027/01/01 00:01:00 ERROR : Get "https://user:PASS-SECRET@graph.example.invalid/v1.0/drive?access_token=TOKEN-SECRET&x=1": 401 Unauthorized
2027/01/01 00:01:01 ERROR : refresh failed: token=abc.TOKEN2-SECRET password: PW-SECRET Authorization: Bearer eyJhbGciOiJIUzI1NiJ9abcdefghijklmnop1234567890
2027/01/01 00:01:02 ERROR : key a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0 rejected
2027/01/01 00:01:36 ERROR : Persoonlijke kluis: error reading source directory: couldn't list files: invalidRequest: invalidResourceId: ObjectHandle is Invalid
Transferred:   0 B / 0 B, -, 0 B/s, ETA -
Errors:                 3 (retrying may help)
2027/01/01 00:05:00 ERROR : Study/Year 2/Course/Week3/report.zip.a1bce14f.partial: corrupted on transfer: sizes differ src(OneDrive root '') 104180 vs dst(Local file system at /mnt/archive-pool/archives/onedrive) 65
2027/01/01 00:14:03 NOTICE: Failed to copy with 3 errors: last error was: couldn't list files: invalidRequest: invalidResourceId: ObjectHandle is Invalid
EOF
    fixture app.query <<'EOF'
[{"name": "gatus", "state": "RUNNING", "upgrade_available": false, "image_updates_available": true, "custom_app": true, "config": {"PASSWORD": "APP-SECRET"}},
 {"name": "immich", "state": "CRASHED", "upgrade_available": false, "image_updates_available": false, "custom_app": true},
 {"name": "plex", "state": "STOPPED", "upgrade_available": false, "image_updates_available": false, "custom_app": true}]
EOF
    fixture service.query <<'EOF'
[{"id": 20, "service": "ups", "enable": false, "state": "STOPPED", "pids": []}]
EOF
}

write_sysfs() {
    local s="${TRUENAS_HEALTH_SYSFS}" n
    mkdir -p "${s}/devices/pci0/ata4/host4/target4:0:0/4:0:0:0" "${s}/devices/pci0/nvme/nvme0" "${s}/block/sdb" "${s}/block/nvme0n1"
    ln -s "${s}/devices/pci0/ata4/host4/target4:0:0/4:0:0:0" "${s}/block/sdb/device"
    ln -s "${s}/devices/pci0/nvme/nvme0" "${s}/block/nvme0n1/device"
    for n in enp3s0 br0; do
        mkdir -p "${s}/class/net/${n}/statistics"
        printf 'up\n' >"${s}/class/net/${n}/operstate"
        printf '2500\n' >"${s}/class/net/${n}/speed"
        printf '3\n' >"${s}/class/net/${n}/carrier_changes"
        printf '0\n' >"${s}/class/net/${n}/statistics/rx_errors"
        printf '0\n' >"${s}/class/net/${n}/statistics/tx_errors"
        printf '12\n' >"${s}/class/net/${n}/statistics/rx_dropped"
    done
    printf '5\n' >"${s}/class/net/enp3s0/statistics/rx_crc_errors"
    mkdir -p "${s}/devices/pci0/net0"
    ln -s "${s}/devices/pci0/net0" "${s}/class/net/enp3s0/device"
}

report() {
    run --separate-stderr bash "${SCRIPT}" "$@"
}

@test "truenas-health-report: -h prints usage and bad arguments exit 2" {
    run bash "${SCRIPT}" -h
    assert_success
    assert_output --partial "Usage: truenas-health-report.sh"

    run bash "${SCRIPT}" --bogus
    assert_failure 2
    run grep -c . "${MOCK_CALLS}"
    assert_output 0
}

@test "truenas-health-report: exits 2 without midclt" {
    rm "${BIN}/midclt"
    run --separate-stderr env PATH="${BIN}:/usr/bin:/bin" bash "${SCRIPT}" --no-log
    assert_failure 2
    [[ "${stderr}" == *"midclt and jq not found"* ]]
}

@test "truenas-health-report: system, alert and pool lines" {
    report --no-log
    assert_success
    assert_line "event=system version=25.10.1 uptime_s=345600 ecc=true"
    assert_line "event=alert klass=SMARTFailedSelfTest level=WARNING since=$((NOW - 30 * 3600))"
    assert_line "event=alert klass=VolumeStatus level=CRITICAL since=$((NOW - 2 * 3600))"
    refute_line --partial "klass=SSHLoginFailures"
    assert_line "event=alerts total=3 emergency=0 alert=0 critical=1 error=0 warning=1 notice=0 info=1 dismissed=1"
    assert_line "event=pool_health pool=archive-pool status=DEGRADED healthy=false warning=false read_err=2 write_err=1 cksum_err=4 scan_fn=SCRUB scan_state=FINISHED scan_end=$((NOW - 240 * 3600)) scan_errors=0 scrub_age_d=10 scrub_threshold_d=35 scrub_enabled=true"
    # The last scan was a resilver, so the scrub age is unknown.
    assert_line "event=pool_health pool=vm-pool status=ONLINE healthy=true warning=false read_err=0 write_err=0 cksum_err=0 scan_fn=RESILVER scan_state=FINISHED scan_end=$((NOW - 5 * 3600)) scan_errors=0 scrub_age_d=- scrub_threshold_d=30 scrub_enabled=false"
    assert_line "event=pool_health pool=boot-pool status=ONLINE healthy=true warning=false read_err=0 write_err=0 cksum_err=0 scan_fn=SCRUB scan_state=FINISHED scan_end=$((NOW - 72 * 3600)) scan_errors=0 scrub_age_d=3 scrub_threshold_d=- scrub_enabled=-"
}

@test "truenas-health-report: disk and SMART lines for ATA, NVMe and a disk in standby" {
    export MOCK_SMART_RC=64
    report --no-log
    assert_success
    assert_line "event=disk dev=sdb type=HDD pool=archive-pool bus=ATA model=WDC_WD40EFRX-68N32N0 serial4=ABCD hctl=4:0:0:0"
    assert_line "event=disk dev=nvme0n1 type=SSD pool=vm-pool bus=NVME model=Samsung_SSD_980_PRO_2TB serial4=3456 hctl=nvme0"
    assert_line "event=disk dev=sdc type=HDD pool=archive-pool bus=ATA model=WDC_WD40EFRX serial4=EFGH hctl=-"
    assert_line "event=smart dev=sdb proto=ATA standby=false passed=true poh=31234 temp=34 realloc=8 pending=2 offline_unc=0 crc=1 reported_unc=0 cmd_timeout=- start_stop=1016 load_cycle=32184 power_cycle=34 test=extended test_passed=false test_age_h=170"
    assert_line "event=smart dev=nvme0n1 proto=NVMe standby=false passed=true poh=9876 temp=52 crit_warning=0 pct_used=3 spare=100 spare_thresh=10 media_err=0 err_log=12 unsafe_shutdowns=7 test=none test_passed=- test_age_h=-"
    assert_line "event=smart dev=sdc standby=true"
    assert_line "event=smart_schedule jobs=2 enabled=1 long=1"
    run grep -cxF 'midclt call disk.query [] {"extra":{"pools":true}}' "${MOCK_CALLS}"
    assert_output 1

    # smartctl only reads: never a test, never without -n standby, and never on
    # a name that is not a plain kernel device name.
    run grep '^smartctl ' "${MOCK_CALLS}"
    assert_output "smartctl -n standby -j -a /dev/sdb
smartctl -n standby -j -a /dev/nvme0n1
smartctl -n standby -j -a /dev/sdc"
}

@test "truenas-health-report: the ATA self-test age handles the 16-bit lifetime-hours wrap" {
    jq '.power_on_time.hours = 70000 | .ata_smart_self_test_log.standard.table[0].lifetime_hours = 4463' \
        "${MOCK_DIR}/smart-sdb.json" >"${MOCK_DIR}/smart-sdb.tmp"
    mv "${MOCK_DIR}/smart-sdb.tmp" "${MOCK_DIR}/smart-sdb.json"
    report --no-log
    assert_success
    assert_line --partial "event=smart dev=sdb proto=ATA standby=false passed=true poh=70000 "
    assert_line --partial " test=extended test_passed=false test_age_h=1"
}

@test "truenas-health-report: an ATA disk without the spin-up and load-cycle attributes logs them as -" {
    jq '.ata_smart_attributes.table |= map(select(.id != 4 and .id != 12 and .id != 193))' \
        "${MOCK_DIR}/smart-sdb.json" >"${MOCK_DIR}/smart-sdb.tmp"
    mv "${MOCK_DIR}/smart-sdb.tmp" "${MOCK_DIR}/smart-sdb.json"
    report --no-log
    assert_success
    assert_line --partial " cmd_timeout=- start_stop=- load_cycle=- power_cycle=- test=extended "
}

@test "truenas-health-report: task, app, UPS, NIC and summary lines" {
    report --no-log
    assert_success
    assert_line "event=task kind=snapshot id=1 name=vm-pool/apps enabled=true state=FINISHED last=$((NOW - 2 * 3600)) age_h=2"
    assert_line "event=task kind=snapshot id=2 name=archive-pool/archives enabled=true state=ERROR last=$((NOW - 30 * 3600)) age_h=30"
    assert_line "event=task kind=snapshot id=3 name=vm-pool/new enabled=false state=PENDING last=- age_h=-"
    assert_line "event=task kind=replication id=7 name=apps_to_archive enabled=true state=FINISHED last=$((NOW - 5 * 3600)) age_h=5"
    assert_line "event=task kind=replication id=8 name=vms_offsite enabled=true state=ERROR last=$((NOW - 3 * 3600)) age_h=3"
    assert_line "event=task kind=cloudsync id=3 name=offsite_B2 enabled=true state=FAILED last=$((NOW - 32 * 3600)) age_h=32"
    assert_line "event=task kind=cloud_backup id=1 name=truecloud enabled=false state=FAILED last=- age_h=-"
    assert_line "event=app name=immich state=CRASHED"
    assert_line "event=app name=plex state=STOPPED"
    assert_line "event=apps total=3 running=1 not_running=2 image_updates=1 upgrades=0"
    assert_line "event=ups enabled=false state=STOPPED"
    assert_line "event=nic if=enp3s0 oper=up speed=2500 rx_errors=0 tx_errors=0 rx_dropped=12 rx_crc_errors=5 carrier_changes=3"
    refute_line --partial "if=br0"
    assert_line --regexp "^event=summary format=1 duration_s=[0-9]+ calls=13 failed_calls=0 disks=4 smart_read=3 lines=[0-9]+$"
    [ "${lines[-1]%% *}" = "event=summary" ]
    run grep -cxF 'midclt call service.query [["service","=","ups"]]' "${MOCK_CALLS}"
    assert_output 1
}

@test "truenas-health-report: a failed task logs a task_error line with the last distinct error lines of its job log" {
    report --no-log
    assert_success
    # Cloud Sync: the job error and the last 5 of 6 distinct error lines of
    # /var/log/jobs/40075.log, oldest first, redacted and with shortened paths.
    assert_line "event=task_error kind=cloudsync id=3 job=40075 state=FAILED error=EFAULT_Failed_to_sync:_Get_https://REDACTED@api.example.invalid/b2_REDACTED_401 source=log err_lines=6 log1=ERROR:_refresh_failed:_token_REDACTED_password_REDACTED_Authorization_REDACTED_REDACTED log2=ERROR:_key_REDACTED_rejected log3=ERROR:_Persoonlijke_kluis:_error_reading_source_directory:_couldn_t_list_files:_invalidRequest:_invalidResourceId:_ObjectHandle_is_Invalid log4=ERROR:_Study/.../report.zip.a1bce14f.partial:_corrupted_on_transfer:_sizes_differ_src_OneDrive_root_104180_vs_dst_Local_file_system_at_/mnt/.../onedrive_65 log5=NOTICE:_Failed_to_copy_with_3_errors:_last_error_was:_couldn_t_list_files:_invalidRequest:_invalidResourceId:_ObjectHandle_is_Invalid"
    # Replication: no log file, so the error lines come from logs_excerpt.
    assert_line "event=task_error kind=replication id=8 job=40080 state=ERROR error=ssh:_connect_to_host_backup.example.invalid_port_22:_Connection_refused source=excerpt err_lines=2 log1=ERROR_replication_task_task_8_For_task_task_8_non-recoverable_replication_error_ConnectionRefusedError_111 log2=ERROR_replication_task_task_8_cannot_read_vm-pool/.../pg_dump_.sql_for_docker_run"
    # Periodic snapshot tasks have no job, only the state error.
    assert_line "event=task_error kind=snapshot id=2 job=- state=ERROR error=cannot_create_snapshot_archive-pool/archives@auto-1_:_dataset_is_busy source=none err_lines=0"
    # Only failed, enabled tasks: not the disabled TrueCloud Backup task.
    run grep -c '^event=task_error ' <<<"${output}"
    assert_output 3

    # Job logs are only read with tail, from the jobs directory, by numeric id.
    run grep '^tail ' "${MOCK_CALLS}"
    assert_output "tail -c 1048577 -- ${TRUENAS_HEALTH_JOBS_DIR}/40080.log
tail -c 1048577 -- ${TRUENAS_HEALTH_JOBS_DIR}/40075.log"
}

@test "truenas-health-report: a job log over 1 MiB drops the line its read starts in" {
    # 1 MiB from the end starts right after 'password="', so a read of the
    # last MiB alone would leave 'error horse battery staple"' unredacted.
    {
        printf 'ERROR : login password="error horse battery staple"\n'
        yes 'INFO : ok' 2>/dev/null | head -c "$((1048576 - 29))"
    } >"${TRUENAS_HEALTH_JOBS_DIR}/40075.log"
    report --no-log
    assert_success
    assert_line --regexp "^event=task_error kind=cloudsync id=3 job=40075 state=FAILED error=[^ ]+ source=log err_lines=0$"
    [[ "${output}" != *horse* ]] || fail "output contains part of the password"
}

@test "truenas-health-report: task_error falls back to the job's logs_excerpt when the log is gone" {
    rm "${TRUENAS_HEALTH_JOBS_DIR}/40075.log"
    report --no-log
    assert_success
    assert_line --regexp "^event=task_error kind=cloudsync id=3 job=40075 state=FAILED error=[^ ]+ source=excerpt err_lines=1 log1=ERROR:_excerpt_only$"
    assert_line --regexp "^event=summary .* calls=13 failed_calls=0 "
}

@test "truenas-health-report: read_job_log refuses a job id that is not a number" {
    run bash -c 'source "$1"; read_job_log "../../etc/shadow"; echo "rc=$?"' _ "${SCRIPT}"
    assert_output "rc=1"
    run grep -c '^tail ' "${MOCK_CALLS}"
    assert_output 0
}

@test "truenas-health-report: msg redacts credentials and tokens and caps free text" {
    local out
    out="$(bash -c 'source "$1"; jq -r --argjson now 0 "${JQ_LIB}.[] | msg"' _ "${SCRIPT}" <<'EOF'
["Get https://me:PW-SECRET@host.example.invalid/a?sig=SIG-SECRET failed",
 "ftp://SECRET-USER@host.example.invalid/x",
 "client_secret = CS-SECRET, api-key: AK-SECRET; Passphrase=PP-SECRET",
 "Authorization: Basic dXNlcjpTRUNSRVQ= and Bearer BEARER-SECRET",
 "token 0123456789abcdef0123456789ABCDEF0123 and run_0123456789abcdefABCDEF0123456789abcd",
 "a/b/c/d/e.txt and /mnt/pool/x/y",
 "Study/Medical Records/report.zip: failed",
 "password=\"correct horse battery staple\" and x",
 "{\"passphrase\": \"a \\\"b\\\" c\", \"secret\": 'two words'}",
 "pg_dump.sql psql docker podman_x",
 "password='it\\'s two words' end",
 null,
 "   ",
 "x=1 \"quoted\" back\\slash tab\there"]
EOF
)"
    assert_equal "${out}" "Get_https://REDACTED@host.example.invalid/a_REDACTED_failed
ftp://REDACTED@host.example.invalid/x
client_secret_REDACTED_api-key_REDACTED_Passphrase_REDACTED
Authorization_REDACTED_REDACTED_and_Bearer_REDACTED
token_REDACTED_and_REDACTED
a/.../e.txt_and_/mnt/.../y
Study/.../report.zip:_failed
password_REDACTED_and_x
passphrase_REDACTED_secret_REDACTED
pg_dump_.sql_psql_docker_podman_x
password_REDACTED_end
-
-
x_1_quoted_back_slash_tab_here"
    out="$(bash -c 'source "$1"; jq -nr --argjson now 0 "${JQ_LIB}\"word \" * 100 | msg | length"' _ "${SCRIPT}")"
    assert_equal "${out}" 199
}

@test "truenas-health-report: free text cut at the 1000-character limit leaks no secret" {
    local pad out keep text expected
    # Each case: how many characters of the text fit before the
    # 1000-character cut, the text, and the expected msg result.
    while IFS='|' read -r keep text expected; do
        printf -v pad '%*s' "$((1000 - 5 - keep))" ''
        # msg, as for a job error.
        out="$(printf '%s\n' "ERROR${pad}${text}" | bash -c 'source "$1"; jq -R -r --argjson now 0 "${JQ_LIB}msg"' _ "${SCRIPT}")"
        assert_equal "${out}" "ERROR${expected}"
        # errlines, as for a job log line.
        out="$(printf '%s\n' "ERROR${pad}${text}" | bash -c 'source "$1"; jq -R -s -r --argjson now 0 "${JQ_LIB}errlines(5)"' _ "${SCRIPT}")"
        assert_equal "${out}" "err_lines=1 log1=ERROR${expected}"
    done <<'EOF'
20|password="correct horse battery staple"|_password_REDACTED
32|password="correct horse battery\staple"|_password_REDACTED
32|password='correct horse battery\'staple'|_password_REDACTED
22|https://alice:pwSample@host.example.invalid/x|
EOF
}

@test "truenas-health-report: no secret or unredacted free text reaches the output or the journal" {
    report
    assert_success
    local printed="${output}" marker
    for marker in SECRET 203.0.113.9 DOMAINNAME BEGIN LOG- PASSWORD WD-WCC7K disk.smart_test "midclt call" "[" eyJ a1b2c3d4e5f6 Year_2/Course Week3; do
        [[ "${printed}" != *"${marker}"* ]] || fail "output contains ${marker}"
        if grep -qF -- "${marker}" "${JOURNAL}"; then
            fail "journal contains ${marker}"
        fi
    done
}

@test "truenas-health-report: every line goes to the journal with tag truenas-health" {
    report
    assert_success
    local printed logged
    printed="$(grep -c '^event=' <<<"${output}")"
    logged="$(grep -c '^-t truenas-health -p user.info -- INFO event=' "${JOURNAL}")"
    [ "${printed}" -eq "${logged}" ] || fail "printed ${printed} lines, logged ${logged}"
    [[ "${stderr}" == *"Journal: wrote ${logged} line(s) with tag truenas-health."* ]]
    run grep -c 'event=summary format=1' "${JOURNAL}"
    assert_output 1

    rm "${JOURNAL}"
    report --no-log
    assert_success
    [ ! -e "${JOURNAL}" ]
}

@test "truenas-health-report: a failed read is logged, counted and exits 1 while the rest still runs" {
    export MOCK_FAIL_METHOD=replication.query
    printf 'not json' >"${MOCK_DIR}/smart-nvme0n1.json"
    # Exit bit 2: a SMART command failed, so the data may be incomplete.
    jq '.smartctl.exit_status = 4' "${MOCK_DIR}/smart-sdb.json" >"${MOCK_DIR}/smart-sdb.tmp"
    mv "${MOCK_DIR}/smart-sdb.tmp" "${MOCK_DIR}/smart-sdb.json"
    # Exit bit 1 without a standby message: the device did not open.
    printf '%s' '{"smartctl": {"exit_status": 2, "messages": [{"string": "Smartctl open device: /dev/sdc failed: No such device"}]}, "device": {"name": "/dev/sdc"}}' >"${MOCK_DIR}/smart-sdc.json"
    report --no-log
    assert_failure 1
    assert_line "event=error step=replication.query"
    # Each failed SMART read says why: smartctl's exit code, then the JSON
    # exit status and message, or jq's exit code and first error line (jq 1.6,
    # as on TrueNAS, prints it without the "jq: " prefix).
    assert_line --regexp "^event=error step=smartctl:nvme0n1 rc=0 jq_rc=[1-9][0-9]* bytes=8 msg=(jq:_)?parse_error:_Invalid_[^ ]*$"
    assert_line "event=error step=smartctl:sdc rc=0 exit_status=2 msg=Smartctl_open_device:_/dev/sdc_failed:_No_such_device"
    refute_line --partial "event=smart dev=sdc"
    # The partial read keeps its data and is counted as a failure too.
    assert_line --partial "event=smart dev=sdb proto=ATA standby=false passed=true poh=31234"
    assert_line "event=error step=smartctl:sdb rc=0 exit_status=4 msg=-"
    refute_line --partial "kind=replication"
    assert_line --partial "event=task kind=cloudsync"
    assert_line --partial "event=nic if=enp3s0"
    assert_line --regexp "^event=summary .* calls=13 failed_calls=4 disks=4 smart_read=1 "
    [[ "${stderr}" == *"ERROR replication.query failed."* ]]
    [[ "${stderr}" != *"Traceback"* ]]
}

@test "truenas-health-report: a smartctl that prints no JSON logs its exit code and stderr" {
    # shellcheck disable=SC2016 # expanded by the mock
    write_mock smartctl 'echo "sudo: a password is required for ${*: -1}" >&2
exit 1'
    report --no-log
    assert_failure 1
    assert_line "event=error step=smartctl:sdb rc=1 jq_rc=0 bytes=0 msg=sudo:_a_password_is_required_for_/dev/sdb"
    assert_line "event=error step=smartctl:nvme0n1 rc=1 jq_rc=0 bytes=0 msg=sudo:_a_password_is_required_for_/dev/nvme0n1"
    assert_line --regexp "^event=summary .* failed_calls=3 disks=4 smart_read=0 "
    run printf '%s' "${stderr}"
    assert_output --partial "ERROR smartctl:sdc failed (rc=1 jq_rc=0 bytes=0 msg=sudo:_a_password_is_required_for_/dev/sdc)."
}

@test "truenas-health-report: text_token logs - instead of unredacted text when jq fails" {
    run bash -c 'source "$1"; jq() { return 1; }; text_token "password=PW-SECRET https://user:URL-SECRET@host.example.invalid/x"' _ "${SCRIPT}"
    assert_success
    assert_equal "${output}" "-"
}

@test "truenas-health-report: --no-smart skips smartctl" {
    report --no-smart --no-log
    assert_success
    refute_line --partial "event=smart "
    assert_line --partial "event=smart_schedule"
    run grep -c '^smartctl ' "${MOCK_CALLS}"
    assert_output 0
}

@test "truenas-health-report: mw_call refuses methods outside the read-only allowlist" {
    run bash -c 'source "$1"; mw_call system.reboot; echo "rc=$?"' _ "${SCRIPT}"
    assert_output --partial "system.reboot is not on the read-only allowlist"
    assert_output --partial "rc=2"
    run grep -c '^midclt ' "${MOCK_CALLS}"
    assert_output 0
}

@test "truenas-health-report: only read methods are allowed and every call goes through mw_call" {
    local allowed method
    allowed="$(bash -c 'source "$1"; printf "%s\n" "${MW_ALLOWED[@]}"' _ "${SCRIPT}")"
    while IFS= read -r method; do
        [[ "${method}" =~ ^[a-z_.]+\.(query|list|info|get_state)$ ]] || fail "not a read method: ${method}"
    done <<<"${allowed}"

    # midclt runs in exactly one place: mw_call.
    run grep -c 'midclt call' "${SCRIPT}"
    assert_output 1
    # shellcheck disable=SC2016 # the literal source line
    run grep -cF 'priv midclt call "${method}"' "${SCRIPT}"
    assert_output 1

    # Every query names an allowlisted method.
    local used
    used="$(grep -oE '^ +(if )?(! )?query [a-z_.]+' "${SCRIPT}" | awk '{ print $NF }')"
    [ "$(grep -c . <<<"${used}")" -ge 13 ] || fail "found too few query calls: ${used}"
    while IFS= read -r method; do
        grep -qxF "${method}" <<<"${allowed}" || fail "query uses ${method}, which is not allowlisted"
    done <<<"${used}"

    # smartctl only reads (comments left out).
    run bash -c 'grep -vE "^[[:space:]]*#" "$1" | grep -oE "smartctl -[^\"]*\""' _ "${SCRIPT}"
    assert_output 'smartctl -n standby -j -a "'

    # Never called: they return passwords or keys in plain text, or change the system.
    run grep -cE 'ups\.config|keychaincredential|cloudsync\.credentials|app\.config|update\.(run|download)' "${SCRIPT}"
    assert_output 0
}

@test "truenas-health-report: Vector's journal filter keeps every line" {
    report --no-log
    assert_success
    local text patterns pattern
    text="INFO ${output//$'\n'/$'\n'INFO }"
    # The message drops in services/vector/config/journal.yaml that apply to
    # any tag: SQL clients and docker/podman exec or run.
    patterns="$(grep -oE "^ +!match\(msg, r'\(\?i\)\((psql|docker)[^']*'" "${REPO_ROOT}/services/vector/config/journal.yaml" |
        sed -E "s/^ +!match\(msg, r'//; s/'$//")"
    [ "$(grep -c . <<<"${patterns}")" -eq 2 ] || fail "expected 2 message drop patterns in journal.yaml, got: ${patterns}"
    while IFS= read -r pattern; do
        if grep -P -- "${pattern}" <<<"${text}"; then
            fail "journal_filter drops the lines above (${pattern})"
        fi
    done <<<"${patterns}"
}
