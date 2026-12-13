#!/usr/bin/env bash
# Clingrove database bootstrap: one database per service (HLD-001 §10.1).
# Idempotent: safe to run many times. Every CREATE is guarded by an existence check;
# nothing is ever dropped or recreated and no data is changed. Passwords, role
# attributes and grants are re-applied on every run.
# Runs as the superuser over the local socket, inside the postgres container:
#   - automatically from /docker-entrypoint-initdb.d on an empty volume
#   - manually: make db-bootstrap (docker compose exec -T postgres /clingrove-db/bootstrap.sh)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SERVICES_FILE="${SERVICES_FILE:-$SCRIPT_DIR/services.txt}"
EXTRA_ROLES_FILE="${EXTRA_ROLES_FILE:-$SCRIPT_DIR/extra-roles.txt}"
EXTENSIONS_FILE="${EXTENSIONS_FILE:-$SCRIPT_DIR/extensions.txt}"
SECRETS_DIR="${SECRETS_DIR:-/clingrove-secrets}"
PGUSER="${POSTGRES_USER:-postgres}"

DB_CREATED=0
DB_KEPT=0
ROLE_CREATED=0
ROLE_UPDATED=0

psql_su() {
  psql -v ON_ERROR_STOP=1 -X -q -t -A -U "$PGUSER" -d postgres "$@"
}

psql_db() {
  local db="$1"
  shift
  psql -v ON_ERROR_STOP=1 -X -q -t -A -U "$PGUSER" -d "$db" "$@"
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
    DB_KEPT=$((DB_KEPT + 1))
    echo "database $db: exists"
  else
    psql_su -c "CREATE DATABASE $db ENCODING 'UTF8' TEMPLATE template0"
    DB_CREATED=$((DB_CREATED + 1))
    echo "database $db: created"
  fi
  psql_su -c "REVOKE ALL ON DATABASE $db FROM PUBLIC"
  echo "database $db: revoked PUBLIC privileges"
}

# Per service three LOGIN roles (LLD-PLT-00 §9, ADR-001):
#   <svc>_owner    owns schema public; Flyway (service and platform) runs as it
#   <svc>_app      DML only, via default privileges from <svc>_owner
#   <svc>_platform USAGE only; its table grants come from the platform Flyway
# Passwords are read from $SECRETS_DIR/db_<role> by psql itself (\set with backticks),
# so they never appear in argv or output. Statement logging is switched off for the
# session that sets them, because log_statement=ddl would log CREATE/ALTER ROLE.
ROLE_ATTRS="LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT"

