# Services: Adding a business service

The one checklist for a new business service (scheduling, billing, …): every file in
every repo, in the order you do it, from its settings to its first start in Docker and in
IntelliJ. Each step is short and links to the page with the details. Part of
[Services](README.md) in the [clingrove-infra docs](../overview.md).

**Contents**

- [Names used on this page](#names-used-on-this-page)
- [The whole job at a glance](#the-whole-job-at-a-glance)
- [Step 1. Service repo: settings](#step-1-service-repo-settings)
- [Step 2. Database and secrets](#step-2-database-and-secrets)
- [Step 3. Database extensions](#step-3-database-extensions)
- [Step 4. RabbitMQ permissions](#step-4-rabbitmq-permissions)
- [Step 5. compose.yml](#step-5-composeyml)
- [Step 6. Makefile](#step-6-makefile)
- [Step 7. Gateway](#step-7-gateway)
- [Step 8. IDE mode](#step-8-ide-mode)
- [Step 9. First start](#step-9-first-start)
- [patient: where it stands](#patient-where-it-stands)
- [Traps](#traps)

## Names used on this page

The examples use **scheduling**. A service has three spellings:

| Name | Example | Used in |
|---|---|---|
| `<svc>` | `scheduling`, `tenant-admin` | `compose.yml`, `IDE=`, `config/ide-services.txt`, RabbitMQ exchange and queue names |
| `<key>` | `scheduling`, `tenant_admin` | `db/services.txt`, database `clingrove_<key>`, logins, secret names, first column of `permissions.txt` |
| `<SVC>` | `SCHEDULING`, `TENANT_ADMIN` | The gateway setting `<SVC>_URI` |

Run every `make` and `docker` command in the `clingrove-infra` folder, **in Git Bash on
Windows**.

## The whole job at a glance

| Step | Repo | File | Needed |
|---|---|---|---|
| 1 | service repo | `src/main/resources/application.yml` | Always |
| 2 | `clingrove-infra` | `db/services.txt`, `secrets.manifest` | Always (the key is usually there already) |
| 3 | `clingrove-infra` | `db/extensions.txt` | Only if its migrations run `CREATE EXTENSION` |
| 4 | `clingrove-infra` | `config/rabbitmq/permissions.txt` | Always, to keep its RabbitMQ rights narrow |
| 5 | `clingrove-infra` | `compose.yml` | Always; plus its helper containers |
| 6 | `clingrove-infra` | `Makefile` | To start it with `make up-apps` |
| 7 | `clingrove-api-gateway` + `clingrove-infra` | gateway `application.yml`, `compose.yml` | If it has an API |
| 8 | `clingrove-infra` | `config/ide-services.txt`, `config/ide/<svc>.env` | To run it in IntelliJ |
| 9 | — | — | First start: order and checks |

Steps 3 and 4 are the ones that surprise: patient's first start failed on both. Answer
their questions in step 1, while you read the service's code.

## Step 1. Service repo: settings

In `src/main/resources/application.yml`:

- **Secrets from one folder.** Every secret path starts with
  `${CLINGROVE_SECRETS_DIR:/run/secrets}`: `spring.config.import:
  optional:configtree:${CLINGROVE_SECRETS_DIR:/run/secrets}/`, and key files as
  `${CLINGROVE_SECRETS_DIR:/run/secrets}/<file>`. Never `/run/secrets` on its own. In
  Docker the variable isn't set, so `/run/secrets` is used; in IntelliJ `make ide-env`
  sets it to this repo's `secrets/`.
- **Every address is a setting with the Docker default**: `DB_URL`, `RABBITMQ_HOST`,
  `RABBITMQ_PORT`, `KC_ISSUER_URI`, `KC_JWK_SET_URI`, `KC_BASE_URL`, and any container it
  calls, e.g. patient's `CLINGROVE_PATIENT_OCR_BASE_URL` (default
  `http://clingrove-ocr:8080`). IDE mode replaces them with `127.0.0.1` addresses.
- **Management on 8081**, with `/actuator/health/readiness` for the health check.

While you're in the code, write down the answers for the next steps:

| Question | How to find out | For step |
|---|---|---|
| Which secrets does it read? | The `${CLINGROVE_SECRETS_DIR…}` lines | 2 |
| Do its migrations create extensions? | `grep -rn "CREATE EXTENSION" src/main/resources/db/migration` | 3 |
| Which services' events does it consume? | Its listeners (`from` = the publisher) | 4, 9 |
| Does it call a container directly, not through the gateway? | Addresses with a container name | 5, 8 |
| Which public hosts does it serve? | Gateway routes, e.g. `intake.localhost` | 7 |

## Step 2. Database and secrets

1. **`db/services.txt`:** its `<key>` on one line. The planned services are already
   there: `tenant_admin patient scheduling clinical billing document notification audit
   reporting`.
2. **`secrets.manifest`:** `db_<key>_owner`, `db_<key>_app`, `db_<key>_platform`,
   `mq_<key>`, and its own keys from step 1 (add `:key32` for a 32-byte key). In
   `compose.yml`, declare each in the top-level `secrets:` block.
3. Apply:

   ```bash
   make init            # creates the missing secret files
   make db-bootstrap    # creates clingrove_<key> and its three logins (safe to repeat)
   ```

The three logins: `<key>_owner` runs Flyway, `<key>_app` reads and writes, `<key>_platform`
is for the platform libraries. Details: [Database: Adding a service or a
login](../database/changes.md#adding-a-service-or-a-login), [Secrets: Adding a
secret](../secrets/changes.md#adding-a-secret).

## Step 3. Database extensions

Only if step 1 found `CREATE EXTENSION` in its migrations. `<key>_owner` may not create
extensions, so without this step its first start fails with `permission denied to create
extension "<name>"`.

1. **`db/extensions.txt`:** one `clingrove_<key> <extension>` line each, e.g.
   `clingrove_patient pg_trgm`.
2. `make db-bootstrap`: creates them as superuser.
3. Keep `CREATE EXTENSION IF NOT EXISTS <extension>;` in the migration: it then only
   checks.

Details: [Database: Adding an extension](../database/changes.md#adding-an-extension).

## Step 4. RabbitMQ permissions

Without a line in `config/rabbitmq/permissions.txt` a service may do anything in the vhost
(`.*`). Give it a line that allows only what it does. RabbitMQ checks each operation
against one of three rules:

| The service… | Needs | On |
|---|---|---|
| declares its exchange `clingrove.<svc>` (it publishes) | configure | `clingrove.<svc>` |
| declares its queues `<svc>.<publisher>.<event>`, their `.retry.<wait>` and `.dlq` | configure | `<svc>.*` |
| binds its queue to a publisher's exchange | write on the queue, read on the exchange | `<svc>.*`, `clingrove.<publisher>` |
| publishes events | write | `clingrove.<svc>` |
| sends retries and dead letters through the default exchange | write | `amq.default` |
| consumes its queues | read | `<svc>.*` |

The line is `<key> <configure> <write> <read>`. For a service that publishes and consumes
tenant-admin's events:

```text
scheduling ^(clingrove\.scheduling|scheduling\..*)$ ^(clingrove\.scheduling|scheduling\..*|amq\.default)$ ^(clingrove\.tenant-admin|scheduling\..*)$
```

Add each publisher it consumes to the read rule: `^(clingrove\.tenant-admin|clingrove\.patient|scheduling\..*)$`.

Apply:

```bash
make rabbit-definitions
docker compose up -d --force-recreate rabbitmq
docker compose exec rabbitmq rabbitmqctl list_permissions -p clingrove
```

Use `--force-recreate`, not `restart`: a restarted container may keep the old
definitions file. A missing right shows at the service's start as `ACCESS_REFUSED -
configure access to exchange …` (or `write`, `read`). Details: [Messaging: A service's
permissions](../messaging/changes.md#a-services-permissions).

## Step 5. compose.yml

The service follows tenant-admin's pattern: profile `apps`, image built from its sibling
repo or pulled through `<SVC>_IMAGE`, secrets as Docker secrets, network `internal` only,
no published port, health check on 8081, `depends_on` healthy postgres, rabbitmq and
keycloak. The 8 rules: [Gateway: How a new app joins](../gateway/new-app.md#how-a-new-app-joins-the-stack).

**Helper containers** that only this service calls (patient: `clingrove-ocr`) get their own
block in the `apps` profile, and the service `depends_on` them. To let the service reach a
helper from IntelliJ, publish the helper on loopback only: `127.0.0.1:<port>:8080`. Taken:
8190 (`clingrove-ocr`); use 8191 and up.

## Step 6. Makefile

Two choices:

| Choice | How | Then |
|---|---|---|
| **In `make up-apps`** | Add it to `APPS_SERVICES`, and its build step to `up-apps` (Gradle `bootJar`, then `docker compose build`, or `pull` when `<SVC>_IMAGE` is set; tenant-admin's and clingrove-ocr's blocks are the model) | Every `make up-apps` builds and starts it, so everyone needs its repo |
| **Not yet** (patient today) | Nothing | It runs in IntelliJ through `make up-ide`, or in Docker with `make up-apps APPS_SERVICES="… <svc>"`. `make test-ide` skips it when it is in neither |

## Step 7. Gateway

If the service has an API:

1. **Gateway repo**, `src/main/resources/application.yml`, under
   `clingrove.gateway.backends`: `<svc>: ${<SVC>_URI:http://<svc>:8080}`, and its routes
   use that backend. A second public host (patient's `intake.localhost`) uses the same
   backend.
2. **`compose.yml`**, service `gateway`, under `environment:`:
   `<SVC>_URI: ${<SVC>_URI:-http://<svc>:8080}`.

`make up-ide` sets `<SVC>_URI` to `http://host.docker.internal:<port>` when the service is
in `IDE=`. Details: [Gateway and apps](../gateway/apps.md).

## Step 8. IDE mode

1. **`config/ide-services.txt`:** one line, the next free port pair (start 8090, +2):

   ```text
   # service       port   management   gateway setting    helpers
   scheduling      8094   8095         SCHEDULING_URI
   ```

   | Ports | Service |
   |---|---|
   | 8090 / 8091 | tenant-admin |
   | 8092 / 8093 | patient |
   | 8094 / 8095 | next new service |

   **helpers** (optional): its helper containers from step 5, comma-separated.
   `make up-ide IDE="<svc>"` builds and starts them in Docker; otherwise nothing would
   start them, since only the service's container depends on them.
2. **`config/ide/<svc>.env`** (optional): non-secret settings for IntelliJ only, one
   `KEY=value` per line, e.g. a helper's loopback address:
   `CLINGROVE_PATIENT_OCR_BASE_URL=http://127.0.0.1:8190`. `make ide-env s=<svc>` prints
   them after its own lines. Never a secret: those come from `CLINGROVE_SECRETS_DIR`.

The `Makefile` needs no change for IDE mode: `make up-ide`, `make ide-env` and
`make test-ide` read only the table. Details: [Services in your IDE](../running/ide.md#the-service-table).

## Step 9. First start

1. **Order.** A consumer declares its queues when it starts; events published before
   that are lost. Start the new service before the services whose events it consumes
   publish anything, or have them send their data again (tenant-admin: **Resend org
   data**, `POST /api/v1/platform/organizations/resend-events` as `super.dev`).
2. **Run it in IntelliJ**, step by step: [Run a service in IntelliJ](../running/ide-run-service.md).
3. **Check:**

   | Check | Expect |
   |---|---|
   | `curl -s http://127.0.0.1:<mgmt>/actuator/health` | `"status":"UP"` |
   | `make test-ide` | `PASS <svc> in your IDE: …` and `PASS make ide-env s=<svc>: …` |
   | A breakpoint in a controller, called through the gateway | IntelliJ stops; the gateway waits up to 10 minutes |
   | `docker compose exec rabbitmq rabbitmqctl list_queues -p clingrove name` | Its `<svc>.*` queues |

If the first start fails, find the message in [Troubleshooting: A service's first
start](../troubleshooting/README.md#a-services-first-start).

## patient: where it stands

| Step | patient | Done |
|---|---|---|
| 1 | Secrets via `CLINGROVE_SECRETS_DIR` (five key files); `CLINGROVE_PATIENT_OCR_BASE_URL` | Yes |
| 2 | `patient` in `db/services.txt`; 9 secrets in `secrets.manifest` | Yes |
| 3 | `clingrove_patient pg_trgm`, `clingrove_patient btree_gin` in `db/extensions.txt` | Yes |
| 4 | `patient ^(clingrove\.patient|patient\..*)$ ^(clingrove\.patient|patient\..*|amq\.default)$ ^(clingrove\.tenant-admin|patient\..*)$` | Yes |
| 5 | `patient` in profile `apps`; helper `clingrove-ocr`, published on `127.0.0.1:8190` | Yes |
| 6 | Not in `APPS_SERVICES` | Not yet, by choice |
| 7 | `patient: ${PATIENT_URI:http://patient:8080}`; `PATIENT_URI` in `compose.yml`; also serves `intake.localhost` | Yes |
| 8 | `patient 8092 8093 PATIENT_URI clingrove-ocr`; `config/ide/patient.env` | Yes |
| 9 | Consumes `clingrove.tenant-admin`: start it before creating organisations | — |

## Traps

### A service in the table but not started anywhere

`make test-ide` checks every line of `config/ide-services.txt`. A service not in `IDE=`
must have a running container, unless it is in neither `IDE=` nor `APPS_SERVICES`: then
`make up-ide` starts it nowhere and `make test-ide` prints `SKIP <svc>`. If you start it
with `make up-apps APPS_SERVICES="… <svc>"`, run `make test-ide` with the same
`APPS_SERVICES=`.

### Platform migrations out of order

The platform libraries ship their own migrations (`flyway_platform_history`), numbered
per library: 4.x `clingrove-platform-messaging`, 5.x `clingrove-platform-data`. A database
that ran 5.1 refuses a later 4.3 (`Detected resolved migration not applied to database:
4.3`), because `PlatformFlywayRunner` doesn't allow out-of-order migrations. Until that is
fixed in `clingrove-platform-data`, the local fix is `make reset`.

### Helper containers reachable only by Docker name

A service in IntelliJ resolves only `127.0.0.1` and published ports. A helper reached by
its container name needs steps 5 (loopback port) and 8 (helpers column and `.env` line);
without them its calls fail while the rest of the service works.
