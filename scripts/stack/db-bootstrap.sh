#!/usr/bin/env bash
# Run db/bootstrap.sh again in the running postgres container of the Swarm stack (CLG-260).
# make stack-db-bootstrap runs it.
#
#   scripts/stack/db-bootstrap.sh
#
# Creates the databases, roles and extensions that are missing and applies the grants again. It
# drops nothing and changes no data. It does set every role password again, from the secrets
# mounted in the container (/run/secrets/db_*); they are never printed or passed as arguments.
# Uses the bootstrap files that are deployed, not the ones of this checkout: deploy first after
# a change in db/. Check afterwards: make stack-db-check. Docs: docs/production/database.md.
set -euo pipefail

cd "$(dirname "$0")/../.."
# shellcheck source=scripts/stack/lib.sh
. scripts/stack/lib.sh

case "${1:-}" in
  "") ;;
  -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "unknown argument: $1" >&2; exit 1 ;;
esac

log() { echo "stack-db-bootstrap: $*"; }
die() { echo "stack-db-bootstrap: FAIL $*" >&2; exit 1; }

stack_db_select
stack_db_warn_not_deployed
log "running bootstrap.sh in the postgres container on $(docker info --format '{{.Name}}' | tr -d '\r')"
MSYS_NO_PATHCONV=1 docker exec "$DB_CID" /clingrove-db/bootstrap.sh ||
  die "bootstrap.sh stopped (see above); fix the cause and run this again"
log "done; check with: make stack-db-check"
