#!/usr/bin/env bash
# Service-to-service smoke test (CLG-218): what patient does when it calls clingrove-ocr,
# run from a throwaway curl container on the compose network (so the addresses are the
# ones the services use inside Docker):
#
#   a. client_credentials token for clingrove-patient from KC_TOKEN_URI;
#   b. the token's iss equals KC_ISSUER_URI (what the services compare it with);
#   c. POST http://clingrove-ocr:8080/read with the token and an empty body: 401 means
#      clingrove-ocr rejects service tokens; any other status passes.
#
# KC_TOKEN_URI and KC_ISSUER_URI come from the x-keycloak-env block of compose.yml; set
# either in the environment to override it (KC_TOKEN_URI= make smoke-s2s shows step a fail).
# The client secret and the token go to curl on stdin, never in argv or output.
# Usage: make smoke-s2s   (needs make up-apps with clingrove-ocr in APPS_SERVICES)
#
# Stack mode (CLG-253): scripts/smoke-s2s.sh --stack runs the same checks against the local
# Swarm stack (make stack-up-local; make stack-smoke-local runs it). The Swarm network is
# also clingrove_internal (attachable in stack/stack.local.yml); KC_TOKEN_URI comes from the
# x-keycloak-env block of stack/stack.yml and KC_ISSUER_URI is AUTH_URL from
# stack/env/local.env plus /realms/clingrove. Without --stack nothing changes.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_DIR"

NETWORK="clingrove_internal"
CURL_IMAGE="curlimages/curl:8.17.0"
OCR_URL="http://clingrove-ocr:8080/read"
CLIENT_ID="clingrove-patient"
SECRET_FILE="secrets/kc_patient_client_secret"
# Git Bash would turn /dev/null in the container's arguments into a Windows path.
export MSYS_NO_PATHCONV=1

MODE=compose
case "${1:-}" in
  "") ;;
  --stack) MODE=stack ;;
  *) echo "usage: scripts/smoke-s2s.sh [--stack]" >&2; exit 1 ;;
esac

pass() { echo "smoke-s2s: PASS $*"; }
fail() { echo "smoke-s2s: FAIL $*" >&2; exit 1; }

# Value of KEY in the x-keycloak-env block of compose.yml.
compose_kc() {
  tr -d '\r' < compose.yml |
    awk -v k="$1" '/^x-keycloak-env:/ {b=1; next} b && /^[^ ]/ {b=0} b && $1 == k":" {print $2; exit}'
}
if [[ "$MODE" == stack ]]; then
  # Value of KEY in the x-keycloak-env block of stack/stack.yml; AUTH_URL from the local env.
  stack_kc() {
    tr -d '\r' < stack/stack.yml |
      awk -v k="$1" '/^x-keycloak-env:/ {b=1; next} b && /^[^ ]/ {b=0} b && $1 == k":" {print $2; exit}'
  }
  auth_url="$(tr -d '\r' < stack/env/local.env | sed -n 's/^AUTH_URL=//p' | tail -n 1)"
  KC_TOKEN_URI="${KC_TOKEN_URI-$(stack_kc KC_TOKEN_URI)}"
  KC_ISSUER_URI="${KC_ISSUER_URI-${auth_url:+$auth_url/realms/clingrove}}"
else
  KC_TOKEN_URI="${KC_TOKEN_URI-$(compose_kc KC_TOKEN_URI)}"
  KC_ISSUER_URI="${KC_ISSUER_URI-$(compose_kc KC_ISSUER_URI)}"
fi

command -v jq >/dev/null || fail "jq is not installed"
[[ -s "$SECRET_FILE" ]] || fail "$SECRET_FILE missing (run: make init)"
if [[ "$MODE" == stack ]]; then
  replicas="$(docker service ls --filter name=clingrove_clingrove-ocr --format '{{.Name}} {{.Replicas}}' 2>/dev/null |
    awk '$1 == "clingrove_clingrove-ocr" {print $2}')"
  [[ "$replicas" =~ ^([0-9]+)/([0-9]+) && "${BASH_REMATCH[1]}" == "${BASH_REMATCH[2]}" && "${BASH_REMATCH[1]}" != 0 ]] ||
    fail "clingrove-ocr is not running in the stack (make stack-up-local)"
else
  [[ -n "$(docker compose --profile apps ps -q --status running clingrove-ocr 2>/dev/null)" ]] ||
    fail "clingrove-ocr is not running (make up-apps APPS_SERVICES=\"... clingrove-ocr\")"
fi

curl_net() { docker run --rm -i --network "$NETWORK" "$CURL_IMAGE" "$@"; }

# a. Service token (client credentials), as patient gets it.
secret="$(cat "$SECRET_FILE")"
secret="${secret%$'\n'}"
token_json=""
if [[ -n "$KC_TOKEN_URI" ]]; then
  token_json="$(printf '%s' "$secret" | curl_net -sS --max-time 15 \
      --data-urlencode "grant_type=client_credentials" \
      --data-urlencode "client_id=$CLIENT_ID" \
      --data-urlencode "client_secret@-" \
      "$KC_TOKEN_URI" 2>/dev/null)" || true
fi
token="$(jq -r '.access_token // empty' <<<"$token_json" 2>/dev/null || true)"
[[ -n "$token" ]] || fail "a. token-uri: cannot get service token (KC_TOKEN_URI=${KC_TOKEN_URI:-<unset>})"
pass "a. service token for $CLIENT_ID from $KC_TOKEN_URI"

# b. Issuer: decode the JWT payload (base64url) and compare iss.
payload="$(cut -d. -f2 <<<"$token" | tr '_-' '/+')"
while (( ${#payload} % 4 )); do payload+="="; done
iss="$(base64 -d <<<"$payload" 2>/dev/null | jq -r '.iss // empty' 2>/dev/null || true)"
[[ "$iss" == "$KC_ISSUER_URI" ]] ||
  fail "b. issuer: token iss '${iss:-<none>}' != KC_ISSUER_URI '$KC_ISSUER_URI'"
pass "b. token iss = $KC_ISSUER_URI"

# c. clingrove-ocr accepts the service token (any status but 401 passes).
status="$(printf 'Authorization: Bearer %s\n' "$token" | curl_net -s --max-time 15 \
    -o /dev/null -w '%{http_code}' -X POST -H @- --data '' "$OCR_URL" || true)"
case "$status" in
  401) fail "c. ocr rejects service tokens (jwk-set-uri / train)" ;;
  000|"") fail "c. clingrove-ocr unreachable at $OCR_URL" ;;
esac
pass "c. $OCR_URL accepted the service token (HTTP $status)"

echo "smoke-s2s: all checks passed"
