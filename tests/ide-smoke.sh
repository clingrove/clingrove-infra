#!/usr/bin/env bash
# IDE mode check (CLG-149): is the stack started by make up-ide wired as docs/running/ide.md says?
#
#   1. the gateway runs in IDE mode (web apps at host.docker.internal:4200/4201, timeout 10m);
#   2. every service in config/ide-services.txt is either in your IDE (gateway setting
#      http://host.docker.internal:<port from the table>, no container) or in Docker (its
#      container address, container running); a service in neither IDE= nor APPS_SERVICES
#      is skipped, since make up-ide starts it nowhere; no web-clinic / web-platform container;
#   3. make ide-env s=<service> shows no secret value (compared in memory; only the secret's
#      file name is reported) and every path it prints exists;
#   4. the admin route through the gateway answers: 2xx, 401 or 403 when tenant-admin runs,
#      503 when it is in IDE= but not started in your IDE.
#
# The password goes to curl on stdin and the token through a mode-600 header file, so
# neither appears in argv or output.
# Usage: make test-ide   (stack must be running: make up-ide IDE="...")
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_DIR"

KC_URL="http://127.0.0.1:8180"
GATEWAY_URL="http://127.0.0.1:8080"
APP_HOST="app.localhost:8080"
ADMIN_PATH="/api/v1/admin/centers"
TABLE="config/ide-services.txt"
HOST_URI="http://host.docker.internal"
# From the Makefile (same default as make up-apps); a table service outside it may have no container.
APPS_SERVICES="${APPS_SERVICES:-gateway echo-stub tenant-admin web-clinic web-platform}"

WORK_DIR="$(mktemp -d)"
chmod 700 "$WORK_DIR"
AUTH_HEADER="$WORK_DIR/auth-header"
trap 'rm -rf "$WORK_DIR"' EXIT

log() { echo "ide-smoke: $*"; }
die() { echo "ide-smoke: FAIL $*" >&2; exit 1; }

command -v jq >/dev/null || die "jq is not installed"
command -v curl >/dev/null || die "curl is not installed"
[[ -r "$TABLE" ]] || die "$TABLE is missing"
[[ -r secrets/kc_dev_user_password ]] || die "secrets/kc_dev_user_password missing (run: make init)"

running() { [[ -n "$(docker compose --profile apps ps -q --status running "$1" 2>/dev/null)" ]]; }

# --- 1. The stack is in IDE mode --------------------------------------------------------

running gateway || die "the gateway is not running; start IDE mode with: make up-ide IDE=\"<services>\""
gw_env="$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' \
  "$(docker compose --profile apps ps -q gateway)" | tr -d '\r')"
gw() { printf '%s\n' "$gw_env" | sed -n "s/^$1=//p"; }

if [[ "$(gw WEB_CLINIC_URI)" != "$HOST_URI:4200" ]]; then
  die "the stack is not in IDE mode (the gateway sends the clinic app to '$(gw WEB_CLINIC_URI)', not $HOST_URI:4200); start it with: make up-ide IDE=\"<services>\""
fi
[[ "$(gw WEB_PLATFORM_URI)" == "$HOST_URI:4201" ]] ||
  die "gateway WEB_PLATFORM_URI is '$(gw WEB_PLATFORM_URI)', want $HOST_URI:4201"
timeout="$(gw SPRING_CLOUD_GATEWAY_SERVER_WEBFLUX_HTTPCLIENT_RESPONSETIMEOUT)"
[[ "$timeout" == "10m" ]] || die "gateway response timeout is '$timeout', want 10m"
log "PASS gateway in IDE mode: web apps at $HOST_URI:4200/4201, timeout 10m"

for s in web-clinic web-platform; do
  [[ -z "$(docker compose --profile apps ps -aq "$s" 2>/dev/null)" ]] ||
    die "a $s container exists; in IDE mode the web apps run in VS Code (re-run make up-ide)"
done
log "PASS no web-clinic / web-platform container"

# --- 2. Each service of the table: in your IDE or in Docker -----------------------------

