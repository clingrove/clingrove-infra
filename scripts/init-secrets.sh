#!/bin/sh
# Create missing secret files listed in secrets.manifest. Existing files are kept.
set -eu

cd "$(dirname "$0")/.."

manifest=secrets.manifest
dir=secrets

mkdir -p "$dir"
chmod 700 "$dir"

gen() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | cut -c1-32
  else
    LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 32
  fi
}

while IFS= read -r line || [ -n "$line" ]; do
  name=$(printf '%s' "$line" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  case "$name" in
    ''|'#'*) continue ;;
  esac
  case "$name" in
    *[!a-z0-9_]*)
      echo "invalid secret name: '$name' (must match [a-z0-9_]+)" >&2
      exit 1
      ;;
  esac
  file="$dir/$name"
  if [ -e "$file" ]; then
    echo "kept $name"
    continue
  fi
  value=$(gen)
  if [ "${#value}" -ne 32 ]; then
    echo "failed to generate value for $name" >&2
    exit 1
  fi
  (umask 077 && printf '%s' "$value" >"$file")
  chmod 600 "$file"
  echo "created $name"
done <"$manifest"
