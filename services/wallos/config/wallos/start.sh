#!/bin/sh
# Starts Wallos as svc-app-wallos (3145) on a read-only root filesystem.
#
# The image's own startup.sh needs root: it rewrites the www-data UID with
# usermod, chowns the web root and starts dcron, whose binary is root-only
# (mode 0700). This script keeps the same order without root: schema setup,
# then PHP-FPM, nginx and the scheduler, then the startup jobs. The scheduled
# jobs and their times come from the image's own crontab, so a Wallos update
# brings its jobs along. A crontab line this scheduler does not understand
# stops the container instead of being skipped.
set -eu
# shellcheck disable=SC3040 # BusyBox ash supports pipefail.
set -o pipefail
# Crontab fields contain `*`; never expand them as file names.
set -f

app=/var/www/html
config_dir=/wallos-config
# Every scheduled job must be one PHP script under endpoints/cronjobs, with at
# most one lower-case argument, behind upstream's timeout.
job_pattern='^timeout [0-9]+ /usr/local/bin/php /var/www/html/endpoints/cronjobs/[a-z]+\.php( [a-z]+)?$'

log() {
    printf 'wallos-start: %s\n' "$*"
}

# Sets crontab to the image's crontab; Wallos 6.0.1 moved it out of
# /etc/cron.d.
find_crontab() {
    crontab=""
    for candidate in /etc/wallos/cronjobs /etc/cron.d/cronjobs; do
        if [ -r "${candidate}" ]; then
            crontab="${candidate}"
            return 0
        fi
    done
    log "no Wallos crontab in the image" >&2
    return 1
}

# Prints decimal $1 without leading zeros, so shell arithmetic never reads it
# as octal (date prints 08 and 09).
decimal() {
    number="${1#"${1%%[!0]*}"}"
    printf '%s\n' "${number:-0}"
}

# Prints a crontab command without upstream's `>> /var/log/cron/<job>.log 2>&1`
# (the root filesystem is read-only); job output goes to the container log.
job_command() {
    printf '%s\n' "$1" | sed -E 's#[[:space:]]*>>[[:space:]]*/var/log/cron/[^[:space:]]+[[:space:]]+2>&1[[:space:]]*$##'
}

# Succeeds when value $1 matches cron field $2, whose wildcard covers $3 to $4.
# Supports *, N, N-M, comma lists and /step. Returns 1 when the value does
# not match and 2 when any list item uses other syntax; every item is
# checked, so the result never depends on the current time.
field_matches() {
    value="$(decimal "$1")"
    rest="$2,"
    matched=1
    while [ -n "${rest}" ]; do
        part="${rest%%,*}"
        rest="${rest#*,}"
        step=1
        case "${part}" in
        */*)
            step="${part#*/}"
            part="${part%/*}"
            ;;
        *) ;;
        esac
        case "${part}" in
        '*')
            low="$3"
            high="$4"
            ;;
        *-*)
            low="${part%-*}"
            high="${part#*-}"
            ;;
        *)
            low="${part}"
            high="${part}"
            if [ "${step}" != 1 ]; then
                high="$4"
            fi
            ;;
        esac
        for number in "${low}" "${high}" "${step}"; do
            case "${number}" in
            '' | *[!0-9]*) return 2 ;;
            *) ;;
            esac
        done
        low="$(decimal "${low}")"
        high="$(decimal "${high}")"
        step="$(decimal "${step}")"
        if [ "${step}" -eq 0 ] || [ "${low}" -lt "$3" ] || [ "${high}" -gt "$4" ]; then
            return 2
        fi
        if [ "${value}" -ge "${low}" ] && [ "${value}" -le "${high}" ] &&
            [ "$(((value - low) % step))" -eq 0 ]; then
            matched=0
        fi
    done
    return "${matched}"
}

# Sets due=1 when value $1 does not match field $2 ($3 to $4). Returns 2 for
# unsupported syntax.
require_field() {
    rc=0
    field_matches "$1" "$2" "$3" "$4" || rc=$?
    if [ "${rc}" -eq 2 ]; then
        return 2
    fi
    if [ "${rc}" -ne 0 ]; then
        due=1
    fi
    return 0
}

# Succeeds when a schedule ($1-$5) is due at minute $6, hour $7, day $8,
# month $9 and weekday ${10} (0 = Sunday). Returns 2 for unsupported syntax.
# As in cron, a schedule that restricts both day fields runs on either.
schedule_due() {
    due=0
    require_field "$6" "$1" 0 59 || return 2
    require_field "$7" "$2" 0 23 || return 2
    require_field "$9" "$4" 1 12 || return 2
    day_rc=0
    field_matches "$8" "$3" 1 31 || day_rc=$?
    weekday_rc=0
    field_matches "${10}" "$5" 0 6 || weekday_rc=$?
    if [ "${day_rc}" -eq 2 ] || [ "${weekday_rc}" -eq 2 ]; then
        return 2
    fi
    if [ "$3" != '*' ] && [ "$5" != '*' ]; then
        if [ "${day_rc}" -ne 0 ] && [ "${weekday_rc}" -ne 0 ]; then
            due=1
        fi
    elif [ "${day_rc}" -ne 0 ] || [ "${weekday_rc}" -ne 0 ]; then
        due=1
    fi
    return "${due}"
}

