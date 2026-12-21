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
# Staging and production: Caddy in front (CLG-257). Used by check.sh only.
STACK_PROXY_FILE=stack/stack.proxy.yml
STACK_NAME=clingrove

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
