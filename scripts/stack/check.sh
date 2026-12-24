#!/usr/bin/env bash
# Check the stack files without secrets, a running daemon or a running stack (CLG-253).
# make stack-check runs it; so does CI (job stack-check) and make ci.
#
#   scripts/stack/check.sh
#
# 1. Renders the local web config, computes the config hashes and loads stack/env/local.env,
#    deploy/images.env and the hashes (scripts/stack/lib.sh).
# 2. docker compose config -q for stack/stack.yml alone, for stack.yml + stack.local.yml, for
#    stack.yml + stack.proxy.yml and, with stack/env/local-https.env, for stack.yml +
#    stack.proxy.yml + stack.local-https.yml, for stack.yml + stack.proxy.yml + stack.staging.yml,
#    and docker stack config for the same when the docker CLI has
#    it (Docker 25+).
# 3. Fails if stack.yml publishes a port, if a service other than alloy mounts the Docker
#    socket, if a ghcr.io/clingrove image has no @sha256 digest, or if the network internal is
#    not internal: true, in any result, or if a ${VAR:?message} message has a hyphen.
# 4. Fails if a secret of stack.yml is neither a non-dev name of secrets.manifest nor
#    rabbitmq_definitions, so scripts/stack/create-secrets.sh can create it (CLG-254).
# 5. With stack.proxy.yml (CLG-257): fails unless caddy alone publishes ports, exactly 80 and 443
#    (tcp, mode host), its image has a digest, it is only on edge without secrets, and the gateway
#    and Keycloak trust exactly the subnet of edge. Fails if AUTH_HOST is not the host of AUTH_URL
#    or PLATFORM_TRUSTED_PROXIES is not EDGE_SUBNET in the env files.
# 6. With stack.local-https.yml (CLG-258): fails unless exactly caddy 80 and 443, grafana 3000 and
#    mailpit 8025 are published, only the proxy and its two upstreams are on edge, the only added
#    service is mailpit, and Mailpit and Grafana are the same as in stack.local.yml.
# 7. With stack.staging.yml: fails unless caddy alone publishes ports, exactly 80 and 443, every
#    image has a digest, only the proxy and its two upstreams are on edge, the only added service
#    is mailpit, and mailpit alone is on mail_view, with internal as its only other network, no
#    volume and the version of stack.local.yml, and Loki, Alloy and Grafana have 0 tasks. Prints
#    the sum of the memory limits of the services that run. Fails if production settings (the example, and
#    production.env if it exists) use Mailpit as SMTP_HOST.
# 8. With stack.local.yml (local.env) and with stack.local-https.yml (local-https.env): fails
#    unless patient's CLINGROVE_APP_BASE_URL is APP_URL and its CLINGROVE_INTAKE_BASE_URL is
#    INTAKE_URL of that env file. Unset, patient falls back to a localhost address.
# Prints PASS or FAIL per check; exit 1 if any fails.
set -euo pipefail

cd "$(dirname "$0")/../.."
# shellcheck source=scripts/stack/lib.sh
. scripts/stack/lib.sh

case "${1:-}" in
  "") ;;
  -h|--help) sed -n '2,35p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "unknown argument: $1" >&2; exit 1 ;;
esac

command -v jq >/dev/null 2>&1 || { echo "stack-check: jq is not installed" >&2; exit 1; }
docker compose version >/dev/null 2>&1 || { echo "stack-check: docker compose v2 is not installed" >&2; exit 1; }

failed=0
pass() { echo "stack-check: PASS $*"; }
fail() { echo "stack-check: FAIL $*" >&2; failed=1; }

# First, in a subshell: the local env below must be the one that stays in generated/.
HTTPS_FILES="$STACK_FILE + $STACK_PROXY_FILE + $STACK_LOCAL_HTTPS_FILE"
https_json=$(
  stack_load_env local-https >&2
  docker compose -f "$STACK_FILE" -f "$STACK_PROXY_FILE" -f "$STACK_LOCAL_HTTPS_FILE" config -q >&2
  docker compose -f "$STACK_FILE" -f "$STACK_PROXY_FILE" -f "$STACK_LOCAL_HTTPS_FILE" config --format json
) || https_json=""
if [ -n "$https_json" ]; then
  pass "docker compose config -q: $HTTPS_FILES (local-https env)"
else
  fail "docker compose config -q: $HTTPS_FILES (local-https env)"
fi

stack_load_env local
pass "local env, image pins and config hashes loaded"

# Compose prints Windows paths on Windows; the checks below only look at names, images,
# ports and the socket path, so that does not matter.
alone_json=""
merged_json=""
proxy_json=""
staging_json=""
STAGING_FILES="$STACK_FILE + $STACK_PROXY_FILE + $STACK_STAGING_FILE"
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
if docker compose -f "$STACK_FILE" -f "$STACK_PROXY_FILE" config -q; then
  pass "docker compose config -q: $STACK_FILE + $STACK_PROXY_FILE"
  proxy_json=$(docker compose -f "$STACK_FILE" -f "$STACK_PROXY_FILE" config --format json)
