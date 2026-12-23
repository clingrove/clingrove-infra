#!/usr/bin/env bash
# Server side of a deploy (CLG-268). scripts/stack/deploy.sh sends the files and starts it; by hand,
# to go back, on the server: docs/production/deploy.md.
#
#   deploy-remote.sh deploy X.Y.Z      nothing else is accepted
#
# Works in /opt/clingrove: incoming/ (files just sent), releases/X.Y.Z (each with its own settings,
# stack/env/staging.env), env/staging.env (the settings in use), current (the last version that
# worked), runs/ (output of each deploy).
#
# 1. Takes a lock: a second deploy is refused at once.
# 2. Checks, changing nothing on failure: Swarm manager, settings, every secret of the stack with
#    label clingrove.env=staging, ports 80 and 443 free or used by our Caddy, free disk space.
# 3. Pulls every image that will run, by digest.
# 4. docker stack deploy with stack.yml, stack.proxy.yml and stack.staging.yml.
# 5. keycloak-config runs once for this deploy, then keycloak-permissions.sh and db-check.sh.
# 6. Waits until every service runs the digest of this version, healthy, not paused or rolled back.
# 7. Asks the four addresses through Caddy on this server.
# On failure: shows the tasks and filtered logs of the failing services, deploys the last version
# that worked again, once, and exits 1. A first deploy that fails is left as it is.
# On success: remembers the version, keeps the last 5 release folders. One line per deploy in
# /var/log/clingrove-deploy.log. Database migrations are never undone.
#
# DEPLOY_WAIT_SECONDS (900): how long the services may take. DEPLOY_MIN_DISK_GB (10).
set -euo pipefail

ROOT=/opt/clingrove
DEPLOY_LOG=/var/log/clingrove-deploy.log
KEEP_RELEASES=5
WAIT_SECONDS=${DEPLOY_WAIT_SECONDS:-900}
MIN_DISK_GB=${DEPLOY_MIN_DISK_GB:-10}

log() { echo "deploy: $*"; }
die() { echo "deploy: FAIL $*" >&2; exit 1; }

version_re='^(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$'
if [ "$#" -ne 2 ] || [ "$1" != deploy ] || ! [[ "$2" =~ $version_re ]]; then
  echo "deploy: FAIL only this is accepted: deploy X.Y.Z (three numbers, for example deploy 1.4.0)" >&2
  exit 2
fi
VERSION=$2
[[ "$WAIT_SECONDS" =~ ^[1-9][0-9]*$ ]] || die "DEPLOY_WAIT_SECONDS is not a number"
[[ "$MIN_DISK_GB" =~ ^[0-9]+$ ]] || die "DEPLOY_MIN_DISK_GB is not a number"

umask 077
cd "$(dirname "$0")/../.."
# shellcheck source=scripts/stack/lib.sh
. scripts/stack/lib.sh

