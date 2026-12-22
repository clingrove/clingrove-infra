# Shared helpers for scripts/stack/*.sh (CLG-253). Source it, do not run it:
#
#   . "$(dirname "$0")/lib.sh"
#
# The caller has set -euo pipefail and is in the repo root.

# shellcheck source=scripts/secrets-lib.sh
. scripts/secrets-lib.sh

# jq without CR: the Windows jq.exe ends its lines with CRLF, which would end up in names and
# comparisons. With pipefail the exit code is still jq's (jq -e keeps working).
jq() { command jq "$@" | tr -d '\r'; }

# stack_load_env <env>: render the web config for <env>, compute the config hashes and load
# stack/env/<env>.env, deploy/images.env and the hashes into the shell (exported), in that
# order. The three are joined, without CR characters, into generated/stack-<env>.env first,
# so a Windows checkout with CRLF files loads clean values. No secrets are read.
stack_load_env() {
  local env_name=$1 joined
  joined="generated/stack-${env_name}.env"
  # Called with bash: the scripts are not executable in git (mode 100644), as everywhere here.
  bash scripts/stack/render-web-config.sh "$env_name" >/dev/null
  mkdir -p generated
  bash scripts/stack/config-hashes.sh > generated/stack-config-hashes.env
  cat "stack/env/${env_name}.env" deploy/images.env generated/stack-config-hashes.env \
    | tr -d '\r' > "$joined"
  set -a
  # shellcheck disable=SC1090
  . "./$joined"
  set +a
}

# stack_secret_names [file]: the names under the top-level secrets: key of a stack file, one
# per line. Reads the YAML text: no docker compose run and no variables needed.
stack_secret_names() {
  tr -d '\r' <"${1:-$STACK_FILE}" | awk '
    /^secrets:/ { s = 1; next }
    s && /^[^[:space:]#]/ { s = 0 }
    s && /^  [a-z0-9_]+:/ { sub(/^  /, ""); sub(/:.*/, ""); print }'
}

# stack_secrets_problems <stack file> <manifest>: one line per secret of the stack file that
# is neither a non-dev name of the manifest nor rabbitmq_definitions (CLG-254); nothing when
# all are covered. Fails if the manifest is invalid.
stack_secrets_problems() {
  local entries name kind scope secret
  local -A scope_of=()
  entries=$(secrets_manifest_list "$2") || return 1
  while read -r name kind scope; do
    [ -n "$name" ] && scope_of[$name]=$scope
  done <<<"$entries"
  while read -r secret; do
    [ -n "$secret" ] && [ "$secret" != rabbitmq_definitions ] || continue
    case "${scope_of[$secret]:-}" in
      all) ;;
      dev) echo "$secret is marked :dev in $2 (dev only, never on a server)" ;;
      *) echo "$secret is not in $2" ;;
    esac
  done < <(stack_secret_names "$1")
}

# The files of the local stack, as docker compose -f / docker stack deploy -c arguments.
STACK_FILE=stack/stack.yml
STACK_LOCAL_FILE=stack/stack.local.yml
# Caddy in front (CLG-257): staging, production and the local HTTPS run.
STACK_PROXY_FILE=stack/stack.proxy.yml
# Mailpit: staging only, merged over stack.yml and stack.proxy.yml.
STACK_STAGING_FILE=stack/stack.staging.yml
# Local HTTPS run (CLG-258), merged over stack.yml and stack.proxy.yml.
STACK_LOCAL_HTTPS_FILE=stack/stack.local-https.yml
STACK_NAME=clingrove

# --- The two local modes (CLG-253, CLG-258) -------------------------------------------------
# local: make stack-up-local, plain HTTP, no proxy. local-https: make stack-up-local-https,
# behind Caddy with its own test certificates. Both use the same stack name, volumes and Docker
# secrets, so only one can run at a time.

# Public certificate of Caddy's test authority, copied out of the container (gitignored). Its
# private key never leaves the volume.
CADDY_ROOT=generated/caddy-local-root.crt

