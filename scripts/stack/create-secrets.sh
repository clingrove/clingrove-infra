#!/usr/bin/env bash
# Create the Docker secrets of the stack on a Swarm, with new values (CLG-254).
#
#   scripts/stack/create-secrets.sh <test|staging|production> --recipient <age public key> \
#     --out <folder> [--dry-run]
#
# Secrets: every name of secrets.manifest except the ":dev" ones, plus rabbitmq_definitions.
# 1. Checks, creating nothing on failure: every secret of stack/stack.yml is one of them;
#    the recipient is an age public key; --out exists and is outside this repo; age, openssl,
#    tar and docker are installed; Docker is reachable and this node is a Swarm manager.
# 2. Existing secrets: none -> create all. All, with label clingrove.env=<env> -> nothing to
#    do (exit 0). Any with another or no clingrove.env label -> stop. Some missing -> create
#    only those, but stop if one of them is an mq_* or rabbitmq_definitions: the definitions
#    hold every mq_* password and Swarm never returns the existing ones.
# 3. Shows the Docker context, server name, environment and the names to create, then goes
#    on only after you type the environment name. --dry-run stops before that question.
# 4. Generates the values as make init does (scripts/secrets-lib.sh) in a private temporary
#    folder (umask 077, in /dev/shm when it exists, removed on every exit), renders
#    rabbitmq_definitions from the new mq_* values, and writes
#    <out>/clingrove-secrets-<env>-<UTC time>.age: a tar of every new value, one file per
#    secret named exactly like it, plus clingrove.env holding the environment name (read by
#    scripts/stack/restore-secrets.sh), encrypted to the recipient. Never overwrites a file;
#    if this fails, nothing is created.
# 5. docker secret create --label clingrove.env=<env> <name> - (value on stdin), per secret.
#    On a failure it stops, names the secrets already created and keeps the encrypted copy.
# Values are never printed, never passed as arguments and never read from secrets/.
# Docs: docs/production/secrets.md.
set -euo pipefail

cd "$(dirname "$0")/../.."
# shellcheck source=scripts/stack/lib.sh
. scripts/stack/lib.sh

log() { echo "create-secrets: $*"; }
die() { echo "create-secrets: FAIL $*" >&2; exit 1; }
usage() { sed -n '/^# Create the Docker secrets/,/^# Docs:/p' "$0" | sed 's/^# \{0,1\}//'; }

# --- 1. Checks (nothing is created before all of them pass) -------------------------------

env_name=
recipient=
out=
dry_run=false
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --recipient) [ $# -ge 2 ] || die "--recipient needs an age public key"; recipient=$2; shift 2 ;;
    --out) [ $# -ge 2 ] || die "--out needs a folder"; out=$2; shift 2 ;;
    --dry-run) dry_run=true; shift ;;
    test|staging|production)
      [ -z "$env_name" ] || die "more than one environment given"
      env_name=$1
      shift
      ;;
    *) die "unknown argument: $1 (see --help)" ;;
  esac
done
[ -n "$env_name" ] || die "give the environment: test, staging or production (see --help)"
[ -n "$recipient" ] || die "--recipient <age public key> is required"
[ -n "$out" ] || die "--out <folder> is required"

# Overridable for the tests only (scripts/stack/test-create-secrets.sh).
manifest=${CLINGROVE_SECRETS_MANIFEST:-secrets.manifest}
stack=${CLINGROVE_STACK_FILE:-$STACK_FILE}
[ -f "$manifest" ] || die "$manifest not found"
[ -f "$stack" ] || die "$stack not found"

secrets_check_stack "$stack" "$manifest"

names=()
declare -A kind_of=()
entries=$(secrets_manifest_list "$manifest")
while read -r name kind scope; do
  [ -n "$name" ] && [ "$scope" = all ] || continue
  names+=("$name")
  kind_of[$name]=$kind
done <<<"$entries"
names+=(rabbitmq_definitions)

# age1 + 58 characters (X25519), or age1pq1... (post-quantum, the default of age-keygen 1.4).
[[ "$recipient" =~ ^age1[a-z0-9]{58,}$ ]] ||
  die "--recipient is not an age public key (age1..., printed by age-keygen)"

