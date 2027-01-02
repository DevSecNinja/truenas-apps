#!/bin/bash
# shellcheck disable=SC2016 # The jq filters in single quotes use jq variables, not shell ones.
# truenas-health-report.sh - read-only daily health snapshot of a TrueNAS host.
#
# Run it nightly on svlnas from a TrueNAS Cron Job, or by hand to see the lines:
#   bash /mnt/vm-pool/apps/scripts/truenas-health-report.sh [options]
#
# It prints compact logfmt lines (event=alert, event=smart, event=task, ...)
# and, unless --no-log is given, writes each one to the system journal with
# tag truenas-health through lib/log.sh, so Vector ships them to VictoriaLogs
# (identifier truenas-health). It logs what node_exporter cannot see: active
# TrueNAS alerts, SMART counters and self-tests, pool errors and scrub age,
# snapshot, replication and cloud task results, app states and host NIC error
# counters. Temperatures, ECC errors and the pool online state are already
# metrics, so they are left out.
#
# Read-only by construction:
#   - middleware calls go through mw_call, which only allows the query
#     methods in MW_ALLOWED;
#   - every API result goes straight through a jq filter that keeps only
#     named, non-secret fields. Raw API output is never stored, printed or
#     logged; replication.query, for example, returns encryption keys and SSH
#     credentials in plain text;
#   - free-text API fields (alert text, job logs) are never logged, and every
#     value is reduced to [A-Za-z0-9._:/@+-]. The one exception is
#     event=task_error for a failed, enabled task: its error text and up to
#     five distinct error lines from its job log, after redacting URL
#     credentials and query strings, key=value secrets and long tokens,
#     shortening paths to their first and last part and capping each value;
#   - job logs are only read as "tail -c 1048577 -- <jobs dir>/<id>.log",
#     with a path built from the numeric job id;
#   - smartctl only runs as "smartctl -n standby -j -a", which reads the
#     SMART data without starting a test or waking a sleeping disk.
#
# midclt, smartctl and the job log read run through sudo unless the script
# runs as root. Dependencies on the TrueNAS host: bash 4.2+, midclt, jq,
# smartctl and tail (all part of TrueNAS), and sysfs.

set -uo pipefail

usage() {
    cat <<'EOF'
Usage: truenas-health-report.sh [--no-smart] [--no-log]

Read-only health snapshot of a TrueNAS host as logfmt lines: alerts, pools and
scrubs, disks and SMART, snapshot/replication/cloud tasks (with redacted error
lines from the job log of a failed task), apps, UPS and NICs.
Exits 0 when every read worked, 1 when a read failed and 2 on usage errors or
when midclt or jq is missing.

      --no-smart   Skip smartctl (the event=smart lines)
      --no-log     Print the lines only; do not write them to the system
                   journal. By default each line also goes to the journal
                   with tag truenas-health, and Vector ships it to
                   VictoriaLogs (identifier truenas-health)
  -h, --help       Show this help
EOF
}

_HEALTH_REPORT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# The only middleware methods this script may call. All of them only read.
MW_ALLOWED=(
    system.info
    alert.list
    pool.query
    pool.scrub.query
    boot.get_state
    disk.query
    cronjob.query
    pool.snapshottask.query
    replication.query
    cloudsync.query
    cloud_backup.query
    app.query
    service.query
)

SYSFS="${TRUENAS_HEALTH_SYSFS:-/sys}"
JOBS_DIR="${TRUENAS_HEALTH_JOBS_DIR:-/var/log/jobs}"
TAB=$'\t'
SMART=1
LOG_ON=1
SUDO=()
NOW=0
CALLS=0
FAILED=0
EMITTED=0
DISKS=0
SMART_READ=0
QUERY_OUT=""
JOURNAL_LOGGER=""
JOURNAL_SENT=0
JOURNAL_LINES=0
JOURNAL_FAILED=0

