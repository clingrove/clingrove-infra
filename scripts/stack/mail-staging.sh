#!/usr/bin/env bash
# Open the staging Mailpit page on this laptop through an SSH tunnel (docs/production/staging-mail.md).
# make stack-mail-staging runs it. Ctrl+C closes the tunnel.
#
#   STAGING_SSH=<ssh target> scripts/stack/mail-staging.sh
#
# STAGING_SSH  required: what you type after ssh, for example a Host name of ~/.ssh/config, or
#              user@server. Never write it in this repo. That user must be allowed to run docker.
# MAIL_PORT    optional (8025): port on this laptop, if 8025 is taken.
#
# 1. Asks the server for the address of the Mailpit container on docker_gwbridge, a bridge only the
#    server itself can reach. Changes nothing on the server.
# 2. Forwards localhost:MAIL_PORT on this laptop to port 8025 of that address.
set -euo pipefail

case "${1:-}" in
  "") ;;
  -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) echo "unknown argument: $1" >&2; exit 1 ;;
esac

log() { echo "stack-mail-staging: $*"; }
die() { echo "stack-mail-staging: FAIL $*" >&2; exit 1; }

target=${STAGING_SSH:-}
port=${MAIL_PORT:-8025}
[ -n "$target" ] || die "STAGING_SSH is not set: make stack-mail-staging STAGING_SSH=<ssh target>"
# A leading - would be read as an ssh option.
case "$target" in -*|*[[:space:]]*) die "STAGING_SSH must be one ssh target, without options" ;; esac
[[ "$port" =~ ^[1-9][0-9]{0,4}$ ]] && [ "$port" -le 65535 ] || die "MAIL_PORT is not a port: $port"
command -v ssh >/dev/null 2>&1 || die "ssh is not installed"

# On Windows two programs can listen on one port: without this you could be reading the Mailpit of
# a stack on this laptop.
if (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then
  die "port $port is in use on this laptop (a local stack?): add MAIL_PORT=<free port>"
fi

# The script goes to the server on stdin. MAILPIT_IP= marks the answer among login messages.
answer=$(ssh "$target" sh -s <<'REMOTE'
cid=$(docker ps -q --no-trunc --filter label=com.docker.swarm.service.name=clingrove_mailpit) || exit 3
cid=$(echo "$cid" | head -n 1)
[ -n "$cid" ] || exit 4
ip=$(docker network inspect docker_gwbridge --format "{{range \$id, \$c := .Containers}}{{if eq \$id \"$cid\"}}{{\$c.IPv4Address}}{{end}}{{end}}") || exit 5
echo "MAILPIT_IP=${ip%%/*}"
REMOTE
) || case $? in
  3) die "docker does not work for this user on the server" ;;
  4) die "no Mailpit container on this server: is stack/stack.staging.yml deployed?" ;;
  5) die "cannot read the network docker_gwbridge on the server" ;;
  *) die "ssh to STAGING_SSH failed" ;;
esac
ip=$(tr -d '\r' <<<"$answer" | sed -n 's/^MAILPIT_IP=//p' | tail -n 1)
[[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || die "Mailpit has no address on docker_gwbridge: is it on the network mail_view?"

log "open http://localhost:$port (Ctrl+C closes the tunnel)"
trap 'echo; log "tunnel closed"; exit 0' INT TERM
# localhost: only this laptop can use the tunnel, not others on its network.
ssh -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -L "localhost:$port:$ip:8025" "$target" ||
  die "the tunnel ended (connection lost, or port $port is taken)"
