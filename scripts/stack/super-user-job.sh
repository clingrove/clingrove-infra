#!/usr/bin/env bash
# Runs inside the one-off service of scripts/stack/create-super-user.sh (CLG-267), not by hand.
#
# Input: /run/secrets/input, JSON {mode: create|resend, email, first, last}; the password of
# kcadmin in /run/secrets/kc_admin. Its output goes to the service log: no email address, no
# password and no token in it. The password goes to curl on stdin and the token through a
# mode-600 header file.
set -euo pipefail

INPUT=/run/secrets/input
BASE=$KC_URL/admin/realms/clingrove
ROLE=SUPER_USER
# As the invites of tenant-admin: 72 hours.
LIFESPAN=259200

say() { echo "super-user: $*"; }
die() { echo "super-user: FAIL $*" >&2; exit 1; }

W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
umask 077

status=$(tr -d '\r\n' <"$CLINGROVE_KC_ADMIN_PASSWORD_FILE" | curl -sS --max-time 30 -o "$W/token.json" -w '%{http_code}' \
  --data-urlencode grant_type=password --data-urlencode client_id=admin-cli --data-urlencode username=kcadmin \
  --data-urlencode password@- "$KC_URL/realms/master/protocol/openid-connect/token") || die "Keycloak does not answer at $KC_URL"
[ "$status" = 200 ] || die "Keycloak refused the login of kcadmin (HTTP $status): is the secret kc_admin its password?"
jq -r '"Authorization: Bearer " + .access_token' "$W/token.json" >"$W/header"
rm -f "$W/token.json"

# api <method> <path> [curl args...]: sets STATUS; the answer is in $W/body.
api() {
  local method=$1 path=$2
  shift 2
  STATUS=$(curl -sS --max-time 90 -o "$W/body" -w '%{http_code}' -X "$method" -H "@$W/header" \
    -H 'Content-Type: application/json' "$@" "$BASE/$path") || STATUS=000
}
# get <path>: the JSON on stdout.
get() {
  api GET "$1"
  [ "$STATUS" = 200 ] || die "GET ${1%%\?*} returned HTTP $STATUS"
  cat "$W/body"
}
# reason: Keycloak's error text of the last answer.
reason() { jq -r '[.. | objects | .errorMessage // .error_description // .error | strings] | unique | join("; ")' "$W/body" 2>/dev/null || true; }

mode=$(jq -r .mode "$INPUT")
query=$(jq -r '.email | @uri' "$INPUT")

# By email and by username: tenant-admin uses the email as username too.
id=$(get "users?email=$query&exact=true" | jq -r '.[0].id // empty')
[ -n "$id" ] || id=$(get "users?username=$query&exact=true" | jq -r '.[0].id // empty')

if [ -n "$id" ]; then
  [ "$mode" = resend ] || say "a user with this email exists already: nothing was changed"
  get "users/$id" >"$W/user.json"
  problems=()
  get "users/$id/role-mappings/realm" | jq -e --arg r "$ROLE" 'any(.[]; .name == $r)' >/dev/null || problems+=("no role $ROLE")
  jq -e '(.attributes.org_id // []) | length == 0' "$W/user.json" >/dev/null || problems+=("belongs to an organisation (org_id)")
  jq -e '.enabled' "$W/user.json" >/dev/null || problems+=("disabled")
  [ "${#problems[@]}" -eq 0 ] ||
    die "this user is not a working Super User: $(printf '%s, ' "${problems[@]}" | sed 's/, $//'). No link was sent; look at the user in the admin console"
  # What is still missing: a password, an authenticator or both.
  actions=$(get "users/$id/credentials" | jq -c '[.[].type] as $have
    | [["password", "UPDATE_PASSWORD"], ["otp", "CONFIGURE_TOTP"]] | map(select(.[0] as $t | $have | index($t) | not) | .[1])')
  if [ "$actions" = "[]" ]; then
    say "the setup is finished (password and authenticator): no link is needed and none was sent"
    exit 0
  fi
  if [ "$mode" = create ]; then
    say "the setup is NOT finished (still to do: $(jq -r 'join(", ")' <<<"$actions")). For a new link, run this again with --resend and the email"
    exit 0
  fi
else
  [ "$mode" = create ] || die "there is no user with this email: nothing was sent"
  get "roles/$ROLE" | jq -c '[{id, name}]' >"$W/role.json"
  # emailVerified stays false: opening the link sets it.
  jq -c '{username: .email, email, firstName: .first, lastName: .last, enabled: true, emailVerified: false}' "$INPUT" >"$W/new.json"
  api POST users --data-binary "@$W/new.json"
  [ "$STATUS" = 201 ] || die "Keycloak did not create the user (HTTP $STATUS): $(reason)"
  id=$(get "users?username=$query&exact=true" | jq -r '.[0].id // empty')
  [ -n "$id" ] || die "the user was created but cannot be found"
  api POST "users/$id/role-mappings/realm" --data-binary "@$W/role.json"
  if [ "$STATUS" != 204 ]; then
    role_status=$STATUS
    api DELETE "users/$id"
    [ "$STATUS" = 204 ] || die "the user has no role $ROLE (HTTP $role_status) and could not be deleted again (HTTP $STATUS): delete it in the admin console"
    die "Keycloak did not give the role $ROLE (HTTP $role_status); the new user was deleted again"
  fi
  say "created the user with role $ROLE, no org_id and no password"
  actions='["UPDATE_PASSWORD","CONFIGURE_TOTP"]'
fi

# With the platform app as client, the last page links to it.
app=$(get "clients?clientId=clingrove-platform" | jq -r '.[0].redirectUris[0] // empty | sub("\\*$"; "")')
[ -n "$app" ] || die "the client clingrove-platform has no address: no email was sent"
api PUT "users/$id/execute-actions-email?lifespan=$LIFESPAN&client_id=clingrove-platform&redirect_uri=$(jq -rn --arg a "$app" '$a | @uri')" \
  --data-binary "$actions"
case "$STATUS" in
  200|204) say "PASS Keycloak handed the email to the mail server; its link is valid for 72 hours" ;;
  *) die "THE EMAIL WAS NOT SENT (HTTP $STATUS: $(reason)). The user exists. Check the SMTP settings (docker service logs clingrove_keycloak), then run this again with --resend and the email" ;;
esac