else
  fail "docker compose config -q: $STACK_FILE + $STACK_PROXY_FILE"
fi
if docker compose -f "$STACK_FILE" -f "$STACK_PROXY_FILE" -f "$STACK_STAGING_FILE" config -q; then
  pass "docker compose config -q: $STAGING_FILES"
  staging_json=$(docker compose -f "$STACK_FILE" -f "$STACK_PROXY_FILE" -f "$STACK_STAGING_FILE" config --format json)
else
  fail "docker compose config -q: $STAGING_FILES"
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
  if docker stack config -c "$STACK_FILE" -c "$STACK_PROXY_FILE" >/dev/null; then
    pass "docker stack config: $STACK_FILE + $STACK_PROXY_FILE"
  else
    fail "docker stack config: $STACK_FILE + $STACK_PROXY_FILE"
  fi
  if docker stack config -c "$STACK_FILE" -c "$STACK_PROXY_FILE" -c "$STACK_LOCAL_HTTPS_FILE" >/dev/null; then
    pass "docker stack config: $HTTPS_FILES"
  else
    fail "docker stack config: $HTTPS_FILES"
  fi
  if docker stack config -c "$STACK_FILE" -c "$STACK_PROXY_FILE" -c "$STACK_STAGING_FILE" >/dev/null; then
    pass "docker stack config: $STAGING_FILES"
  else
    fail "docker stack config: $STAGING_FILES"
  fi
else
  echo "stack-check: SKIP docker stack config (not in this docker CLI; Docker 25+ has it)"
fi

# Old docker stack deploy (before Docker 23) reads ${VAR:?a-b} as a default value (it splits at
# the first hyphen) and deploys the message instead of failing: no hyphen in such messages.
bad=$(grep -nE '^[^#]*\$\{[A-Za-z_][A-Za-z0-9_]*:?\?[^}]*-[^}]*\}' "$STACK_FILE" "$STACK_LOCAL_FILE" "$STACK_PROXY_FILE" "$STACK_LOCAL_HTTPS_FILE" "$STACK_STAGING_FILE" | cut -d: -f1,2 || true)
if [ -z "$bad" ]; then
  pass "no \${VAR:?message} with a hyphen in the message"
else
  fail "\${VAR:?message} with a hyphen (old docker stack deploy reads it as a default): $(echo $bad)"
fi

# rules <label> <json>: the rules that hold for every result.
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
rules "$STACK_FILE + $STACK_PROXY_FILE" "$proxy_json"
rules "$HTTPS_FILES" "$https_json"
rules "$STAGING_FILES" "$staging_json"

# Reverse proxy (CLG-257).
if [ -n "$proxy_json" ]; then
  label="$STACK_FILE + $STACK_PROXY_FILE"
  ports=$(jq -r '[.services | to_entries[] | .key as $s | .value.ports[]?
      | "\($s):\(.published):\(.target):\(.protocol):\(.mode)"] | sort | join(" ")' <<<"$proxy_json")
  if [ "$ports" = "caddy:443:443:tcp:host caddy:80:80:tcp:host" ]; then
    pass "$label: only caddy publishes ports, 80 and 443 (tcp, mode host)"
  else
    fail "$label: published ports must be caddy 80 and 443 (tcp, mode host) only, got: ${ports:-none}"
  fi

  image=$(jq -r '.services.caddy.image // ""' <<<"$proxy_json")
  if [[ "$image" =~ ^caddy:[0-9]+\.[0-9]+\.[0-9]+@sha256:[0-9a-f]{64}$ ]]; then
    pass "$label: caddy image is an exact version with a digest"
  else
    fail "$label: caddy image must be caddy:X.Y.Z@sha256:<digest>, got: ${image:-none}"
  fi

  if jq -e '.services.caddy | ((.networks | keys) == ["edge"]) and ((.secrets // []) | length == 0)' >/dev/null <<<"$proxy_json"; then
    pass "$label: caddy is only on edge and has no secrets"
  else
    fail "$label: caddy must be on edge only, without secrets"
  fi

  if jq -e '(.networks.edge.ipam.config[0].subnet // "") as $n | $n != ""
      and .services.gateway.environment.PLATFORM_TRUSTED_PROXIES == $n
      and .services.keycloak.environment.KC_PROXY_TRUSTED_ADDRESSES == $n' >/dev/null <<<"$proxy_json"; then
    pass "$label: gateway and keycloak trust exactly the subnet of edge"
  else
    fail "$label: PLATFORM_TRUSTED_PROXIES and KC_PROXY_TRUSTED_ADDRESSES must be the subnet of edge"
  fi