# stack_local_select <local|local-https>: sets the files, ports and curl options of a mode.
stack_local_select() {
  LOCAL_MODE=$1
  LOCAL_ENV_FILE=stack/env/$1.env
  case "$1" in
    local)
      LOCAL_STACK_FILES=("$STACK_FILE" "$STACK_LOCAL_FILE")
      LOCAL_PORTS="8080 8180 3000 8025"
      LOCAL_CURL=()
      LOCAL_UP="make stack-up-local"
      ;;
    local-https)
      LOCAL_STACK_FILES=("$STACK_FILE" "$STACK_PROXY_FILE" "$STACK_LOCAL_HTTPS_FILE")
      LOCAL_PORTS="80 443 3000 8025"
      LOCAL_CURL=(--cacert "$CADDY_ROOT")
      LOCAL_UP="make stack-up-local-https"
      ;;
    *) echo "unknown local mode: $1" >&2; return 1 ;;
  esac
}

# stack_running_mode: the mode of the deployed stack (local-https has the service caddy), or
# nothing when no stack is deployed.
stack_running_mode() {
  local names
  names=$(docker service ls --filter "label=com.docker.stack.namespace=$STACK_NAME" --format '{{.Name}}' 2>/dev/null | tr -d '\r') || return 0
  [ -n "$names" ] || return 0
  if grep -qx "${STACK_NAME}_caddy" <<<"$names"; then echo local-https; else echo local; fi
}

# stack_env_value <file> <NAME>: the last NAME=value of an env file, without CR.
stack_env_value() { tr -d '\r' <"$1" | sed -n "s/^$2=//p" | tail -n 1; }

# stack_container <service>: the id of the running container of a service, or nothing.
stack_container() {
  docker ps -q --filter "label=com.docker.swarm.service.name=${STACK_NAME}_$1" | tr -d '\r' | head -n 1
}

# --- Database (CLG-260) ---------------------------------------------------------------------
# Shared by db-check.sh and db-bootstrap.sh. The caller defines log and die.

# stack_db_select: sets DB_CID to the running postgres container of the stack. Stops if there is
# none, or if it is not healthy yet: on a first start the bootstrap may still be running in it.
stack_db_select() {
  local health
  docker info >/dev/null 2>&1 || die "Docker is not reachable"
  DB_CID=$(stack_container postgres)
  [ -n "$DB_CID" ] ||
    die "no running postgres container of stack $STACK_NAME on this Docker host (docker service ps ${STACK_NAME}_postgres)"
  health=$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$DB_CID" | tr -d '\r')
  [ "$health" = healthy ] || die "postgres is not healthy yet (health: $health); wait until it is, then run this again"
}

# stack_db_file <name>: a file of /clingrove-db in the container, the ones bootstrap.sh reads.
# MSYS_NO_PATHCONV: Git Bash would turn the container path into a Windows path.
stack_db_file() {
  MSYS_NO_PATHCONV=1 docker exec "$DB_CID" cat "/clingrove-db/$1" | tr -d '\r'
}

# stack_db_warn_not_deployed: warns when db/ of this checkout is not what the container has.
stack_db_warn_not_deployed() {
  local name deployed changed=()
  for name in bootstrap.sh services.txt extensions.txt extra-roles.txt; do
    deployed=$(stack_db_file "$name") || die "cannot read /clingrove-db/$name in the postgres container"
    [ "$deployed" = "$(tr -d '\r' <"db/$name")" ] || changed+=("db/$name")
  done
  [ "${#changed[@]}" -eq 0 ] ||
    log "WARNING: not deployed, so not used here: ${changed[*]} (this checkout differs from the running postgres; deploy first)" >&2
}

# stack_fetch_caddy_root: copies the certificate of Caddy's test authority to $CADDY_ROOT, to
# trust it explicitly (curl --cacert). Fails if Caddy does not run or has none yet.
stack_fetch_caddy_root() {
  local cid
  cid=$(stack_container caddy)
  [ -n "$cid" ] || return 1
  mkdir -p generated
  # MSYS_NO_PATHCONV: Git Bash would turn the container path into a Windows path.
  MSYS_NO_PATHCONV=1 docker exec "$cid" cat /data/caddy/pki/authorities/local/root.crt >"$CADDY_ROOT.tmp" 2>/dev/null || return 1
  grep -q 'BEGIN CERTIFICATE' "$CADDY_ROOT.tmp" || return 1
  mv -f "$CADDY_ROOT.tmp" "$CADDY_ROOT"
}

