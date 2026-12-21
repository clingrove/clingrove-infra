#!/bin/sh
# Create missing secret files listed in secrets.manifest. Existing files are kept.
# A name ending in ":key32" creates secrets/<name without suffix> holding exactly 32
# random bytes, base64-encoded (openssl rand -base64 32). A name ending in ":dev" is
# created here like any other (dev stack); scripts/stack/create-secrets.sh never creates it
# on a server. Parsing and generation: scripts/secrets-lib.sh. Values are never printed.
set -eu

cd "$(dirname "$0")/.."
. scripts/secrets-lib.sh

manifest=secrets.manifest
dir=secrets

mkdir -p "$dir"
chmod 700 "$dir"

entries=$(secrets_manifest_list "$manifest")

while read -r name kind scope; do
  [ -n "$name" ] || continue
  file="$dir/$name"
  if [ -e "$file" ]; then
    echo "kept $name"
    continue
  fi
  if ! (umask 077 && secrets_gen_value "$kind" >"$file.tmp"); then
    rm -f "$file.tmp"
    echo "failed to generate value for $name" >&2
    exit 1
  fi
  mv "$file.tmp" "$file"
  chmod 600 "$file"
  echo "created $name"
done <<EOF
$entries
EOF
