#!/usr/bin/env bash
# E3 end-to-end test (CLG-108): Keycloak tokens -> gateway (127.0.0.1:8080) -> echo-stub.
#
# Runs 15 checks against the running dev stack (make up-apps) and prints PASS/FAIL for each;
# exits 1 if any check fails. It only tests: a FAIL names the task whose behaviour is wrong.
#
# Tokens: password grant via clingrove-dev-cli (doctor.a, doctor.b, receptionist.a, nurse.a)
# and via clingrove-dev-noaud (doctor.a, no clingrove-api audience). The password goes to curl
# on stdin and each token into a mode-600 header file, so neither appears in argv or output.
# Org UUIDs: clingrove-keycloak README. Routes: clingrove-api-gateway application.yml/README.
#
# Usage: make test-e3
set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_DIR"

KC_URL="http://127.0.0.1:8180"
GW="http://127.0.0.1:8080"
ECHO="$GW/api/v1/echo"
ORG_A="3f6c2a1e-8b4d-4e7a-9c15-2d8e6f0a4b71"
ORG_B="9a2e5d7c-1f3b-4c8e-a6d2-7b9f0e3c5a18"
NATIONAL_ID="29001011234567"
UUID_RE='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'

WORK_DIR="$(mktemp -d)"
chmod 700 "$WORK_DIR"
trap 'rm -rf "$WORK_DIR"' EXIT

FAILS=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1 -- $2"; FAILS=$((FAILS + 1)); }
die() { echo "test-e3: $*" >&2; exit 1; }

# --- Preconditions ----------------------------------------------------------------------

command -v jq >/dev/null || die "jq is not installed"
command -v curl >/dev/null || die "curl is not installed"
[[ -r secrets/kc_dev_user_password ]] || die "secrets/kc_dev_user_password missing (run: make init)"
for s in gateway echo-stub keycloak; do
  [[ -n "$(docker compose --profile apps ps -q --status running "$s" 2>/dev/null)" ]] ||
    die "$s is not running (start it with: make up-apps)"
done
# IDE mode (make up-ide) runs the gateway with a 10-minute timeout, so check 12 can't pass.
gw_timeout="$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' \
    "$(docker compose --profile apps ps -q gateway)" 2>/dev/null |
  sed -n 's/^SPRING_CLOUD_GATEWAY_SERVER_WEBFLUX_HTTPCLIENT_RESPONSETIMEOUT=//p' | tr -d '\r')"
[[ -z "$gw_timeout" || "$gw_timeout" == "10s" ]] ||
  die "the gateway runs in IDE mode (response timeout $gw_timeout); run make up-apps first"

# token <client> <user> <header-file>: writes "Authorization: Bearer <token>" (mode 600).
token() {
  local client="$1" user="$2" out="$3" password status tok
  password="$(cat secrets/kc_dev_user_password)"
  password="${password%$'\n'}"
  status="$(printf '%s' "$password" | curl -sS -o "$WORK_DIR/token.json" -w '%{http_code}' \
      --data-urlencode "grant_type=password" \
      --data-urlencode "client_id=$client" \
      --data-urlencode "scope=openid" \
      --data-urlencode "username=$user" \
      --data-urlencode "password@-" \
      "$KC_URL/realms/clingrove/protocol/openid-connect/token" | tr -d '\r')" ||
    die "token request for $user via $client failed"
  [[ "$status" == "200" ]] || die "token request for $user via $client returned HTTP $status"
  tok="$(jq -r '.access_token // empty' "$WORK_DIR/token.json" | tr -d '\r')"
  rm -f "$WORK_DIR/token.json"
  [[ -n "$tok" ]] || die "no access_token for $user via $client"
  (umask 077 && printf 'Authorization: Bearer %s\n' "$tok" >"$out")
}

