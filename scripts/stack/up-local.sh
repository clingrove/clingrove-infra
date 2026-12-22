#!/usr/bin/env bash
# Start the production stack on a single-node Swarm on this machine (CLG-253).
# Running it again updates the stack in place.
#
#   scripts/stack/up-local.sh           make stack-up-local: plain HTTP on 8080 and 8180
#   scripts/stack/up-local.sh --https   make stack-up-local-https: behind Caddy on 80 and 443
#                                       with its own test certificates (CLG-258)
#
# 1. Checks, changing nothing on failure: local Docker daemon (no remote DOCKER_HOST or
#    context), dev stack (compose project clingrove) and the other local mode not running, the
#    ports of the mode (and 3000 8025) free or used by this stack, make check-secrets, Swarm
#    inactive or a single node, no Docker secret of the stack without the label
#    clingrove.env=local. Warns below 10 GB of Docker memory.
# 2. Pulls the images (GHCR login needed for ghcr.io/clingrove).
# 3. docker swarm init on 127.0.0.1 if Swarm is inactive.
# 4. Creates the missing Docker secrets (label clingrove.env=local) from secrets/<name>;
#    rabbitmq_definitions from generated/rabbitmq-definitions.json (make rabbit-definitions).
# 5. docker stack deploy with stack.yml and stack.local.yml, or with stack.yml, stack.proxy.yml
#    and stack.local-https.yml.
# 6. Waits up to 15 minutes (STACK_WAIT_SECONDS) for every service, and keycloak-config to
#    complete, then runs apply-admin-permissions.sh from clingrove-keycloak and checks that the
#    realm accepts the login return addresses of this mode. With --https both go through Caddy
#    and trust its test certificate explicitly (generated/caddy-local-root.crt).
# Secret values are never printed and never passed as arguments.
set -euo pipefail

cd "$(dirname "$0")/../.."
# shellcheck source=scripts/stack/lib.sh
. scripts/stack/lib.sh

case "${1:-}" in
  "") stack_local_select local ;;
  --https) stack_local_select local-https ;;
  -h|--help) sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "unknown argument: $1" >&2; exit 1 ;;
esac

CLINGROVE_KEYCLOAK_DIR=${CLINGROVE_KEYCLOAK_DIR:-../clingrove-keycloak}
WAIT_SECONDS=${STACK_WAIT_SECONDS:-900}
LABEL=clingrove.env=local
MIN_MEMORY=$((10 * 1000 * 1000 * 1000))

log() { echo "stack-up-$LOCAL_MODE: $*"; }
die() { echo "stack-up-$LOCAL_MODE: FAIL $*" >&2; exit 1; }

# --- 1. Checks (nothing is changed before all of them pass) -----------------------------

command -v jq >/dev/null 2>&1 || die "jq is not installed"
command -v curl >/dev/null 2>&1 || die "curl is not installed"
[ -f "$CLINGROVE_KEYCLOAK_DIR/scripts/apply-admin-permissions.sh" ] ||
  die "clingrove-keycloak not found: $CLINGROVE_KEYCLOAK_DIR/scripts/apply-admin-permissions.sh (set CLINGROVE_KEYCLOAK_DIR)"

docker info >/dev/null 2>&1 || die "the Docker daemon is not reachable (start Docker Desktop)"

# Local daemon only: a remote DOCKER_HOST or context would deploy to another machine.
is_local_endpoint() {
  case "$1" in
    ""|unix://*|npipe://*) return 0 ;;
    *) return 1 ;;
  esac
}
is_local_endpoint "${DOCKER_HOST:-}" || die "DOCKER_HOST points to a remote daemon; unset it (this run is for this machine only)"
context=$(docker context show 2>/dev/null || echo default)
endpoint=$(docker context inspect --format '{{.Endpoints.docker.Host}}' "$context" 2>/dev/null || echo "")
is_local_endpoint "$endpoint" || die "docker context '$context' points to $endpoint; switch back with: docker context use default"

if [ -n "$(docker ps -q --filter label=com.docker.compose.project=clingrove)" ]; then
  die "the dev stack (compose project clingrove) is running; stop it first with: make down"
fi

