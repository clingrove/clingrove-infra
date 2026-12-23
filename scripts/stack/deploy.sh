#!/usr/bin/env bash
# Deploy a tagged version of this repo to staging over SSH (CLG-268). make deploy-staging runs it.
#
#   STAGING_SSH=<ssh target> scripts/stack/deploy.sh staging X.Y.Z
#
# STAGING_SSH  required: what you type after ssh (a Host name of ~/.ssh/config, or user@server).
#              Never write it in this repo.
# CLINGROVE_KEYCLOAK_DIR  clingrove-keycloak (default ../clingrove-keycloak).
# DEPLOY_WAIT_SECONDS     how long the services may take (default 900).
#
# 1. Takes the files from the tag vX.Y.Z, never from the working folder. The tag must exist here
#    and be the same on GitHub (origin).
# 2. Checks stack/env/staging.env (the only file taken from the working folder): every required
#    value set, no example placeholder, no production value. Then runs the checks of
#    make stack-check on the tagged files, and docker compose config with the staging settings.
# 3. Adds apply-admin-permissions.sh of clingrove-keycloak, from the tag of the pinned image.
# 4. Sends all of it to /opt/clingrove on the server and starts scripts/stack/deploy-remote.sh
#    there. It goes on if the connection drops; this script then connects again.
# Shows the server's output and returns its exit code. Values of settings are never printed.
# Docs: docs/production/deploy.md.
set -euo pipefail

cd "$(dirname "$0")/../.."
# shellcheck source=scripts/stack/lib.sh
. scripts/stack/lib.sh

log() { echo "deploy-staging: $*"; }
die() { echo "deploy-staging: FAIL $*" >&2; exit 1; }
usage() { sed -n '/^# Deploy a tagged version/,/^# Docs:/p' "$0" | sed 's/^# \{0,1\}//'; }

# --- 1. Arguments and tag -----------------------------------------------------------------

case "${1:-}" in -h|--help) usage; exit 0 ;; esac
[ "$#" -eq 2 ] && [ "$1" = staging ] || die "usage: deploy.sh staging X.Y.Z (make deploy-staging VERSION=X.Y.Z)"
version=$2
[[ "$version" =~ ^(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$ ]] ||
  die "the version must be X.Y.Z, three numbers without v (make deploy-staging VERSION=1.4.0)"
tag=v$version
target=${STAGING_SSH:-}
[ -n "$target" ] || die "STAGING_SSH is not set: make deploy-staging VERSION=$version STAGING_SSH=<ssh target>"
# A leading - would be read as an ssh option.
case "$target" in -*|*[[:space:]]*) die "STAGING_SSH must be one ssh target, without options" ;; esac
wait_seconds=${DEPLOY_WAIT_SECONDS:-900}
[[ "$wait_seconds" =~ ^[1-9][0-9]*$ ]] || die "DEPLOY_WAIT_SECONDS is not a number"
for tool in git ssh tar jq docker; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool is not installed"
done

commit=$(git rev-parse -q --verify "refs/tags/$tag^{commit}") || die "the tag $tag does not exist in this repo (git fetch --tags?)"
remote_tags=$(git ls-remote --tags origin "refs/tags/$tag" "refs/tags/$tag^{}") || die "cannot ask GitHub (origin) for its tags"
[ -n "$remote_tags" ] || die "the tag $tag is not on GitHub: push it first"
# An annotated tag has a second line, ^{}, with its commit.
remote_commit=$(tr -d '\r' <<<"$remote_tags" | awk '{ if ($2 ~ /\^\{\}$/) peeled = $1; else plain = $1 } END { print (peeled != "" ? peeled : plain) }')
[ "$remote_commit" = "$commit" ] || die "the tag $tag is another commit on GitHub than here"

umask 077
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tree=$work/tree
mkdir "$tree"
# autocrlf=false: the files as they are in git, with LF, also on Windows.
git -c core.autocrlf=false -c core.eol=lf archive "$tag" | tar -xf - -C "$tree"
[ -f "$tree/scripts/stack/deploy-remote.sh" ] || die "$tag is older than this deploy script: it has no scripts/stack/deploy-remote.sh"
log "files of $tag (${commit:0:12})"

# --- 2. Settings and stack files ----------------------------------------------------------

settings=stack/env/staging.env
[ -f "$settings" ] || die "$settings is missing: copy $settings.example and fill it in"
tr -d '\r' <"$settings" >"$tree/$settings"
settings=$tree/stack/env/staging.env

