# Checks 8 to 16 of scripts/stack/smoke-local.sh --https (CLG-258). Sourced by it, not run: uses
# its variables and its functions gw, header, pass and fail.

CURL_IMAGE=curlimages/curl:8.17.0
AUTH_HOST=$(env_value AUTH_HOST)
KEYCLOAK_ADMIN_CIDRS=$(env_value KEYCLOAK_ADMIN_CIDRS)
ISSUER="$AUTH_URL/realms/clingrove"
ALL_HOSTS=("$APP_HOST" "$PLATFORM_HOST" "$INTAKE_HOST" "$AUTH_HOST")

# 8. Certificates. openssl checks the chain against Caddy's root only, and the host name.
for host in "${ALL_HOSTS[@]}"; do
  path=/
  [ "$host" != "$AUTH_HOST" ] || path=/realms/clingrove
  status=$(gw "$host" "$path")
  tls=$(openssl s_client -connect 127.0.0.1:443 -servername "$host" -CAfile "$CADDY_ROOT" -no-CApath \
    -verify_hostname "$host" -verify_return_error </dev/null 2>/dev/null | tr -d '\r' || true)
  cert=$(openssl x509 -noout -issuer -fingerprint -sha256 <<<"$tls" 2>/dev/null | tr -d '\r' || true)
  if [ "$status" = 200 ] && grep -q 'Verify return code: 0 (ok)' <<<"$tls" && grep -q 'Caddy Local Authority' <<<"$cert"; then
    pass "8. https://$host$path -> 200, certificate from Caddy's test authority, $(grep -i fingerprint <<<"$cert")"
  else
    fail "8. https://$host$path -> HTTP $status, $(grep 'Verify return code' <<<"$tls" | head -n 1), ${cert:-no certificate}"
  fi
done

# 9. Redirects and unknown hosts.
# plain <host> <path>: like gw, over http on port 80.
plain() {
  sleep "$DELAY"
  curl -sS --max-time 15 -o "$WORK_DIR/body" -D "$WORK_DIR/headers" -w '%{http_code}' \
    --resolve "$1:80:127.0.0.1" "http://$1$2" 2>/dev/null || true
}
for host in "${ALL_HOSTS[@]}"; do
  status=$(plain "$host" "/some/page?a=b")
  location=$(header location)
  if [ "$status" = 308 ] && [ "$location" = "https://$host/some/page?a=b" ]; then
    pass "9. http://$host redirects to https://$host (308, same path)"
  else
    fail "9. http://$host/some/page?a=b -> $status, location '${location:-none}'"
  fi
done
unknown=unknown.tls.localhost
status=$(plain "$unknown" /)
if [ "$status" = 404 ]; then
  pass "9. http://$unknown -> 404"
else
  fail "9. http://$unknown -> $status (want 404)"
fi
# curl exit 35: the server ended the TLS handshake. 60 would mean it offered some certificate.
code=0
curl -sS --max-time 15 "${LOCAL_CURL[@]}" -o /dev/null --resolve "$unknown:443:127.0.0.1" "https://$unknown/" 2>/dev/null || code=$?
if [ "$code" = 35 ]; then
  pass "9. https://$unknown is refused in the TLS handshake"
else
  fail "9. https://$unknown: curl exit $code (want 35, handshake refused)"
fi

# 10. The https addresses in config.json.
for triple in "clinic $APP_HOST $APP_URL" "platform $PLATFORM_HOST $PLATFORM_URL"; do
  read -r app host url <<<"$triple"
  gw "$host" /assets/config.json >/dev/null
  if [[ "$url" == "https://$host" ]] && jq -e --arg i "$ISSUER" --arg u "$url" \
    '.authority == $i and .redirectUrl == $u and .postLogoutRedirectUri == $u' "$WORK_DIR/body" >/dev/null 2>&1; then
    pass "10. $app config.json: login at $ISSUER, return to $url"
  else
    fail "10. $app config.json does not have the https addresses: $(head -c 400 "$WORK_DIR/body")"
  fi
done

# 11. Issuer and login return addresses.
status=$(gw "$AUTH_HOST" /realms/clingrove/.well-known/openid-configuration)
issuer=$(jq -r '.issuer // empty' "$WORK_DIR/body" 2>/dev/null || true)
if [ "$issuer" = "https://auth.tls.localhost/realms/clingrove" ] && [ "$issuer" = "$ISSUER" ]; then
  pass "11. issuer is $issuer"