fi

# Local HTTPS run (CLG-258).
if [ -n "$https_json" ] && [ -n "$merged_json" ] && [ -n "$proxy_json" ]; then
  label="$HTTPS_FILES"
  ports=$(jq -r '[.services | to_entries[] | .key as $s | .value.ports[]? | "\($s):\(.published)"] | sort | join(" ")' <<<"$https_json")
  if [ "$ports" = "caddy:443 caddy:80 grafana:3000 mailpit:8025" ]; then
    pass "$label: publishes only caddy 80 and 443, grafana 3000 and mailpit 8025"
  else
    fail "$label: published ports must be caddy 80 and 443, grafana 3000, mailpit 8025, got: ${ports:-none}"
  fi

  # The gateway and Keycloak trust every address on edge.
  on_edge=$(jq -r '[.services | to_entries[] | select((.value.networks // {}) | has("edge")) | .key] | sort | join(" ")' <<<"$https_json")
  if [ "$on_edge" = "caddy gateway keycloak" ]; then
    pass "$label: only caddy, gateway and keycloak are on edge"
  else
    fail "$label: only caddy, gateway and keycloak may be on edge, got: $on_edge"
  fi

  if jq -e '.services.gateway.environment.PLATFORM_TRUSTED_PROXIES == .networks.edge.ipam.config[0].subnet
      and .services.keycloak.environment.KC_PROXY_TRUSTED_ADDRESSES == .networks.edge.ipam.config[0].subnet' >/dev/null <<<"$https_json"; then
    pass "$label: gateway and keycloak trust exactly the subnet of edge"
  else
    fail "$label: gateway and keycloak must trust exactly the subnet of edge"
  fi

  added=$(comm -13 <(jq -r '.services | keys[]' <<<"$proxy_json" | sort) <(jq -r '.services | keys[]' <<<"$https_json" | sort) | paste -sd ' ' -)
  if [ "$added" = mailpit ]; then
    pass "$label: adds only the service mailpit"
  else
    fail "$label: may add only the service mailpit, got: ${added:-none}"
  fi

  same='[.services.mailpit, .services.grafana] | map(del(.networks))'
  if [ "$(jq -S "$same" <<<"$https_json")" = "$(jq -S "$same" <<<"$merged_json")" ]; then
    pass "$label: mailpit and grafana are the same as with $STACK_LOCAL_FILE (networks aside)"
  else
    fail "$label: mailpit or grafana differs from $STACK_LOCAL_FILE"
  fi
fi

