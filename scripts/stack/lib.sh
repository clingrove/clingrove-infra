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
STACK_NAME=clingrove
