#!/usr/bin/env bash
# Keycloak smoke test (CLG-80): proves Keycloak keeps its data in PostgreSQL.
#
# From the host, against http://127.0.0.1:8180, with bash + curl + jq:
#   1. wait (max 120 s) until the keycloak container is healthy;
#   2. get an admin token (master realm, client admin-cli, user kcadmin, password from
#      secrets/kc_admin);
#   3. create realm 'smoke-test' and verify it exists;
#   4. docker compose restart keycloak, wait healthy, get a new token and verify that
#      'smoke-test' still exists;
#   5. delete 'smoke-test' (an exit trap also deletes it if a step fails).
#
# The password goes to curl on stdin and the token through a mode-600 header file, so
# neither appears in argv or output.
# Usage: make test-keycloak   (postgres and keycloak must be running: make up)
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_DIR"

KC_URL="http://127.0.0.1:8180"
REALM="smoke-test"
WAIT_SECONDS=120

WORK_DIR="$(mktemp -d)"
chmod 700 "$WORK_DIR"
AUTH_HEADER="$WORK_DIR/auth-header"
REALM_CREATED=0

log() { echo "keycloak-smoke: $*"; }
die() { echo "keycloak-smoke: FAIL $*" >&2; exit 1; }

wait_healthy() {
  local cid status deadline=$((SECONDS + WAIT_SECONDS))
  cid="$(docker compose ps -q keycloak)"
  [[ -n "$cid" ]] || die "keycloak container is not running (start it with: make up)"
  while :; do
    status="$(docker inspect -f '{{.State.Health.Status}}' "$cid" 2>/dev/null | tr -d '\r')"
    [[ "$status" == "healthy" ]] && { log "keycloak is healthy"; return 0; }
    ((SECONDS < deadline)) || die "keycloak not healthy after ${WAIT_SECONDS}s (status: ${status:-unknown})"
    sleep 3
  done
}

get_token() {
  local password token
  password="$(cat secrets/kc_admin)"
  password="${password%$'\n'}"
  token="$(printf '%s' "$password" | curl -sS -f \
      --data-urlencode "grant_type=password" \
      --data-urlencode "client_id=admin-cli" \
      --data-urlencode "username=kcadmin" \
      --data-urlencode "password@-" \
      "$KC_URL/realms/master/protocol/openid-connect/token" |
    jq -r '.access_token // empty' | tr -d '\r')" || die "admin token request failed"
  [[ -n "$token" ]] || die "no access_token in token response"
  (umask 077 && printf 'Authorization: Bearer %s\n' "$token" >"$AUTH_HEADER")
  log "got admin token"
}

# admin <method> <path> [json-body]: prints the HTTP status code only.
admin() {
  local method="$1" path="$2" body="${3:-}"
  local args=(-sS -o /dev/null -w '%{http_code}' -X "$method" -H "@$AUTH_HEADER")
  [[ -n "$body" ]] && args+=(-H 'Content-Type: application/json' --data "$body")
  curl "${args[@]}" "$KC_URL/admin$path" | tr -d '\r'
}

realm_status() { admin GET "/realms/$REALM"; }

cleanup() {
  local rc=$?
  if ((REALM_CREATED)) && [[ -s "$AUTH_HEADER" ]]; then
    local code
    code="$(admin DELETE "/realms/$REALM" 2>/dev/null || true)"
    if [[ "$code" == "204" ]]; then
      log "deleted realm '$REALM'"
    else
      echo "keycloak-smoke: WARN could not delete realm '$REALM' (HTTP ${code:-none})" >&2
      rc=1
    fi
  fi
  rm -rf "$WORK_DIR"
  exit "$rc"
}
trap cleanup EXIT

command -v jq >/dev/null || die "jq is not installed"
command -v curl >/dev/null || die "curl is not installed"
[[ -r secrets/kc_admin ]] || die "secrets/kc_admin missing (run: make init)"

wait_healthy
get_token

# Leftover from an aborted run: remove it so the create below is a real test.
if [[ "$(realm_status)" == "200" ]]; then
  log "removing leftover realm '$REALM'"
  [[ "$(admin DELETE "/realms/$REALM")" == "204" ]] || die "could not delete leftover realm"
fi

code="$(admin POST /realms "{\"realm\":\"$REALM\",\"enabled\":true}")"
[[ "$code" == "201" ]] || die "create realm '$REALM' returned HTTP $code"
REALM_CREATED=1
log "created realm '$REALM'"
[[ "$(realm_status)" == "200" ]] || die "realm '$REALM' not found after create"
log "PASS realm '$REALM' exists"

log "restarting keycloak"
docker compose restart keycloak >/dev/null
wait_healthy
get_token
[[ "$(realm_status)" == "200" ]] || die "realm '$REALM' lost after restart (data not in PostgreSQL?)"
log "PASS realm '$REALM' survived the restart (stored in PostgreSQL)"
