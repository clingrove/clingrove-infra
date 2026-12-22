#!/usr/bin/env bash
# Create a Super User in the Keycloak of the Swarm stack (CLG-267). The person chooses the
# password and sets up the authenticator through a link that Keycloak emails.
# make stack-super-user runs it. docs/production/keycloak-setup.md.
#
#   scripts/stack/create-super-user.sh <email> <first name> <last name>
#   scripts/stack/create-super-user.sh --resend <email>
#
# Asks for the environment name first. The user gets the role SUPER_USER, no org_id and no
# password. A user that exists is never changed. --resend emails a new link, only to a Super User
# who has not finished the setup. The link is valid for 72 hours.
# Runs scripts/stack/super-user-job.sh in a one-off Swarm service on the network internal, removed
# on every exit; the name and email reach it as a temporary Docker secret. No password is printed,
# and the script never sees the link.
set -euo pipefail

cd "$(dirname "$0")/../.."
# shellcheck source=scripts/stack/lib.sh
. scripts/stack/lib.sh

log() { echo "stack-super-user: $*"; }
die() { echo "stack-super-user: FAIL $*" >&2; exit 1; }
usage() { sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; }

MODE=create
case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  --resend) MODE=resend; shift ;;
  -*) usage >&2; exit 1 ;;
esac
if [ "$MODE" = create ]; then want=3; else want=1; fi
[ "$#" -eq "$want" ] || { usage >&2; exit 1; }
EMAIL=${1,,}
FIRST=${2:-}
LAST=${3:-}

[[ "$EMAIL" =~ ^[^[:space:][:cntrl:]@]+@[^[:space:][:cntrl:]@]+\.[^[:space:][:cntrl:]@]+$ ]] || die "'$EMAIL' is not an email address"
if [ "$MODE" = create ]; then
  for value in "$FIRST" "$LAST"; do
    [[ "$value" =~ [^[:space:]] ]] && [[ ! "$value" =~ [[:cntrl:]] ]] || die "the first and last name may not be empty"
  done
fi
command -v jq >/dev/null 2>&1 || die "jq is not installed"

stack_kc_select
secrets_show_target "$KC_ENV"
if [ "$MODE" = create ]; then
  log "Super User:     $FIRST $LAST, $EMAIL"
else
  log "new link for:   $EMAIL"
fi
printf 'stack-super-user: type the environment name (%s) to go on: ' "$KC_ENV"
answer=
read -r answer || true
answer=${answer%$'\r'}
[ "$answer" = "$KC_ENV" ] || die "you typed '$answer', not '$KC_ENV' (nothing changed)"

stack_kc_wait
stack_kc_job_traps
KC_JOB_INPUT=yes stack_kc_job super-user scripts/stack/super-user-job.sh \
  < <(jq -nc --arg m "$MODE" --arg e "$EMAIL" --arg f "$FIRST" --arg l "$LAST" '{mode: $m, email: $e, first: $f, last: $l}') ||
  die "$EMAIL: not finished, see above"
