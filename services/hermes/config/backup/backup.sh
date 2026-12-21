#!/usr/bin/env bash
# Do not trust v4's exit code alone: it can report success without a dump.
set -Eeuo pipefail
umask 077

fail() {
    printf 'ERROR: Hermes backup: %s\n' "${1}" >&2
    exit 1
}

# The stages share 70 seconds plus one stage's 10-second KILL grace; the
# failure cleanup scan reserves another 30 (20 + 10 grace). The worst case of
# 110 seconds fits DCCD's default 120-second backup check (scripts/dccd.sh
# WAIT_TIMEOUT).
budget_seconds=70
deadline=$((SECONDS + budget_seconds))

run_stage() {
    local stage="${1}" remaining status
    shift
    remaining=$((deadline - SECONDS))
    if ((remaining <= 0)); then
        printf 'ERROR: Hermes backup: time budget exhausted before %s\n' "${stage}" >&2
        return 124
    fi
    if timeout --signal=TERM --kill-after=10s "${remaining}s" "$@"; then
        return 0
    else
        status=$?
        printf 'ERROR: Hermes backup: %s failed (exit %s)\n' "${stage}" "${status}" >&2
        return "${status}"
    fi
}

case "${DEFAULT_ENCRYPT_PASSPHRASE:-}" in
"" | GENERATE | CHANGE_ME) fail "a populated encryption passphrase is required" ;;
*) ;;
esac

work="$(mktemp -d "${TMPDIR:-/tmp}/hermes-backup.XXXXXX")"
cleanup() {
    local status=$? output cleanup_failed=0
    local -A retained=()
    if ((status != 0)) && [[ -n "${inventory_complete:-}" && ! -f "${work}/outputs" ]]; then
        # A dump or discovery failure exits before new outputs are listed.
        # Reconcile against the completed pre-run inventory with a bounded scan.
        while IFS= read -r output; do
            retained["${output}"]=1
        done <"${work}/before"
        : >"${work}/outputs"
        while IFS= read -r -d '' output; do
            [[ -n "${retained["${output}"]+x}" ]] ||
                printf '%s\n' "${output}" >>"${work}/outputs"
        done < <(timeout --signal=TERM --kill-after=10s 20s find /backup -type f -print0 ||
            printf 'ERROR: Hermes backup: failure cleanup scan incomplete\n' >&2)
    fi
    if ((status != 0)) && [[ -f "${work}/outputs" ]]; then
        # Never retain a new unencrypted or unexpected output in backups.
        # Pre-existing files never appear in this list.
        while IFS= read -r output; do
            [[ "${output}" =~ /sqlite3_state_[^/]+\.sqlite3\.zst\.gpg(\.sha1)?$ ]] &&
                continue
            if rm -f -- "${output}"; then
                printf 'ERROR: Hermes backup: removed new unexpected output %s\n' "${output##*/}" >&2
            else
                printf 'ERROR: Hermes backup: failed to remove new unexpected output %s\n' "${output##*/}" >&2
            fi
        done <"${work}/outputs"
    fi
    if ! rm -f -- "${work}/before" "${work}/retained" "${work}/after" "${work}/outputs" "${work}/expired" "${work}/prune.sh" "${work}/restored.sqlite3"; then
        printf '%s\n' 'ERROR: Hermes backup: scratch file cleanup failed' >&2
        cleanup_failed=1
    fi
    # GnuPG owns files beneath this private, per-run temporary directory.
    if ! rm -rf -- "${work}/gnupg"; then
        printf '%s\n' 'ERROR: Hermes backup: GnuPG scratch cleanup failed' >&2
        cleanup_failed=1
    fi
    if ! rmdir -- "${work}"; then
        printf '%s\n' 'ERROR: Hermes backup: temporary directory cleanup failed' >&2
        cleanup_failed=1
    fi
    # Keep an earlier failure status; otherwise a cleanup failure fails the run.
    if ((status == 0 && cleanup_failed)); then
        exit 1
    fi
    return "${status}"
}
trap cleanup EXIT
trap 'printf "ERROR: Hermes backup or verification command failed\n" >&2' ERR

# Compare paths, not mtimes: retained files with future timestamps must not
# be mistaken for this run's output.
run_stage inventory find /backup -type f -print >"${work}/before"
inventory_complete=1

# A previous run whose failure cleanup could not delete its plaintext output
# left it here as a "pre-existing" file. Remove such leftovers before dumping,
# and refuse to run beside any other unexpected file. Removed paths leave the
# baseline, so a recreated file at the same path still counts as new output.
: >"${work}/retained"
while IFS= read -r output; do
    if [[ "${output}" =~ /sqlite3_state_[^/]+\.sqlite3\.zst\.gpg(\.sha1)?$ ]]; then
        printf '%s\n' "${output}" >>"${work}/retained"
        continue
    fi
    [[ "${output}" =~ /sqlite3_state_[^/]+$ ]] ||
        fail "unexpected file ${output##*/} in the backup directory; inspect and remove it"
    rm -f -- "${output}" ||
        fail "could not remove leftover unencrypted output ${output##*/}"
    printf 'ERROR: Hermes backup: removed leftover unencrypted output %s\n' "${output##*/}" >&2
done <"${work}/before"
mv -f -- "${work}/retained" "${work}/before"