# One local mode at a time: Swarm never changes the subnet of an existing network, and a deploy
# does not remove the services of the other mode.
running_mode=$(stack_running_mode)
if [ -n "$running_mode" ] && [ "$running_mode" != "$LOCAL_MODE" ]; then
  die "the stack is running in the other mode ($running_mode); stop it first with: make stack-down-local (volumes are kept)"
fi

# Ports: free, or published by this stack (a second run).
stack_ports=$(docker ps --filter "label=com.docker.stack.namespace=$STACK_NAME" --format '{{.Ports}}' 2>/dev/null || true)
for p in $LOCAL_PORTS; do
  if printf '%s\n' "$stack_ports" | grep -qE "(0\.0\.0\.0|\[::\]|::|127\.0\.0\.1):$p->"; then
    continue
  fi
  if (exec 3<>"/dev/tcp/127.0.0.1/$p") 2>/dev/null; then
    die "port $p is in use by another program (Windows: netstat -ano | findstr :$p)"
  fi
done

make --no-print-directory check-secrets || die "secrets are missing (run: make init)"

mem=$(docker info --format '{{.MemTotal}}')
if [ "$mem" -lt "$MIN_MEMORY" ]; then
  log "WARNING: Docker has $((mem / 1000 / 1000)) MB of memory; the stack's limits add up to about 9 GB. Give Docker 10 GB or more (Docker Desktop: Settings, Resources)."
fi

swarm_state=$(docker info --format '{{.Swarm.LocalNodeState}}')
case "$swarm_state" in
  inactive) ;;
  active)
    [ "$(docker info --format '{{.Swarm.ControlAvailable}}')" = "true" ] ||
      die "this node is a Swarm worker, not a manager; this run needs a single-node Swarm"
    nodes=$(docker node ls -q | wc -l)
    [ "$nodes" -le 1 ] || die "Swarm is active with $nodes nodes; this run is for a single-node Swarm only (nothing changed)"
    ;;
  *) die "Swarm is in state '$swarm_state'; fix it or leave it (docker swarm leave --force) first" ;;
esac

stack_load_env "$LOCAL_MODE"
compose_args=()
deploy_args=()
for f in "${LOCAL_STACK_FILES[@]}"; do
  compose_args+=(-f "$f")
  deploy_args+=(-c "$f")
done
merged_json=$(docker compose "${compose_args[@]}" config --format json)
mapfile -t secret_names < <(jq -r '.secrets | keys[]' <<<"$merged_json")
mapfile -t images < <(jq -r '[.services[].image] | unique[]' <<<"$merged_json")
mapfile -t services < <(jq -r '.services | keys[]' <<<"$merged_json")

# Existing secrets must carry the local label: never reuse a secret made for something else.
missing_secrets=()
if [ "$swarm_state" = "active" ]; then
  for name in "${secret_names[@]}"; do
    if label=$(docker secret inspect --format '{{index .Spec.Labels "clingrove.env"}}' "$name" 2>/dev/null); then
      [ "$label" = "local" ] ||
        die "Docker secret $name exists without the label $LABEL; it was not made by this script (remove it or use another Swarm; nothing changed)"
    else
      missing_secrets+=("$name")
    fi
  done
else
  missing_secrets=("${secret_names[@]}")
fi
for name in "${missing_secrets[@]}"; do
  [ "$name" = rabbitmq_definitions ] && continue
  [ -s "secrets/$name" ] || die "secrets/$name is missing or empty (run: make init)"
done
log "checks passed"

# --- 2. Images ---------------------------------------------------------------------------

for image in "${images[@]}"; do
  if ! out=$(docker pull -q "$image" 2>&1); then
    echo "$out" | tail -n 3 >&2
    case "$out" in
      *denied*|*unauthorized*|*authentication*)
        echo "stack-up-$LOCAL_MODE: cannot pull $image: log in to GHCR first:" >&2
        echo "  docker login ghcr.io -u <your GitHub user> --password-stdin" >&2
        echo "  (paste a GitHub token with read:packages on stdin; it is not stored in this repo)" >&2
        ;;
    esac
    die "pull failed: $image (nothing changed)"
  fi
