#!/usr/bin/env bash
# Mailpit test (CLG-95): Keycloak sends realm email through Mailpit in dev (K11).
#
#   1. Mailpit API answers on http://127.0.0.1:8025;
#   2. earlier messages to doctor.a@dev.local are deleted from Mailpit;
#   3. the Keycloak admin API sends execute-actions-email (UPDATE_PASSWORD) to
#      doctor.a@dev.local;
#   4. the Mailpit API is polled until exactly one message to doctor.a@dev.local arrives.
#
# The message is left in Mailpit so it can be checked at http://127.0.0.1:8025.
# The password goes to curl on stdin and the token through a mode-600 header file, so
# neither appears in argv or output.
# Usage: make test-mailpit   (stack must be running: make up)
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_DIR"

KC_URL="http://127.0.0.1:8180"
MP_URL="http://127.0.0.1:8025"
REALM="clingrove"
RCPT="doctor.a@dev.local"
QUERY="to:$RCPT"
TIMEOUT_S=30

WORK_DIR="$(mktemp -d)"
chmod 700 "$WORK_DIR"
AUTH_HEADER="$WORK_DIR/auth-header"
trap 'rm -rf "$WORK_DIR"' EXIT

log() { echo "mailpit: $*"; }
die() { echo "mailpit: FAIL $*" >&2; exit 1; }

command -v jq >/dev/null || die "jq is not installed"
command -v curl >/dev/null || die "curl is not installed"
[[ -r secrets/kc_admin ]] || die "secrets/kc_admin missing (run: make init)"
for svc in keycloak mailpit; do
  [[ -n "$(docker compose ps -q --status running "$svc" 2>/dev/null)" ]] ||
    die "$svc is not running (start the stack with: make up)"
done

curl -sS -f -o /dev/null "$MP_URL/api/v1/info" || die "Mailpit API $MP_URL not reachable"
log "PASS Mailpit API reachable at $MP_URL"

curl -sS -f -o /dev/null -X DELETE -G --data-urlencode "query=$QUERY" "$MP_URL/api/v1/search" ||
  die "could not delete earlier messages to $RCPT"

password="$(cat secrets/kc_admin)"
password="${password%$'\n'}"
token="$(printf '%s' "$password" | curl -sS -f \
    --data-urlencode "grant_type=password" \
    --data-urlencode "client_id=admin-cli" \
    --data-urlencode "username=kcadmin" \
    --data-urlencode "password@-" \
    "$KC_URL/realms/master/protocol/openid-connect/token" |
  jq -r '.access_token // empty' | tr -d '\r')" || die "admin token request failed"
unset password
[[ -n "$token" ]] || die "no access_token in token response"
(umask 077 && printf 'Authorization: Bearer %s\n' "$token" >"$AUTH_HEADER")
unset token

user_id="$(curl -sS -f -H "@$AUTH_HEADER" -G \
    --data-urlencode "username=$RCPT" --data-urlencode "exact=true" \
    "$KC_URL/admin/realms/$REALM/users" | jq -r '.[0].id // empty' | tr -d '\r')" ||
  die "user lookup for $RCPT failed"
[[ -n "$user_id" ]] || die "user $RCPT not found in realm $REALM (run: make kc-apply)"

code="$(curl -sS -o "$WORK_DIR/exec.out" -w '%{http_code}' -X PUT -H "@$AUTH_HEADER" \
    -H 'Content-Type: application/json' -d '["UPDATE_PASSWORD"]' \
    "$KC_URL/admin/realms/$REALM/users/$user_id/execute-actions-email" | tr -d '\r')"
if [[ "$code" != "204" ]]; then
  head -c 400 "$WORK_DIR/exec.out" >&2; echo >&2
  die "execute-actions-email returned HTTP $code"
fi
log "PASS execute-actions-email (UPDATE_PASSWORD) sent for $RCPT"

count=0
for ((i = 0; i < TIMEOUT_S; i++)); do
  count="$(curl -sS -f -G --data-urlencode "query=$QUERY" "$MP_URL/api/v1/search" |
    jq -r '.messages_count // 0' | tr -d '\r')" || count=0
  ((count >= 1)) && break
  sleep 1
done
[[ "$count" == "1" ]] || die "want 1 message to $RCPT in Mailpit after ${TIMEOUT_S}s, got $count"
subject="$(curl -sS -f -G --data-urlencode "query=$QUERY" "$MP_URL/api/v1/search" |
  jq -r '.messages[0].Subject' | tr -d '\r')"
log "PASS 1 message to $RCPT in Mailpit (subject: $subject); see $MP_URL"