DOC_A="$WORK_DIR/doctor-a"
DOC_B="$WORK_DIR/doctor-b"
REC_A="$WORK_DIR/receptionist-a"
NUR_A="$WORK_DIR/nurse-a"
DOC_A_NOAUD="$WORK_DIR/doctor-a-noaud"
token clingrove-dev-cli doctor.a@dev.local "$DOC_A"
token clingrove-dev-cli doctor.b@dev.local "$DOC_B"
token clingrove-dev-cli receptionist.a@dev.local "$REC_A"
token clingrove-dev-cli nurse.a@dev.local "$NUR_A"
token clingrove-dev-noaud doctor.a@dev.local "$DOC_A_NOAUD"

# req <name> [curl args...]: body -> $WORK_DIR/<name>.body, headers -> <name>.hdr, prints code.
req() {
  local name="$1"; shift
  curl -sS -o "$WORK_DIR/$name.body" -D "$WORK_DIR/$name.hdr" -w '%{http_code}' "$@" | tr -d '\r'
}
# hdr <name> <header>: value of a response header (case-insensitive, last one wins).
hdr() {
  tr -d '\r' <"$WORK_DIR/$1.hdr" | awk -v h="$(echo "$2" | tr 'A-Z' 'a-z')" -F': ' \
    'tolower($1) == h { sub(/^[^:]*: /, ""); v = $0 } END { print v }'
}
# js <name> <jq filter>
js() { jq -r "$2" "$WORK_DIR/$1.body" 2>/dev/null | tr -d '\r'; }

# --- 1. No token -> 401 Problem Details (CLG-101, CLG-106) -------------------------------
c="$(req c1 "$ECHO/me")"
ct="$(hdr c1 content-type)"
st="$(js c1 '.status // empty')"
if [[ "$c" == "401" && "$ct" == application/problem+json* && "$st" == "401" ]]; then
  pass "1 no token -> 401 application/problem+json"
else
  fail "1 no token -> 401 Problem Details" "got $c, Content-Type '$ct', status '$st' (CLG-101/CLG-106)"
fi

# --- 2. doctor.a -> 200, org A, [DOCTOR], USER (CLG-100, CLG-101) -----------------------
c="$(req c2 -H "@$DOC_A" "$ECHO/me")"
org="$(js c2 '.orgId // empty')"; roles="$(js c2 '.roles | join(",")')"; type="$(js c2 '.contextType // empty')"
if [[ "$c" == "200" && "$org" == "$ORG_A" && "$roles" == "DOCTOR" && "$type" == "USER" ]]; then
  pass "2 doctor.a -> 200, orgId=org A, roles=[DOCTOR], contextType=USER"
else
  fail "2 doctor.a echo" "got $c, orgId=$org, roles=[$roles], contextType=$type (CLG-100/CLG-101/CLG-96)"
fi

# --- 3. Token without clingrove-api audience -> 401 (CLG-101) ---------------------------
c="$(req c3 -H "@$DOC_A_NOAUD" "$ECHO/me")"
if [[ "$c" == "401" ]]; then
  pass "3 doctor.a via clingrove-dev-noaud -> 401"
else
  fail "3 wrong audience -> 401" "got $c (CLG-101)"
fi

# Log window for check 14 starts here (ACCESS_DENIED must come from check 4).
LOG_SINCE="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# --- 4. receptionist.a on /doctor-only -> 403 (CLG-102) ---------------------------------
c="$(req c4 -H "@$REC_A" "$ECHO/doctor-only")"
if [[ "$c" == "403" ]]; then
  pass "4 receptionist.a on /doctor-only -> 403"
else
  fail "4 receptionist.a on /doctor-only -> 403" "got $c (CLG-102)"
fi

# --- 5. Unknown path with valid token -> 403 deny by default (CLG-102) ------------------
c="$(req c5 -H "@$DOC_A" "$GW/api/v1/unknown")"
if [[ "$c" == "403" ]]; then
  pass "5 /api/v1/unknown with valid token -> 403 (deny by default)"
else
  fail "5 deny by default" "got $c (CLG-102)"
fi

# --- 6. Client X-Clingrove-Org-Id is stripped (CLG-103) ---------------------------------
c="$(req c6 -H "@$DOC_A" -H "X-Clingrove-Org-Id: $ORG_B" "$ECHO/me")"
seen="$(js c6 '.orgHeaderSeen')"; org="$(js c6 '.orgId // empty')"
if [[ "$c" == "200" && "$seen" == "false" && "$org" == "$ORG_A" ]]; then
  pass "6 X-Clingrove-Org-Id: org B stripped (orgHeaderSeen=false, orgId=org A)"
