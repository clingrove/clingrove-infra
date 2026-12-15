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
- [`make smoke-s2s`: service-to-service calls](#make-smoke-s2s-service-to-service-calls)
- [In IDE mode](#in-ide-mode)
- [A service's first start](#a-services-first-start)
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
| After `make reset`, every invite ends `FAILED` and Keycloak logs `user.login-failed` (`403` from its Admin API) | tenant-admin's service account has no admin permissions: `apply-admin-permissions.sh` sets them, and only `kc-apply` runs it | `make kc-apply` (look for `apply-admin-permissions: PASS`), then send the invite again |
| Scan ID says "The ID could not be read" for every photo | patient can't call clingrove-ocr: its service token or the OCR's token check fails, logged by patient as `clingrove-ocr read failed: <exception>` | `make ps`: `clingrove-ocr` must be `healthy`. `make logs s=patient` for the exception. Run patient on train 2026.1.8 or later and clingrove-ocr on 2026.1.7 or later, with `KC_TOKEN_URI` set on patient in `compose.yml` (rebuild both with `make up-apps`) |
| Grafana shows no logs | The observability profile isn't running, or Loki isn't ready yet | `make up-obs`, then `make loki-ready` |
| Something odd after a `git pull` | Something changed that `make` hasn't applied yet | See [After a `git pull`](../running/after.md#after-a-git-pull) |

## `make smoke-s2s`: service-to-service calls

`make smoke-s2s` does what patient does when it calls clingrove-ocr, from a throwaway curl
container on the `internal` network: it gets a `clingrove-patient` service token, checks its
issuer, and calls `POST http://clingrove-ocr:8080/read` with it. It stops at the first
failing step. Needs `make up-apps` with `clingrove-ocr` in `APPS_SERVICES`.

| You see | Cause | Fix |
|---|---|---|
| `clingrove-ocr is not running` | The OCR container isn't started | `make up-apps APPS_SERVICES="… clingrove-ocr"` |
| `a. token-uri: cannot get service token` | Keycloak can't be reached at `KC_TOKEN_URI`, or it refuses the client: `KC_TOKEN_URI` is empty or uses `127.0.0.1:8180` (inside Docker that is the container itself), the realm isn't applied, or the secret in `secrets/kc_patient_client_secret` differs from Keycloak's | `KC_TOKEN_URI` in the `x-keycloak-env` block of `compose.yml` must be `http://keycloak:8080/…/token`. `make ps`: keycloak `healthy`. Then `make kc-apply` (loads the client and its secret) |
| `b. issuer: token iss '…' != KC_ISSUER_URI '…'` | Keycloak signs tokens with another issuer than the services expect, so every service would reject them | `KC_HOSTNAME` of keycloak and `KC_ISSUER_URI` in `compose.yml` must name the same public address (`http://127.0.0.1:8180`); recreate keycloak and the apps with `make up-apps` |
| `c. ocr rejects service tokens (jwk-set-uri / train)` | clingrove-ocr answers `401`: it can't fetch the keys from `KC_JWK_SET_URI`, or its train doesn't accept service tokens | `KC_JWK_SET_URI` in `compose.yml` must be `http://keycloak:8080/…/certs`. Run clingrove-ocr 2026.1.7 or later (`OCR_IMAGE`, or rebuild with `make up-apps`). `make logs s=clingrove-ocr` for the reason |
| `c. clingrove-ocr unreachable` | Nothing answers on `clingrove-ocr:8080` in the `internal` network | `make ps`: `clingrove-ocr` must be `healthy` (it loads its models first, up to 2 minutes) |

## In IDE mode

For `make up-ide`, see [Services in your IDE](../running/ide.md). `make test-ide` checks
the wiring and names what is wrong.

| You see | Cause | Fix |
|---|---|---|
| `make up-ide` fails with `port is already allocated` on 5432 | A PostgreSQL installed on your computer holds 5432 | Stop it (Windows: Services, `postgresql-x64-…`), then `make up-ide` again. Don't move Docker's postgres port: `make ide-env` always prints `127.0.0.1:5432` |
| `make up-ide` fails with `port is already allocated` on 8180 | Another Keycloak holds 8180, often the `clingrove-keycloak-ci` container | `docker stop clingrove-keycloak-ci`, then `make up-ide` again |
| The service in IntelliJ connects, but its tables or logins are wrong | It reached another postgres on 5432, not Docker's | Stop the other postgres. `make doctor` shows who holds 5432 |
| `unknown service in IDE=: <name>` | The name isn't in `config/ide-services.txt` | Use a name from the list it prints. A new service needs a line there, see [Adding a business service](../services/new-service.md#step-8-ide-mode) |
| `503` from `/api/v1/admin/…` | tenant-admin is in `IDE=` but not running in your IDE | Start it in IntelliJ, on the port `make ide-env` prints |
| `504` after a breakpoint | The gateway still has the 10-second timeout: it was started by `make up-apps` | `make up-ide IDE="…"` again: it sets 10 minutes |
| The page at `app.localhost:8080` answers `503` | The web dev server isn't running | In `clingrove-web`: `npm run start:clinic` (platform: `npm run start:platform`) |
| The service in IntelliJ can't read a secret | `CLINGROVE_SECRETS_DIR` is missing from its run configuration, or a file is missing | Paste `make ide-env s=<service>` again; `make init` for a missing file |
| Windows asks to let Java or Node through the firewall | Docker reaches your IDE through `host.docker.internal` | Allow it for private networks |
| `make test-ide`: `the stack is not in IDE mode` | The stack was started by `make up-apps` | `make up-ide IDE="…"` first |
| `make test-e3`: `the gateway runs in IDE mode` | `make test-e3` needs the full stack | `make up-apps` first |
| `make test-ide`: `<svc> is not in IDE= but its container isn't running` | The service is in `APPS_SERVICES` but its container isn't running | Start it, or put it in `IDE=` |
| A feature that calls a helper container fails in IntelliJ (patient: ID card scan) | The helper isn't started, or the service lacks its loopback address | `make up-ide IDE="<svc>"` starts the helpers of its table line; paste `make ide-env s=<svc>` again and restart the service. See [Adding a business service: IDE mode](../services/new-service.md#step-8-ide-mode) |

## A service's first start

Errors met when a service starts for the first time, in IntelliJ or in Docker. The
checklist that prevents them: [Adding a business service](../services/new-service.md).

| You see | Cause | Fix |
|---|---|---|
| `Detected resolved migration not applied to database: 4.3` (any service, e.g. tenant-admin restarting) | The database ran a platform migration with a higher number (5.1) before a library added 4.3; `PlatformFlywayRunner` doesn't allow out-of-order migrations | Local data not needed: `make reset`, then start again. The permanent fix belongs in `clingrove-platform-data` |
| `permission denied to create extension "<name>"` | `<key>_owner` may not create extensions | Add `clingrove_<key> <name>` to `db/extensions.txt`, `make db-bootstrap`, start again. See [Database: Adding an extension](../database/changes.md#adding-an-extension) |
| `ACCESS_REFUSED - configure access to exchange '…' … refused for user '<key>_svc'` (or `write`, `read`) | Its line in `config/rabbitmq/permissions.txt` doesn't allow that operation | Fix the line, `make rabbit-definitions`, `docker compose up -d --force-recreate rabbitmq`, restart the service. See [Messaging: A service's permissions](../messaging/changes.md#a-services-permissions) |
| `rabbitmqctl list_permissions` still shows the old rule | RabbitMQ was restarted, not recreated, and kept the old file | `docker compose up -d --force-recreate rabbitmq` |
| `Could not resolve placeholder '…'` for a secret | The service doesn't read secrets from `CLINGROVE_SECRETS_DIR`, or the run configuration lacks it | [Adding a business service: Step 1](../services/new-service.md#step-1-service-repo-settings); paste `make ide-env s=<svc>` again |
| `502` or `503` from the gateway for the service's routes | Nothing listens on its table port | Start it in IntelliJ with the pasted settings; check `SERVER_PORT` |
| The gateway still calls the container | The gateway doesn't read `<SVC>_URI` | [Adding a business service: Step 7](../services/new-service.md#step-7-gateway), then `make up-ide` again |
| The service has no data from another service | Its queues didn't exist when the events were published | Ask the publisher to send again (tenant-admin: **Resend org data**) |

## Terminal problems on Windows

| You see | Cause | Fix |
|---|---|---|
| `Unterminated quoted string` in cmd | cmd doesn't treat `'...'` as quotes | Open a shell in the container first (`docker compose exec postgres bash`), then run the command there, or use Git Bash |
| A command with `$(...)` runs on your machine instead of in the container | PowerShell and Git Bash expand `$(...)` inside double quotes | Open a shell in the container first, as above |
| `docker compose exec … /etc/…` says `C:/Program Files/Git/etc/…: No such file or directory` | Git Bash turns a `/…` argument into a Windows path | Put `MSYS_NO_PATHCONV=1` in front of the command |

## Starting from zero

If the data itself is broken and you don't need it:

```text
make reset        type yes when asked
make up-apps
```

This deletes all data (databases, RabbitMQ, Loki, Grafana) and starts as on the first
day. `secrets/` is kept, so passwords stay the same. It's the last resort.