done
log "images pulled (${#images[@]})"

# --- 3. Swarm ----------------------------------------------------------------------------

if [ "$swarm_state" = "inactive" ]; then
  docker swarm init --advertise-addr 127.0.0.1 --listen-addr 127.0.0.1:2377 >/dev/null
  log "single-node Swarm started on 127.0.0.1 (leave it with: docker swarm leave --force)"
fi

# --- 4. Secrets --------------------------------------------------------------------------

if [ "${#missing_secrets[@]}" -gt 0 ]; then
  for name in "${missing_secrets[@]}"; do
    if [ "$name" = rabbitmq_definitions ]; then
      make --no-print-directory rabbit-definitions >/dev/null
      src=generated/rabbitmq-definitions.json
    else
      src=secrets/$name
    fi
    docker secret create --label "$LABEL" "$name" "$src" >/dev/null
  done
  log "created ${#missing_secrets[@]} Docker secrets (label $LABEL)"
else
  log "all ${#secret_names[@]} Docker secrets exist"
fi

# --- 5. Deploy ---------------------------------------------------------------------------

docker stack deploy --with-registry-auth "${deploy_args[@]}" "$STACK_NAME" >/dev/null
log "stack $STACK_NAME deployed; waiting up to $((WAIT_SECONDS / 60)) minutes for every service"

# --- 6. Wait -----------------------------------------------------------------------------

# ready_service <name>: all desired tasks running (Swarm counts a task with a healthcheck as
# running only once it is healthy), checked again against the containers' health.
ready_service() {
  local svc="${STACK_NAME}_$1" replicas update
  # A rolling update in progress (after a redeploy) is not ready yet.
  update=$(docker service inspect --format '{{if .UpdateStatus}}{{.UpdateStatus.State}}{{end}}' "$svc" 2>/dev/null || echo missing)
  case "$update" in
    ""|completed) ;;
    paused|rollback_*) echo "$1" >> "$WORK_DIR/rolled-back"; return 1 ;;
    *) return 1 ;;
  esac
  replicas=$(docker service ls --filter "name=$svc" --format '{{.Name}} {{.Replicas}}' | awk -v s="$svc" '$1 == s {print $2}')
  [[ "$replicas" =~ ^([0-9]+)/([0-9]+) ]] || return 1
  [ "${BASH_REMATCH[1]}" = "${BASH_REMATCH[2]}" ] && [ "${BASH_REMATCH[2]}" -gt 0 ] || return 1
  [ -z "$(docker ps -q --filter "label=com.docker.swarm.service.name=$svc" --filter health=starting)" ] &&
    [ -z "$(docker ps -q --filter "label=com.docker.swarm.service.name=$svc" --filter health=unhealthy)" ]
}

# keycloak_config_state: complete, failed or running (the newest task decides).
keycloak_config_state() {
  local tasks first
  tasks=$(docker service ps --format '{{.DesiredState}}|{{.CurrentState}}' "${STACK_NAME}_keycloak-config" 2>/dev/null || true)
  first=$(head -n 1 <<<"$tasks")
  case "$first" in
    *"|Complete"*) echo complete; return ;;
  esac
  if ! grep -qE '^(Running|Ready)\|' <<<"$tasks" && grep -qE '\|(Failed|Rejected)' <<<"$tasks"; then
    echo failed
  else
    echo running
  fi
}

