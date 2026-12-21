#!/usr/bin/env bash
# Create the local Super User in the local Swarm stack's Keycloak (CLG-253). The released
# realm (realm/base) has no users, so the platform app has nobody to log in with.
# make stack-super-user-local runs it.
#
#   scripts/stack/create-super-user-local.sh
#
# User super.local, email super.local@example.test, first name Super, last name Local, realm
# role SUPER_USER, no org_id, password from secrets/kc_dev_user_password (not temporary). At
# the first login Keycloak asks to set up an authenticator app (MFA for SUPER_USER).
# Only against http://127.0.0.1:8180 (the local stack). Running it again changes nothing: an
# existing user is checked, never changed (its password is not reset).
# Passwords go to curl on stdin and the token through a mode-600 header file: neither
# appears in argv or output.
set -euo pipefail

cd "$(dirname "$0")/../.."
# shellcheck source=scripts/stack/lib.sh
. scripts/stack/lib.sh

case "${1:-}" in
  "") ;;
  -h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "unknown argument: $1" >&2; exit 1 ;;
esac

KC_URL=http://127.0.0.1:8180
REALM=clingrove
USERNAME=super.local
EMAIL=super.local@example.test
FIRST=Super
LAST=Local
ROLE=SUPER_USER
ADMIN_FILE=secrets/kc_admin
PASSWORD_FILE=secrets/kc_dev_user_password

log() { echo "stack-super-user-local: $*"; }
die() { echo "stack-super-user-local: FAIL $*" >&2; exit 1; }

command -v jq >/dev/null || die "jq is not installed"
command -v curl >/dev/null || die "curl is not installed"
[ -s "$ADMIN_FILE" ] || die "$ADMIN_FILE missing (run: make init)"
[ -s "$PASSWORD_FILE" ] || die "$PASSWORD_FILE missing (run: make init)"
[ -n "$(docker ps -q --filter label=com.docker.swarm.service.name=clingrove_keycloak 2>/dev/null)" ] ||
  die "the local stack's keycloak is not running (make stack-up-local)"

WORK_DIR="$(mktemp -d)"
chmod 700 "$WORK_DIR"
AUTH_HEADER="$WORK_DIR/auth-header"
trap 'rm -rf "$WORK_DIR"' EXIT

# Admin token for kcadmin (master realm); the password goes on stdin.
status="$(tr -d '\r\n' < "$ADMIN_FILE" | curl -sS -o "$WORK_DIR/token.json" -w '%{http_code}' \
    --data-urlencode "grant_type=password" \
    --data-urlencode "client_id=admin-cli" \
    --data-urlencode "username=kcadmin" \
    --data-urlencode "password@-" \
    "$KC_URL/realms/master/protocol/openid-connect/token")" || die "admin token request to $KC_URL failed"
[ "$status" = "200" ] || die "admin token request returned HTTP $status"
(umask 077 && jq -r '"Authorization: Bearer " + .access_token' "$WORK_DIR/token.json" > "$AUTH_HEADER")
rm -f "$WORK_DIR/token.json"

BASE="$KC_URL/admin/realms/$REALM"
get() { curl -sS -f -H "@$AUTH_HEADER" "$BASE/$1" | tr -d '\r' || die "GET $1 failed"; }
# send <POST|PUT> <path>: JSON body on stdin.
send() {
  curl -sS -f -o /dev/null -X "$1" -H "@$AUTH_HEADER" -H 'Content-Type: application/json' \
    --data-binary @- "$BASE/$2" || die "$1 $2 failed"
}

role_json="$(get "roles/$ROLE")"
[ -n "$(jq -r '.id // empty' <<<"$role_json")" ] || die "realm role $ROLE not found (did keycloak-config run?)"

user_id="$(get "users?username=$USERNAME&exact=true" | jq -r 'first.id // empty')"
if [ -z "$user_id" ]; then
  jq -nc --arg u "$USERNAME" --arg e "$EMAIL" --arg f "$FIRST" --arg l "$LAST" \
    '{username: $u, email: $e, emailVerified: true, enabled: true, firstName: $f, lastName: $l}' |
    send POST users
  user_id="$(get "users?username=$USERNAME&exact=true" | jq -r 'first.id // empty')"
  [ -n "$user_id" ] || die "user $USERNAME not found after create"
  # Password: jq reads the file itself, the JSON goes to curl on stdin.
  jq -nc --rawfile p "$PASSWORD_FILE" '{type: "password", temporary: false, value: ($p | sub("[\r\n]+$"; ""))}' |
    send PUT "users/$user_id/reset-password"
  jq -c '[{id, name}]' <<<"$role_json" | send POST "users/$user_id/role-mappings/realm"
  log "created $USERNAME ($EMAIL) with role $ROLE"
else
  log "$USERNAME exists; checking it (nothing is changed)"
fi

# Check the user as it is now, whether new or existing.
user="$(get "users/$user_id")"
problems=()
[ "$(jq -r '.email' <<<"$user")" = "$EMAIL" ] || problems+=("email is not $EMAIL")
[ "$(jq -r '.firstName' <<<"$user")" = "$FIRST" ] || problems+=("first name is not $FIRST")
[ "$(jq -r '.lastName' <<<"$user")" = "$LAST" ] || problems+=("last name is not $LAST")
[ "$(jq -r '.enabled' <<<"$user")" = "true" ] || problems+=("user is disabled")
[ -z "$(jq -r '.attributes.org_id // empty | .[]?' <<<"$user")" ] || problems+=("user has an org_id")
get "users/$user_id/role-mappings/realm" | jq -e --arg r "$ROLE" 'any(.[]; .name == $r)' >/dev/null ||
  problems+=("role $ROLE is not mapped")
if [ "${#problems[@]}" -gt 0 ]; then
  die "$USERNAME: $(IFS=';'; echo "${problems[*]}") (fix it in the admin console, or make stack-reset-local)"
fi
log "PASS $USERNAME: $EMAIL, $FIRST $LAST, role $ROLE, no org_id"
log "log in at http://platform.localhost:8080 with $EMAIL and the password in $PASSWORD_FILE"
