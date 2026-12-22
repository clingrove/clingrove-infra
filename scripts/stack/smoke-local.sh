#!/usr/bin/env bash
# Smoke tests of the local Swarm stack (CLG-253). Prints PASS or FAIL per check; exit 1 if any
# fails.
#
#   scripts/stack/smoke-local.sh           make stack-smoke-local, after make stack-up-local
#   scripts/stack/smoke-local.sh --https   make stack-smoke-local-https, after
#                                          make stack-up-local-https (CLG-258)
#
# In both modes:
#  1. scripts/smoke-s2s.sh --stack: patient's service token, its iss, clingrove-ocr accepts it.
#  2. The app, platform and intake hosts return HTML.
#  3. assets/config.json of clinic and platform equals generated/web/<app>.config.json.
#  4. Content-Security-Policy contains AUTH_URL; no Strict-Transport-Security header.
#  5. GET /api/v1/patients on the app host without a token: 401.
#  6. /api/v1/platform/x on the app host and /api/v1/admin/x on the intake host: 404.
#  7. Through Grafana (admin, secrets/grafana_admin): Loki has env=local lines for gateway,
#     patient and tenant-admin, and no service alloy.
# Only with --https (every request trusts Caddy's test authority explicitly, never without checks):
#  8. All four addresses answer with a certificate from Caddy's test authority; its fingerprint is
#     printed, to compare before and after a restart.
#  9. http:// redirects to https:// on all four. An unknown host is refused on 80 and 443.
# 10. config.json of clinic and platform has the https addresses.
# 11. The issuer is AUTH_URL/realms/clingrove. The realm accepts the https login return addresses
#     and refuses those of make stack-up-local.
# 12. A real login on the platform app's client (password, authenticator code, PKCE) with a
#     temporary Super User, deleted afterwards; its token opens the platform API.
# 13. /admin and /realms/master are 404 for a caller outside KEYCLOAK_ADMIN_CIDRS (a container on
#     edge), also with a made-up X-Forwarded-For.
# 14. HSTS: only Keycloak sends it, for its own host, which covers no address of the dev stack.
# 15. 8080, 8180 and 8081 cannot be reached.
# 16. A burst with a made-up X-Forwarded-For per request still hits the anonymous limit.
# Gateway requests are spaced (STACK_SMOKE_DELAY, default 0.25s) to stay below the gateway's
# anonymous limit of 10 requests per second, except in 16. No secret is printed. None is passed in
# argv but the authenticator key of the temporary user of 12.
set -euo pipefail

cd "$(dirname "$0")/../.."
# shellcheck source=scripts/stack/lib.sh
. scripts/stack/lib.sh

case "${1:-}" in
  "") stack_local_select local ;;
  --https) stack_local_select local-https ;;
  -h|--help) sed -n '2,37p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "unknown argument: $1" >&2; exit 1 ;;
esac

DELAY=${STACK_SMOKE_DELAY:-0.25}
GRAFANA=http://127.0.0.1:3000

failed=0
pass() { echo "stack-smoke: PASS $*"; }
fail() { echo "stack-smoke: FAIL $*" >&2; failed=1; }

command -v jq >/dev/null 2>&1 || { echo "stack-smoke: jq is not installed" >&2; exit 1; }
[ -s secrets/grafana_admin ] || { echo "stack-smoke: secrets/grafana_admin missing" >&2; exit 1; }

running_mode=$(stack_running_mode)
if [ "$running_mode" != "$LOCAL_MODE" ]; then
  echo "stack-smoke: the running stack is '${running_mode:-none}', not $LOCAL_MODE (start it with: $LOCAL_UP)" >&2
  exit 1
fi

env_value() { stack_env_value "$LOCAL_ENV_FILE" "$1"; }
AUTH_URL=$(env_value AUTH_URL)
APP_HOST=$(env_value APP_HOST)
PLATFORM_HOST=$(env_value PLATFORM_HOST)
INTAKE_HOST=$(env_value INTAKE_HOST)
APP_URL=$(env_value APP_URL)
PLATFORM_URL=$(env_value PLATFORM_URL)
if [ "$LOCAL_MODE" = local-https ]; then
  SCHEME=https PORT=443 PORT_SUFFIX=
  stack_fetch_caddy_root || { echo "stack-smoke: no certificate from Caddy (docker service logs clingrove_caddy)" >&2; exit 1; }
else
  SCHEME=http PORT=8080 PORT_SUFFIX=:8080
fi
# The files check 3 compares with, for this mode (make stack-check or the other mode may have
# rendered them since).
bash scripts/stack/render-web-config.sh "$LOCAL_MODE" >/dev/null

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