# stack_kc_login_status <Keycloak URL> <client id> <return address>: HTTP status of the login page
# for that return address: 200 when the realm allows it, 400 when it does not.
stack_kc_login_status() {
  curl -sS --max-time 15 ${LOCAL_CURL[@]+"${LOCAL_CURL[@]}"} -o /dev/null -w '%{http_code}' -G \
    --data-urlencode "client_id=$2" --data-urlencode "redirect_uri=$3" \
    --data-urlencode response_type=code --data-urlencode scope=openid \
    --data-urlencode code_challenge_method=S256 \
    --data-urlencode code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM \
    "$1/realms/clingrove/protocol/openid-connect/auth" || true
}

# stack_kc_admin_header <Keycloak URL> <password file> <header file>: admin token of kcadmin as a
# mode-600 header file for curl -H @file. The password goes on stdin; neither is printed.
stack_kc_admin_header() {
  local status
  status="$(tr -d '\r\n' <"$2" | curl -sS --max-time 30 ${LOCAL_CURL[@]+"${LOCAL_CURL[@]}"} -o "$3.json" -w '%{http_code}' \
      --data-urlencode "grant_type=password" \
      --data-urlencode "client_id=admin-cli" \
      --data-urlencode "username=kcadmin" \
      --data-urlencode "password@-" \
      "$1/realms/master/protocol/openid-connect/token")" || { echo "admin token request to $1 failed" >&2; return 1; }
  [ "$status" = 200 ] || { echo "admin token request to $1 returned HTTP $status" >&2; return 1; }
  (umask 077 && jq -r '"Authorization: Bearer " + .access_token' "$3.json" >"$3")
  rm -f "$3.json"
}

# --- Swarm secrets (CLG-254, CLG-255) -----------------------------------------------------
# Shared by create-secrets.sh and restore-secrets.sh. The caller defines log and die.

# The file in every encrypted copy that states its environment (test, staging or production).
# Not a secret name: those match [a-z0-9_]+.
SECRETS_ENV_FILE=clingrove.env

# secrets_server_names <manifest>: the Docker secrets of a server, one per line: every
# manifest name not marked :dev, then rabbitmq_definitions. Fails if the manifest is invalid.
secrets_server_names() {
  local entries name kind scope
  entries=$(secrets_manifest_list "$1") || return 1
  while read -r name kind scope; do
    if [ -n "$name" ] && [ "$scope" = all ]; then echo "$name"; fi
  done <<<"$entries"
  echo rabbitmq_definitions
}

# secrets_check_stack <stack file> <manifest>: stops unless every secret of the stack file is a
# server name of the manifest (secrets_server_names).
secrets_check_stack() {
  local problems
  problems=$(stack_secrets_problems "$1" "$2") || die "$2 is invalid"
  [ -z "$problems" ] || die "$1 needs secrets this script cannot handle: $(echo "$problems" | paste -sd ';' -)"
  [ -n "$(stack_secret_names "$1")" ] || die "no secrets found under secrets: in $1"
}

# secrets_check_tools <tool...>: stops if one is not installed.
secrets_check_tools() {
  local tool
  for tool in "$@"; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool is not installed (docs/production/secrets.md)"
  done
}

secrets_dinfo() { docker info --format "$1" 2>/dev/null | tr -d '\r'; }

# secrets_check_swarm_manager: stops unless Docker answers and this node is a Swarm manager.
secrets_check_swarm_manager() {
  docker info >/dev/null 2>&1 || die "Docker is not reachable"
  [ "$(secrets_dinfo '{{.Swarm.LocalNodeState}}')" = active ] && [ "$(secrets_dinfo '{{.Swarm.ControlAvailable}}')" = true ] ||
    die "this Docker is not a Swarm manager (docker info: Swarm, Is Manager)"
}