services=()
ide_services=()
declare -A PORT MGMT
while read -r name port mgmt setting _; do
  [[ -z "$name" || "$name" == \#* ]] && continue
  services+=("$name")
  PORT[$name]="$port"
  MGMT[$name]="$mgmt"
  uri="$(gw "$setting")"
  if [[ "$uri" == "$HOST_URI:"* ]]; then
    [[ "$uri" == "$HOST_URI:$port" ]] ||
      die "gateway $setting is '$uri', want $HOST_URI:$port ($TABLE)"
    [[ -z "$(docker compose --profile apps ps -aq "$name" 2>/dev/null)" ]] ||
      die "$name is in IDE= but a $name container exists; it must run in one place only (re-run make up-ide)"
    ide_services+=("$name")
    log "PASS $name in your IDE: gateway $setting=$uri, no container"
  elif [[ " $APPS_SERVICES " != *" $name "* ]]; then
    # Neither in IDE= nor in APPS_SERVICES: make up-ide starts it nowhere, nothing to check.
    log "SKIP $name: not in IDE= and not in APPS_SERVICES ($APPS_SERVICES)"
  else
    running "$name" || die "$name is not in IDE= but its container isn't running (gateway $setting='$uri')"
    log "PASS $name in Docker: gateway $setting=$uri, container running"
  fi
done < <(tr -d '\r' <"$TABLE")
[[ ${#services[@]} -gt 0 ]] || die "$TABLE lists no service"

# --- 3. make ide-env: no secret value, printed paths exist ------------------------------

for s in "${services[@]}"; do
  out="$(make --no-print-directory ide-env s="$s" 2>&1 | tr -d '\r')" || die "make ide-env s=$s failed"
  for f in secrets/*; do
    [[ -f "$f" ]] || continue
    value="$(cat "$f")"
    value="${value%$'\n'}"
    if [[ -n "$value" && "$out" == *"$value"* ]]; then
      unset value out
      die "make ide-env s=$s prints the value of secret $(basename "$f")"
    fi
  done
  unset value
  [[ "$out" == *"SERVER_PORT=${PORT[$s]}"* && "$out" == *"MANAGEMENT_SERVER_PORT=${MGMT[$s]}"* ]] ||
    die "make ide-env s=$s does not print ports ${PORT[$s]}/${MGMT[$s]} from $TABLE"
  dir="$(printf '%s\n' "$out" | sed -n 's/^CLINGROVE_SECRETS_DIR=//p')"
  [[ -n "$dir" ]] || die "make ide-env s=$s prints no CLINGROVE_SECRETS_DIR"
  [[ -d "$dir" && -r "$dir/postgres_password" ]] || die "CLINGROVE_SECRETS_DIR=$dir is not this repo's secrets/ folder"
  log "PASS make ide-env s=$s: no secret value, ports ${PORT[$s]}/${MGMT[$s]}, CLINGROVE_SECRETS_DIR exists"
done

# --- 4. The admin route answers ---------------------------------------------------------

password="$(cat secrets/kc_dev_user_password)"
password="${password%$'\n'}"
status="$(printf '%s' "$password" | curl -sS -o "$WORK_DIR/token.json" -w '%{http_code}' \
    --data-urlencode "grant_type=password" \
    --data-urlencode "client_id=clingrove-dev-cli" \
    --data-urlencode "scope=openid" \
    --data-urlencode "username=orgadmin.a@dev.local" \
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

ta_in_ide=""
for s in "${ide_services[@]}"; do [[ "$s" == "tenant-admin" ]] && ta_in_ide=1; done
if [[ -n "$ta_in_ide" ]]; then
  # Any HTTP answer on its port means tenant-admin runs in your IDE.
  if curl -s -o /dev/null --max-time 3 "http://127.0.0.1:${PORT[tenant-admin]}/"; then
    expect="up" where="in your IDE on port ${PORT[tenant-admin]}"
  else
    expect="503" where="in IDE= but not started in your IDE"
  fi
else
  expect="up" where="in Docker"
fi

code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 30 -H "@$AUTH_HEADER" -H "Host: $APP_HOST" \
  "$GATEWAY_URL$ADMIN_PATH" | tr -d '\r')" || die "GET $APP_HOST$ADMIN_PATH failed"
if [[ "$expect" == "503" ]]; then
  [[ "$code" == "503" ]] || die "GET $APP_HOST$ADMIN_PATH returned HTTP $code, want 503 (tenant-admin $where)"
else
  [[ "$code" == 2?? || "$code" == "401" || "$code" == "403" ]] ||
    die "GET $APP_HOST$ADMIN_PATH returned HTTP $code, want 2xx, 401 or 403 (tenant-admin $where)"
fi
log "PASS GET $APP_HOST$ADMIN_PATH via gateway: HTTP $code (tenant-admin $where)"
log "all checks passed"