# Shared jq helpers. s turns any value into one safe logfmt token ("-" for
# null). ts reads the middleware's {"$date": ms} datetimes (and plain epoch or
# ISO values) as epoch seconds. $now is passed in by query. msg turns free
# text into one redacted, capped token; errlines picks the last $n distinct
# error lines of a job log; task_error prints the row that emit_task_rows
# turns into an event=task_error line.
JQ_LIB='
def s: if . == null then "-" else tostring | gsub("[^A-Za-z0-9._:/@+-]"; "_") | .[0:80] | if . == "" then "-" else . end end;
def n: if . == null then "-" elif type == "number" then (. | floor) elif type == "string" then ((tonumber? | floor) // "-") else "-" end;
def ts: if type == "object" and has("$date") then (.["$date"] / 1000 | floor)
    elif type == "number" then (if . > 100000000000 then (. / 1000 | floor) else floor end)
    elif type == "string" then (try (sub("\\.[0-9]+"; "") | sub("(\\+00:00|Z)$"; "Z") | fromdateiso8601) catch null)
    else null end;
def age_h: if . == null then "-" else (($now - .) / 3600 | floor) end;
def age_d: if . == null then "-" else (($now - .) / 86400 | floor) end;
def errsum($k): [.topology // {} | .[]? | .[]? | recurse(.children[]?) | (.stats // {})[$k] // 0] | add // 0;
# cut keeps the first 1000 characters of overlong text and drops the token
# the cut split, such as half a URL authority. A quoted value that has lost
# its closing quote in the cut is redacted to the end of the text.
def cut: if length > 1000 then .[0:1000] | sub("\\S*\\z"; "") else . end;
def redact:
    gsub("(?<a>[A-Za-z][A-Za-z0-9+.-]*://)[^/\\s@]+@"; "\(.a)REDACTED@")
    | gsub("(?<a>[A-Za-z][A-Za-z0-9+.-]*://[^\\s?#]+)[?#][^\\s]+"; "\(.a)?REDACTED")
    | gsub("(?i)(?<a>bearer|basic)\\s+[A-Za-z0-9._~+/=-]+"; "\(.a) REDACTED")
    | gsub("(?i)(?<a>[a-z0-9_-]*(token|secret|passw(or)?d|passphrase|api[_-]?key|access[_-]?key|private[_-]?key|credentials?|signature|authorization|auth|sig|key))[\"\u0027]?\\s*[:=]\\s*(\"(?:[^\"\\\\]|\\\\.)*(?:\"|\\\\?\\z)|\u0027(?:[^\u0027\\\\]|\\\\.)*(?:\u0027|\\\\?\\z)|[^\\s,;&]+)"; "\(.a)=REDACTED")
    | gsub("(?=[A-Za-z0-9+_-]*[0-9])(?=[A-Za-z0-9+_-]*[A-Za-z])[A-Za-z0-9+_-]{32,}=*"; "REDACTED");
# Middle segments may hold spaces (not at either end) but no colon, so
# "a/My Folder/b.txt: x" still shortens to "a/.../b.txt:".
def shortpaths: gsub("(?<a>[^\\s/]+)/(?:[^/:\\s](?:[^/:\\n]{0,98}[^/:\\s])?/)+(?<b>[^\\s/]+)"; "\(.a)/.../\(.b)");
# Vector drops any journal line matching (psql|pg_dump|...)\b or
# (docker|podman)\b.*(exec|run)\b, so a trailing "_" keeps a file or command
# name in a task_error value from dropping the whole line.
def msg: if . == null then "-" else tostring | cut | redact | shortpaths
    | gsub("\\s+"; "_") | gsub("[^A-Za-z0-9._:/@+-]"; "_") | gsub("__+"; "_") | sub("^_"; "") | .[0:199] | sub("_$"; "")
    | gsub("(?i)(?<w>psql|pg_dump|pg_dumpall|pg_restore|docker|podman)(?![A-Za-z0-9_])"; "\(.w)_")
    | if . == "" then "-" else . end end;
def errlines($n):
    [split("\n")[] | select(test("(?i)(^|[^a-z])(error|fatal|failed|failure)([^a-z]|$)")) | cut
        | sub("^\\s*\\[?[0-9]{4}[/-][0-9]{2}[/-][0-9]{2}[ T][0-9:.,]+\\]?\\s*"; "")
        | sub("^(?<l>[A-Z]+)\\s*:\\s*"; "\(.l): ")] as $all
    | reduce ($all | reverse | .[]) as $l ([]; if length >= $n or any(.[]; . == $l) then . else . + [$l] end)
    | reverse | map(msg) | to_entries
    | "err_lines=\($all | unique | length)" + (map(" log\(.key + 1)=\(.value)") | join(""));
def task_error($kind; $state; $error; $job):
    "task_error\t\($job.id | n)\tkind=\($kind) id=\(.id | n) job=\($job.id | n) state=\($state | s) error=\($error | msg)"
    + "\t\(if $job.logs_excerpt == null then "none" else "excerpt" end)\t\($job.logs_excerpt // "" | tostring | errlines(5))";
'

# event=pool_health for one pool.query or boot.get_state entry. $sc maps pool
# names to their scrub task (threshold in days and enabled).
F_POOL='
def pool_line($sc):
    (.scan // {}) as $scan
    | (if ($scan.function // "") == "SCRUB" then ($scan.end_time | ts) else null end) as $scrub_end
    | ($sc[.name // ""] // {}) as $task
    | "event=pool_health pool=\(.name | s) status=\(.status | s) healthy=\(.healthy | s) warning=\(.warning | s)"
      + " read_err=\(errsum("read_errors")) write_err=\(errsum("write_errors")) cksum_err=\(errsum("checksum_errors"))"
      + " scan_fn=\($scan.function | s) scan_state=\($scan.state | s) scan_end=\($scan.end_time | ts | s)"
      + " scan_errors=\($scan.errors | n) scrub_age_d=\($scrub_end | age_d)"
      + " scrub_threshold_d=\($task.threshold | n) scrub_enabled=\($task.enabled | s)";
'

F_SYSTEM='"event=system version=\(.version | s) uptime_s=\(.uptime_seconds | n) ecc=\(.ecc_memory | s)"'

F_ALERTS='
[.[] | select(.dismissed != true)] as $a
| def count($l): [$a[] | select(.level == $l)] | length;
($a[] | "event=alert klass=\(.klass | s) level=\(.level | s) since=\(.datetime | ts | s)"),
"event=alerts total=\($a | length) emergency=\(count("EMERGENCY")) alert=\(count("ALERT")) critical=\(count("CRITICAL"))"
    + " error=\(count("ERROR")) warning=\(count("WARNING")) notice=\(count("NOTICE")) info=\(count("INFO"))"
    + " dismissed=\([.[] | select(.dismissed == true)] | length)"
'

F_SCRUB_MAP='[.[] | {key: (.pool_name // "" | tostring), value: {threshold, enabled}}] | from_entries'

# One TAB-separated row per disk: the device name, then its event=disk line
# without hctl (added from sysfs).
F_DISKS='
.[] | "\(.name | s)\t"
    + "event=disk dev=\(.name | s) type=\(.type | s) pool=\(.pool | s) bus=\(.bus | s) model=\(.model | s)"
    + " serial4=\((.serial // "") | tostring | .[-4:] | s)"
'

# One "smartctl -j -a" result: a status line, then (unless failed) its
# event=smart line. $dev is the disk name. smartctl's exit status is a bit
# mask: bit 0 (bad command line) or 1 (device did not open) means nothing
# usable was read ("failed"); bit 1 with a standby message is a sleeping disk
# ("ok"); bit 2 means a SMART command failed and the data may be incomplete
# ("partial"). Bits 3 to 7 describe the disk's health, not the read. A failed
# or partial status line also carries why: the JSON exit status and
# smartctl's first error or warning message (else its first message).
F_SMART='
def attr($id): [.ata_smart_attributes.table[]? | select(.id == $id) | .raw.value] | first | n;
def standby: [.smartctl.messages[]?.string // empty] | any(test("STANDBY|SLEEP"; "i"));
def bit($x; $n): (($x / $n) | floor) % 2 == 1;
def why($x): "exit_status=\($x | n) msg=\([.smartctl.messages[]? | select(.severity != "information")] + [.smartctl.messages[]?] | first | .string? | msg)";
def tests($type; $passed; $age):
    "test=\(if $type == null then "none" else ($type | tostring | ascii_downcase | split(" ")[0] | s) end)"
    + " test_passed=\($passed | s) test_age_h=\(if $age == null or $age < 0 then "-" else ($age | floor) end)";
(.smartctl.exit_status // 0) as $x
| (.device.protocol // null) as $p
| (.power_on_time.hours // null) as $poh
| if standby then "ok", "event=smart dev=\($dev) standby=true"
  elif bit($x; 1) or bit($x; 2) then "failed \(why($x))"
  else
    (if bit($x; 4) then "partial \(why($x))" else "ok" end),
    ("event=smart dev=\($dev) proto=\($p | s) standby=false passed=\(.smart_status.passed | s) poh=\($poh | n) temp=\(.temperature.current | n) "
    + (if $p == "ATA" then
        (.ata_smart_self_test_log.standard.table[0]? // null) as $t
        | "realloc=\(attr(5)) pending=\(attr(197)) offline_unc=\(attr(198)) crc=\(attr(199))"
          + " reported_unc=\(attr(187)) cmd_timeout=\(attr(188))"
          + " start_stop=\(attr(4)) load_cycle=\(attr(193)) power_cycle=\(attr(12)) "
          # The ATA self-test log keeps lifetime hours in 16 bits, so the
          # difference wraps at 65536 on older drives.
          + tests($t.type.string; $t.status.passed;
              (if $t == null or $poh == null or $t.lifetime_hours == null then null
               elif $poh >= 65536 then ((($poh - $t.lifetime_hours) % 65536) + 65536) % 65536
               else $poh - $t.lifetime_hours end))
      elif $p == "NVMe" then
        (.nvme_smart_health_information_log // {}) as $h
        | (.nvme_self_test_log.table[0]? // null) as $t
        | "crit_warning=\($h.critical_warning | n) pct_used=\($h.percentage_used | n) spare=\($h.available_spare | n)"
          + " spare_thresh=\($h.available_spare_threshold | n) media_err=\($h.media_errors | n)"
          + " err_log=\($h.num_err_log_entries | n) unsafe_shutdowns=\($h.unsafe_shutdowns | n) "
          + tests($t.self_test_code.string; (if $t == null then null else ($t.self_test_result.value == 0) end);
              (if $t == null or $h.power_on_hours == null or $t.power_on_hours == null then null else $h.power_on_hours - $t.power_on_hours end))
      elif $p == "SCSI" then
        (.scsi_error_counter_log // {}) as $e
        | (.scsi_self_test_0 // null) as $t
        | "grown_defects=\(.scsi_grown_defect_list | n)"
          + " uncorrected=\([$e.read.total_uncorrected_errors, $e.write.total_uncorrected_errors, $e.verify.total_uncorrected_errors] | map(select(. != null)) | if length == 0 then null else add end | n) "
          + tests($t.code.string; (if $t == null then null else ($t.result.value == 0) end);
              (if $t == null or $poh == null or $t.power_on_time.hours == null then null else $poh - $t.power_on_time.hours end))
      else "test=-" end))
  end
'

# Counts the cron jobs that TrueNAS 25.10 created for SMART tests (they run
# disk.smart_test through the middleware client). The command itself is
# never printed.
F_SMART_SCHEDULE='
[.[] | select((.command // "") | tostring | test("disk\\.smart_test"))]
| "event=smart_schedule jobs=\(length) enabled=\([.[] | select(.enabled == true)] | length)"
    + " long=\([.[] | select(.command | test("smart_test +.?LONG"))] | length)"
'

F_SNAPSHOT_TASKS='
.[] | (.state.datetime | ts) as $last
| "event=task kind=snapshot id=\(.id | n) name=\(.dataset | s) enabled=\(.enabled | s) state=\(.state.state | s) last=\($last | s) age_h=\($last | age_h)",
  (select(.enabled == true and .state.state == "ERROR") | task_error("snapshot"; .state.state; .state.error; null))
'

F_REPLICATION_TASKS='
.[] | (.state.datetime | ts) as $last | (.state.state // .job.state) as $state
| "event=task kind=replication id=\(.id | n) name=\(.name | s) enabled=\(.enabled | s) state=\($state | s) last=\($last | s) age_h=\($last | age_h)",
  (select(.enabled == true and ($state == "ERROR" or $state == "FAILED"))
    | task_error("replication"; $state; (.state.error // .job.error); .job))
'

# Cloud Sync and TrueCloud Backup tasks share the job shape. $kind names them.
F_CLOUD_TASKS='
.[] | ((.job.time_finished // .job.time_started) | ts) as $last
| "event=task kind=\($kind) id=\(.id | n) name=\(.description | s) enabled=\(.enabled | s) state=\(.job.state | s) last=\($last | s) age_h=\($last | age_h)",
  (select(.enabled == true and (.job.state == "FAILED" or .job.state == "ERROR"))
    | task_error($kind; .job.state; .job.error; .job))
'

F_APPS='
[.[] | select(.state != "RUNNING")] as $down
| ($down[] | "event=app name=\(.name | s) state=\(.state | s)"),
"event=apps total=\(length) running=\([.[] | select(.state == "RUNNING")] | length) not_running=\($down | length)"
    + " image_updates=\([.[] | select(.image_updates_available == true)] | length)"
    + " upgrades=\([.[] | select(.upgrade_available == true)] | length)"
'

F_UPS='(.[0] // {}) | "event=ups enabled=\(.enable | s) state=\(.state | s)"'

parse_args() {
    while [ "$#" -gt 0 ]; do
        case "$1" in
        -h | --help)
            usage
            return 3
            ;;
        --no-smart)
            SMART=0
            shift
            ;;
        --no-log)
            LOG_ON=0
            shift
            ;;
        *)
            echo "ERROR: unknown argument: $1" >&2
            usage >&2
            return 2
            ;;
        esac
    done
    return 0
}

priv() { "${SUDO[@]}" "$@"; }

# jq_lib FILTER [jq options]: runs jq with JQ_LIB plus FILTER. The program goes
# in through a file descriptor, never argv: TrueNAS cron runs jobs under sudo
# with "Defaults log_subcmds", and sudo 1.9.12 to 1.9.17p1 then refuses to
# start any child process with an argument or environment string of 4096
# bytes or more (sudo GitHub issue #453). JQ_LIB plus F_SMART is over 6 KB.
jq_lib() {
    local filter="$1"
    shift
    jq "$@" -f <(printf '%s' "${JQ_LIB}${filter}")
}

# The only place that runs midclt. Refuses any method outside MW_ALLOWED.
mw_call() {
    local method="$1" m
    shift
    for m in "${MW_ALLOWED[@]}"; do
        if [ "${m}" = "${method}" ]; then
            priv midclt call "${method}" "$@" 2>/dev/null
            return
        fi
    done
    echo "ERROR: ${method} is not on the read-only allowlist." >&2
    return 2
}

fail_step() {
    FAILED=$((FAILED + 1))
    echo "ERROR ${1} failed${2:+ (${2})}." >&2
    emit "event=error step=${1}${2:+ ${2}}"
}

# One line of free text (stderr or non-JSON output) as a redacted msg token.
# Falls back to plain character filtering when jq itself fails.
text_token() {
    local t
    t="$(jq_lib msg -R -s -r --argjson now 0 <<<"${1:0:2000}" 2>/dev/null)" || t=""
    if [ -z "${t}" ]; then
        t="${1:0:120}"
        t="${t//[^A-Za-z0-9._:\/@+-]/_}"
    fi
    printf '%s' "${t:--}"
}

# query METHOD ARGS FILTER [jq options]: runs one allowlisted method and pipes
# the result straight into jq. ARGS is a JSON array of the method's arguments
# (empty for none), for example '[[], {"extra": {"pools": true}}]'. The
# filtered lines land in QUERY_OUT.
query() {
    local method="$1" args="$2" filter="$3" out
    shift 3
    local -a mw_args=()
    if [ -n "${args}" ]; then
        mapfile -t mw_args < <(jq -c '.[]' <<<"${args}")
    fi
    CALLS=$((CALLS + 1))
    QUERY_OUT=""
    if ! out="$(mw_call "${method}" ${mw_args[@]+"${mw_args[@]}"} | jq_lib "${filter}" -r --argjson now "${NOW}" "$@")"; then
        fail_step "${method}"
        return 1
    fi
    QUERY_OUT="${out}"
}

# Prints one line (the arguments joined by spaces) and writes it to the
# journal. Values never contain spaces, quotes or "=", so the line splits into
# its key=value pairs on spaces.
emit() {
    local -a kv
    printf '%s\n' "$*"
    EMITTED=$((EMITTED + 1))
    [ "${LOG_ON}" -eq 1 ] || return 0
    read -r -a kv <<<"$*"
    JOURNAL_SENT=0
    log_kv "${kv[@]}"
    if [ "${JOURNAL_SENT}" -eq 1 ]; then
        JOURNAL_LINES=$((JOURNAL_LINES + 1))
    else
        JOURNAL_FAILED=$((JOURNAL_FAILED + 1))
    fi
}

emit_lines() {
    local line
    while IFS= read -r line; do
        [ -z "${line}" ] || emit "${line}"
    done <<<"$1"
}

# Reads one sysfs value; "-" when it is missing or not a plain token.
sysfs_value() {
    local v=""
    { read -r v <"$1"; } 2>/dev/null || v=""
    if [[ "${v}" =~ ^[A-Za-z0-9._-]{1,32}$ ]]; then
        printf '%s' "${v}"
    else
        printf '%s' "-"
    fi
}

# SCSI address (H:C:T:L, as in node_exporter's drivetemp chip label
# targetH:C:T_H:C:T:L) or NVMe controller of a block device.
disk_hctl() {
    local link
    link="$(readlink -f "${SYSFS}/block/$1/device" 2>/dev/null)" || link=""
    link="${link##*/}"
    if [[ "${link}" =~ ^[A-Za-z0-9:._-]{1,32}$ ]]; then
        printf '%s' "${link}"
    else
        printf '%s' "-"
    fi
}

section_system() {
    query system.info "" "${F_SYSTEM}" && emit_lines "${QUERY_OUT}"
}

section_alerts() {
    query alert.list "" "${F_ALERTS}" && emit_lines "${QUERY_OUT}"
}

section_pools() {
    local scrubs='{}'
    if query pool.scrub.query "" "${F_SCRUB_MAP}" -c && [ -n "${QUERY_OUT}" ]; then
        scrubs="${QUERY_OUT}"
    fi
    query pool.query "" "${F_POOL}.[] | pool_line(\$sc)" --argjson sc "${scrubs}" && emit_lines "${QUERY_OUT}"
    query boot.get_state "" "${F_POOL}pool_line({})" && emit_lines "${QUERY_OUT}"
}

section_disks() {
    local rows dev line out status json rc err jq_rc detail err_file
    local -a devs=()
    # extra.pools joins the pool name, which disk.query leaves out by default.
    query disk.query '[[], {"extra": {"pools": true}}]' "${F_DISKS}" || return
    rows="${QUERY_OUT}"
    while IFS="${TAB}" read -r dev line; do
        [ -n "${dev}" ] || continue
        DISKS=$((DISKS + 1))
        emit "${line} hctl=$(disk_hctl "${dev}")"
        # Only plain kernel names reach /dev and sysfs paths.
        if [[ "${dev}" =~ ^[a-z][a-z0-9]{1,15}$ ]]; then
            devs+=("${dev}")
        fi
    done <<<"${rows}"

    if [ "${SMART}" -eq 1 ]; then
        if ! command -v smartctl >/dev/null 2>&1; then
            fail_step smartctl
        else
            # stderr of smartctl (sudo or exec errors; smartctl itself reports
            # in the JSON) and of jq goes to a temp file, so a failed read can
            # say why.
            err_file="$(mktemp 2>/dev/null)" || err_file=/dev/null
            for dev in ${devs[@]+"${devs[@]}"}; do
                json="$(priv smartctl -n standby -j -a "/dev/${dev}" 2>"${err_file}")"
                rc=$?
                err="$(head -c 2000 "${err_file}")"
                # smartctl's exit status is a bit mask that is often non-zero
                # on healthy disks, so F_SMART reads it from the JSON.
                out="$(printf '%s' "${json}" |
                    jq_lib "${F_SMART}" -r --argjson now "${NOW}" --arg dev "${dev}" 2>"${err_file}")"
                jq_rc=$?
                status="${out%%$'\n'*}"
                [ "${jq_rc}" -eq 0 ] || status=""
                detail="${status#* }"
                case "${status%% *}" in
                ok | partial)
                    SMART_READ=$((SMART_READ + 1))
                    emit_lines "${out#*$'\n'}"
                    # A partial read still logs its data, but counts as a failure.
                    [ "${status}" = ok ] || fail_step "smartctl:${dev}" "rc=${rc} ${detail}"
                    ;;
                failed) fail_step "smartctl:${dev}" "rc=${rc} ${detail}" ;;
                *)
                    # No usable JSON. The first error comes from smartctl's
                    # stderr, else jq's, else the first line of the output.
                    [ -n "${err}" ] || err="$(head -c 2000 "${err_file}")"
                    [ -n "${err}" ] || err="${json%%$'\n'*}"
                    fail_step "smartctl:${dev}" "rc=${rc} jq_rc=${jq_rc} bytes=${#json} msg=$(text_token "${err}")"
                    ;;
                esac
            done
            [ "${err_file}" = /dev/null ] || rm -f -- "${err_file}"
        fi
    fi
    query cronjob.query "" "${F_SMART_SCHEDULE}" && emit_lines "${QUERY_OUT}"
}

section_tasks() {
    query pool.snapshottask.query "" "${F_SNAPSHOT_TASKS}" && emit_task_rows "${QUERY_OUT}"
    query replication.query "" "${F_REPLICATION_TASKS}" && emit_task_rows "${QUERY_OUT}"
    query cloudsync.query "" "${F_CLOUD_TASKS}" --arg kind cloudsync && emit_task_rows "${QUERY_OUT}"
    query cloud_backup.query "" "${F_CLOUD_TASKS}" --arg kind cloud_backup && emit_task_rows "${QUERY_OUT}"
}

# Emits the event=task lines and turns each task_error row (TAB-separated: job
# id, fields, excerpt source, excerpt error lines) into an event=task_error
# line. The error lines come from the job's log when it can be read, else from
# the job's logs_excerpt (its first and last 10 lines).
emit_task_rows() {
    local row job fields source lines from_log
    while IFS= read -r row; do
        case "${row}" in
        "task_error${TAB}"*)
            IFS="${TAB}" read -r job fields source lines <<<"${row#task_error"${TAB}"}"
            if from_log="$(read_job_log "${job}" </dev/null)"; then
                source=log lines="${from_log}"
            fi
            emit "event=task_error ${fields} source=${source} ${lines}"
            ;;
        *) [ -z "${row}" ] || emit "${row}" ;;
        esac
    done <<<"$1"
}

# The only place that reads a job log: the last MiB of <jobs dir>/<id>.log,
# where id must be numeric. Prints the err_lines and logN fields. Fails when
# the log is missing or unreadable; TrueNAS clears /var/log/jobs on boot.
# tail reads one byte more than a MiB. When it gets them all, the log is
# longer and the first line may start mid-line (inside a secret, say), so it
# is dropped.
read_job_log() {
    [[ "$1" =~ ^[0-9]{1,12}$ ]] || return 1
    priv tail -c 1048577 -- "${JOBS_DIR}/$1.log" 2>/dev/null |
        jq_lib "(if utf8bytelength > 1048576 then sub(\"^[^\\n]*\\n?\"; \"\") else . end) | errlines(5)" -R -s -r --argjson now "${NOW}"
}

section_apps() {
    query app.query "" "${F_APPS}" && emit_lines "${QUERY_OUT}"
    query service.query '[[["service", "=", "ups"]]]' "${F_UPS}" && emit_lines "${QUERY_OUT}"
}

# Physical NICs only (they have a device link). node_exporter reads its own
# network namespace, so these host counters are not metrics yet.
section_nics() {
    local n name stats
    for n in "${SYSFS}"/class/net/*; do
        [ -e "${n}/device" ] || continue
        name="${n##*/}"
        [[ "${name}" =~ ^[A-Za-z0-9._-]{1,15}$ ]] || continue
        stats="${n}/statistics"
        emit "event=nic if=${name} oper=$(sysfs_value "${n}/operstate") speed=$(sysfs_value "${n}/speed")" \
            "rx_errors=$(sysfs_value "${stats}/rx_errors") tx_errors=$(sysfs_value "${stats}/tx_errors")" \
            "rx_dropped=$(sysfs_value "${stats}/rx_dropped") rx_crc_errors=$(sysfs_value "${stats}/rx_crc_errors")" \
            "carrier_changes=$(sysfs_value "${n}/carrier_changes")"
    done
}

# Loads lib/log.sh for the journal, as storage-report.sh does. Without a
# logger or journal it warns once on stderr and only prints the lines.
setup_journal() {
    # shellcheck source=lib/log.sh disable=SC1091
    if ! . "${_HEALTH_REPORT_DIR}/lib/log.sh"; then
        echo "WARN  journal logging skipped: cannot load ${_HEALTH_REPORT_DIR}/lib/log.sh." >&2
        LOG_ON=0
        return
    fi
    # log.sh discards the logger's exit status, so it calls journal_send, which
    # records whether the real logger accepted the line.
    JOURNAL_LOGGER="${LOG_LOGGER_COMMAND:-logger}"
    # shellcheck disable=SC2034 # read by log.sh
    LOG_TAG="truenas-health" LOG_TO_STDIO=0 LOG_JOURNAL="${LOG_JOURNAL:-auto}" LOG_LEVEL=INFO LOG_FORMAT=text LOG_FILE=""
    # shellcheck disable=SC2034 # read by log.sh
    LOG_LOGGER_COMMAND=journal_send
    if ! command -v "${JOURNAL_LOGGER}" >/dev/null 2>&1 || ! _log_journal_available; then
        echo "WARN  journal logging skipped: logger or the journal socket is not available (use --no-log to silence this)." >&2
        LOG_ON=0
    fi
}

journal_send() {
    if "${JOURNAL_LOGGER}" "$@"; then
        JOURNAL_SENT=1
    else
        return 1
    fi
}

main() {
    local rc=0 started
    parse_args "$@" || rc=$?
    [ "${rc}" -ne 3 ] || return 0
    [ "${rc}" -eq 0 ] || return "${rc}"
    # smartctl lives in /usr/sbin, which a non-root PATH may lack.
    PATH="${PATH}:/usr/sbin:/sbin"
    if ! command -v midclt >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
        echo "ERROR: midclt and jq not found; run this on the TrueNAS host." >&2
        return 2
    fi
    if [ "${EUID}" -ne 0 ]; then
        SUDO=(sudo)
    fi
    [ "${LOG_ON}" -eq 0 ] || setup_journal
    printf -v NOW '%(%s)T' -1
    started="${SECONDS}"

    section_system
    section_alerts
    section_pools
    section_disks
    section_tasks
    section_apps
    section_nics
    emit "event=summary format=1 duration_s=$((SECONDS - started)) calls=${CALLS} failed_calls=${FAILED}" \
        "disks=${DISKS} smart_read=${SMART_READ} lines=$((EMITTED + 1))"

    if [ "${LOG_ON}" -eq 1 ]; then
        printf 'Journal: wrote %d line(s) with tag truenas-health.\n' "${JOURNAL_LINES}" >&2
        if [ "${JOURNAL_FAILED}" -gt 0 ]; then
            echo "WARN  journal logging failed for ${JOURNAL_FAILED} line(s); logger could not send them." >&2
        fi
    fi
    [ "${FAILED}" -eq 0 ]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
