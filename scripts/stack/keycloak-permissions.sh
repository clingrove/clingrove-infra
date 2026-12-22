#!/usr/bin/env bash
# Give tenant-admin its admin permissions in the Keycloak of the Swarm stack (CLG-267): run it
# after a deploy. make stack-keycloak-permissions runs it. docs/production/keycloak-setup.md.
#
#   scripts/stack/keycloak-permissions.sh <path to apply-admin-permissions.sh>
#
# The script it runs belongs to clingrove-keycloak (scripts/apply-admin-permissions.sh).
# 1. Waits until keycloak is healthy and keycloak-config has completed (KC_WAIT_SECONDS,
#    default 600). Stops with the last log lines if the import failed.
# 2. Runs the script against http://keycloak:8080 in a one-off Swarm service on the network
#    internal, and removes that service on every exit. The admin pages stay closed to the internet.
# Safe to run again: what is already right is not changed. On a manager of any stack clingrove,
# also the local one. The password of kcadmin is only a mounted secret, never printed.
set -euo pipefail

usage() { sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; }
case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  ""|-*) usage >&2; exit 1 ;;
esac
[ "$#" -eq 1 ] || { usage >&2; exit 1; }
# Absolute, because the script changes to the repo root below.
case "$1" in
  /*|[A-Za-z]:*) SCRIPT=$1 ;;
  *) SCRIPT=$PWD/$1 ;;
esac

cd "$(dirname "$0")/../.."
# shellcheck source=scripts/stack/lib.sh
. scripts/stack/lib.sh

log() { echo "stack-keycloak-permissions: $*"; }
die() { echo "stack-keycloak-permissions: FAIL $*" >&2; exit 1; }

[ -f "$SCRIPT" ] && [ -r "$SCRIPT" ] || die "cannot read $SCRIPT (scripts/apply-admin-permissions.sh of clingrove-keycloak)"
# It gets the admin password, so refuse a wrong file.
grep -q 'apply-admin-permissions:' "$SCRIPT" && grep -q 'CLINGROVE_KC_ADMIN_PASSWORD_FILE' "$SCRIPT" ||
  die "$SCRIPT is not apply-admin-permissions.sh of clingrove-keycloak"

stack_kc_select
secrets_show_target "$KC_ENV"
stack_kc_wait
stack_kc_job_traps
stack_kc_job permissions "$SCRIPT" || die "the admin permissions were not (all) applied, see above; it is safe to run this again"
log "PASS the admin permissions of tenant-admin are in place"
