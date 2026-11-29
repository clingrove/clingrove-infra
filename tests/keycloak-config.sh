#!/usr/bin/env bash
# keycloak-config test (CLG-88): the realm is applied by keycloak-config-cli.
#
#   1. make kc-apply twice; both runs must exit 0 (idempotent);
#   2. realm 'clingrove' exists (Admin REST API from the host, http://127.0.0.1:8180);
#   3. a container on the internal network can GET
#      http://keycloak:8080/realms/clingrove/protocol/openid-connect/certs (JWKS with keys);
#   4. the discovery document reports iss=http://127.0.0.1:8180/realms/clingrove, also when
#      fetched over the backchannel http://keycloak:8080 (fixed hostname + dynamic backchannel).
#
# The password goes to curl on stdin and the token through a mode-600 header file, so
# neither appears in argv or output.
# Usage: make test-keycloak-config   (stack must be running: make up)
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_DIR"

KC_URL="http://127.0.0.1:8180"
REALM="clingrove"
ISSUER="$KC_URL/realms/$REALM"
CURL_IMAGE="curlimages/curl:8.17.0"
NETWORK="clingrove_internal"

WORK_DIR="$(mktemp -d)"
chmod 700 "$WORK_DIR"
AUTH_HEADER="$WORK_DIR/auth-header"
trap 'rm -rf "$WORK_DIR"' EXIT

log() { echo "keycloak-config: $*"; }
die() { echo "keycloak-config: FAIL $*" >&2; exit 1; }

command -v jq >/dev/null || die "jq is not installed"
command -v curl >/dev/null || die "curl is not installed"
[[ -r secrets/kc_admin ]] || die "secrets/kc_admin missing (run: make init)"
[[ -n "$(docker compose ps -q --status running keycloak 2>/dev/null)" ]] ||
  die "keycloak is not running (start the stack with: make up)"

for run in 1 2; do
  log "kc-apply run $run"
  make --no-print-directory kc-apply >"$WORK_DIR/apply-$run.log" 2>&1 || {
    tail -n 40 "$WORK_DIR/apply-$run.log" >&2
    die "kc-apply run $run exited non-zero"
  }
  log "PASS kc-apply run $run exited 0"
done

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

code="$(curl -sS -o /dev/null -w '%{http_code}' -H "@$AUTH_HEADER" "$KC_URL/admin/realms/$REALM" | tr -d '\r')"
[[ "$code" == "200" ]] || die "realm '$REALM' not found via admin API (HTTP $code)"
log "PASS realm '$REALM' exists"

# MSYS_NO_PATHCONV: keep Git Bash on Windows from rewriting the URL paths.
jwks="$(MSYS_NO_PATHCONV=1 docker run --rm --network "$NETWORK" "$CURL_IMAGE" -sS -f \
  "http://keycloak:8080/realms/$REALM/protocol/openid-connect/certs")" ||
  die "GET http://keycloak:8080/realms/$REALM/protocol/openid-connect/certs failed from $NETWORK"
nkeys="$(printf '%s' "$jwks" | jq '.keys | length' | tr -d '\r')"
((nkeys > 0)) || die "JWKS from keycloak:8080 has no keys"
log "PASS internal network GET keycloak:8080 certs ($nkeys keys)"

iss_host="$(curl -sS -f "$ISSUER/.well-known/openid-configuration" | jq -r .issuer | tr -d '\r')"
iss_internal="$(MSYS_NO_PATHCONV=1 docker run --rm --network "$NETWORK" "$CURL_IMAGE" -sS -f \
  "http://keycloak:8080/realms/$REALM/.well-known/openid-configuration" | jq -r .issuer | tr -d '\r')"
[[ "$iss_host" == "$ISSUER" ]] || die "issuer from host is '$iss_host', want '$ISSUER'"
[[ "$iss_internal" == "$ISSUER" ]] || die "issuer from keycloak:8080 is '$iss_internal', want '$ISSUER'"
log "PASS issuer is $ISSUER from host and internal network"