# Runs one validated job command in the background, its output prefixed with
# the job name. Jobs print nothing when there is nothing to do, so only a
# failure is logged here.
run_job() {
    name="${1##*/cronjobs/}"
    name="${name%%.php*}"
    (
        # Word splitting is intended: job_pattern allows only plain words.
        # shellcheck disable=SC2086
        ${1} 2>&1 || log "${name} exited with status $?"
    ) | sed "s/^/[${name}] /" &
}

# The image's checkforupdates.php asks api.github.com, which the egress
# allowlist refuses, so it can only fail here. Renovate tracks releases.
skipped_job() {
    case "$1" in
    */checkforupdates.php*) return 0 ;;
    *) return 1 ;;
    esac
}

# Reads the crontab and calls $1 with the five schedule fields and the
# command of each job line.
each_job() {
    while IFS= read -r line || [ -n "${line}" ]; do
        case "${line}" in
        '' | '#'*) continue ;;
        *) ;;
        esac
        # shellcheck disable=SC2086 # Split the schedule from the command.
        set -- "$1" ${line}
        if [ "$#" -lt 7 ]; then
            log "malformed crontab line: ${line}" >&2
            return 1
        fi
        handler="$1"
        schedule="$2 $3 $4 $5 $6"
        shift 6
        command="$(job_command "$*")"
        # shellcheck disable=SC2086 # Five schedule fields.
        "${handler}" ${schedule} "${command}" || return 1
        set -- "${handler}"
    done <"${crontab}"
}

validate_job() {
    rc=0
    schedule_due "$1" "$2" "$3" "$4" "$5" 0 0 1 1 0 || rc=$?
    if [ "${rc}" -eq 2 ]; then
        log "unsupported schedule '$1 $2 $3 $4 $5' in ${crontab}" >&2
        return 1
    fi
    if ! grep -Eq "${job_pattern}" <<EOF
$6
EOF
    then
        log "unexpected job command in ${crontab}: $6" >&2
        return 1
    fi
    if skipped_job "$6"; then
        log "skipping ${6##*/}: it cannot reach api.github.com"
    else
        log "scheduled '$1 $2 $3 $4 $5' ${6##*/cronjobs/}"
    fi
}

start_due_job() {
    if skipped_job "$6"; then
        return 0
    fi
    if schedule_due "$1" "$2" "$3" "$4" "$5" \
        "${now_minute}" "${now_hour}" "${now_day}" "${now_month}" "${now_weekday}"; then
        run_job "$6"
    fi
}

scheduler() {
    while :; do
        sleep "$((60 - $(date +%s) % 60))"
        # shellcheck disable=SC2046 # Five numeric words.
        set -- $(date '+%M %H %d %m %w')
        now_minute="$1"
        now_hour="$2"
        now_day="$3"
        now_month="$4"
        now_weekday="$5"
        each_job start_due_job || log "scheduler could not read ${crontab}" >&2
    done
}

# Main program; not run when a test sources this file.
if [ "${WALLOS_START_SOURCE_ONLY:-}" = 1 ]; then
    # shellcheck disable=SC2317 # exit only runs when executed, not sourced.
    return 0 2>/dev/null || exit 0
fi

find_crontab
each_job validate_job

# Same order as the image's startup.sh. The setup token only unlocks a
# database restore before the first account exists; keep it out of the logs
# (it stays in db/setup_token.db).
php "${app}/endpoints/cronjobs/createdatabase.php" |
    sed 's#^\(Setup token for database restore:\).*#\1 [not logged; read db/setup_token.db]#'
php "${app}/endpoints/db/migrate.php"
mkdir -p "${app}/images/uploads/logos/avatars"

php-fpm -F -y "${config_dir}/php-fpm.conf" &
fpm_pid=$!
nginx -c "${config_dir}/nginx.conf" -e stderr &
nginx_pid=$!
scheduler &
scheduler_pid=$!

# The image's startup jobs, except checkforupdates.php (see skipped_job).
(
    for job in updatenextpayment updateexchange; do
        timeout 300 php "${app}/endpoints/cronjobs/${job}.php" 2>&1 | sed "s/^/[${job}] /" ||
            log "startup job ${job} failed" >&2
    done
) &
startup_pid=$!

# Waits only for the processes it signals: a startup or scheduled job still
# running must not delay a restart. Leftover job processes end with the
# container when this script, dumb-init's only child, exits. The image's stop
# signal is SIGQUIT, so QUIT stops cleanly too.
stop() {
    kill "${fpm_pid}" "${nginx_pid}" "${scheduler_pid}" "${startup_pid}" 2>/dev/null || true
    wait "${fpm_pid}" "${nginx_pid}" "${scheduler_pid}" "${startup_pid}" 2>/dev/null || true
    exit "$1"
}
trap 'stop 0' TERM INT QUIT

while kill -0 "${fpm_pid}" 2>/dev/null &&
    kill -0 "${nginx_pid}" 2>/dev/null &&
    kill -0 "${scheduler_pid}" 2>/dev/null; do
    sleep 5
done
log "PHP-FPM, nginx or the scheduler exited; stopping" >&2
stop 1
