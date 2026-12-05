#!/usr/bin/env bash
# OpenClaw native backup freshness check, run by `dccd.sh -B` as a per-app hook.
#
# Contract (see docs/BACKUP.md): exit 0 = ok, non-zero = failed; stdout lines
# are logged. Context arrives via DCCD_* environment variables. The check only
# lists archives through the running container (which already holds the storage
# passphrase); it never reads ./backups on the host and never decrypts content.
#
# Optional: BACKUP_CHECK_VERIFY=1 also runs `backup verify latest`, which
# decrypts and unpacks the whole archive (heavy; use manually, not by default).
set -euo pipefail

CONTAINER="${OPENCLAW_CONTAINER:-openclaw}"
LOCATION="${OPENCLAW_BACKUP_LOCATION:-local-backups}"
NAMESPACE="${OPENCLAW_BACKUP_NAMESPACE:-openclaw}"
MAX_AGE_HOURS="${DCCD_BACKUP_MAX_AGE_HOURS:-48}"
EXPECTED_ARCHIVES="${OPENCLAW_BACKUP_KEEP_DAILY:-3}"
ATTEMPTS="${BACKUP_CHECK_ATTEMPTS:-3}"
RETRY_SLEEP="${BACKUP_CHECK_RETRY_SLEEP:-15}"

# DCCD_SUDO may legitimately be empty; only default when it is unset.
read -r -a sudo_cmd <<<"${DCCD_SUDO-sudo}"

oc() {
    "${sudo_cmd[@]}" docker exec "$@"
}

fail() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

# Runs inside the container (node is guaranteed there) so the host needs no jq.
# Accepts either a bare array or an object wrapping one, and the timestamp and
# size keys listed below; prints "epoch<TAB>count<TAB>name<TAB>bytes".
# shellcheck disable=SC2016  # JavaScript source, not shell
PARSER='
let s = "";
process.stdin.on("data", (d) => (s += d)).on("end", () => {
  let j;
  try { j = JSON.parse(s); } catch { console.error("backup list output is not JSON"); process.exit(2); }
  const list = Array.isArray(j) ? j : j.archives || j.entries || j.items || j.backups || [];
  if (!Array.isArray(list)) { console.error("unrecognised backup list shape"); process.exit(2); }
  const epoch = (v) => {
    if (typeof v === "number") return v > 1e12 ? v / 1000 : v;
    if (typeof v === "string") { const t = Date.parse(v); return Number.isNaN(t) ? null : t / 1000; }
    return null;
  };
  let best = null;
  let dated = 0;
  for (const e of list) {
    let t = null;
    for (const k of ["createdAt", "timestamp", "createdAtMs", "modifiedAt", "mtime", "lastModified"]) {
      if (e && e[k] !== undefined && (t = epoch(e[k])) !== null) break;
    }
    if (t === null) continue;
    dated++;
    if (!best || t > best.t) {
      const size = e.size ?? e.bytes ?? e.sizeBytes;
      best = { t, name: String(e.name || e.id || e.key || e.path || "unknown").replace(/\s/g, "_"), size: size === undefined ? null : size };
    }
  }
  if (list.length > 0 && dated === 0) { console.error("no timestamp field found in backup list entries"); process.exit(2); }
  if (best && best.size === null) { console.error("backup list entry for the newest archive reports no size"); process.exit(2); }
  console.log([best ? Math.floor(best.t) : 0, list.length, best ? best.name : "none", best ? best.size : 0].join("\t"));
});
'

if ! oc "${CONTAINER}" true >/dev/null 2>&1; then
    fail "container ${CONTAINER} is not running"
fi

# The gateway runs SQLite maintenance at startup; CLI calls can fail briefly.
list_json=""
attempt=1
while true; do
    if list_json=$(oc "${CONTAINER}" node dist/index.js backup list \
        --from "${LOCATION}" --namespace "${NAMESPACE}" --json 2>/dev/null); then
        break
    fi
    if [ "${attempt}" -ge "${ATTEMPTS}" ]; then
        fail "backup list failed ${attempt} time(s) for location ${LOCATION}, namespace ${NAMESPACE}"
    fi
    attempt=$((attempt + 1))
    sleep "${RETRY_SLEEP}"
done

parsed=""
if ! parsed=$(printf '%s' "${list_json}" | oc -i "${CONTAINER}" node -e "${PARSER}" 2>&1); then
    fail "unable to parse backup list: ${parsed}"
fi

IFS=$'\t' read -r newest_epoch count newest_name newest_bytes <<<"${parsed}"

if [ "${count}" -eq 0 ]; then
    fail "no backup archives found in ${LOCATION}/${NAMESPACE}"
fi

now=$(date +%s)
age_seconds=$((now - newest_epoch))
age_hours=$((age_seconds / 3600))

if [ "${age_seconds}" -lt 0 ]; then
    fail "newest archive ${newest_name} has a timestamp $(((-age_seconds) / 3600))h in the future"
fi
if [ "${age_seconds}" -gt $((MAX_AGE_HOURS * 3600)) ]; then
    fail "newest archive ${newest_name} is ${age_hours}h old (limit ${MAX_AGE_HOURS}h)"
fi
if [ "${newest_bytes}" = "0" ]; then
    fail "newest archive ${newest_name} is empty"
fi

printf 'newest archive %s, %sh old, %s bytes, %s archive(s) retained\n' \
    "${newest_name}" "${age_hours}" "${newest_bytes}" "${count}"
if [ "${count}" -lt "${EXPECTED_ARCHIVES}" ]; then
    printf 'WARN: only %s of %s daily archives retained (expected after a first deploy)\n' \
        "${count}" "${EXPECTED_ARCHIVES}"
fi

if [ "${BACKUP_CHECK_VERIFY:-0}" = "1" ]; then
    if ! oc "${CONTAINER}" node dist/index.js backup verify \
        --from "${LOCATION}" --namespace "${NAMESPACE}" latest >/dev/null 2>&1; then
        fail "backup verify latest failed"
    fi
    printf 'backup verify latest passed\n'
fi
