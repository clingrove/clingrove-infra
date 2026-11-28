#!/usr/bin/env bash
# Runs once, only when the data volume is empty (docker-entrypoint-initdb.d).
set -euo pipefail
bash /clingrove-db/bootstrap.sh