else
  fail "6 org header stripped" "got $c, orgHeaderSeen=$seen, orgId=$org (CLG-103)"
fi

# --- 7. doctor.b -> 200, org B (CLG-96, CLG-100) ----------------------------------------
c="$(req c7 -H "@$DOC_B" "$ECHO/me")"
org="$(js c7 '.orgId // empty')"
if [[ "$c" == "200" && "$org" == "$ORG_B" ]]; then
  pass "7 doctor.b -> 200, orgId=org B"
else
  fail "7 doctor.b echo" "got $c, orgId=$org (CLG-96/CLG-100)"
fi

# --- 8. Correlation ID (CLG-105) --------------------------------------------------------
sent="$(cat /proc/sys/kernel/random/uuid 2>/dev/null || uuidgen 2>/dev/null || echo 7d1c2b3a-4e5f-4a6b-8c7d-9e0f1a2b3c4d)"
sent="$(echo "$sent" | tr 'A-Z' 'a-z' | tr -d '\r')"
req c8a -H "@$DOC_A" "$ECHO/me" >/dev/null
req c8b -H "@$DOC_A" -H "X-Correlation-Id: $sent" "$ECHO/me" >/dev/null
req c8c -H "@$DOC_A" -H "X-Correlation-Id: not-a-uuid<script>" "$ECHO/me" >/dev/null
new="$(hdr c8a x-correlation-id)"; same="$(hdr c8b x-correlation-id)"; junk="$(hdr c8c x-correlation-id)"
problems=""
[[ "$new" =~ $UUID_RE ]] || problems+=" none-sent='$new'"
[[ "$same" == "$sent" ]] || problems+=" valid-sent='$same' want '$sent'"
[[ "$junk" =~ $UUID_RE ]] || problems+=" junk-sent='$junk'"
if [[ -z "$problems" ]]; then
  pass "8 correlation ID: new UUID when absent, kept when valid, replaced when junk"
else
  fail "8 correlation ID" "${problems# } (CLG-105)"
fi

# --- 9. Security headers (CLG-103) ------------------------------------------------------
problems=""
[[ "$(hdr c2 x-content-type-options)" == "nosniff" ]] || problems+=" X-Content-Type-Options"
[[ "$(hdr c2 x-frame-options)" == "DENY" ]] || problems+=" X-Frame-Options"
[[ "$(hdr c2 referrer-policy)" == "no-referrer" ]] || problems+=" Referrer-Policy"
[[ -n "$(hdr c2 content-security-policy)" ]] || problems+=" Content-Security-Policy"
[[ "$(hdr c2 cache-control)" == *no-store* ]] || problems+=" Cache-Control:no-store"
if [[ -z "$problems" ]]; then
  pass "9 security headers (CSP, nosniff, X-Frame-Options DENY, no-referrer, no-store)"
else
  fail "9 security headers" "missing/wrong:$problems (CLG-103)"
fi

# --- 10. Rate limit per user (CLG-104): capacity 40, refill 20/s ------------------------
sleep 3   # let doctor.a's bucket refill after the checks above
curl -sS -Z --parallel-max 100 -H "@$DOC_A" \
  -o "$WORK_DIR/flood_#1.body" -w '%{http_code} %header{retry-after}\n' \
  "$ECHO/me?n=[1-300]" >"$WORK_DIR/flood.txt" 2>/dev/null &
flood_pid=$!
sleep 0.3
nc="$(req c10n -H "@$NUR_A" "$ECHO/me")"
wait "$flood_pid"
n429="$(tr -d '\r' <"$WORK_DIR/flood.txt" | grep -c '^429 [0-9]')"
nany429="$(tr -d '\r' <"$WORK_DIR/flood.txt" | grep -c '^429')"
if [[ "$n429" -ge 1 && "$nc" == "200" ]]; then
  pass "10 flood doctor.a -> $n429 x 429 with Retry-After; nurse.a during flood -> 200"