# patient_urls <label> <json> <env file>: patient's public addresses are those of the env file.
patient_urls() {
  local label=$1 json=$2 env_file=$3 pair name var got want
  [ -n "$json" ] || return 0
  for pair in CLINGROVE_APP_BASE_URL:APP_URL CLINGROVE_INTAKE_BASE_URL:INTAKE_URL; do
    name=${pair%%:*}
    var=${pair#*:}
    got=$(jq -r --arg name "$name" '.services.patient.environment[$name] // ""' <<<"$json")
    want=$(stack_env_value "$env_file" "$var")
    if [ -n "$want" ] && [ "$got" = "$want" ]; then
      pass "$label: patient has $name = $var of $env_file"
    else
      fail "$label: patient's $name must be $var of $env_file (${want:-not set}), got: ${got:-none}"
    fi
  done
}
patient_urls "$STACK_FILE + $STACK_LOCAL_FILE" "$merged_json" stack/env/local.env
patient_urls "$HTTPS_FILES" "$https_json" stack/env/local-https.env

# Staging: Mailpit, never reachable from the internet (docs/production/staging-mail.md).
if [ -n "$staging_json" ] && [ -n "$proxy_json" ] && [ -n "$merged_json" ]; then
  label="$STAGING_FILES"
  ports=$(jq -r '[.services | to_entries[] | .key as $s | .value.ports[]?
      | "\($s):\(.published):\(.target):\(.protocol):\(.mode)"] | sort | join(" ")' <<<"$staging_json")
  if [ "$ports" = "caddy:443:443:tcp:host caddy:80:80:tcp:host" ]; then
    pass "$label: only caddy publishes ports, 80 and 443 (tcp, mode host)"
  else
    fail "$label: published ports must be caddy 80 and 443 (tcp, mode host) only, got: ${ports:-none}"
  fi

  bad=$(jq -r '.services | to_entries[]
      | select((.value.image // "") | test("@sha256:[0-9a-f]{64}$") | not)
      | "\(.key)=\(.value.image)"' <<<"$staging_json")
  if [ -z "$bad" ]; then
    pass "$label: every image is pinned by digest"
  else
    fail "$label: image without @sha256 digest: $(echo $bad)"
  fi

  # The gateway and Keycloak trust every address on edge.
  on_edge=$(jq -r '[.services | to_entries[] | select((.value.networks // {}) | has("edge")) | .key] | sort | join(" ")' <<<"$staging_json")
  if [ "$on_edge" = "caddy gateway keycloak" ]; then
    pass "$label: only caddy, gateway and keycloak are on edge"
  else
    fail "$label: only caddy, gateway and keycloak may be on edge, got: $on_edge"
  fi

  added=$(comm -13 <(jq -r '.services | keys[]' <<<"$proxy_json" | sort) <(jq -r '.services | keys[]' <<<"$staging_json" | sort) | paste -sd ' ' -)
  if [ "$added" = mailpit ]; then
    pass "$label: adds only the service mailpit"
  else
    fail "$label: may add only the service mailpit, got: ${added:-none}"
  fi

  on_view=$(jq -r '[.services | to_entries[] | select((.value.networks // {}) | has("mail_view")) | .key] | sort | join(" ")' <<<"$staging_json")
  if [ "$on_view" = mailpit ]; then
    pass "$label: only mailpit is on mail_view"
  else
    fail "$label: only mailpit may be on mail_view, got: ${on_view:-none}"
  fi

  # mail_view must not be internal: the SSH tunnel needs the address it gives on docker_gwbridge.
  if jq -e '(.services.mailpit.networks | keys) == ["internal", "mail_view"]
      and (.networks.mail_view.internal // false) == false
      and (.services.mailpit.volumes // [] | length) == 0' >/dev/null <<<"$staging_json"; then
    pass "$label: mailpit is on internal and mail_view only (mail_view not internal), without volumes"
  else
    fail "$label: mailpit must be on internal and mail_view only (mail_view not internal), without volumes"
  fi

  image=$(jq -r '.services.mailpit.image // ""' <<<"$staging_json")
  if [ "${image%%@*}" = "$(jq -r '.services.mailpit.image // ""' <<<"$merged_json")" ]; then
    pass "$label: mailpit has the version of $STACK_LOCAL_FILE"
  else
    fail "$label: mailpit does not have the version of $STACK_LOCAL_FILE, got: ${image:-none}"
  fi
fi

if [ -n "$staging_json" ]; then
  off=$(stack_off_services | sort | paste -sd ' ' -)
  # A global service ignores replicas.
  if [ "$off" = "alloy grafana loki" ] &&
    jq -e '[.services[] | select(.deploy.mode == "global")] | length == 0' >/dev/null <<<"$staging_json"; then
    pass "$STAGING_FILES: loki, alloy and grafana have 0 tasks, everything else runs"
  else
    fail "$STAGING_FILES: exactly loki, alloy and grafana must have 0 tasks, got: ${off:-none}"
  fi
  echo "stack-check: INFO $STAGING_FILES: memory limits add up to $(stack_memory_mib <<<"$staging_json") MiB (keycloak-config included, it runs only during a deploy)"
fi

env_value() { stack_env_value "$@"; }
# Production needs a real email service. production.env is gitignored: checked where it exists.
for env_file in stack/env/production.env.example stack/env/production.env; do
  [ -f "$env_file" ] || continue
  smtp_host=$(env_value "$env_file" SMTP_HOST)
  if [[ "${smtp_host,,}" == *mailpit* ]]; then
    fail "$env_file: SMTP_HOST is Mailpit, which sends no email: production needs a real email service"
  else
    pass "$env_file: SMTP_HOST is not Mailpit"
  fi
done
for env_file in stack/env/local.env stack/env/local-https.env stack/env/staging.env.example stack/env/production.env.example; do
  url_host=$(env_value "$env_file" AUTH_URL)
  url_host=${url_host#*://}
  url_host=${url_host%%:*}
  if [ -n "$url_host" ] && [ "$(env_value "$env_file" AUTH_HOST)" = "$url_host" ]; then
    pass "$env_file: AUTH_HOST is the host of AUTH_URL"
  else
    fail "$env_file: AUTH_HOST is not the host of AUTH_URL"
  fi
  # The local stack has no proxy: it trusts only loopback.
  [ "$env_file" != stack/env/local.env ] || continue
  if [ "$(env_value "$env_file" PLATFORM_TRUSTED_PROXIES)" = "$(env_value "$env_file" EDGE_SUBNET)" ]; then
    pass "$env_file: PLATFORM_TRUSTED_PROXIES is EDGE_SUBNET"
  else
    fail "$env_file: PLATFORM_TRUSTED_PROXIES is not EDGE_SUBNET"
  fi
done

if [ "$failed" -ne 0 ]; then
  echo "stack-check: some checks failed" >&2
  exit 1
fi
echo "stack-check: all checks passed"