[ -d "$out" ] || die "--out $out is not an existing folder"
out_abs=$(cd "$out" && pwd -P)
repo_abs=$(pwd -P)
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
case "$(lower "$out_abs")/" in
  "$(lower "$repo_abs")"/*) die "--out $out is inside this repo; keep the encrypted copy outside it" ;;
esac
[ -w "$out_abs" ] || die "--out $out is not writable"

secrets_check_tools age openssl tar docker
printf 'check' | age -r "$recipient" >/dev/null 2>&1 || die "age does not accept the recipient $recipient"
secrets_check_swarm_manager

# --- 2. Existing secrets ------------------------------------------------------------------

secrets_split_existing "$env_name" "${names[@]}"
present=("${SECRETS_PRESENT[@]}")
missing=("${SECRETS_MISSING[@]}")

if [ "${#missing[@]}" -eq 0 ]; then
  log "all ${#names[@]} Docker secrets exist with label clingrove.env=$env_name; nothing to do"
  exit 0
fi

if [ "${#present[@]}" -gt 0 ]; then
  blocked=()
  for name in "${missing[@]}"; do
    case "$name" in mq_*|rabbitmq_definitions) blocked+=("$name") ;; esac
  done
  [ "${#blocked[@]}" -eq 0 ] ||
    die "missing: ${blocked[*]}. rabbitmq_definitions holds every mq_* password and Swarm never returns the existing ones, so it cannot be rebuilt (see docs/production/secrets.md; nothing created)"
fi

# --- 3. Confirm ---------------------------------------------------------------------------

secrets_show_target "$env_name"
log "to create (${#missing[@]} of ${#names[@]}): ${missing[*]}"
if "$dry_run"; then
  log "dry run: nothing created"
  exit 0
fi
secrets_confirm "$env_name" create-secrets

# --- 4. Values and encrypted copy ---------------------------------------------------------

created=()
copy=
abort() {
  local message=$1
  if [ "${#created[@]}" -gt 0 ]; then
    message+="; created before the stop: ${created[*]}"
  else
    message+="; no Docker secret created"
  fi
  [ -z "$copy" ] || message+="; encrypted copy of all new values kept: $copy"
  die "$message"
}

umask 077
work=
trap '[ -z "$work" ] || rm -rf "$work"' EXIT
trap 'echo >&2; abort "interrupted"' INT TERM
work=$(secrets_work_dir)
mkdir "$work/values" "$work/rabbitmq"

for name in "${missing[@]}"; do
  [ "$name" = rabbitmq_definitions ] && continue
  secrets_gen_value "${kind_of[$name]}" >"$work/values/$name" || abort "could not generate $name"
done
if [[ " ${missing[*]} " == *" rabbitmq_definitions "* ]]; then
  bash scripts/render-rabbitmq-definitions.sh --secrets-dir "$work/values" --out-dir "$work/rabbitmq" >/dev/null ||
    abort "could not render rabbitmq_definitions"
  mv "$work/rabbitmq/rabbitmq-definitions.json" "$work/values/rabbitmq_definitions"
fi
printf '%s' "$env_name" >"$work/values/$SECRETS_ENV_FILE"

target="$out_abs/clingrove-secrets-$env_name-$(date -u +%Y%m%dT%H%M%SZ).age"
# Claim the name first (noclobber): an existing file is never touched.
( set -o noclobber; : >"$target" ) 2>/dev/null || abort "$target already exists; not overwritten"
if ! tar -C "$work/values" --owner=0 --group=0 --numeric-owner --mode=0600 -cf - "$SECRETS_ENV_FILE" "${missing[@]}" |
    age -r "$recipient" >"$target" || [ ! -s "$target" ]; then
  rm -f "$target"
  abort "could not write the encrypted copy $target"
fi
copy=$target

# --- 5. Docker secrets --------------------------------------------------------------------

for name in "${missing[@]}"; do
  if docker secret create --label "clingrove.env=$env_name" "$name" - <"$work/values/$name" >/dev/null; then
    created+=("$name")
  else
    abort "docker secret create $name failed"
  fi
done

log "created ${#created[@]} Docker secrets with label clingrove.env=$env_name: ${created[*]}"
log "encrypted copy: $copy"
log "keep it, and the age private key, off the server and away from the database backups (docs/production/secrets.md)"
