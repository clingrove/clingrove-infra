#!/usr/bin/env bash
# Restore the Docker secrets of the stack on a Swarm from encrypted copies (CLG-255).
#
#   scripts/stack/restore-secrets.sh <test|staging|production> --identity <age private key file> \
#     --from <file.age> [--from <file.age> ...]
#
# The copies are the .age files written by scripts/stack/create-secrets.sh. Each states its
# environment inside (the file clingrove.env); copies made before CLG-255 do not and are refused.
# 1. Checks, creating nothing on failure: every secret of stack/stack.yml is a manifest name
#    (not :dev) or rabbitmq_definitions; the identity file exists and is outside this repo;
#    every --from file exists; age, openssl, jq, tar and docker are installed; Docker is
#    reachable and this node is a Swarm manager.
# 2. Decrypts every copy into a private temporary folder (umask 077, in /dev/shm when it
#    exists, removed on every exit) and stops if a copy cannot be opened (wrong key, damaged
#    file), holds anything but plain files, states no environment or another one, holds a name
#    that is not a server secret of secrets.manifest or an empty value, or if two copies hold
#    different values for the same name. rabbitmq_definitions must hold the hash of every
#    mq_* value of the copies.
# 3. Existing secrets: any with another or no clingrove.env label -> stop. The others are
#    kept, not compared: Swarm never returns a value.
# 4. Shows the Docker context, server name, environment and the names to create and keep,
#    then goes on only after you type the environment name.
# 5. docker secret create --label clingrove.env=<env> <name> - (value on stdin), per missing
#    name found in the copies. On a failure it stops and names the secrets already created;
#    running it again creates the rest.
# Ends with the names created and kept, and the secrets of stack/stack.yml still missing.
# Values are never printed, never passed as arguments and never read from secrets/.
# Docs: docs/production/secrets.md.
set -euo pipefail

cd "$(dirname "$0")/../.."
# shellcheck source=scripts/stack/lib.sh
. scripts/stack/lib.sh

log() { echo "restore-secrets: $*"; }
die() { echo "restore-secrets: FAIL $*" >&2; exit 1; }
usage() { sed -n '/^# Restore the Docker secrets/,/^# Docs:/p' "$0" | sed 's/^# \{0,1\}//'; }

# --- 1. Checks (nothing is created before all of them pass) -------------------------------

env_name=
identity=
froms=()
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --identity) [ $# -ge 2 ] || die "--identity needs the age private key file"; identity=$2; shift 2 ;;
    --from) [ $# -ge 2 ] || die "--from needs an encrypted copy (.age)"; froms+=("$2"); shift 2 ;;
    test|staging|production)
      [ -z "$env_name" ] || die "more than one environment given"
      env_name=$1
      shift
      ;;
    *) die "unknown argument: $1 (see --help)" ;;
  esac
done
[ -n "$env_name" ] || die "give the environment: test, staging or production (see --help)"
[ -n "$identity" ] || die "--identity <age private key file> is required"
[ "${#froms[@]}" -gt 0 ] || die "--from <file.age> is required (it can be repeated)"

# Overridable for the tests only (scripts/stack/test-create-secrets.sh).
manifest=${CLINGROVE_SECRETS_MANIFEST:-secrets.manifest}
stack=${CLINGROVE_STACK_FILE:-$STACK_FILE}
[ -f "$manifest" ] || die "$manifest not found"
[ -f "$stack" ] || die "$stack not found"
secrets_check_stack "$stack" "$manifest"
mapfile -t names < <(secrets_server_names "$manifest")
declare -A known=()
for name in "${names[@]}"; do known[$name]=1; done