# secrets_split_existing <env> <name...>: sets the arrays SECRETS_PRESENT (Docker secrets that
# exist) and SECRETS_MISSING, in the order given. Stops if one that exists has another or no
# clingrove.env label.
secrets_split_existing() {
  local env_name=$1 name label
  shift
  local -A exists=()
  local wrong=()
  SECRETS_PRESENT=()
  SECRETS_MISSING=()
  while read -r name; do
    if [ -n "$name" ]; then exists[$name]=1; fi
  done < <(docker secret ls --format '{{.Name}}' | tr -d '\r')
  for name in "$@"; do
    if [ -n "${exists[$name]:-}" ]; then SECRETS_PRESENT+=("$name"); else SECRETS_MISSING+=("$name"); fi
  done
  if [ "${#SECRETS_PRESENT[@]}" -gt 0 ]; then
    while read -r name label; do
      [ -n "$name" ] || continue
      [ "$label" != "<no value>" ] || label=
      [ "$label" = "$env_name" ] || wrong+=("$name (${label:-no label})")
    done < <(docker secret inspect --format '{{.Spec.Name}} {{index .Spec.Labels "clingrove.env"}}' "${SECRETS_PRESENT[@]}" | tr -d '\r')
  fi
  [ "${#wrong[@]}" -eq 0 ] ||
    die "Docker secrets exist without the label clingrove.env=$env_name: $(printf '%s, ' "${wrong[@]}" | sed 's/, $//'); made for another environment or by hand (nothing created)"
}

# secrets_show_target <env>: logs the Docker context, the server name and the environment, and
# sets SECRETS_SERVER.
secrets_show_target() {
  local context endpoint
  context=$(docker context show 2>/dev/null | tr -d '\r' || echo default)
  endpoint=${DOCKER_HOST:-$(docker context inspect --format '{{.Endpoints.docker.Host}}' "$context" 2>/dev/null | tr -d '\r' || true)}
  SECRETS_SERVER=$(secrets_dinfo '{{.Name}}')
  log "Docker context: $context ($endpoint)"
  log "server:         $SECRETS_SERVER"
  log "environment:    $1 (label clingrove.env=$1)"
}

# secrets_confirm <env> <script name>: goes on only if the environment name is typed.
secrets_confirm() {
  local answer=
  printf '%s: type the environment name (%s) to create them on %s: ' "$2" "$1" "$SECRETS_SERVER"
  read -r answer || true
  answer=${answer%$'\r'}
  [ "$answer" = "$1" ] || die "you typed '$answer', not '$1' (nothing created)"
}

# secrets_work_dir: a new private folder (umask 077) on stdout, in /dev/shm (memory) when it
# exists and is usable (Git Bash has one that is not), otherwise in ${TMPDIR:-/tmp}.
secrets_work_dir() {
  (umask 077 && { mktemp -d /dev/shm/clingrove-secrets.XXXXXX 2>/dev/null ||
    mktemp -d "${TMPDIR:-/tmp}/clingrove-secrets.XXXXXX"; })
}

# --- Keycloak setup (CLG-267) ---------------------------------------------------------------
# Shared by keycloak-permissions.sh and create-super-user.sh. The caller defines log and die and
# runs stack_kc_job_traps before stack_kc_job.

# Tools for the one-off jobs: bash, curl and jq, which no image of the stack has together.
# Exact version and digest (multi-arch index): change both together.
KC_JOB_IMAGE=mcr.microsoft.com/azure-cli:2.77.0@sha256:d41153958a61392a4c9db1591e33b533ca8ab8b59529d212d06bb6ec7e9c1f25

# stack_kc_select: stops unless this is a Swarm manager with the stack's Keycloak. Sets
# KC_ADMIN_SECRET, the Docker secret that holds kcadmin's password: normally kc_admin, another
# name while it is being changed (docs/production/secrets.md); and KC_ENV, its clingrove.env label.
stack_kc_select() {
  local service
  secrets_check_swarm_manager
  for service in keycloak keycloak-config; do
    docker service inspect "${STACK_NAME}_$service" >/dev/null 2>&1 ||
      die "service ${STACK_NAME}_$service not found: deploy the stack first (docs/production/stack.md)"
  done
  KC_ADMIN_SECRET=$(docker service inspect "${STACK_NAME}_keycloak-config" --format \
    '{{range .Spec.TaskTemplate.ContainerSpec.Secrets}}{{if eq .File.Name "kc_admin"}}{{.SecretName}}{{end}}{{end}}' | tr -d '\r')
  [ -n "$KC_ADMIN_SECRET" ] || die "${STACK_NAME}_keycloak-config has no secret kc_admin"
  KC_ENV=$(docker secret inspect "$KC_ADMIN_SECRET" --format '{{index .Spec.Labels "clingrove.env"}}' | tr -d '\r')
  [ -n "$KC_ENV" ] && [ "$KC_ENV" != "<no value>" ] ||
    die "the Docker secret $KC_ADMIN_SECRET has no label clingrove.env (docs/production/secrets.md)"
}