STAGING_FILES=("$STACK_FILE" "$STACK_PROXY_FILE" "$STACK_STAGING_FILE")
SOURCE=$(pwd -P)
INCOMING=
case "$SOURCE" in "$ROOT"/incoming/*) INCOMING=$SOURCE ;; esac
CHANGING=no

# result <text>: the line of this deploy in the log.
result() {
  CHANGING=no
  printf '%s %s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$VERSION" "$1" >>"$DEPLOY_LOG"
}

on_exit() {
  if [ "$CHANGING" = yes ]; then
    result "stopped before the end"
    echo "deploy: FAIL stopped before the end: look at the stack, then deploy again" >&2
  fi
  # Files that never became a release.
  if [ -n "$INCOMING" ]; then rm -rf "$INCOMING"; fi
}
trap on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# load <release folder>: goes there and loads its variables, services and images.
load() {
  local name image replicas
  cd "$1"
  stack_load_env staging
  RUNNING=()
  STACK_IMAGES=()
  local services
  services=$(stack_config_services "${STAGING_FILES[@]}") || die "docker stack config refuses the stack files"
  while read -r name image replicas; do
    [ -n "$name" ] || continue
    [[ "$image" =~ @sha256:[0-9a-f]{64}$ ]] || die "the image of $name has no digest: $image"
    # 0 tasks: switched off in stack.staging.yml.
    [ "$replicas" != 0 ] || continue
    RUNNING+=("$name")
    STACK_IMAGES[$name]=$image
  done <<<"$services"
  [ "${#RUNNING[@]}" -gt 0 ] || die "no services found in the stack files"
}

# --- Bring a version up -------------------------------------------------------------------

# config_runs <old task id>: makes sure that keycloak-config has a new task. docker stack deploy
# starts one only when an image or a setting of it changed.
config_runs() {
  local i
  for i in 1 2 3 4 5 6; do
    [ "$(stack_kc_config_task)" = "$1" ] || return 0
    sleep 3
  done
  log "keycloak-config did not change: running it again for this deploy"
  docker service update --detach=true --quiet --force --with-registry-auth "${STACK_NAME}_keycloak-config" >/dev/null
  for i in 1 2 3 4 5 6 7 8 9 10; do
    [ "$(stack_kc_config_task)" = "$1" ] || return 0
    sleep 3
  done
  die "keycloak-config did not start"
}

# stack_deploy <-c file...>: docker stack deploy. Swarm refuses it with "update out of sequence"
# while it changes a service itself, for example at the end of its own rollback: tried again then.
stack_deploy() {
  local i out
  for i in 1 2 3 4 5 6; do
    if out=$(docker stack deploy --detach=true --with-registry-auth "$@" "$STACK_NAME" 2>&1); then return 0; fi
    [[ "$out" == *"update out of sequence"* ]] || break
    log "Swarm is still changing a service: trying again ($i)"
    sleep 10
  done
  tail -n 5 <<<"$out" >&2
  die "docker stack deploy failed"
}

# check_addresses: the four addresses, from this server, through Caddy.
check_addresses() {
  local deadline=$((SECONDS + 180)) name host path codes status tls=()
  case "$TLS_MODE" in
    internal)
      until stack_fetch_caddy_root; do
        [ "$SECONDS" -lt "$deadline" ] || die "Caddy has no test authority yet"
        sleep 3
      done
      tls=(--cacert "$CADDY_ROOT")
      ;;
    # Practice certificates: no computer trusts them. Without any certificate it still fails.
    letsencrypt-staging) tls=(--insecure) ;;
  esac
  while read -r name host path codes; do
    while :; do
      status=$(curl -sS --max-time 10 "${tls[@]}" -o /dev/null -w '%{http_code}' \
        --resolve "$host:443:127.0.0.1" "https://$host$path" 2>/dev/null) || true
      [[ ",$codes," != *",$status,"* ]] || break
      if [ "$SECONDS" -ge "$deadline" ]; then
        case "$status:$name" in
          000:*) stack_report_failure caddy ;;
          *:AUTH_HOST) stack_report_failure caddy keycloak ;;
          *) stack_report_failure caddy gateway ;;
        esac
        die "the address in $name answers HTTP $status through Caddy (000: no connection or no certificate)"
      fi
      sleep 5
    done
    log "$name answers through Caddy (HTTP $status)"
  done <<EOF
APP_HOST $APP_HOST / 200
PLATFORM_HOST $PLATFORM_HOST / 200,403,404
INTAKE_HOST $INTAKE_HOST / 200
AUTH_HOST $AUTH_HOST /realms/clingrove 200
EOF
  # PLATFORM_HOST: 403 or 404 when PLATFORM_ALLOWED_CIDRS leaves this server out. The gateway
  # answered, which is what counts here.
}

# bring_up <release folder>: runs in a subshell of its own (attempt), so die ends only this try.
bring_up() {
  local old_task off f args=()
  load "$1"
  install -m 600 stack/env/staging.env "$ROOT/env/staging.env"
  old_task=$(stack_kc_config_task)
  for f in "${STAGING_FILES[@]}"; do args+=(-c "$f"); done
  stack_deploy "${args[@]}"
  log "stack $STACK_NAME deployed; waiting up to $((WAIT_SECONDS / 60)) minutes for the services"
  config_runs "$old_task"
  stack_wait_services "$WAIT_SECONDS" postgres keycloak keycloak-config || die "$STACK_WAIT_ERROR"
  log "keycloak-config has completed"
  bash scripts/stack/keycloak-permissions.sh deploy/apply-admin-permissions.sh || die "the Keycloak permissions failed"
  bash scripts/stack/db-check.sh || die "the database check failed (docs/production/deploy.md, Common problems)"
  stack_wait_services "$WAIT_SECONDS" "${RUNNING[@]}" || die "$STACK_WAIT_ERROR"
  off=$(docker ps --filter "label=com.docker.stack.namespace=$STACK_NAME" --format '{{.Label "com.docker.swarm.service.name"}}' |
    grep -E "^${STACK_NAME}_(loki|alloy|grafana)$" || true)
  [ -z "$off" ] || die "must not run on staging: $(echo "$off" | paste -sd ' ' -)"
  log "every service runs the image of this version and is healthy"
  check_addresses
}

# attempt <release folder>: bring_up; returns its exit code. Not in an if or before ||: bash would
# then ignore set -e in it.
attempt() {
  local code
  set +e
  ( set -e; bring_up "$1" )
  code=$?
  set -e
  return "$code"
}

# --- 1. Lock ------------------------------------------------------------------------------

for tool in docker flock jq curl; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool is not installed on the server (apt install $tool); nothing changed"
done
mkdir -p "$ROOT/releases" "$ROOT/env" "$ROOT/runs" "$ROOT/incoming"
exec 9>>"$ROOT/deploy.lock"
flock -n 9 || die "another deploy is running ($(cat "$ROOT/deploy.running" 2>/dev/null || echo "version unknown")): this one is refused, nothing changed"
echo "version $VERSION, since $(date -u +%H:%M:%S) UTC" >"$ROOT/deploy.running"

RELEASE_DIR=$ROOT/releases/$VERSION
# The folder of the version in use while the same version is deployed again.
BEFORE_DIR=$ROOT/releases/.before-$VERSION
[ -n "$INCOMING" ] || SOURCE=$RELEASE_DIR
[ -f "$SOURCE/RELEASE" ] || die "there is no release folder $SOURCE: run make deploy-staging on the laptop; nothing changed"
[ "$(sed -n 1p "$SOURCE/RELEASE")" = "$VERSION" ] || die "$SOURCE holds another version; nothing changed"

# --- 2. Checks ----------------------------------------------------------------------------

log "version $VERSION on $(hostname)"
secrets_check_swarm_manager
( load "$SOURCE" ) || die "the files or settings of $VERSION are not usable; nothing changed"
load "$SOURCE"
[ "$CLINGROVE_ENV" = staging ] || die "the settings are not for staging (CLINGROVE_ENV); nothing changed"

mapfile -t secret_names < <(stack_secret_names "$STACK_FILE")
[ "${#secret_names[@]}" -gt 0 ] || die "no secrets found in $STACK_FILE"
secrets_split_existing staging "${secret_names[@]}"
[ "${#SECRETS_MISSING[@]}" -eq 0 ] ||
  die "Docker secrets missing: ${SECRETS_MISSING[*]} (scripts/stack/create-secrets.sh, docs/production/secrets.md); nothing changed"

for port in 80 443; do
  if stack_port_taken "$port" caddy; then
    die "port $port is used by another program, not by our Caddy; nothing changed"
  fi
done

docker_root=$(docker info --format '{{.DockerRootDir}}')
free_gb=$(df -Pk "$docker_root" | awk 'NR == 2 {print int($4 / 1048576)}')
[ "$free_gb" -ge "$MIN_DISK_GB" ] ||
  die "only $free_gb GB free for Docker, at least $MIN_DISK_GB GB needed (docs/production/deploy.md); nothing changed"
log "checks passed (${#secret_names[@]} secrets, $free_gb GB free)"

# --- 3. Images ----------------------------------------------------------------------------

mapfile -t images < <(printf '%s\n' "${STACK_IMAGES[@]}" "$KC_JOB_IMAGE" | sort -u)
stack_pull_images "${images[@]}" || die "an image could not be pulled; nothing changed"
log "images pulled (${#images[@]})"

# --- 4 to 7. Deploy -----------------------------------------------------------------------

previous=$(cat "$ROOT/current" 2>/dev/null || true)
CHANGING=yes
if [ -n "$INCOMING" ]; then
  if [ "$previous" = "$VERSION" ] && [ -d "$RELEASE_DIR" ] && [ ! -d "$BEFORE_DIR" ]; then
    mv "$RELEASE_DIR" "$BEFORE_DIR"
  fi
  rm -rf "$RELEASE_DIR"
  mv "$INCOMING" "$RELEASE_DIR"
  INCOMING=
fi
cd "$RELEASE_DIR"
touch "$RELEASE_DIR"

code=0
attempt "$RELEASE_DIR" || code=$?

if [ "$code" -eq 0 ]; then
  echo "$VERSION" >"$ROOT/current.new"
  mv -f "$ROOT/current.new" "$ROOT/current"
  rm -rf "$BEFORE_DIR"
  result success
  # Newest first; the current version is always kept.
  n=0
  while IFS= read -r name; do
    [[ "$name" =~ $version_re ]] || continue
    n=$((n + 1))
    if [ "$n" -gt "$KEEP_RELEASES" ] && [ "$name" != "$VERSION" ]; then
      rm -rf "${ROOT:?}/releases/$name"
      log "removed the old release folder $name"
    fi
  done < <(ls -1t "$ROOT/releases")
  find "$ROOT/runs" "$ROOT/incoming" -mindepth 1 -maxdepth 1 -mtime +30 -exec rm -rf {} +
  log "PASS version $VERSION is running"
  exit 0
fi

# --- Going back ---------------------------------------------------------------------------

log "version $VERSION failed, see above" >&2
if [ -z "$previous" ]; then
  result "failed, first deploy, left as it is"
  die "this was the first deploy, so there is no version to go back to. Nothing is tried again: the stack is left as it is for you to look at (docker service ls)"
fi
if [ "$previous" = "$VERSION" ]; then
  if [ ! -d "$BEFORE_DIR" ]; then
    result "failed, no other version to go back to"
    die "$VERSION is also the last version that worked, with the same files: nothing to go back to. The stack is left as it is for you to look at"
  fi
  rm -rf "$RELEASE_DIR"
  mv "$BEFORE_DIR" "$RELEASE_DIR"
fi
if [ ! -f "$ROOT/releases/$previous/RELEASE" ]; then
  result "failed, the folder of $previous is gone"
  die "cannot go back to $previous: its release folder is gone. The stack is left as it is for you to look at"
fi

# Swarm may still be rolling services back itself: give it up to two minutes to finish.
for ((i = 0; i < 24; i++)); do
  states=$(docker service ls -q --filter "label=com.docker.stack.namespace=$STACK_NAME" |
    xargs -r docker service inspect --format '{{if .UpdateStatus}}{{.UpdateStatus.State}}{{end}}' || true)
  grep -qE '^(updating|rollback_started)$' <<<"$states" || break
  sleep 5
done
log "going back to $previous, with the settings it had (database migrations are not undone)"
code=0
attempt "$ROOT/releases/$previous" || code=$?
if [ "$code" -ne 0 ]; then
  result "failed, going back to $previous failed too"
  die "GOING BACK TO $previous FAILED TOO. Nothing more is tried: look at the stack now (docker service ls)"
fi
result "failed, went back to $previous"
[ "$previous" != "$VERSION" ] || die "$VERSION did not work with the new settings; it is running again with its earlier settings"
die "version $VERSION did not work; $previous is running again"
