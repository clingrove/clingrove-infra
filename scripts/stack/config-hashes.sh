#!/usr/bin/env bash
# Print the content hash of every file used as a Swarm config in stack/stack.yml (CLG-249).
# Swarm configs cannot be changed in place, so stack.yml names each config
# clingrove_<config>_${CONFIG_HASH_<CONFIG>}: a changed file gets a new name and
# docker stack deploy rolls the services that use it.
#
#   scripts/stack/config-hashes.sh            NAME=hash lines (an env file)
#   scripts/stack/config-hashes.sh --export   export NAME=hash lines (for eval)
#
#   scripts/stack/config-hashes.sh > generated/stack-config-hashes.env
#   eval "$(scripts/stack/config-hashes.sh --export)"
#
# Hash: first 12 hex characters of the file's sha256. Exit 1 if a file is missing or has
# CRLF line endings (configs run inside Linux containers; .gitattributes keeps them LF).
set -euo pipefail

cd "$(dirname "$0")/../.."

prefix=
case "${1:-}" in
  "") ;;
  --export) prefix="export " ;;
  -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "unknown argument: $1" >&2; exit 1 ;;
esac

# Variable name and file, one per config in stack/stack.yml.
configs=(
  "CONFIG_HASH_DB_BOOTSTRAP db/bootstrap.sh"
  "CONFIG_HASH_DB_SERVICES db/services.txt"
  "CONFIG_HASH_DB_EXTENSIONS db/extensions.txt"
  "CONFIG_HASH_DB_EXTRA_ROLES db/extra-roles.txt"
  "CONFIG_HASH_DB_INITDB db/initdb/10-bootstrap.sh"
  "CONFIG_HASH_RABBITMQ_CONF config/rabbitmq/rabbitmq.conf"
)

if command -v sha256sum >/dev/null 2>&1; then
  sha() { sha256sum "$1" | cut -c1-12; }
else
  sha() { shasum -a 256 "$1" | cut -c1-12; }
fi

status=0
out=()
for entry in "${configs[@]}"; do
  read -r name path <<<"$entry"
  if [ ! -f "$path" ]; then
    echo "config-hashes: missing $path" >&2
    status=1
    continue
  fi
  if grep -q $'\r' "$path"; then
    echo "config-hashes: $path has CRLF line endings; configs must be LF" >&2
    echo "  fix: rm $path && git checkout -- $path   (keeps the committed LF version)" >&2
    status=1
    continue
  fi
  out+=("${prefix}${name}=$(sha "$path")")
done

[ "$status" -eq 0 ] || exit 1
printf '%s\n' "${out[@]}"