# stack_kc_healthy: all tasks of keycloak run (Swarm counts a task only once it is healthy) and
# no update is in progress.
stack_kc_healthy() {
  local update replicas
  update=$(docker service inspect --format '{{if .UpdateStatus}}{{.UpdateStatus.State}}{{end}}' "${STACK_NAME}_keycloak" 2>/dev/null | tr -d '\r') || return 1
  case "$update" in ""|completed|rollback_completed) ;; *) return 1 ;; esac
  replicas=$(docker service ls --format '{{.Name}} {{.Replicas}}' | tr -d '\r' | awk -v s="${STACK_NAME}_keycloak" '$1 == s {print $2}')
  [[ "$replicas" =~ ^([0-9]+)/([0-9]+)$ ]] && [ "${BASH_REMATCH[1]}" = "${BASH_REMATCH[2]}" ] && [ "${BASH_REMATCH[1]}" -gt 0 ]
}

# stack_kc_config_state: complete, failed or running (the newest task of keycloak-config decides).
stack_kc_config_state() {
  local tasks first
  tasks=$(docker service ps --format '{{.DesiredState}}|{{.CurrentState}}' "${STACK_NAME}_keycloak-config" 2>/dev/null | tr -d '\r' || true)
  first=$(sed -n 1p <<<"$tasks")
  if [[ "$first" == *"|Complete"* ]]; then
    echo complete
    return
  fi
  if ! grep -qE '^(Running|Ready)\|' <<<"$tasks" && grep -qE '\|(Failed|Rejected)' <<<"$tasks"; then
    echo failed
  else
    echo running
  fi
}

# stack_kc_report <service>: its tasks and last log lines, on stderr.
stack_kc_report() {
  {
    echo "--- docker service ps $1"
    docker service ps --no-trunc --format '{{.Name}} {{.CurrentState}} {{.Error}}' "$1" 2>&1 | sed -n 1,5p || true
    echo "--- last log lines of $1"
    docker service logs --raw --tail 30 "$1" 2>&1 | tail -n 30 || true
  } >&2
}

# stack_kc_wait: waits until keycloak is healthy and keycloak-config has completed
# (KC_WAIT_SECONDS, default 600). Stops if the import failed or the time is over.
stack_kc_wait() {
  local seconds=${KC_WAIT_SECONDS:-600} deadline config pending
  deadline=$((SECONDS + seconds))
  while :; do
    pending=()
    stack_kc_healthy || pending+=(keycloak)
    config=$(stack_kc_config_state)
    if [ "$config" = failed ]; then
      stack_kc_report "${STACK_NAME}_keycloak-config"
      die "keycloak-config failed (realm import), see above; nothing was done"
    fi
    [ "$config" = complete ] || pending+=(keycloak-config)
    [ "${#pending[@]}" -gt 0 ] || break
    if [ "$SECONDS" -ge "$deadline" ]; then
      for config in "${pending[@]}"; do stack_kc_report "${STACK_NAME}_$config"; done
      die "not ready after $seconds seconds: ${pending[*]}; nothing was done"
    fi
    log "waiting for: ${pending[*]}"
    sleep 5
  done
  log "keycloak is healthy and keycloak-config has completed"
}

# The job that runs, or nothing. Its name is also the name of its script (a Swarm config) and of
# its input (a Swarm secret).
KC_JOB=