report_failure() {
  local svc
  for svc in "$@"; do
    echo "--- docker service ps ${STACK_NAME}_$svc" >&2
    docker service ps --no-trunc --format '{{.Name}} {{.CurrentState}} {{.Error}}' "${STACK_NAME}_$svc" 2>&1 | head -n 8 >&2 || true
    echo "--- last logs of ${STACK_NAME}_$svc" >&2
    docker service logs --no-task-ids --tail 40 "${STACK_NAME}_$svc" 2>&1 | tail -n 40 >&2 || true
  done
}

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
# Give Swarm a moment to start rolling the changed services before the first check.
sleep 5
deadline=$((SECONDS + WAIT_SECONDS))
while :; do
  rm -f "$WORK_DIR/rolled-back"
  pending=()
  for s in "${services[@]}"; do
    [ "$s" = keycloak-config ] && continue
    ready_service "$s" || pending+=("$s")
  done
  kc_state=$(keycloak_config_state)
  if [ "$kc_state" = failed ]; then
    report_failure keycloak-config
    die "keycloak-config failed (realm import); see above"
  fi
  [ "$kc_state" = complete ] || pending+=(keycloak-config)
  if [ -s "$WORK_DIR/rolled-back" ]; then
    mapfile -t rolled < "$WORK_DIR/rolled-back"
    report_failure "${rolled[@]}"
    die "update failed and was rolled back or paused: ${rolled[*]}"
  fi
  [ "${#pending[@]}" -eq 0 ] && break
  if [ "$SECONDS" -ge "$deadline" ]; then
    report_failure "${pending[@]}"
    die "not ready after $((WAIT_SECONDS / 60)) minutes: ${pending[*]}"
  fi
  log "waiting for: ${pending[*]}"
  sleep 15
done
log "every service is running (healthy where it has a healthcheck); keycloak-config complete"

# --- 7. Admin permissions (as make kc-apply) ---------------------------------------------

if [ "$LOCAL_MODE" = local-https ]; then
  # Caddy makes its certificates right after its start.
  deadline=$((SECONDS + 90))
  until stack_fetch_caddy_root &&
    curl -fsS --max-time 10 "${LOCAL_CURL[@]}" -o /dev/null "$AUTH_URL/realms/clingrove" 2>"$WORK_DIR/tls-error"; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      cat "$WORK_DIR/tls-error" >&2 || true
      report_failure caddy
      die "$AUTH_URL does not answer with a certificate of Caddy's test authority"
    fi
    sleep 3
  done
  log "$AUTH_URL answers with a certificate of Caddy's test authority ($CADDY_ROOT)"
  # The clingrove-keycloak script calls curl itself: this makes it trust Caddy's authority only.
  export CURL_CA_BUNDLE="$PWD/$CADDY_ROOT"
fi

KC_URL="$AUTH_URL" CLINGROVE_KC_ADMIN_PASSWORD_FILE=secrets/kc_admin \
  bash "$CLINGROVE_KEYCLOAK_DIR/scripts/apply-admin-permissions.sh"

# --- 8. Login return addresses -----------------------------------------------------------
# The realm is in the database, which both modes share: keycloak-config must have replaced the
# addresses of the other mode.

for pair in "clingrove-web $APP_URL" "clingrove-platform $PLATFORM_URL"; do
  read -r client url <<<"$pair"
  status=$(stack_kc_login_status "$AUTH_URL" "$client" "$url")
  [ "$status" = 200 ] ||
    die "Keycloak refuses the login return address $url of $client (HTTP $status); see: docker service logs clingrove_keycloak-config"
done
log "login return addresses: $APP_URL and $PLATFORM_URL"

if [ "$LOCAL_MODE" = local-https ]; then
  cat <<EOF

stack-up-local-https: the stack is up (made-up data only: these ports are open to your network).
  Clinic app      $APP_URL
  Platform app    $PLATFORM_URL
  Patient intake  $INTAKE_URL
  Keycloak        $AUTH_URL   (admin console: /admin/, user kcadmin, password secrets/kc_admin)
  Grafana         http://127.0.0.1:3000   (user admin, password secrets/grafana_admin)
  Mailpit         http://127.0.0.1:8025
The browser warns about the test certificate: open $AUTH_URL first and accept it there too, or the
login fails (docs/production/local-run.md).
Next: make stack-smoke-local-https, then make stack-super-user-local
EOF
  exit 0
fi

cat <<EOF

stack-up-local: the stack is up (made-up data only: these ports are open to your network).
  Clinic app      http://app.localhost:8080
  Platform app    http://platform.localhost:8080
  Patient intake  http://intake.localhost:8080
  Keycloak        http://127.0.0.1:8180   (admin console: user kcadmin, password secrets/kc_admin)
  Grafana         http://127.0.0.1:3000   (user admin, password secrets/grafana_admin)
  Mailpit         http://127.0.0.1:8025
Next: make stack-smoke-local, then make stack-super-user-local
EOF
