#!/bin/sh
# RabbitMQ entrypoint wrapper (CLG-77).
# The image has no RABBITMQ_DEFAULT_PASS_FILE: read the admin password from the Docker
# secret, export it, and exec the image's original entrypoint. RabbitMQ uses
# RABBITMQ_DEFAULT_USER/PASS only when it initialises an empty node (first boot); the
# guest user is then never created. Changing the secret later does not change the
# password stored in the volume.
set -eu

secret=/run/secrets/mq_admin
if [ ! -r "$secret" ]; then
  echo "clingrove-entrypoint: $secret missing or unreadable (run: make init)" >&2
  exit 1
fi

RABBITMQ_DEFAULT_PASS=$(tr -d '\r\n' <"$secret")
if [ -z "$RABBITMQ_DEFAULT_PASS" ]; then
  echo "clingrove-entrypoint: $secret is empty" >&2
  exit 1
fi
export RABBITMQ_DEFAULT_PASS

exec docker-entrypoint.sh "$@"
