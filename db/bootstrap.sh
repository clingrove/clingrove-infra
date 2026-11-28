#!/usr/bin/env bash
# Clingrove database bootstrap: one database per service (HLD-001 §10.1).
# Idempotent: safe to run many times; creates only what is missing.
# Runs as the superuser over the local socket, inside the postgres container:
#   - automatically from /docker-entrypoint-initdb.d on an empty volume
#   - manually: docker compose exec postgres /clingrove-db/bootstrap.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SERVICES_FILE="${SERVICES_FILE:-$SCRIPT_DIR/services.txt}"
PGUSER="${POSTGRES_USER:-postgres}"

psql_su() {
  psql -v ON_ERROR_STOP=1 -X -q -t -A -U "$PGUSER" -d postgres "$@"
}

read_services() {
  local line key
  SERVICES=()
  while IFS= read -r line || [[ -n "$line" ]]; do
    key="${line%%#*}"
    key="${key//[[:space:]]/}"
    [[ -z "$key" ]] && continue
    if [[ ! "$key" =~ ^[a-z_]+$ ]]; then
      echo "bootstrap: invalid service key '$key' in $SERVICES_FILE (allowed: [a-z_]+)" >&2
      exit 1
    fi
    SERVICES+=("$key")
  done < "$SERVICES_FILE"
  if [[ ${#SERVICES[@]} -eq 0 ]]; then
    echo "bootstrap: no services in $SERVICES_FILE" >&2
    exit 1
  fi
}

create_database() {
  local key="$1" db="clingrove_$1"
  if [[ "$(psql_su -c "SELECT 1 FROM pg_database WHERE datname = '$db'")" == "1" ]]; then
    echo "database $db: exists"
  else
    psql_su -c "CREATE DATABASE $db ENCODING 'UTF8' TEMPLATE template0"
    echo "database $db: created"
  fi
  psql_su -c "REVOKE ALL ON DATABASE $db FROM PUBLIC"
  echo "database $db: revoked PUBLIC privileges"
}

# create_roles (CLG-73) and keycloak (CLG-74) are added here.

main() {
  read_services
  local key
  for key in "${SERVICES[@]}"; do
    create_database "$key"
  done
  echo "bootstrap: done (${#SERVICES[@]} services)"
}

main "$@"