problems=()
while IFS= read -r line; do
  case "$line" in ""|"#"*) continue ;; esac
  # The file is loaded by a shell: only plain NAME=value lines, spaces only in double quotes.
  [[ "$line" =~ ^[A-Z][A-Z0-9_]*=([^[:space:]\"\'\$\;\&\|\<\>\(\)\`\\]*|\"[^\"\$\`\\]*\")[[:space:]]*$ ]] ||
    problems+=("${line%%=*}: not a plain NAME=value line")
done <"$settings"

# setting <file> <NAME>: its value without quotes.
setting() {
  local value
  value=$(stack_env_value "$1" "$2")
  value=${value#\"}
  printf '%s' "${value%\"}"
}
# Required: every ${NAME:?...} of the stack files that does not come from another file.
required=$(cd "$tree/stack" && grep -hvE '^ *#' stack.yml stack.proxy.yml stack.staging.yml | grep -oE '\$\{[A-Z][A-Z0-9_]*:\?' |
  tr -d '${:?' | grep -vE '^CONFIG_HASH_|_IMAGE$' | sort -u | paste -sd ' ' -) || required=
[ -n "$required" ] || die "cannot read the required settings from the stack files"
smtp_host=$(setting "$settings" SMTP_HOST)
placeholder_re='example\.(invalid|test|com|org|net)|(^|[^0-9])(192\.0\.2|198\.51\.100|203\.0\.113)\.|<|CHANGE'
while IFS= read -r name; do
  value=$(setting "$settings" "$name")
  if [ -z "$value" ]; then
    [[ " $required " != *" $name "* ]] || problems+=("$name: missing or empty")
  elif [[ "$value" =~ $placeholder_re ]]; then
    # Mailpit sends nothing, so the example sender is fine with it.
    [ "$name" = SMTP_FROM ] && [ "$smtp_host" = mailpit ] || problems+=("$name: still an example value")
  fi
done < <({ tr ' ' '\n' <<<"$required"; sed -n 's/^\([A-Z][A-Z0-9_]*\)=.*/\1/p' "$settings"; } | sed '/^$/d' | sort -u)

[ "$(setting "$settings" CLINGROVE_ENV)" = staging ] || problems+=("CLINGROVE_ENV: must be staging")
[ "$smtp_host" = mailpit ] || problems+=("SMTP_HOST: must be mailpit on staging, or real people get emails")
case "$(setting "$settings" TLS_MODE)" in
  internal|letsencrypt-staging|letsencrypt) ;;
  *) problems+=("TLS_MODE: must be internal, letsencrypt-staging or letsencrypt") ;;
esac
case " $(setting "$settings" KEYCLOAK_ADMIN_CIDRS) " in
  *" 0.0.0.0/0 "*|*"::/0 "*) problems+=("KEYCLOAK_ADMIN_CIDRS: open to everyone") ;;
esac
[ "$(setting "$settings" EDGE_SUBNET)" = "$(setting "$settings" PLATFORM_TRUSTED_PROXIES)" ] ||
  problems+=("PLATFORM_TRUSTED_PROXIES: must be the same as EDGE_SUBNET")
for pair in APP PLATFORM INTAKE AUTH; do
  [ "$(setting "$settings" "${pair}_URL")" = "https://$(setting "$settings" "${pair}_HOST")" ] ||
    problems+=("${pair}_URL: must be https:// and the host of ${pair}_HOST")
  if [ -f stack/env/production.env ] &&
    [ "$(setting "$settings" "${pair}_HOST")" = "$(setting stack/env/production.env "${pair}_HOST")" ]; then
    problems+=("${pair}_HOST: is the production address")
  fi
done
if [ "${#problems[@]}" -gt 0 ]; then
  printf 'deploy-staging:   %s\n' "${problems[@]}" >&2
  die "stack/env/staging.env is not ready, see above (nothing sent)"
fi
if [ "$(setting "$settings" HSTS_ENABLED)" = true ] && [ "$(setting "$settings" TLS_MODE)" != letsencrypt ]; then
  log "WARNING: HSTS_ENABLED=true with practice certificates: browsers that open the site will then refuse it"
fi
log "settings checked"

bash "$tree/scripts/stack/check.sh" >"$work/check.log" 2>&1 || {
  grep -v ' PASS ' "$work/check.log" >&2 || true
  die "make stack-check fails on the files of $tag (nothing sent)"
}
memory=$(
  cd "$tree"
  # shellcheck source=scripts/stack/lib.sh
  . scripts/stack/lib.sh
  stack_load_env staging
  docker compose -f "$STACK_FILE" -f "$STACK_PROXY_FILE" -f "$STACK_STAGING_FILE" config --format json | stack_memory_mib
) || die "the stack files do not work with stack/env/staging.env (nothing sent)"
log "stack files checked; memory limits: $memory MiB in total"

# --- 3. The script of clingrove-keycloak --------------------------------------------------

keycloak_dir=${CLINGROVE_KEYCLOAK_DIR:-../clingrove-keycloak}
# image_version <NAME>: X.Y.Z of image:X.Y.Z@sha256:...
image_version() { stack_env_value "$tree/deploy/images.env" "$1" | sed -nE 's/^.*:([0-9]+\.[0-9]+\.[0-9]+)@sha256:[0-9a-f]{64}$/\1/p'; }
keycloak_version=$(image_version KEYCLOAK_IMAGE)
[ -n "$keycloak_version" ] || die "KEYCLOAK_IMAGE in deploy/images.env has no version and digest"
[ "$(image_version KEYCLOAK_CONFIG_IMAGE)" = "$keycloak_version" ] ||
  die "KEYCLOAK_IMAGE and KEYCLOAK_CONFIG_IMAGE have different versions in deploy/images.env"
git -C "$keycloak_dir" rev-parse -q --verify "refs/tags/v$keycloak_version^{commit}" >/dev/null 2>&1 ||
  die "the tag v$keycloak_version (the pinned Keycloak image) is not in $keycloak_dir: git -C $keycloak_dir fetch --tags"
git -C "$keycloak_dir" show "v$keycloak_version:scripts/apply-admin-permissions.sh" 2>/dev/null | tr -d '\r' >"$tree/deploy/apply-admin-permissions.sh" ||
  die "clingrove-keycloak v$keycloak_version has no scripts/apply-admin-permissions.sh"
log "Keycloak permissions script of clingrove-keycloak v$keycloak_version"

# --- 4. Send and start --------------------------------------------------------------------

rm -rf "$tree/generated"
printf '%s\n%s\n' "$version" "$commit" >"$tree/RELEASE"
with_cr=$(cd "$tree" && grep -rIl $'\r' . || true)
while IFS= read -r file; do
  [ -z "$file" ] || sed -i 's/\r$//' "$tree/$file"
done <<<"$with_cr"

run=$version-$(date -u +%Y%m%dT%H%M%SZ)-$$
remote_log=/opt/clingrove/runs/$run/output.log
ssh_options=(-o ConnectTimeout=20 -o ServerAliveInterval=15 -o ServerAliveCountMax=4)
# MSYS_NO_PATHCONV: Git Bash would turn the server's paths into Windows paths.
on_server() { MSYS_NO_PATHCONV=1 ssh "${ssh_options[@]}" "$target" "$1"; }

# In its own session, without the connection's input and output: it survives a lost connection.
# exit appears last and holds the exit code.
start="set -eu
umask 077
in=/opt/clingrove/incoming/$run
out=/opt/clingrove/runs/$run
mkdir -p /opt/clingrove/incoming /opt/clingrove/runs
mkdir \"\$in\"
tar -xzf - --no-same-owner --no-same-permissions -C \"\$in\" || { rm -rf \"\$in\"; exit 1; }
chmod 600 \"\$in/stack/env/staging.env\"
mkdir \"\$out\"
DEPLOY_WAIT_SECONDS=$wait_seconds setsid nohup bash -c 'echo \$\$ >\"${remote_log%/*}/pid\"
bash /opt/clingrove/incoming/$run/scripts/stack/deploy-remote.sh deploy $version
echo \$? >\"${remote_log%/*}/exit.new\"; mv \"${remote_log%/*}/exit.new\" \"${remote_log%/*}/exit\"' >\"\$out/output.log\" 2>&1 </dev/null &
while [ ! -s \"\$out/pid\" ]; do sleep 0.2; done"

on_server true </dev/null || die "cannot connect to STAGING_SSH; nothing was sent"
log "sending $version"
code=0
tar -C "$tree" --owner=0 --group=0 --numeric-owner -czf - . | on_server "$start" || code=$?
[ "$code" -eq 0 ] || [ "$code" -eq 255 ] || die "the server did not accept the files (exit $code); nothing was deployed"

trap 'echo; log "stopped watching; the deploy goes on on the server, output: $remote_log"; exit 130' INT
seen=$work/seen
: >"$seen"
failures=0
while :; do
  lines=$(wc -l <"$seen")
  follow="d=/opt/clingrove/runs/$run
[ -s \"\$d/pid\" ] || { echo DEPLOY_EXIT=none; exit 0; }
tail -n +$((lines + 1)) -f \"\$d/output.log\" &
t=\$!
while [ ! -f \"\$d/exit\" ] && kill -0 \"\$(cat \"\$d/pid\")\" 2>/dev/null; do sleep 1; done
sleep 2
kill \"\$t\" 2>/dev/null
echo \"DEPLOY_EXIT=\$(cat \"\$d/exit\" 2>/dev/null || echo lost)\""
  # The last line is for this script, not for the screen.
  on_server "$follow" </dev/null | tr -d '\r' | tee -a "$seen" | sed -u '/^DEPLOY_EXIT=/d' || true
  answer=$(sed -n 's/^DEPLOY_EXIT=//p' "$seen" | tail -n 1)
  [ -z "$answer" ] || break
  if [ "$(wc -l <"$seen")" -gt "$lines" ]; then failures=0; else failures=$((failures + 1)); fi
  [ "$failures" -lt 20 ] ||
    die "no connection to the server. The deploy may still be running there: look at $remote_log and /var/log/clingrove-deploy.log"
  log "the connection dropped; the deploy goes on on the server. Connecting again"
  sleep 5
done
case "$answer" in
  0) log "PASS $version is running on staging" ;;
  none) die "the deploy did not start on the server; nothing was changed" ;;
  lost) die "the deploy was killed on the server (restart?): look at the stack and at $remote_log" ;;
  *) echo "deploy-staging: FAIL exit code $answer from the server, see above" >&2 ;;
esac
[[ "$answer" =~ ^[0-9]+$ ]] || exit 1
exit "$answer"