else
  fail "10 rate limit per user" "429 with Retry-After: $n429 (429 total: $nany429), nurse.a: $nc (CLG-104)"
fi
sleep 3   # refill before the next checks

# --- 11. Body size: 2 MB JSON -> 413; 2 MB multipart on upload -> 200 (CLG-107) ---------
# The only POST rule is the upload route (20 MB), so the 1 MB default is checked with a 2 MB
# JSON body on GET /me (allowed by the role rules, default route limit).
{ printf '{"data":"'; head -c 2097152 /dev/zero | tr '\0' 'a'; printf '"}'; } >"$WORK_DIR/big.json"
head -c 2097152 /dev/zero | tr '\0' 'b' >"$WORK_DIR/big.bin"
cj="$(req c11a -X GET -H "@$DOC_A" -H 'Content-Type: application/json' \
  --data-binary "@$WORK_DIR/big.json" "$ECHO/me")"
# Relative file name: Git Bash would rewrite an absolute "@path;type=..." argument.
cu="$(cd "$WORK_DIR" && req c11b -H "@$DOC_A" -F "file=@big.bin;type=application/octet-stream" "$ECHO/upload")"
bytes="$(js c11b '.bytes // empty')"
if [[ "$cj" == "413" && "$cu" == "200" && "$bytes" == "2097152" ]]; then
  pass "11 2 MB JSON -> 413; 2 MB multipart upload -> 200 (bytes=$bytes)"
else
  fail "11 size limits" "JSON: $cj (want 413), upload: $cu bytes=$bytes (want 200, 2097152) (CLG-107)"
fi

# --- 12. Slow upstream -> 504 (CLG-107) -------------------------------------------------
c="$(req c12 --max-time 30 -H "@$DOC_A" "$ECHO/slow?ms=12000")"
if [[ "$c" == "504" ]]; then
  pass "12 /slow?ms=12000 -> 504"
else
  fail "12 response timeout" "got $c (CLG-107)"
fi

# --- 13. Actuator not on the public port (CLG-107) --------------------------------------
c="$(req c13 "$GW/actuator/health")"
if [[ "$c" == "404" ]]; then
  pass "13 $GW/actuator/health -> 404"
else
  fail "13 actuator hidden" "got $c (CLG-107)"
fi

# --- 14. No national ID in logs; ACCESS_DENIED logged (CLG-105, CLG-106) ----------------
c="$(req c14 -H "@$DOC_A" "$ECHO/me?nationalId=$NATIONAL_ID")"
sleep 2   # let the access log line reach docker logs
docker compose --profile apps logs --no-color gateway >"$WORK_DIR/gateway-all.log" 2>&1
docker compose --profile apps logs --no-color --since "$LOG_SINCE" gateway >"$WORK_DIR/gateway.log" 2>&1
leaked="$(grep -c "$NATIONAL_ID" "$WORK_DIR/gateway-all.log")"
denied="$(grep 'ACCESS_DENIED' "$WORK_DIR/gateway.log" | grep -c '/api/v1/echo/doctor-only')"
if [[ "$c" == "200" && "$leaked" == "0" && "$denied" -ge 1 ]]; then
  pass "14 nationalId not in gateway logs; ACCESS_DENIED line for check 4"
else
  fail "14 logs" "request: $c, lines with nationalId: $leaked, ACCESS_DENIED for /doctor-only: $denied (CLG-105/CLG-106)"
fi

# --- 15. Accept-Language: en -> English Problem Details title (CLG-106) -----------------
c="$(req c15 -H 'Accept-Language: en' "$ECHO/me")"
title="$(js c15 '.title // empty')"
if [[ "$c" == "401" && "$title" == "Please sign in to continue." ]]; then
  pass "15 Accept-Language: en -> title '$title'"
else
  fail "15 English title" "got $c, title '$title' (CLG-106)"
fi

echo
if [[ "$FAILS" -gt 0 ]]; then
  echo "test-e3: $FAILS of 15 checks FAILED"
  exit 1
fi
echo "test-e3: all 15 checks PASSED"