# stack_kc_job_cleanup: removes the job's service, config and secret.
stack_kc_job_cleanup() {
  local kind i left=()
  [ -n "$KC_JOB" ] || return 0
  # A second Ctrl+C must not stop the cleanup.
  trap '' INT TERM HUP
  for kind in service config secret; do
    for i in 1 2 3 4 5 6 7 8 9 10; do
      docker "$kind" inspect "$KC_JOB" >/dev/null 2>&1 || break
      docker "$kind" rm "$KC_JOB" >/dev/null 2>&1 || sleep 1
    done
    if docker "$kind" inspect "$KC_JOB" >/dev/null 2>&1; then left+=("docker $kind rm $KC_JOB"); fi
  done
  [ "${#left[@]}" -eq 0 ] || log "WARNING: not removed; run: $(printf '%s; ' "${left[@]}")" >&2
  KC_JOB=
}

# stack_kc_job_traps: the cleanup on every exit, also Ctrl+C and a lost SSH connection.
stack_kc_job_traps() {
  trap stack_kc_job_cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
}

# stack_kc_job <name> <script> [docker service create options...]: runs a bash script once on
# the network internal, where http://keycloak:8080 answers, as a Swarm service without restart.
# kcadmin's password is the file /run/secrets/kc_admin; stdin, if KC_JOB_INPUT=yes, is the file
# /run/secrets/input. Neither is ever an argument or a variable. Prints the job's output;
# returns 1, with the last lines on stderr, when it fails.
stack_kc_job() {
  local name=clingrove-kc-$1 script=$2 seconds=${KC_JOB_SECONDS:-600} deadline task out i
  local options=()
  shift 2
  if docker service inspect "$name" >/dev/null 2>&1; then
    die "the service $name exists: another run is busy, or one was killed (then: docker service rm $name)"
  fi
  # From here on the names are this run's. A killed run may have left its config or secret.
  KC_JOB=$name
  docker config rm "$name" >/dev/null 2>&1 || true
  docker secret rm "$name" >/dev/null 2>&1 || true

  tr -d '\r' <"$script" | docker config create "$name" - >/dev/null || die "cannot store the script as a Swarm config"
  if [ "${KC_JOB_INPUT:-no}" = yes ]; then
    docker secret create "$name" - >/dev/null || die "cannot store the input as a Swarm secret"
    options+=(--secret "source=$name,target=input,uid=65534,gid=65534,mode=0400")
  fi
  # MSYS_NO_PATHCONV: Git Bash would turn the container paths into Windows paths.
  MSYS_NO_PATHCONV=1 docker service create --detach --quiet --name "$name" \
    --restart-condition none --network "${STACK_NAME}_internal" \
    --user 65534:65534 --read-only --cap-drop ALL --limit-memory 128M \
    --mount type=tmpfs,destination=/tmp,tmpfs-mode=1777 \
    --secret "source=$KC_ADMIN_SECRET,target=kc_admin,uid=65534,gid=65534,mode=0400" \
    --config "source=$name,target=/job/run.sh,mode=0444" \
    --env KC_URL=http://keycloak:8080 \
    --env CLINGROVE_KC_ADMIN_PASSWORD_FILE=/run/secrets/kc_admin \
    ${options[@]+"${options[@]}"} "$@" \
    --entrypoint bash "$KC_JOB_IMAGE" /job/run.sh >/dev/null </dev/null || die "cannot start the service $name"
  log "running in the one-off service $name (the first run downloads its image)"

  deadline=$((SECONDS + seconds))
  while :; do
    task=$(docker service ps --no-trunc --format '{{.CurrentState}}|{{.Error}}' "$name" | tr -d '\r' | sed -n 1p) || task=
    case "$task" in Complete*|Failed*|Rejected*|Shutdown*|Orphaned*|Remove*) break ;; esac
    if [ "$SECONDS" -ge "$deadline" ]; then
      stack_kc_report "$name"
      echo "the job did not finish in $seconds seconds (${task:-no task})" >&2
      return 1
    fi
    sleep 2
  done
  # The log can lag a moment behind the end of the task.
  for i in 1 2 3 4 5; do
    out=$(docker service logs --raw "$name" 2>&1 | tr -d '\r') || out=
    [ -z "$out" ] || break
    sleep 1
  done
  case "$task" in
    Complete*) printf '%s\n' "$out" ;;
    *)
      printf '%s\n' "${out:-(no log lines)}" | tail -n 40 >&2
      echo "the job failed: $task" >&2
      return 1
      ;;
  esac
}
