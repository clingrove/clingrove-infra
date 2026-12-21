#!/usr/bin/env bash
# Check the stack files without secrets, a running daemon or a running stack (CLG-253).
# make stack-check runs it; so does CI (job stack-check) and make ci.
#
#   scripts/stack/check.sh
#
# 1. Renders the local web config, computes the config hashes and loads stack/env/local.env,
#    deploy/images.env and the hashes (scripts/stack/lib.sh).
# 2. docker compose config -q for stack/stack.yml alone and for stack.yml + stack.local.yml,
#    and docker stack config for both when the docker CLI has it (Docker 25+).
# 3. Fails if stack.yml publishes a port, if a service other than alloy mounts the Docker
#    socket, if a ghcr.io/clingrove image has no @sha256 digest, or if the network internal is
#    not internal: true, in either result, or if a ${VAR:?message} message has a hyphen.
# 4. Fails if a secret of stack.yml is neither a non-dev name of secrets.manifest nor
#    rabbitmq_definitions, so scripts/stack/create-secrets.sh can create it (CLG-254).
# Prints PASS or FAIL per check; exit 1 if any fails.
set -euo pipefail

cd "$(dirname "$0")/../.."
# shellcheck source=scripts/stack/lib.sh
. scripts/stack/lib.sh

case "${1:-}" in
  "") ;;
  -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "unknown argument: $1" >&2; exit 1 ;;
esac

command -v jq >/dev/null 2>&1 || { echo "stack-check: jq is not installed" >&2; exit 1; }
docker compose version >/dev/null 2>&1 || { echo "stack-check: docker compose v2 is not installed" >&2; exit 1; }

failed=0
pass() { echo "stack-check: PASS $*"; }
fail() { echo "stack-check: FAIL $*" >&2; failed=1; }

stack_load_env local
pass "local env, image pins and config hashes loaded"

# Compose prints Windows paths on Windows; the checks below only look at names, images,
# ports and the socket path, so that does not matter.
alone_json=""
merged_json=""
if docker compose -f "$STACK_FILE" config -q; then
  pass "docker compose config -q: $STACK_FILE"
  alone_json=$(docker compose -f "$STACK_FILE" config --format json)
else
  fail "docker compose config -q: $STACK_FILE"
fi
if docker compose -f "$STACK_FILE" -f "$STACK_LOCAL_FILE" config -q; then
  pass "docker compose config -q: $STACK_FILE + $STACK_LOCAL_FILE"
  merged_json=$(docker compose -f "$STACK_FILE" -f "$STACK_LOCAL_FILE" config --format json)
else
  fail "docker compose config -q: $STACK_FILE + $STACK_LOCAL_FILE"
fi

# docker stack config exists from Docker 25 on; older CLIs only get the compose checks.
if docker stack --help 2>/dev/null | grep -qE '^[[:space:]]+config[[:space:]]'; then
  if docker stack config -c "$STACK_FILE" >/dev/null; then
    pass "docker stack config: $STACK_FILE"
  else
    fail "docker stack config: $STACK_FILE"
  fi
  if docker stack config -c "$STACK_FILE" -c "$STACK_LOCAL_FILE" >/dev/null; then
    pass "docker stack config: $STACK_FILE + $STACK_LOCAL_FILE"
  else
    fail "docker stack config: $STACK_FILE + $STACK_LOCAL_FILE"
  fi
else
  echo "stack-check: SKIP docker stack config (not in this docker CLI; Docker 25+ has it)"
fi

# Old docker stack deploy (before Docker 23) reads ${VAR:?a-b} as a default value (it splits at
# the first hyphen) and deploys the message instead of failing: no hyphen in such messages.
bad=$(grep -nE '^[^#]*\$\{[A-Za-z_][A-Za-z0-9_]*:?\?[^}]*-[^}]*\}' "$STACK_FILE" "$STACK_LOCAL_FILE" | cut -d: -f1,2 || true)
if [ -z "$bad" ]; then
  pass "no \${VAR:?message} with a hyphen in the message"
else
  fail "\${VAR:?message} with a hyphen (old docker stack deploy reads it as a default): $(echo $bad)"
fi

# rules <label> <json>: the rules that hold for both results.
rules() {
  local label=$1 json=$2 bad
  [ -n "$json" ] || return 0

  bad=$(jq -r '.services | to_entries[]
      | select(any(.value.volumes[]?; (.source // "") | test("docker\\.sock$")))
      | select(.key != "alloy") | .key' <<<"$json")
  if [ -z "$bad" ]; then
    pass "$label: only alloy mounts the Docker socket"
  else
    fail "$label: Docker socket mounted by: $(echo $bad)"
  fi

  bad=$(jq -r '.services | to_entries[]
      | select((.value.image // "") | startswith("ghcr.io/clingrove/"))
      | select((.value.image | test("@sha256:[0-9a-f]{64}$")) | not)
      | "\(.key)=\(.value.image)"' <<<"$json")
  if [ -z "$bad" ]; then
    pass "$label: every Clingrove image is pinned by digest"
  else
    fail "$label: Clingrove image without @sha256 digest: $(echo $bad)"
  fi

  if jq -e '.networks.internal.internal == true' >/dev/null <<<"$json"; then
    pass "$label: network internal is internal: true"
  else
    fail "$label: network internal is not internal: true"
  fi
}

if [ -n "$alone_json" ]; then
  bad=$(jq -r '.services | to_entries[] | select((.value.ports // []) | length > 0) | .key' <<<"$alone_json")
  if [ -z "$bad" ]; then
    pass "$STACK_FILE publishes no port"
  else
    fail "$STACK_FILE publishes ports in: $(echo $bad) (local ports belong in $STACK_LOCAL_FILE)"
  fi
fi
rules "$STACK_FILE" "$alone_json"

# Every secret of stack.yml can be created by scripts/stack/create-secrets.sh (CLG-254).
if ! problems=$(stack_secrets_problems "$STACK_FILE" secrets.manifest); then
  fail "secrets.manifest is invalid"
elif [ -z "$(stack_secret_names "$STACK_FILE")" ]; then
  fail "no secrets found under secrets: in $STACK_FILE"
elif [ -n "$problems" ]; then
  fail "$STACK_FILE secrets not covered: $(printf '%s; ' "$problems" | tr '\n' ';')"
else
  pass "every secret of $STACK_FILE is a non-dev name of secrets.manifest or rabbitmq_definitions"
fi
rules "$STACK_FILE + $STACK_LOCAL_FILE" "$merged_json"

if [ "$failed" -ne 0 ]; then
  echo "stack-check: some checks failed" >&2
  exit 1
fi
echo "stack-check: all checks passed"
