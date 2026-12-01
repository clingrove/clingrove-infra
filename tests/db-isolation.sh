#!/usr/bin/env bash
# DB isolation test (CLG-76, PLT-00-T3): checks the roles and grants that the bootstrap
# (db/bootstrap.sh, LLD-PLT-00 §9) creates for every service in db/services.txt, plus the
# tenant-admin registry login and key files (CLG-114, LLD-TA-01 §7.3/§7.4).
#
# Every check connects as the service role itself, over TCP with its password, via
# docker compose exec into the running postgres container (so it does not depend on a
# host psql or on what listens on host port 5432). Passwords are read from secrets/
# (mounted read-only at /clingrove-secrets) inside the container and passed to psql via
# PGPASSWORD; they never appear in argv or output. The postgres superuser is not used.
#
# Prints PASS/FAIL per check with role and database; exits 1 if any check fails.
# Usage: make test-db   (postgres must be running: make up)
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SERVICES_FILE="$REPO_DIR/db/services.txt"
cd "$REPO_DIR" || exit 1
export MSYS_NO_PATHCONV=1

PASSED=0
FAILED=0
PROBES=()

pass() { PASSED=$((PASSED + 1)); echo "PASS  $*"; }
fail() { FAILED=$((FAILED + 1)); echo "FAIL  $*"; }

# psql_as <role> <db> <sql>: runs sql as role on db; prints stdout+stderr, returns psql's status.
psql_as() {
  local role="$1" db="$2" sql="$3"
  printf '%s\n' "$sql" | docker compose exec -T postgres sh -c '
    PGPASSWORD="$(cat "/clingrove-secrets/db_$1")" exec psql -X -q -t -A -v ON_ERROR_STOP=1 \
      -h 127.0.0.1 -U "$1" -d "$2"' sh "$role" "$db" 2>&1
}

read_services() {
  local line key
  SERVICES=()
  while IFS= read -r line || [[ -n "$line" ]]; do
    key="${line%%#*}"
    key="${key//[[:space:]]/}"
    [[ -z "$key" ]] && continue
    SERVICES+=("$key")
  done < "$SERVICES_FILE"
}

cleanup() {
  local key
  for key in "${PROBES[@]}"; do
    psql_as "${key}_owner" "clingrove_$key" "DROP TABLE IF EXISTS iso_probe;" >/dev/null || \
      echo "WARN  could not drop iso_probe in clingrove_$key" >&2
  done
}
trap cleanup EXIT

# expect_connect <role> <db>
expect_connect() {
  local out
  if out="$(psql_as "$1" "$2" "SELECT 1;")" && [[ "$out" == "1" ]]; then
    pass "connect allowed        role=$1 db=$2"
  else
    fail "connect allowed        role=$1 db=$2 (${out##*FATAL:  })"
  fi
}

# expect_no_connect <role> <db>: must be refused for lack of CONNECT privilege
# (not for some other reason such as a wrong password or a missing database).
expect_no_connect() {
  local out
  if out="$(psql_as "$1" "$2" "SELECT 1;")"; then
    fail "connect refused        role=$1 db=$2 (connection succeeded)"
  elif [[ "$out" == *"permission denied for database"* ]]; then
    pass "connect refused        role=$1 db=$2"
  else
    fail "connect refused        role=$1 db=$2 (unexpected error: ${out##*FATAL:  })"
  fi
}