[ -f "$identity" ] && [ -r "$identity" ] || die "--identity $identity is not a readable file"
identity_abs="$(cd "$(dirname "$identity")" && pwd -P)/$(basename "$identity")"
repo_abs=$(pwd -P)
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
case "$(lower "$identity_abs")" in
  "$(lower "$repo_abs")"/*) die "--identity $identity is inside this repo; keep the private key outside it" ;;
esac
for from in "${froms[@]}"; do
  [ -f "$from" ] && [ -r "$from" ] && [ -s "$from" ] || die "--from $from is not a readable, non-empty file"
done

secrets_check_tools age openssl jq tar docker
secrets_check_swarm_manager

# --- 2. Decrypt and check the copies ------------------------------------------------------

work=
created=()
abort() {
  local message=$1
  if [ "${#created[@]}" -gt 0 ]; then
    message+="; created before the stop: ${created[*]} (run again to create the rest)"
  else
    message+="; no Docker secret created"
  fi
  die "$message"
}
umask 077
trap '[ -z "$work" ] || rm -rf "$work"' EXIT
trap 'echo >&2; abort "interrupted"' INT TERM
work=$(secrets_work_dir)

declare -A source_of=()  # name -> decrypted file holding its value
declare -A copy_of=()    # name -> the --from file it came from
i=0
for from in "${froms[@]}"; do
  i=$((i + 1))
  dir="$work/copy$i"
  mkdir "$dir"
  # Stdin and stdout, not paths: age.exe gets no Git Bash path to translate.
  if ! age -d -i "$identity" <"$from" >"$work/copy$i.tar" 2>"$work/age.err"; then
    die "cannot decrypt $from: $(head -n 1 "$work/age.err" | tr -d '\r' | cut -c1-200) (wrong key or damaged file; nothing created)"
  fi
  # Plain files with plain names only: no folders, links or paths.
  listing=$(tar -tvf "$work/copy$i.tar" 2>/dev/null | tr -d '\r') || die "$from does not hold a tar archive (damaged file; nothing created)"
  [ -n "$listing" ] || die "$from is empty (nothing created)"
  if grep -qv '^-' <<<"$listing"; then die "$from holds something other than plain files (nothing created)"; fi
  members=$(tar -tf "$work/copy$i.tar" | tr -d '\r')
  while read -r member; do
    [ "$member" = "$SECRETS_ENV_FILE" ] || [[ "$member" =~ ^[a-z0-9_]+$ ]] ||
      die "$from holds the file '$member', which is not a secret name (nothing created)"
  done <<<"$members"
  [ -z "$(sort <<<"$members" | uniq -d)" ] || die "$from holds a name twice (nothing created)"
  tar -C "$dir" -xf "$work/copy$i.tar"
  rm -f "$work/copy$i.tar"

  [ -f "$dir/$SECRETS_ENV_FILE" ] ||
    die "$from does not state its environment (no $SECRETS_ENV_FILE: made before CLG-255?); nothing created"
  copy_env=$(tr -d '\r\n' <"$dir/$SECRETS_ENV_FILE")
  [ "$copy_env" = "$env_name" ] || die "$from is a copy of '$copy_env', not '$env_name' (nothing created)"

  while read -r name; do
    [ "$name" != "$SECRETS_ENV_FILE" ] || continue
    [ -n "${known[$name]:-}" ] || die "$from holds $name, which is not a server secret of $manifest (nothing created)"
    [ -s "$dir/$name" ] || die "$from holds an empty value for $name (nothing created)"
    if [ -n "${source_of[$name]:-}" ]; then
      cmp -s "${source_of[$name]}" "$dir/$name" ||
        die "$name differs between $(basename "${copy_of[$name]}") and $(basename "$from"); give only the copies of one set of values (nothing created)"
    else
      source_of[$name]="$dir/$name"
      copy_of[$name]=$from
    fi
  done <<<"$members"
done

# rabbitmq_definitions holds base64(salt4 + sha256(salt4 + password)) per user
# (scripts/render-rabbitmq-definitions.sh): it must match every mq_* value of the copies.
# User clingrove_admin is mq_admin, <svc>_svc is mq_<svc>.
if [ -n "${source_of[rabbitmq_definitions]:-}" ]; then
  users=$(jq -r '.users[] | "\(.name) \(.password_hash)"' "${source_of[rabbitmq_definitions]}" 2>/dev/null) ||
    die "rabbitmq_definitions in $(basename "${copy_of[rabbitmq_definitions]}") is not valid JSON (nothing created)"
  while read -r user hash; do
    [ -n "$user" ] || continue
    case "$user" in
      clingrove_admin) mq=mq_admin ;;
      *_svc) mq=mq_${user%_svc} ;;
      *) continue ;;
    esac
    [ -n "${source_of[$mq]:-}" ] || continue
    printf '%s' "$hash" | openssl base64 -d -A >"$work/hash.bin" 2>/dev/null || true
    if ! { head -c 4 "$work/hash.bin"; cat "${source_of[$mq]}"; } | openssl dgst -sha256 -binary |
        cmp -s - <(tail -c +5 "$work/hash.bin"); then
      die "rabbitmq_definitions does not match $mq: the copies come from different runs (nothing created)"
    fi
  done <<<"$users"
  rm -f "$work/hash.bin"
fi

in_copies=()
for name in "${names[@]}"; do
  [ -z "${source_of[$name]:-}" ] || in_copies+=("$name")
done
[ "${#in_copies[@]}" -gt 0 ] || die "the copies hold no secret (nothing created)"

# --- 3. Existing secrets ------------------------------------------------------------------

secrets_split_existing "$env_name" "${names[@]}"
kept=("${SECRETS_PRESENT[@]}")
to_create=()
not_in_copies=()
for name in "${SECRETS_MISSING[@]}"; do
  if [ -n "${source_of[$name]:-}" ]; then to_create+=("$name"); else not_in_copies+=("$name"); fi
done

summary() {
  local still=() name
  local -A done_names=()
  for name in "${kept[@]}" "${created[@]}"; do done_names[$name]=1; done
  while read -r name; do
    [ -z "$name" ] || [ -n "${done_names[$name]:-}" ] || still+=("$name")
  done < <(stack_secret_names "$stack")
  log "created (${#created[@]}): ${created[*]:-none}"
  log "kept, not compared (${#kept[@]}): ${kept[*]:-none}"
  if [ "${#still[@]}" -gt 0 ]; then
    log "stack.yml still misses (${#still[@]}): ${still[*]}"
  else
    log "stack.yml still misses: none"
  fi
}

if [ "${#to_create[@]}" -eq 0 ]; then
  log "nothing to create: every secret of the copies exists with label clingrove.env=$env_name"
  summary
  exit 0
fi

# --- 4. Confirm ---------------------------------------------------------------------------

secrets_show_target "$env_name"
log "to create (${#to_create[@]}): ${to_create[*]}"
[ "${#kept[@]}" -eq 0 ] || log "kept, not compared (${#kept[@]}): ${kept[*]}"
[ "${#not_in_copies[@]}" -eq 0 ] || log "missing and in no copy (${#not_in_copies[@]}): ${not_in_copies[*]}"
secrets_confirm "$env_name" restore-secrets

# --- 5. Docker secrets --------------------------------------------------------------------

for name in "${to_create[@]}"; do
  if docker secret create --label "clingrove.env=$env_name" "$name" - <"${source_of[$name]}" >/dev/null; then
    created+=("$name")
  else
    abort "docker secret create $name failed"
  fi
done

summary