# gw <host> <path> [curl args...]: request to <host> on this machine, spaced out.
# Writes the body to $WORK_DIR/body and the headers to $WORK_DIR/headers, prints the status.
gw() {
  local host=$1 path=$2
  shift 2
  sleep "$DELAY"
  curl -sS --max-time 15 -o "$WORK_DIR/body" -D "$WORK_DIR/headers" -w '%{http_code}' \
    ${LOCAL_CURL[@]+"${LOCAL_CURL[@]}"} --resolve "$host:$PORT:127.0.0.1" "$@" \
    "$SCHEME://$host$PORT_SUFFIX$path" 2>/dev/null || true
}
header() { tr -d '\r' < "$WORK_DIR/headers" | grep -i "^$1:" | head -n 1 | cut -d: -f2- | sed 's/^ *//'; }

# 1. Service to service.
if KC_ISSUER_URI="$AUTH_URL/realms/clingrove" bash scripts/smoke-s2s.sh --stack; then
  pass "1. smoke-s2s --stack"
else
  fail "1. smoke-s2s --stack"
fi

# 2. HTML on the three hosts.
for host in "$APP_HOST" "$PLATFORM_HOST" "$INTAKE_HOST"; do
  status=$(gw "$host" /)
  type=$(header content-type)
  if [ "$status" = 200 ] && [[ "$type" == text/html* ]] && grep -qi '<html' "$WORK_DIR/body"; then
    pass "2. $SCHEME://$host$PORT_SUFFIX/ returns HTML"
  else
    fail "2. $SCHEME://$host$PORT_SUFFIX/ returned HTTP $status, content-type '${type:-none}'"
  fi
done

# 3. Runtime config equals the rendered file.
for pair in "clinic:$APP_HOST" "platform:$PLATFORM_HOST"; do
  app=${pair%%:*}
  host=${pair#*:}
  status=$(gw "$host" /assets/config.json)
  if [ "$status" = 200 ] &&
     [ "$(jq -S . "$WORK_DIR/body" 2>/dev/null)" = "$(jq -S . "generated/web/$app.config.json")" ]; then
    pass "3. $app config.json equals generated/web/$app.config.json"
  else
    fail "3. $app config.json (HTTP $status) differs from generated/web/$app.config.json"
  fi
done

# 4. Security headers on the app host.
gw "$APP_HOST" / >/dev/null
csp=$(header content-security-policy)
if [[ "$csp" == *"$AUTH_URL"* ]]; then
  pass "4. Content-Security-Policy contains $AUTH_URL"
else
  fail "4. Content-Security-Policy does not contain $AUTH_URL: '${csp:-none}'"
fi
if [ -z "$(header strict-transport-security)" ]; then
  pass "4. no Strict-Transport-Security header from the gateway (HSTS_ENABLED=false)"
else
  fail "4. Strict-Transport-Security is set"
fi

# 5. and 6. Routing and authentication.
check_status() {
  local label=$1 want=$2 host=$3 path=$4 got
  got=$(gw "$host" "$path")
  if [ "$got" = "$want" ]; then
    pass "$label GET $SCHEME://$host$PORT_SUFFIX$path -> $want"
  else
    fail "$label GET $SCHEME://$host$PORT_SUFFIX$path -> $got (want $want)"
  fi
}
check_status 5. 401 "$APP_HOST" /api/v1/patients
check_status 6. 404 "$APP_HOST" /api/v1/platform/x
check_status 6. 404 "$INTAKE_HOST" /api/v1/admin/x

# 7. Logs in Loki, through Grafana's datasource proxy. The login goes to curl as a config
#    file on stdin (never in argv).
grafana() {
  local path=$1
  shift
  { printf 'user = "admin:'; tr -d '\r\n' < secrets/grafana_admin; printf '"\n'; } |
    curl -sS --max-time 20 -f -K - -G "$@" "$GRAFANA/api/datasources/proxy/uid/loki/loki/api/v1/$path" 2>/dev/null
}
now=$(date +%s)
start=$(( (now - 3600) * 1000000000 ))
for svc in gateway patient tenant-admin; do
  count=$(grafana query --data-urlencode "query=sum(count_over_time({env=\"local\",service=\"$svc\"}[1h]))" |
    jq -r '.data.result[0].value[1] // "0"' 2>/dev/null || echo 0)
  if [ "${count:-0}" != 0 ]; then
    pass "7. Loki has $count lines with env=local for $svc (last hour)"
  else
    fail "7. Loki has no lines with env=local for $svc (last hour)"
  fi
done
series=$(grafana series --data-urlencode 'match[]={env="local",service="alloy"}' --data-urlencode "start=$start" |
  jq -r '.data | length' 2>/dev/null || echo error)
if [ "$series" = 0 ]; then
  pass "7. no service alloy in Loki"
else
  fail "7. service alloy in Loki, or Loki not reachable through Grafana (series: $series)"
fi

if [ "$LOCAL_MODE" = local-https ]; then
  . scripts/stack/smoke-https.sh
fi

if [ "$failed" -ne 0 ]; then
  echo "stack-smoke: some checks failed" >&2
  exit 1
fi
echo "stack-smoke: all checks passed"
