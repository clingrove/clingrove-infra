# Troubleshooting

What to do when a `make` command fails or the stack doesn't behave. Find the message
you see, then follow the fix.

**First, run `make doctor`.** It checks the most common causes (tools, Docker, ports) and
prints a fix for each. It changes nothing.

**Contents**

- [Before anything starts](#before-anything-starts)
- [While `make up` runs](#while-make-up-runs)
- [While `make up-apps` builds](#while-make-up-apps-builds)
- [Once it's running](#once-its-running)
- [Terminal problems on Windows](#terminal-problems-on-windows)
- [Starting from zero](#starting-from-zero)

## Before anything starts

| You see | Cause | Fix |
|---|---|---|
| `make: command not found` or `'make' is not recognized` | `make` isn't installed, or isn't on your PATH | `winget install ezwinports.make`, then open a new terminal |
| `error during connect … docker_engine` or `docker daemon is not reachable` | Docker Desktop isn't running | Start Docker Desktop, wait until it says it's running, try again |
| `docker compose … is not v2` | An old Docker or Compose | Update Docker Desktop |
| `jq not found`, `openssl not found` or `curl not found` (from `make doctor`) | A tool the scripts need is missing | Install it, see [Once per machine](../running/README.md#1-once-per-machine) |
| `missing secrets: <names>` / `run: make init` | A name in `secrets.manifest` has no file in `secrets/` (new clone, or someone added a secret) | `make init` |
| `clingrove-keycloak not found` (or `clingrove-api-gateway`, `clingrove-tenant-admin`) | That sibling repo isn't cloned next to this one | Clone it next to `clingrove-infra`, or point to it, e.g. `make up CLINGROVE_KEYCLOAK_DIR=D:/code/clingrove-keycloak` |

## While `make up` runs

| You see | Cause | Fix |
|---|---|---|
| `make doctor` says `5432 is used by another process`, or `make up` fails with `port is already allocated` or `ports are not available` | Another program uses that port, often a PostgreSQL installed on Windows (5432) or another Keycloak (8180) | Find it with `netstat -ano \| findstr :5432` (use the port from the message) and stop it, or stop the other Docker stack |
| `dependency failed to start: container … is unhealthy` | A container the others wait for never became healthy | `make ps` to see which one, then `make logs s=<service>` to read why |
| `entrypoint: missing secret <name>` in the `keycloak-config` output | A Keycloak secret file is missing | `make init`, then `make kc-apply` |
| `kc-apply` fails after waiting a long time | Keycloak wasn't up yet, or stopped | `make ps`; if keycloak isn't healthy, `make logs s=keycloak` |

## While `make up-apps` builds

| You see | Cause | Fix |
|---|---|---|
| `401`, `403` or `Could not resolve` during the Gradle build | No GitHub token for GitHub Packages, or it lacks `read:packages` | Add `gpr.user` and `gpr.key`, see [Once per machine](../running/README.md#1-once-per-machine) |
| A Java or toolchain error during the Gradle build | Java 21 isn't installed | Install a JDK 21 |
| `clingrove-tenant-admin not found: … has no gradlew` | The tenant-admin repo isn't cloned | Clone it, or run a published image with `TENANT_ADMIN_IMAGE=<image>`, or skip it with `APPS_SERVICES="gateway echo-stub"` |

## Once it's running

| You see | Cause | Fix |
|---|---|---|
| A container stays `unhealthy` or keeps restarting | The service itself fails | `make ps` to see which one, then `make logs s=<service>` to read why |
| A service can't log in to the database after you changed a `db_*` secret | postgres still has the old password: the database setup runs on its own only on an empty volume | `make db-bootstrap`, then restart the service (`make down-apps`, `make up-apps`). See [Changing a login's password](../database/changes.md#changing-a-logins-password). |
| A service can't log in to RabbitMQ after you changed an `mq_*` secret | RabbitMQ reads its users file only when it starts | `make up`, then `docker compose restart rabbitmq`, then restart the service |
| Realm changes in `clingrove-keycloak` don't show up | The realm is loaded only by `kc-apply` | `make kc-apply` |
| Grafana shows no logs | The observability profile isn't running, or Loki isn't ready yet | `make up-obs`, then `make loki-ready` |
| Something odd after a `git pull` | Something changed that `make` hasn't applied yet | See [After a `git pull`](../running/after.md#after-a-git-pull) |

## Terminal problems on Windows

| You see | Cause | Fix |
|---|---|---|
| `Unterminated quoted string` in cmd | cmd doesn't treat `'...'` as quotes | Open a shell in the container first (`docker compose exec postgres bash`), then run the command there, or use Git Bash |
| A command with `$(...)` runs on your machine instead of in the container | PowerShell and Git Bash expand `$(...)` inside double quotes | Open a shell in the container first, as above |

## Starting from zero

If the data itself is broken and you don't need it:

```text
make reset        type yes when asked
make up-apps
```

This deletes all data (databases, RabbitMQ, Loki, Grafana) and starts as on the first
day. `secrets/` is kept, so passwords stay the same. It's the last resort.