check_service() {
  local key="$1" other="$2" db="clingrove_$1" other_db="clingrove_$2"
  local owner="${key}_owner" app="${key}_app" platform="${key}_platform" role out

  # a. app connects to its own database
  expect_connect "$app" "$db"

  # b. none of the three roles can connect to another service's database
  for role in "$app" "$owner" "$platform"; do
    expect_no_connect "$role" "$other_db"
  done

  # b2. catalog check: no CONNECT privilege on any other service database (or keycloak),
  #     so a grant on a database other than the next key is caught too.
  for role in "$app" "$owner" "$platform"; do
    out="$(psql_as "$app" "$db" "SELECT string_agg(datname, ',' ORDER BY datname) FROM pg_database
      WHERE (datname LIKE 'clingrove\_%' OR datname = 'keycloak') AND datname <> '$db'
        AND has_database_privilege('$role', datname, 'CONNECT');")"
    if [[ -z "$out" ]]; then
      pass "no CONNECT on other service DBs  role=$role db=$db"
    else
      fail "no CONNECT on other service DBs  role=$role db=$db (has CONNECT on: $out)"
    fi
  done

  # c. role attributes (pg_roles is readable by any role; queried as the app role)
  for role in "$owner" "$app" "$platform"; do
    out="$(psql_as "$app" "$db" "SELECT rolbypassrls OR rolsuper OR rolcreatedb OR rolcreaterole
      FROM pg_roles WHERE rolname = '$role';")"
    if [[ "$out" == "f" ]]; then
      pass "no bypassrls/super/createdb/createrole  role=$role db=$db"
    else
      fail "no bypassrls/super/createdb/createrole  role=$role db=$db (got: ${out:-role missing})"
    fi
  done

  # d. app cannot create tables
  if out="$(psql_as "$app" "$db" "CREATE TABLE iso_app_probe(i int);")"; then
    psql_as "$app" "$db" "DROP TABLE IF EXISTS iso_app_probe;" >/dev/null
    fail "CREATE TABLE refused   role=$app db=$db (table was created)"
  elif [[ "$out" == *"permission denied for schema public"* ]]; then
    pass "CREATE TABLE refused   role=$app db=$db"
  else
    fail "CREATE TABLE refused   role=$app db=$db (unexpected error: $out)"
  fi

  # e. owner's table: app gets DML via default privileges, platform gets nothing
  PROBES+=("$key")
  if ! out="$(psql_as "$owner" "$db" "CREATE TABLE iso_probe(i int);")"; then
    fail "CREATE TABLE allowed   role=$owner db=$db ($out)"
    return
  fi
  pass "CREATE TABLE allowed   role=$owner db=$db"

  if out="$(psql_as "$app" "$db" "INSERT INTO iso_probe VALUES (1); SELECT count(*) FROM iso_probe;")" \
      && [[ "$out" == "1" ]]; then
    pass "INSERT+SELECT allowed  role=$app db=$db table=iso_probe"
  else
    fail "INSERT+SELECT allowed  role=$app db=$db table=iso_probe ($out)"
  fi

  if out="$(psql_as "$platform" "$db" "SELECT count(*) FROM iso_probe;")"; then
    fail "SELECT refused         role=$platform db=$db table=iso_probe (select succeeded)"
  elif [[ "$out" == *"permission denied for table iso_probe"* ]]; then
    pass "SELECT refused         role=$platform db=$db table=iso_probe"
  else
    fail "SELECT refused         role=$platform db=$db table=iso_probe (unexpected error: $out)"
  fi
}

# Registry login (CLG-114, db/extra-roles.txt): connects only to clingrove_tenant_admin,
# is refused by every other service database and keycloak, and is no superuser/bypassrls.
check_registry() {
  local role="tenant_admin_registry" db="clingrove_tenant_admin" key out
  expect_connect "$role" "$db"
  for key in "${SERVICES[@]}"; do
    [[ "clingrove_$key" == "$db" ]] && continue
    expect_no_connect "$role" "clingrove_$key"
  done
  expect_no_connect "$role" keycloak
  out="$(psql_as "$role" "$db" "SELECT rolsuper OR rolbypassrls FROM pg_roles WHERE rolname = '$role';")"
  if [[ "$out" == "f" ]]; then
    pass "rolsuper=false rolbypassrls=false  role=$role"
  else
    fail "rolsuper=false rolbypassrls=false  role=$role (got: ${out:-role missing})"
  fi
}

# tenant-admin keys (CLG-114): secrets/<key> must base64-decode to exactly 32 bytes.
# Only the byte count is printed, never the value.
check_keys() {
  local name n
  for name in tenant_admin_field_key tenant_admin_blind_key; do
    if [[ ! -s "secrets/$name" ]]; then
      fail "key is 32 bytes base64  secrets/$name (missing; run make init)"
      continue
    fi
    n="$(tr -d '\r\n' < "secrets/$name" | base64 -d 2>/dev/null | wc -c | tr -d '[:space:]')"
    if [[ "$n" == "32" ]]; then
      pass "key is 32 bytes base64  secrets/$name"
    else
      fail "key is 32 bytes base64  secrets/$name (decoded to ${n:-0} bytes)"
    fi
  done
}

main() {
  if [[ -z "$(docker compose ps -q --status running postgres 2>/dev/null)" ]]; then
    echo "postgres is not running; start it first with: make up" >&2
    exit 1
  fi
  read_services
  local n=${#SERVICES[@]} i
  if [[ $n -lt 2 ]]; then
    echo "need at least 2 services in $SERVICES_FILE" >&2
    exit 1
  fi
  for ((i = 0; i < n; i++)); do
    check_service "${SERVICES[$i]}" "${SERVICES[$(((i + 1) % n))]}"
  done

  # Keycloak is isolated from the service databases too.
  expect_no_connect keycloak clingrove_patient

  check_registry
  check_keys

  echo "db-isolation: $PASSED passed, $FAILED failed"
  [[ $FAILED -eq 0 ]]
}

main "$@"