# v4 names each pair sqlite3_state_<local %Y%m%d-%H%M%S> and moves it over any
# same-named file, so a repeated timestamp would replace a retained backup
# before verification. Run only when this second is newer than every retained
# name; a clock or DST rollback then fails closed instead of overwriting.
newest=""
while IFS= read -r output; do
    if [[ "${output}" =~ /sqlite3_state_([0-9]{8}-[0-9]{6})\.sqlite3\.zst\.gpg(\.sha1)?$ &&
        "${BASH_REMATCH[1]}" > "${newest}" ]]; then
        newest="${BASH_REMATCH[1]}"
    fi
done <"${work}/before"
printf -v now '%(%Y%m%d-%H%M%S)T' -1
[[ -z "${newest}" || "${now}" > "${newest}" ]] ||
    fail "clock ${now} is not after retained backup ${newest}; refusing to risk overwriting it"

(
    # v4 creates SQLite scratch as root, then reads it as the backup user.
    # Its private temporary directory protects that intermediate file.
    umask 022
    run_stage dump backup01-now now
)

run_stage discovery find /backup -type f -print >"${work}/after"
declare -A existing=()
while IFS= read -r output; do
    existing["${output}"]=1
done <"${work}/before"
new_outputs=()
while IFS= read -r output; do
    [[ -n "${existing["${output}"]+x}" ]] || new_outputs+=("${output}")
done <"${work}/after"
if ((${#new_outputs[@]} > 0)); then
    printf '%s\n' "${new_outputs[@]}" >"${work}/outputs"
fi
dumps=()
checksums=()
for output in "${new_outputs[@]}"; do
    if [[ "${output}" =~ /sqlite3_state_[^/]+\.sqlite3\.zst\.gpg$ ]]; then
        dumps+=("${output}")
    elif [[ "${output}" =~ /sqlite3_state_[^/]+\.sqlite3\.zst\.gpg\.sha1$ ]]; then
        checksums+=("${output}")
    fi
done
[[ ${#dumps[@]} -eq 1 && ${#checksums[@]} -eq 1 ]] ||
    fail "expected exactly one new encrypted dump and one SHA1 sidecar"
dump="${dumps[0]}"
[[ "${checksums[0]}" == "${dump}.sha1" && -s "${dump}" ]] ||
    fail "dump and checksum do not form a nonempty output pair"
[[ ${#new_outputs[@]} -eq 2 ]] ||
    fail "unexpected output files; inspect for incomplete or unencrypted backups"

checksum="$(<"${dump}.sha1")"
expected="${checksum:0:40}"
[[ "${expected}" =~ ^[a-f0-9]{40}$ &&
    ("${checksum}" == "${expected}  ${dump##*/}" ||
    "${checksum}" == "${expected} *${dump##*/}") ]] ||
    fail "checksum must contain one SHA1 record naming the selected dump"
actual="$(run_stage checksum sha1sum -- "${dump}")"
[[ "${actual%% *}" == "${expected}" ]] ||
    fail "selected encrypted dump checksum mismatch"
mkdir -m 700 "${work}/gnupg"
printf '%s\n' "${DEFAULT_ENCRYPT_PASSPHRASE}" |
    run_stage decrypt gpg --batch --homedir "${work}/gnupg" --pinentry-mode loopback \
        --passphrase-fd 0 --decrypt "${dump}" |
    run_stage decompress zstd --decompress --stdout >"${work}/restored.sqlite3"
integrity="$(run_stage integrity sqlite3 "${work}/restored.sqlite3" 'PRAGMA quick_check;')"
[[ "${integrity}" == "ok" ]] ||
    fail "restored SQLite integrity check failed"
tables="$(run_stage schema sqlite3 "${work}/restored.sqlite3" "SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('sessions','messages');")"
[[ "${tables}" == "2" ]] ||
    fail "restored database is missing Hermes tables"
# Never report success while decrypted verification scratch remains.
rm -rf -- "${work}/restored.sqlite3" "${work}/gnupg" ||
    fail "verification scratch cleanup failed"

# v4 cleanup is disabled because it prunes before this verification. Expire
# timestamped pairs only now, so a failed run never deletes the last verified
# recovery point. A dump and its sidecar expire together: keep both while
# either is still inside the retention window.
run_stage prune-scan find /backup -type f -name 'sqlite3_state_*' -mmin +2880 -print0 >"${work}/expired"
cat >"${work}/prune.sh" <<'PRUNE'
#!/usr/bin/env bash
set -euo pipefail
declare -A expired=()
while IFS= read -r -d '' output; do
    expired["${output}"]=1
done <"${1}"
for output in "${!expired[@]}"; do
    [[ "${output}" =~ /sqlite3_state_[0-9]{8}-[0-9]{6}\.sqlite3\.zst\.gpg(\.sha1)?$ ]] ||
        continue
    base="${output%.sha1}"
    [[ "${base}" != "${2}" ]] || continue
    if [[ "${output}" == "${base}" ]]; then
        partner="${base}.sha1"
    else
        partner="${base}"
    fi
    [[ -n "${expired["${partner}"]+x}" || ! -e "${partner}" ]] || continue
    rm -f -- "${output}"
done
PRUNE
run_stage prune "${BASH}" "${work}/prune.sh" "${work}/expired" "${dump}"

printf '%s\n' 'Hermes encrypted backup verified: SHA1, GPG, ZSTD, SQLite integrity and schema.'
