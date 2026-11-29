#!/usr/bin/env bash
# Apps smoke test (CLG-100): gateway -> echo-stub with a real Keycloak token.
#
#   1. get a doctor.a@dev.local access token from clingrove-dev-cli (Keycloak 127.0.0.1:8180);
#   2. GET http://127.0.0.1:8080/api/v1/echo/me through the gateway -> 200 with orgId of org A;
#   3. echo-stub publishes no host port (reachable only on the internal network).
#
# The password goes to curl on stdin and the token through a mode-600 header file, so
# neither appears in argv or output.
# Usage: make test-apps   (stack must be running: make up-apps)
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_DIR"

KC_URL="http://127.0.0.1:8180"
GATEWAY_URL="http://127.0.0.1:8080"
ORG_A="3f6c2a1e-8b4d-4e7a-9c15-2d8e6f0a4b71"

WORK_DIR="$(mktemp -d)"
chmod 700 "$WORK_DIR"
AUTH_HEADER="$WORK_DIR/auth-header"
trap 'rm -rf "$WORK_DIR"' EXIT

log() { echo "apps-smoke: $*"; }
die() { echo "apps-smoke: FAIL $*" >&2; exit 1; }

command -v jq >/dev/null || die "jq is not installed"
command -v curl >/dev/null || die "curl is not installed"
[[ -r secrets/kc_dev_user_password ]] || die "secrets/kc_dev_user_password missing (run: make init)"
for s in gateway echo-stub; do
  [[ -n "$(docker compose --profile apps ps -q --status running "$s" 2>/dev/null)" ]] ||
    die "$s is not running (start it with: make up-apps)"
done

password="$(cat secrets/kc_dev_user_password)"
password="${password%$'\n'}"
status="$(printf '%s' "$password" | curl -sS -o "$WORK_DIR/token.json" -w '%{http_code}' \
    --data-urlencode "grant_type=password" \
    --data-urlencode "client_id=clingrove-dev-cli" \
    --data-urlencode "scope=openid" \
    --data-urlencode "username=doctor.a@dev.local" \
    --data-urlencode "password@-" \
    "$KC_URL/realms/clingrove/protocol/openid-connect/token" | tr -d '\r')" ||
  die "token request failed"
unset password
[[ "$status" == "200" ]] || die "token request returned HTTP $status"
token="$(jq -r '.access_token // empty' "$WORK_DIR/token.json" | tr -d '\r')"
rm -f "$WORK_DIR/token.json"
[[ -n "$token" ]] || die "no access_token in token response"
(umask 077 && printf 'Authorization: Bearer %s\n' "$token" >"$AUTH_HEADER")
unset token
log "PASS doctor.a token from clingrove-dev-cli"

code="$(curl -sS -o "$WORK_DIR/me.json" -w '%{http_code}' -H "@$AUTH_HEADER" \
  "$GATEWAY_URL/api/v1/echo/me" | tr -d '\r')" || die "GET $GATEWAY_URL/api/v1/echo/me failed"
[[ "$code" == "200" ]] || die "GET /api/v1/echo/me via gateway returned HTTP $code"
org="$(jq -r '.orgId // empty' "$WORK_DIR/me.json" | tr -d '\r')"
[[ "$org" == "$ORG_A" ]] || die "orgId is '$org', want '$ORG_A'"
log "PASS gateway -> echo-stub /api/v1/echo/me 200, orgId=$org"

ports="$(docker compose --profile apps port echo-stub 8080 2>/dev/null | tr -d '\r' || true)"
published="$(docker inspect -f '{{json .NetworkSettings.Ports}}' \
  "$(docker compose --profile apps ps -q echo-stub)" | jq '[.[]? | select(. != null) | .[]] | length' | tr -d '\r')"
[[ -z "${ports// /}" && "$published" == "0" ]] || die "echo-stub publishes a host port ($ports)"
log "PASS echo-stub has no host port"
