#!/usr/bin/env bash
# Stop the local Swarm stack, HTTP or HTTPS mode (CLG-253, CLG-258). make stack-down-local and make stack-reset-local run it.
#
#   scripts/stack/down-local.sh            remove the stack, keep the volumes
#   scripts/stack/down-local.sh --volumes  also delete the clingrove_stack_* volumes
#                                          (make stack-reset-local asks 'yes' first)
#
# docker stack rm clingrove, waits until its containers and networks are gone, then removes
# only the Docker secrets with the label clingrove.env=local. The Swarm itself is kept (leave
# it with: docker swarm leave --force). Other volumes (the dev stack's) are never touched.
set -euo pipefail

cd "$(dirname "$0")/../.."
# shellcheck source=scripts/stack/lib.sh
. scripts/stack/lib.sh

volumes=0
case "${1:-}" in
  "") ;;
  --volumes) volumes=1 ;;
  -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "unknown argument: $1" >&2; exit 1 ;;
esac

WAIT_SECONDS=${STACK_WAIT_SECONDS:-180}
log() { echo "stack-down-local: $*"; }
die() { echo "stack-down-local: FAIL $*" >&2; exit 1; }

docker info >/dev/null 2>&1 || die "the Docker daemon is not reachable"

if [ "$(docker info --format '{{.Swarm.LocalNodeState}}')" = "active" ]; then
  if docker stack ls --format '{{.Name}}' | grep -qx "$STACK_NAME"; then
    docker stack rm "$STACK_NAME" >/dev/null
    log "stack $STACK_NAME removed; waiting for its containers and networks"
  else
    log "no stack $STACK_NAME"
  fi
  deadline=$((SECONDS + WAIT_SECONDS))
  filter="label=com.docker.stack.namespace=$STACK_NAME"
  while [ -n "$(docker ps -aq --filter "$filter")" ] || [ -n "$(docker network ls -q --filter "$filter")" ]; do
    [ "$SECONDS" -lt "$deadline" ] || die "containers or networks of $STACK_NAME still there after ${WAIT_SECONDS}s (docker ps -a --filter $filter)"
    sleep 3
  done
  mapfile -t secrets < <(docker secret ls -q --filter label=clingrove.env=local)
  if [ "${#secrets[@]}" -gt 0 ]; then
    docker secret rm "${secrets[@]}" >/dev/null
  fi
  log "removed ${#secrets[@]} Docker secrets with label clingrove.env=local; Swarm kept"
else
  log "Swarm is not active: no stack to remove"
fi

if [ "$volumes" -eq 1 ]; then
  mapfile -t vols < <(docker volume ls -q | grep '^clingrove_stack_' || true)
  if [ "${#vols[@]}" -gt 0 ]; then
    docker volume rm "${vols[@]}" >/dev/null
  fi
  log "deleted ${#vols[@]} volumes: ${vols[*]:-none}"
else
  log "volumes kept (clingrove_stack_*)"
fi
