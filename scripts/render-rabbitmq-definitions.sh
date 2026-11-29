#!/usr/bin/env bash
# Render generated/rabbitmq-definitions.json (CLG-78) from db/services.txt and secrets/.
# Users: clingrove_admin (administrator) and <svc>_svc per service key, all on vhost
# 'clingrove' only. No exchanges, queues, bindings or policies: publishers declare their
# exchanges and consumers their queues (LLD-PLT-04 G-15).
# Passwords are stored as rabbit_password_hashing_sha256 hashes:
#   base64(salt4 + sha256(salt4 + password)). Passwords are never printed.
# Needs bash and openssl.
set -euo pipefail

cd "$(dirname "$0")/.."

services=db/services.txt
secrets=secrets
out_dir=generated
out=$out_dir/rabbitmq-definitions.json
vhost=clingrove

command -v openssl >/dev/null 2>&1 || { echo "openssl is required" >&2; exit 1; }

read_secret() {
  local file=$secrets/$1 value
  if [ ! -r "$file" ]; then
    echo "secret $1 missing or unreadable (run: make init)" >&2
    exit 1
  fi
  value=$(tr -d '\r\n' <"$file")
  if [ -z "$value" ]; then
    echo "secret $1 is empty" >&2
    exit 1
  fi
  printf '%s' "$value"
}

# Hash of secret $1 in rabbit_password_hashing_sha256 format.
hash_secret() {
  local pw salt_hex esc i
  pw=$(read_secret "$1")
  salt_hex=$(openssl rand -hex 4)
  esc=
  for i in 0 2 4 6; do esc+="\\x${salt_hex:$i:2}"; done
  {
    printf "$esc"
    { printf "$esc"; printf '%s' "$pw"; } | openssl dgst -sha256 -binary
  } | openssl base64 -A
}

user_json() { # name hash tags_json
  printf '    {"name": "%s", "password_hash": "%s", "hashing_algorithm": "rabbit_password_hashing_sha256", "tags": %s, "limits": {}}' \
    "$1" "$2" "$3"
}

perm_json() { # user
  printf '    {"user": "%s", "vhost": "%s", "configure": ".*", "write": ".*", "read": ".*"}' "$1" "$vhost"
}

keys=()
while IFS= read -r line || [ -n "$line" ]; do
  key=$(printf '%s' "$line" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  case "$key" in ''|'#'*) continue ;; esac
  case "$key" in
    *[!a-z0-9_]*) echo "invalid service key: '$key'" >&2; exit 1 ;;
  esac
  keys+=("$key")
done <"$services"

users=$(user_json clingrove_admin "$(hash_secret mq_admin)" '["administrator"]')
perms=$(perm_json clingrove_admin)
for key in "${keys[@]}"; do
  users+=$',\n'$(user_json "${key}_svc" "$(hash_secret "mq_$key")" '[]')
  perms+=$',\n'$(perm_json "${key}_svc")
done

mkdir -p "$out_dir"
umask 077
tmp=$(mktemp "$out_dir/.rabbitmq-definitions.XXXXXX")
trap 'rm -f "$tmp"' EXIT
cat >"$tmp" <<EOF
{
  "users": [
$users
  ],
  "vhosts": [
    {"name": "$vhost", "description": "Clingrove services", "tags": [], "default_queue_type": "quorum",
     "metadata": {"description": "Clingrove services", "tags": [], "default_queue_type": "quorum"}}
  ],
  "permissions": [
$perms
  ]
}
EOF
# 600 by default (holds password hashes). CI sets RABBITMQ_DEFINITIONS_MODE=644 for its
# throwaway secrets: on Linux the rabbitmq container (uid 999) must be able to read the file.
chmod "${RABBITMQ_DEFINITIONS_MODE:-600}" "$tmp"
mv -f "$tmp" "$out"
trap - EXIT
echo "wrote $out ($((${#keys[@]} + 1)) users, vhost $vhost)"
