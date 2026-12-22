#!/usr/bin/env bash
# Check that the database bootstrap of the Swarm stack is complete (CLG-260). Read-only.
# make stack-db-check runs it.
#
#   scripts/stack/db-check.sh
#
# Looks in the running postgres container of stack clingrove for everything db/bootstrap.sh
# creates. The expected names come from the files bootstrap.sh reads in that container
# (/clingrove-db/services.txt, extensions.txt, extra-roles.txt), plus keycloak.
# One line per item: OK, MISSING (database, role or extension) or WRONG (PUBLIC may connect to a
# database; an _app or _platform role is superuser or has BYPASSRLS).
# Exit 0 if all is OK, otherwise 1. Repair: make stack-db-bootstrap (docs/production/database.md).
set -euo pipefail

cd "$(dirname "$0")/../.."
# shellcheck source=scripts/stack/lib.sh
. scripts/stack/lib.sh

case "${1:-}" in
  "") ;;
  -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "unknown argument: $1" >&2; exit 1 ;;
esac

log() { echo "stack-db-check: $*"; }
die() { echo "stack-db-check: FAIL $*" >&2; exit 1; }

# query <database> <sql>: as the superuser over the local socket, in a read-only session.
query() {
  docker exec -e PGOPTIONS='-c default_transaction_read_only=on' "$DB_CID" \
    psql -v ON_ERROR_STOP=1 -X -q -t -A -F ' ' -U postgres -d "$1" -c "$2" | tr -d '\r'
}

# pairs <file>: its "<database> <name>" lines without comments and blank lines.
pairs() {
  local text line db name rest
  text=$(stack_db_file "$1") || die "cannot read /clingrove-db/$1 in the postgres container"
  while IFS= read -r line; do
    read -r db name rest <<<"${line%%#*}" || true
    [ -n "$db" ] || continue
    [ -n "$name" ] && [ -z "$rest" ] || die "invalid line in $1: $line (bootstrap.sh stops on it too)"
    echo "$db $name"
  done <<<"$text"
}

stack_db_select

# --- Expected -----------------------------------------------------------------------------

databases=()
roles=()
limited_roles=()
text=$(stack_db_file services.txt) || die "cannot read /clingrove-db/services.txt in the postgres container"
while IFS= read -r line; do
  key=${line%%#*}
  key=${key//[[:space:]]/}
  [ -n "$key" ] || continue
  databases+=("clingrove_$key")
  roles+=("${key}_owner" "${key}_app" "${key}_platform")
  limited_roles+=("${key}_app" "${key}_platform")
done <<<"$text"
[ "${#databases[@]}" -gt 0 ] || die "no services in /clingrove-db/services.txt"
extensions=$(pairs extensions.txt)
extra_roles=$(pairs extra-roles.txt)
while read -r _ role; do
  [ -z "$role" ] || roles+=("$role")
done <<<"$extra_roles"
databases+=(keycloak)
roles+=(keycloak)

# --- Actual -------------------------------------------------------------------------------

declare -A public_connect=() role_limited=() has_extension=()
rows=$(query postgres "SELECT datname, has_database_privilege('public', datname, 'CONNECT') FROM pg_database") ||
  die "cannot query postgres"
while read -r name value; do
  [ -z "$name" ] || public_connect[$name]=$value
done <<<"$rows"
rows=$(query postgres "SELECT rolname, NOT (rolsuper OR rolbypassrls) FROM pg_roles") || die "cannot query postgres"
while read -r name value; do
  [ -z "$name" ] || role_limited[$name]=$value
done <<<"$rows"
for db in $(cut -d ' ' -f 1 <<<"$extensions" | sort -u); do
  [ -n "${public_connect[$db]:-}" ] || continue
  rows=$(query "$db" "SELECT extname FROM pg_extension") || die "cannot query $db"
  while read -r name; do
    [ -z "$name" ] || has_extension["$db $name"]=t
  done <<<"$rows"
done

# --- Compare ------------------------------------------------------------------------------

checks=0
failed=0
# report <t|other> <word when not t> <item>
report() {
  local word=OK
  checks=$((checks + 1))
  if [ "$1" != t ]; then
    word=$2
    failed=$((failed + 1))
  fi
  printf '%-8s %s\n' "$word" "$3"
}

for db in "${databases[@]}"; do
  report "${public_connect[$db]:+t}" MISSING "database $db"
done
for role in "${roles[@]}"; do
  report "${role_limited[$role]:+t}" MISSING "role $role"
done
while read -r db name; do
  [ -n "$db" ] || continue
  report "${has_extension["$db $name"]:-}" MISSING "extension $name in $db"
done <<<"$extensions"
# Rights of what exists; what does not is MISSING above.
for db in "${databases[@]}"; do
  [ -n "${public_connect[$db]:-}" ] || continue
  if [ "${public_connect[$db]}" = f ]; then ok=t; else ok=f; fi
  report "$ok" WRONG "database $db: PUBLIC cannot connect"
done
for role in "${limited_roles[@]}"; do
  [ -n "${role_limited[$role]:-}" ] || continue
  report "${role_limited[$role]}" WRONG "role $role: not superuser, no BYPASSRLS"
done

stack_db_warn_not_deployed
if [ "$failed" -gt 0 ]; then
  log "FAIL $failed of $checks checks are not OK; repair with: make stack-db-bootstrap" >&2
  exit 1
fi
log "all $checks checks OK"
