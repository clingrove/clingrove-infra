#!/usr/bin/env bash
# Render the runtime config (assets/config.json) of the clinic and platform web apps for one
# stack environment (CLG-251). stack/stack.yml mounts each file as a Swarm config over
# /usr/share/nginx/html/assets/config.json. Browsers read these files: no secrets in them.
#
#   scripts/stack/render-web-config.sh <env>     env: local, local-https, staging or production
#
# Reads AUTH_URL, APP_URL and PLATFORM_URL from stack/env/<env>.env only (never from the
# shell), fills stack/web/<app>.config.json.tmpl and writes generated/web/clinic.config.json
# and generated/web/platform.config.json (LF). Each URL must be http(s)://host[:port] with no
# trailing slash. AUTH_HOST (stack/stack.proxy.yml), when set, must be the host of AUTH_URL
# (CLG-257). Both files are checked with jq before either is written. Run
# scripts/stack/config-hashes.sh afterwards: the hashes cover the generated files.
set -euo pipefail

cd "$(dirname "$0")/../.."

usage() { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; }
fail() { echo "render-web-config: $*" >&2; exit 1; }

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  local|local-https|staging|production) env_name=$1 ;;
  "") usage >&2; exit 1 ;;
  *) fail "unknown environment '$1' (expected local, local-https, staging or production)" ;;
esac
[ "$#" -eq 1 ] || fail "expected one argument, got $#"

command -v jq >/dev/null 2>&1 || fail "jq is not installed"

env_file="stack/env/${env_name}.env"
if [ ! -f "$env_file" ]; then
  if [ -f "${env_file}.example" ]; then
    fail "missing $env_file: copy ${env_file}.example to $env_file and fill it in"
  fi
  fail "missing $env_file"
fi

# Values from the env file only: the last KEY=value line wins, CR characters are dropped.
auth_url=
auth_host=
app_url=
platform_url=
while IFS= read -r line || [ -n "$line" ]; do
  line=${line//$'\r'/}
  case "$line" in
    AUTH_URL=*) auth_url=${line#*=} ;;
    AUTH_HOST=*) auth_host=${line#*=} ;;
    APP_URL=*) app_url=${line#*=} ;;
    PLATFORM_URL=*) platform_url=${line#*=} ;;
  esac
done < "$env_file"

url_re='^https?://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?$'
check_url() {
  local name=$1 value=$2
  [ -n "$value" ] || fail "$name is missing or empty in $env_file"
  case "$value" in
    */) fail "$name must not end with a slash: $value" ;;
  esac
  [[ "$value" =~ $url_re ]] || fail "$name must be http(s)://host[:port]: $value"
}
check_url AUTH_URL "$auth_url"
check_url APP_URL "$app_url"
check_url PLATFORM_URL "$platform_url"

# Caddy serves AUTH_HOST and Keycloak calls itself AUTH_URL: another host breaks every login.
url_host=${auth_url#*://}
url_host=${url_host%%:*}
[ -z "$auth_host" ] || [ "$auth_host" = "$url_host" ] ||
  fail "AUTH_HOST ($auth_host) is not the host of AUTH_URL ($auth_url) in $env_file"

# Replace only the three placeholders (no envsubst).
render() {
  local tmpl=$1 out
  [ -f "$tmpl" ] || fail "missing template $tmpl"
  out=$(tr -d '\r' < "$tmpl")
  out=${out//'${AUTH_URL}'/"$auth_url"}
  out=${out//'${APP_URL}'/"$app_url"}
  out=${out//'${PLATFORM_URL}'/"$platform_url"}
  printf '%s\n' "$out"
}

clinic=$(render stack/web/clinic.config.json.tmpl)
platform=$(render stack/web/platform.config.json.tmpl)

for pair in "clinic:$clinic" "platform:$platform"; do
  app=${pair%%:*}
  json=${pair#*:}
  printf '%s\n' "$json" | jq -e 'type == "object"' >/dev/null 2>&1 \
    || fail "rendered $app config is not valid JSON"
  case "$json" in
    *'${'*) fail "rendered $app config still has a \${...} placeholder" ;;
  esac
done

# Write both to temporary files first, then move them into place.
mkdir -p generated/web
printf '%s\n' "$clinic" > generated/web/clinic.config.json.tmp
printf '%s\n' "$platform" > generated/web/platform.config.json.tmp
mv -f generated/web/clinic.config.json.tmp generated/web/clinic.config.json
mv -f generated/web/platform.config.json.tmp generated/web/platform.config.json

echo "render-web-config: $env_name -> generated/web/clinic.config.json, generated/web/platform.config.json"
