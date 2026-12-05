# E2 demo (CLG-85)

- **Date:** 2026-11-28 (run started 17:22 UTC)
- **Commit:** `56ccb81` (`main`, CLG-84), fresh `git clone` of
  `https://github.com/clingrove/clingrove-infra.git` into an empty temp folder
- **Host:** Windows 11, Git Bash, Docker 20.10.22, Docker Compose 2.15.1
- **Start state:** no `clingrove` containers and no `clingrove_*` volumes (`make reset` run
  before the clone); new secrets created by `make init` in the clone
- **Result:** all checks PASS

## Commands

```sh
git clone https://github.com/clingrove/clingrove-infra.git e2demo && cd e2demo
make doctor && make init && make up && make up-obs && make test
make loki-ready
# Grafana check through its API, logged in as admin (password from secrets/grafana_admin,
# passed to curl on stdin):
#   GET /api/search?query=Logs by service
#   GET /api/datasources/proxy/uid/loki/loki/api/v1/query  with the dashboard's
#       "Log volume by service" expression, all variables at All, over the last 15 minutes
RESET_CONFIRM=yes make reset   # cleanup
```

## Checks

| # | Check | Result |
|---|-------|--------|
| 1 | `make doctor`: docker, daemon, compose v2, make, openssl, jq, curl present; ports 5432, 5672, 15672, 8180, 3000 free | PASS |
| 2 | `make init`: all secrets in `secrets.manifest` created | PASS |
| 3 | `make up`: postgres, rabbitmq, keycloak healthy (`--wait`) | PASS |
| 4 | `make up-obs`: loki, alloy, grafana started, grafana healthy | PASS |
| 5 | `make loki-ready`: Loki `/ready` answers `ready` | PASS |
| 6 | `make test-db`: `db-isolation: 127 passed, 0 failed` | PASS |
| 7 | `make test-keycloak`: realm `smoke-test` created, survives a Keycloak restart, deleted | PASS |
| 8 | Grafana dashboard **Clingrove · Logs by service** (folder `Clingrove`, uid `clingrove-logs-by-service`) is provisioned | PASS |
| 9 | Dashboard query returns logs for `postgres`, `rabbitmq` and `keycloak` (also `grafana`, `loki`) | PASS |
| 10 | Loki `service` label values: `grafana`, `keycloak`, `loki`, `postgres`, `rabbitmq` | PASS |
| 11 | Unauthenticated Grafana API call (`/api/search`) returns `401` | PASS |
| 12 | Published ports bound to `127.0.0.1` only (e.g. grafana `3000/tcp -> 127.0.0.1:3000`) | PASS |

No screenshots are attached; no credentials were printed or recorded.

## Image tags

| Service    | Image                              |
|------------|------------------------------------|
| `postgres` | `postgres:18.7`                    |
| `rabbitmq` | `rabbitmq:4.4.1-management`        |
| `keycloak` | `quay.io/keycloak/keycloak:26.8.2` |
| `loki`     | `grafana/loki:3.7.11`              |
| `alloy`    | `grafana/alloy:v1.22.0`            |
| `grafana`  | `grafana/grafana:13.3.2`           |
| (helper for `make loki-ready`) | `curlimages/curl:8.17.0` |