set_role() {
  local role="$1" pwfile="$SECRETS_DIR/db_$1" attrs="${2:-$ROLE_ATTRS}"
  if [[ ! -r "$pwfile" || ! -s "$pwfile" ]]; then
    echo "bootstrap: missing or empty secret $pwfile (run make init)" >&2
    exit 1
  fi
  local result
  result="$(psql_su <<SQL
SET log_statement = 'none';
SET log_min_error_statement = 'panic';
\set pw \`cat '$pwfile'\`
SELECT NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = '$role') AS missing \gset
\if :missing
CREATE ROLE $role $attrs;
\echo created
\else
\echo updated
\endif
ALTER ROLE $role WITH $attrs PASSWORD :'pw';
\unset pw
SQL
)"
  if [[ "$result" == "created" ]]; then
    ROLE_CREATED=$((ROLE_CREATED + 1))
  else
    ROLE_UPDATED=$((ROLE_UPDATED + 1))
  fi
  echo "role $role: $result"
}

create_roles() {
  local key="$1" db="clingrove_$1"
  local owner="${key}_owner" app="${key}_app" platform="${key}_platform"
  set_role "$owner"
  set_role "$app"
  set_role "$platform"
  psql_su -c "GRANT CONNECT ON DATABASE $db TO $owner, $app, $platform"
  psql_db "$db" <<SQL
ALTER SCHEMA public OWNER TO $owner;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM $app, $platform;
GRANT USAGE ON SCHEMA public TO $app, $platform;
ALTER DEFAULT PRIVILEGES FOR ROLE $owner IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO $app;
ALTER DEFAULT PRIVILEGES FOR ROLE $owner IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO $app;
SQL
  echo "database $db: roles and schema privileges applied"
}

# Keycloak (CLG-74): one LOGIN role that owns its database and schema public, because
# Keycloak creates and migrates its own schema. Password from $SECRETS_DIR/db_keycloak.
KEYCLOAK_ATTRS="LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS"

create_keycloak() {
  local db="keycloak" role="keycloak"
  set_role "$role" "$KEYCLOAK_ATTRS"
  if [[ "$(psql_su -c "SELECT 1 FROM pg_database WHERE datname = '$db'")" == "1" ]]; then
    psql_su -c "ALTER DATABASE $db OWNER TO $role"
    DB_KEPT=$((DB_KEPT + 1))
    echo "database $db: exists"
  else
    psql_su -c "CREATE DATABASE $db OWNER $role ENCODING 'UTF8' TEMPLATE template0"
    DB_CREATED=$((DB_CREATED + 1))
    echo "database $db: created"
  fi
  psql_su -c "REVOKE ALL ON DATABASE $db FROM PUBLIC"
  psql_db "$db" -c "ALTER SCHEMA public OWNER TO $role"
  echo "database $db: owned by $role, PUBLIC privileges revoked"
}

# Extra roles (CLG-114, LLD-TA-01 §7.3): db/extra-roles.txt lists "<database> <role>"
# pairs. Each role may only CONNECT to its database and use its schema public; table
# grants come from the owning service's Flyway. REVOKE ... FROM PUBLIC on every database
# keeps it out of all others.
create_extra_roles() {
  [[ -f "$EXTRA_ROLES_FILE" ]] || return 0
  local line db role rest
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%%#*}"
    line="${line//$'\r'/}"
    read -r db role rest <<<"$line" || true
    [[ -z "${db:-}" ]] && continue
    if [[ -z "${role:-}" || -n "${rest:-}" || ! "$db" =~ ^[a-z_]+$ || ! "$role" =~ ^[a-z_]+$ ]]; then
      echo "bootstrap: invalid line '$line' in $EXTRA_ROLES_FILE (expected: <database> <role>)" >&2
      exit 1
    fi
    if [[ "$(psql_su -c "SELECT 1 FROM pg_database WHERE datname = '$db'")" != "1" ]]; then
      echo "bootstrap: database $db for extra role $role does not exist" >&2
      exit 1
    fi
    set_role "$role"
    psql_su -c "GRANT CONNECT ON DATABASE $db TO $role"
    psql_db "$db" -c "GRANT USAGE ON SCHEMA public TO $role"
    echo "database $db: extra role $role granted CONNECT and USAGE on schema public"
  done < "$EXTRA_ROLES_FILE"
}

# Extensions (db/extensions.txt): "<database> <extension>" pairs, created as superuser
# because the <svc>_owner login that runs Flyway may not create extensions. IF NOT EXISTS
# keeps it idempotent; an extension already there is left as it is.
create_extensions() {
  [[ -f "$EXTENSIONS_FILE" ]] || return 0
  local line db ext rest
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%%#*}"
    line="${line//$'\r'/}"
    read -r db ext rest <<<"$line" || true
    [[ -z "${db:-}" ]] && continue
    if [[ -z "${ext:-}" || -n "${rest:-}" || ! "$db" =~ ^[a-z_]+$ || ! "$ext" =~ ^[a-z0-9_]+$ ]]; then
      echo "bootstrap: invalid line '$line' in $EXTENSIONS_FILE (expected: <database> <extension>)" >&2
      exit 1
    fi
    if [[ "$(psql_su -c "SELECT 1 FROM pg_database WHERE datname = '$db'")" != "1" ]]; then
      echo "bootstrap: database $db for extension $ext does not exist" >&2
      exit 1
    fi
    psql_db "$db" -c "CREATE EXTENSION IF NOT EXISTS $ext SCHEMA public"
    echo "database $db: extension $ext present"
  done < "$EXTENSIONS_FILE"
}

main() {
  read_services
  local key
  for key in "${SERVICES[@]}"; do
    create_database "$key"
    create_roles "$key"
  done
  create_extensions
  create_extra_roles
  create_keycloak
  echo "bootstrap: done (${#SERVICES[@]} services):" \
    "databases created $DB_CREATED/kept $DB_KEPT," \
    "roles created $ROLE_CREATED/updated $ROLE_UPDATED"
}

main "$@"