else
  fail "11. issuer is '${issuer:-none}' (HTTP $status)"
fi
for triple in "clingrove-web $APP_URL APP_URL" "clingrove-platform $PLATFORM_URL PLATFORM_URL"; do
  read -r client url name <<<"$triple"
  other=$(stack_env_value stack/env/local.env "$name")
  good=$(stack_kc_login_status "$AUTH_URL" "$client" "$url")
  bad=$(stack_kc_login_status "$AUTH_URL" "$client" "$other")
  if [ "$good" = 200 ] && [ "$bad" = 400 ]; then
    pass "11. $client: login may return to $url, not to $other"
  else
    fail "11. $client: return to $url -> $good (want 200), to $other -> $bad (want 400)"
  fi
done

# 12. A real login, as the platform app does it, then an API call with its token.
SMOKE_USER=smoke.https
KC_ADMIN="$AUTH_URL/admin/realms/clingrove"
ADMIN_HEADER="$WORK_DIR/admin-header"
kc() { curl -sS --max-time 20 "${LOCAL_CURL[@]}" "$@"; }
delete_smoke_user() {
  local id
  [ -s "$ADMIN_HEADER" ] || return 0
  for id in $(kc -f -H "@$ADMIN_HEADER" "$KC_ADMIN/users?username=$SMOKE_USER&exact=true" | jq -r '.[].id'); do
    kc -f -X DELETE -H "@$ADMIN_HEADER" "$KC_ADMIN/users/$id" || return 1
  done
}
# totp <key>: the current 6-digit code (RFC 6238: SHA-1, 30 seconds), as an authenticator app.
totp() {
  local counter mac offset
  counter=$(printf '%016x' $(($(date +%s) / 30)) | sed 's/../\\x&/g')
  mac=$(printf '%b' "$counter" | openssl dgst -sha1 -hmac "$1" | tr -d '\r' | sed 's/.*[= ]//')
  offset=$((16#${mac:39:1} * 2))
  printf '%06d' $(((16#${mac:offset:8} & 0x7fffffff) % 1000000))
}
form_action() {
  tr -d '\r' <"$WORK_DIR/page" | grep -o 'action="[^"]*login-actions/authenticate[^"]*"' | head -n 1 |
    cut -d'"' -f2 | sed 's/&amp;/\&/g'
}
b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '=\r\n'; }

# login_and_call: sets token_iss and api_status; prints why and returns 1 when a step fails.
login_and_call() {
  local password otp_key verifier challenge user_id action status code
  local jar="$WORK_DIR/cookies" token_header="$WORK_DIR/token-header"
  stack_kc_admin_header "$AUTH_URL" secrets/kc_admin "$ADMIN_HEADER" || return 1
  delete_smoke_user || { echo "cannot delete the old user $SMOKE_USER"; return 1; }

  password=$(openssl rand -hex 16 | tr -d '\r')
  otp_key=$(openssl rand -hex 10 | tr -d '\r')
  P="$password" O="$otp_key" jq -nc --arg u "$SMOKE_USER" '{username: $u, email: ($u + "@example.test"),
      emailVerified: true, enabled: true, firstName: "Smoke", lastName: "Test", credentials: [
        {type: "password", temporary: false, value: env.P},
        {type: "otp", userLabel: "smoke", secretData: ({value: env.O} | tojson),
         credentialData: ({subType: "totp", digits: 6, counter: 0, period: 30, algorithm: "HmacSHA1"} | tojson)}]}' |
    kc -f -o /dev/null -H "@$ADMIN_HEADER" -H 'Content-Type: application/json' --data-binary @- "$KC_ADMIN/users" ||
    { echo "cannot create the user $SMOKE_USER"; return 1; }
  user_id=$(kc -f -H "@$ADMIN_HEADER" "$KC_ADMIN/users?username=$SMOKE_USER&exact=true" | jq -r '.[0].id // empty')
  kc -f -H "@$ADMIN_HEADER" "$KC_ADMIN/roles/SUPER_USER" | jq -c '[{id, name}]' |
    kc -f -o /dev/null -H "@$ADMIN_HEADER" -H 'Content-Type: application/json' --data-binary @- \
      "$KC_ADMIN/users/$user_id/role-mappings/realm" || { echo "cannot give $SMOKE_USER the role"; return 1; }

  verifier=$(openssl rand -hex 32 | tr -d '\r')
  challenge=$(printf '%s' "$verifier" | openssl dgst -sha256 -binary | b64url)
  kc -c "$jar" -b "$jar" -o "$WORK_DIR/page" -G --data-urlencode client_id=clingrove-platform \
    --data-urlencode "redirect_uri=$PLATFORM_URL" --data-urlencode response_type=code --data-urlencode scope=openid \
    --data-urlencode "code_challenge=$challenge" --data-urlencode code_challenge_method=S256 \
    "$ISSUER/protocol/openid-connect/auth" || return 1
  action=$(form_action)
  [ -n "$action" ] || { echo "no login form"; return 1; }
  printf '%s' "$password" | kc -c "$jar" -b "$jar" -o "$WORK_DIR/page" --data-urlencode "username=$SMOKE_USER" \
    --data-urlencode password@- "$action" || return 1
  action=$(form_action)
  { [ -n "$action" ] && grep -q 'name="otp"' "$WORK_DIR/page"; } || { echo "no authenticator code form after the password"; return 1; }
  status=$(kc -c "$jar" -b "$jar" -o "$WORK_DIR/page" -D "$WORK_DIR/headers" -w '%{http_code}' \
    --data-urlencode "otp=$(totp "$otp_key")" "$action") || return 1
  code=$(header location)
  if [ "$status" != 302 ] || [[ "$code" != "$PLATFORM_URL"* ]] || [[ "$code" != *code=* ]]; then
    echo "login did not return to $PLATFORM_URL (HTTP $status, location '${code%%\?*}')"
    return 1
  fi
  code=${code##*[?&]code=}
  code=${code%%&*}
  printf '%s' "$code" | kc -f --data-urlencode grant_type=authorization_code --data-urlencode client_id=clingrove-platform \
    --data-urlencode "redirect_uri=$PLATFORM_URL" --data-urlencode "code_verifier=$verifier" --data-urlencode code@- \
    "$ISSUER/protocol/openid-connect/token" >"$WORK_DIR/token.json" || { echo "no token for the login code"; return 1; }
  token_iss=$(jq -r '.access_token | split(".")[1] | gsub("-"; "+") | gsub("_"; "/") | @base64d | fromjson | .iss' "$WORK_DIR/token.json")
  (umask 077 && jq -r '"Authorization: Bearer " + .access_token' "$WORK_DIR/token.json" >"$token_header")
  rm -f "$WORK_DIR/token.json"
  api_status=$(gw "$PLATFORM_HOST" /api/v1/platform/reference/governorates -H "@$token_header")
  rm -f "$token_header"
}
token_iss='' api_status=''
trap 'delete_smoke_user >/dev/null 2>&1 || true; rm -rf "$WORK_DIR"' EXIT
if login_and_call >"$WORK_DIR/login-log" 2>&1; then
  pass "12. login with password and authenticator code returns to $PLATFORM_URL with a token"
  if [ "$token_iss" = "$ISSUER" ]; then pass "12. token iss is $token_iss"; else fail "12. token iss is '$token_iss' (want $ISSUER)"; fi
  if [ "$api_status" = 200 ] && jq -e . "$WORK_DIR/body" >/dev/null 2>&1; then
    pass "12. GET https://$PLATFORM_HOST/api/v1/platform/reference/governorates with the token -> 200"
  else
    fail "12. GET https://$PLATFORM_HOST/api/v1/platform/reference/governorates with the token -> $api_status (want 200)"
  fi
else
  fail "12. login: $(tail -n 3 "$WORK_DIR/login-log")"
fi
if delete_smoke_user >/dev/null 2>&1; then
  pass "12. temporary user $SMOKE_USER deleted"
else
  fail "12. temporary user $SMOKE_USER not deleted: delete it in the admin console"
fi

# 13. Keycloak admin paths. Docker Desktop shows Caddy one address for every caller outside Docker,
# so the refused caller is a container that shares the gateway's network: Caddy sees its address on
# edge, outside KEYCLOAK_ADMIN_CIDRS.
gateway_cid=$(stack_container gateway)
# from_edge <path> [curl args...]: status for that caller. The root certificate goes in on stdin.
from_edge() {
  local path=$1
  shift
  MSYS_NO_PATHCONV=1 docker run --rm -i --user root --network "container:$gateway_cid" "$CURL_IMAGE" \
    -sS --max-time 15 -o /dev/null -w '%{http_code}' --cacert /dev/stdin --connect-to "$AUTH_HOST:443:caddy:443" "$@" \
    "$AUTH_URL$path" <"$CADDY_ROOT" 2>/dev/null || true
}
status=$(from_edge /realms/clingrove)
if [ "$status" = 200 ]; then
  pass "13. a caller on edge reaches $AUTH_URL/realms/clingrove"
else
  fail "13. a caller on edge gets $status for $AUTH_URL/realms/clingrove (want 200)"
fi
for path in /admin /admin/ /admin/realms/clingrove /realms/master /realms/master/protocol/openid-connect/auth; do
  status=$(from_edge "$path")
  spoofed=$(from_edge "$path" -H "X-Forwarded-For: 172.16.0.1" -H "X-Real-IP: 172.16.0.1" -H "Forwarded: for=172.16.0.1")
  if [ "$status" = 404 ] && [ "$spoofed" = 404 ]; then
    pass "13. $path from outside KEYCLOAK_ADMIN_CIDRS ($KEYCLOAK_ADMIN_CIDRS) -> 404, also with a made-up address"
  else
    fail "13. $path from outside KEYCLOAK_ADMIN_CIDRS -> $status, with a made-up address -> $spoofed (want 404)"
  fi
done
status=$(gw "$AUTH_HOST" /realms/master)
if [ "$status" = 200 ]; then
  pass "13. /realms/master from this machine, inside KEYCLOAK_ADMIN_CIDRS -> 200"
else
  fail "13. /realms/master from this machine -> $status (want 200)"
fi
echo "stack-smoke: NOTE 13. not testable here: a refused caller on another computer (Docker Desktop hides its address)"

# 14. HSTS. A browser applies it to the host that sent it and to names below it, never to an IP.
for host in "$PLATFORM_HOST" "$INTAKE_HOST"; do
  gw "$host" / >/dev/null
  if [ -z "$(header strict-transport-security)" ]; then
    pass "14. no Strict-Transport-Security header on $host"
  else
    fail "14. Strict-Transport-Security is set on $host"
  fi
done
gw "$AUTH_HOST" /realms/clingrove/protocol/openid-connect/auth >/dev/null
hsts=$(header strict-transport-security)
covered=
for name in APP_HOST PLATFORM_HOST INTAKE_HOST AUTH_HOST; do
  dev=$(stack_env_value stack/env/local.env "$name")
  case "$dev" in "$AUTH_HOST" | *".$AUTH_HOST") covered="$covered $dev" ;; esac
done
if [ -z "$covered" ]; then
  pass "14. Keycloak sends '${hsts:-no HSTS}' for $AUTH_HOST only; no address of the dev stack is covered"
else
  fail "14. Keycloak's HSTS ('$hsts') covers dev addresses:$covered"
fi

# 15. Ports.
for p in 8080 8180 8081; do
  if (exec 3<>"/dev/tcp/127.0.0.1/$p") 2>/dev/null; then
    fail "15. port $p answers on this machine (the stack, or another program: netstat -ano | findstr :$p)"
  else
    pass "15. port $p cannot be reached"
  fi
done

# 16. Anonymous limit (20 at once, then 10 per second, per visitor address). If the made-up
# addresses counted, each request would be a new visitor and none would get 429.
for i in $(seq 1 80); do
  [ "$i" = 1 ] || echo next
  printf 'url = "%s"\nheader = "X-Forwarded-For: 203.0.113.%s"\n' "$APP_URL/assets/config.json" "$i"
  printf 'cacert = "%s"\nresolve = "%s:443:127.0.0.1"\n' "$CADDY_ROOT" "$APP_HOST"
  printf 'max-time = 20\nsilent\nwrite-out = "\\nHTTP_CODE=%%{http_code}\\n"\n'
done >"$WORK_DIR/burst"
curl -Z --parallel-max 80 -K "$WORK_DIR/burst" >"$WORK_DIR/burst-out" 2>/dev/null || true
ok=$(grep -c '^HTTP_CODE=200' "$WORK_DIR/burst-out" || true)
limited=$(grep -c '^HTTP_CODE=429' "$WORK_DIR/burst-out" || true)
if [ "$ok" -gt 0 ] && [ "$limited" -gt 0 ]; then
  pass "16. 80 requests at once, each with another X-Forwarded-For: $ok passed, $limited got 429"
else
  fail "16. 80 requests at once, each with another X-Forwarded-For: $ok passed, $limited got 429 (want some of both)"
fi
# Let the limit recover, so that a second run right after this one starts clean.
sleep 3
