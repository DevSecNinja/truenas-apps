#!/usr/bin/env bash
# PATH dispatcher for the AirTrail init and backup-identity commands. Records
# every call and never touches real paths, /etc/group or a user database:
# grep and id answer only from the synthetic IDENTITY_* inputs.
set -euo pipefail

command_name="${0##*/}"
printf '%s\n' "${*}" >>"${MOCK_LOG:?}/${command_name}.calls"

case "${command_name}" in
chown | chmod | addgroup | adduser) ;;
grep) [[ "${IDENTITY_EXISTS:-false}" == true ]] ;;
id)
  case "${1:-}" in
  -u) printf '%s\n' "${IDENTITY_UID:?}" ;;
  -g) printf '%s\n' "${IDENTITY_GID:?}" ;;
  *) [[ "${IDENTITY_EXISTS:-false}" == true ]] ;;
  esac
  ;;
*)
  printf 'Unexpected AirTrail mock invocation: %s\n' "${command_name}" >&2
  exit 97
  ;;
esac
