# clingrove-infra

The local Docker Compose dev stack for Clingrove. This README is the reference for the repo.
Step-by-step guides and topic explanations start at [docs/overview.md](docs/overview.md); to
get the stack running, start with
[Running the Clingrove stack locally](docs/running/README.md).

## Purpose

Clingrove is a multi-tenant EMR built from Spring Boot services. This repo runs the shared
infrastructure those services need on a developer machine: PostgreSQL (one database per
service), RabbitMQ, Keycloak, and an optional logs pipeline (Loki, Alloy, Grafana). One
Compose file (`compose.yml`, project name `clingrove`). `make` is the only documented entry
point; its targets wrap `docker compose`.

## Architecture

```text
 host ports, all on 127.0.0.1
   :5432      :5672 :15672        :8180                 :3000        :12345
     |           |                  |                     |             |
 +---|-----------|------------------|---------------------|-------------|----+
 |   |           |    network 'edge'|                     |             |    |
 |   |           |          +-------+--------+            |             |    |
 |   |           |          |    keycloak    |            |             |    |
 |   |           |          +-------+--------+            |             |    |
 |   |           |  network 'internal' | (JDBC)           |             |    |
 | +-+--------+  +-+--------+          |                  |             |    |
 | | postgres |<-------------------------+                |             |    |
 | +----------+  | rabbitmq |                             |             |    |
 |               +----------+                             |             |    |
 | - - - - - - - - - profile 'observability' - - - - - - -|- - - - - - -|- - |
 |  +-------+   push   +------+   query   +---------+     |             |    |
 |  | alloy |--------->| loki |<----------| grafana |-----+             |    |
 |  +---+---+          +------+           +---------+                   |    |
 |      +-------------------------------- debug UI ---------------------+    |
 |  alloy reads container logs via /var/run/docker.sock (read-only)          |
 +---------------------------------------------------------------------------+
```

- `postgres`, `rabbitmq`, `loki`, `alloy`, `grafana` are on `internal` only.
- `keycloak` is on `edge` and `internal` (it reaches `postgres` over `internal`; the API
  gateway joins `edge` in E3).
- `keycloak-config` (one-shot, `internal`) applies the `clingrove` realm to `keycloak` and
  exits; see [Keycloak realm](#keycloak-realm-keycloak-config).
- `make up` starts `postgres`, `rabbitmq`, `keycloak`, `mailpit`, then runs `keycloak-config`.
  `make up-obs` also starts the `observability` profile: `loki`, `alloy`, `grafana`.
- Named volumes: `clingrove_pgdata`, `clingrove_rabbitmq`, `clingrove_loki`,
  `clingrove_alloy`, `clingrove_grafana`.
- Images use exact pinned tags, never `latest`.

## Prerequisites

- Docker with Compose v2 (`docker compose`)
- make (on Windows: `winget install ezwinports.make`, run from Git Bash)
- bash, curl and jq (used by `make doctor` and the tests)
- openssl (the RabbitMQ definitions renderer needs it; the secrets script falls back to
  `/dev/urandom`)
- yamllint and gitleaks, only for `make ci` (gitleaks is optional locally)
- The sibling repo [clingrove-keycloak](https://github.com/clingrove/clingrove-keycloak)
  checked out next to this one (it holds the realm files):

  ```text
  clingrove/
    clingrove-infra/      <- this repo
    clingrove-keycloak/   <- realm/base/*.yaml, realm/dev/*.yaml
  ```

  Another location: `export CLINGROVE_KEYCLOAK_DIR=/path/to/clingrove-keycloak`.

## Quick start

```sh
make doctor   # check tools (docker, compose v2, make, openssl, jq, curl) and free ports
make init     # create missing secrets listed in secrets.manifest
make up       # start postgres, rabbitmq, keycloak, mailpit, wait until healthy, apply the realm
make up-obs   # same plus loki, alloy, grafana
make test     # test-db + test-keycloak + test-keycloak-config against the running stack
```

Other targets:

```sh
make ps            # status of all profiles
make logs          # follow logs; one service: make logs s=keycloak
make psql          # psql as the postgres superuser
make loki-ready    # wait until Loki /ready answers
make db-bootstrap  # re-run the DB bootstrap on the running postgres
make kc-apply      # re-apply the realm from clingrove-keycloak (idempotent)
make down          # stop all profiles (data is kept)
make reset         # DESTRUCTIVE: down -v for all profiles after typing 'yes' (secrets/ is kept)
make ci            # the CI checks locally (init, config, lint, gitleaks)
make help          # list every target (default)
```

`make up` fails with `run: make init` if a secret is missing. In CI, skip the `make reset`
prompt with `RESET_CONFIRM=yes make reset`.

## Services and ports

Every published port is bound to `127.0.0.1`; nothing listens on other interfaces.

| Service    | Image                              | Host port                                                   | Profile         |
|------------|------------------------------------|-------------------------------------------------------------|-----------------|
| `postgres` | `postgres:18.7`                    | `127.0.0.1:5432`                                            | default         |
| `rabbitmq` | `rabbitmq:4.4.1-management`        | `127.0.0.1:5672` (AMQP), `127.0.0.1:15672` (management UI)  | default         |
| `keycloak` | `quay.io/keycloak/keycloak:26.8.2` | `127.0.0.1:8180` (management port 9000 not published)       | default         |
| `keycloak-config` | `adorsys/keycloak-config-cli:6.6.0-26.8.1` | none (one-shot, exits after the import)   | default         |
| `mailpit`  | `axllent/mailpit:v1.34.0`          | `127.0.0.1:8025` (web UI and API; SMTP 1025 not published)  | default         |
| `loki`     | `grafana/loki:3.7.11`              | none (internal `http://loki:3100`)                          | `observability` |
| `alloy`    | `grafana/alloy:v1.22.0`            | `127.0.0.1:12345` (debug UI)                                | `observability` |
| `grafana`  | `grafana/grafana:13.3.2`           | `127.0.0.1:3000`                                            | `observability` |
| `tenant-admin` | built from `../clingrove-tenant-admin` (or `$TENANT_ADMIN_IMAGE`) | none (gateway -> `http://tenant-admin:8080`; actuator 8081 not published) | `apps` |
| `patient` | `clingrove-patient:dev` (or `$PATIENT_IMAGE`; not built yet) | none (gateway -> `http://patient:8080`; actuator 8081 not published) | `apps` |
| `clingrove-ocr` | built from `../clingrove-ocr` (or `$OCR_IMAGE`) | none (only patient calls it, at `http://clingrove-ocr:8080`; actuator 8081 not published) | `apps` |
| `web-clinic` | built from `../clingrove-web`, `APP=clinic` (or `$WEB_CLINIC_IMAGE`) | none (gateway -> `http://web-clinic:8080`) | `apps` |
| `web-platform` | built from `../clingrove-web`, `APP=platform` (or `$WEB_PLATFORM_IMAGE`) | none (gateway -> `http://web-platform:8080`) | `apps` |

## Dev addresses

The web apps and the API are reached only through the gateway on `127.0.0.1:8080`; the
apps and services publish no ports of their own, and actuator ports (8081) are never
published. Browsers resolve every `*.localhost` name to loopback, so no hosts-file entry is
needed (for CLI tools that do not, use `127.0.0.1:8080`).

| What | Address | Notes |
|------|---------|-------|
| Clinic web app | <http://app.localhost:8080> | service `web-clinic`, profile `apps`; `CLINGROVE_WEB_BASE_URL`: redirect URIs of `clingrove-web` |
| Platform web app | <http://platform.localhost:8080> | service `web-platform`, profile `apps`; `CLINGROVE_PLATFORM_BASE_URL`: redirect URIs of `clingrove-tenant-admin` |
| Patient intake | <http://intake.localhost:8080> | public intake host (CLG-169), served by the gateway like `app.localhost`; upstream `PATIENT_URI` (default `http://patient:8080`) |
| API (gateway) | `http://127.0.0.1:8080/api/...` | profile `apps` (`make up-apps`) |
| Keycloak | <http://127.0.0.1:8180> | own public address (A2), not behind the gateway; issuer `http://127.0.0.1:8180/realms/clingrove` |
| Mailpit | <http://127.0.0.1:8025> | dev only; SMTP `mailpit:1025` on `internal` only |
| Grafana | <http://127.0.0.1:3000> | profile `observability` (`make up-obs`) |

### tenant-admin in the apps profile (CLG-130)

`make up-apps` starts the stack, then `gateway`, `echo-stub` and `tenant-admin`, and waits
until all are healthy (tenant-admin: `/actuator/health/readiness` on 8081, inside the
container). tenant-admin is reached only through the gateway:

| Host | Path | Role |
|------|------|------|
| `platform.localhost:8080` | `/api/v1/platform/**` | `SUPER_USER` |
| `app.localhost:8080` | `/api/v1/admin/**` | `ORG_ADMIN` |

- Default: the jar is built from the sibling repo (`CLINGROVE_TENANT_ADMIN_DIR`, default
  `../clingrove-tenant-admin`; needs `gpr.user`/`gpr.key` like the gateway), then the image
  `clingrove-tenant-admin:dev`.
- Published image instead: `make up-apps TENANT_ADMIN_IMAGE=ghcr.io/clingrove/clingrove-tenant-admin:<tag>`
  (pulled, nothing built; the sibling repo is not needed).
- Without tenant-admin: `make up-apps APPS_SERVICES="gateway echo-stub"` (CI `e3-e2e`).
- Secrets (Docker secrets, `make init`): `db_tenant_admin_app|owner|platform|registry`,
  `mq_tenant_admin`, `kc_tenant_admin_client_secret`, `tenant_admin_field_key`,
  `tenant_admin_blind_key`. Logs: `make logs-apps` or `make logs s=tenant-admin`; Alloy labels
  them `service=tenant-admin` like every other container.
- The gateway's platform-host IP allow-list is `127.0.0.1/32,::1/128,172.16.0.0/12` in dev:
  Docker Desktop hands host requests over from the bridge gateway (172.x.0.1).

### patient in the apps profile (CLG-169)

`patient` (LLD-PAT-90 §8) has the same shape as `tenant-admin`: profile `apps`, network
`internal` only, no published ports, secrets from `/run/secrets`, waits for healthy
`postgres`, `rabbitmq` and `keycloak`, healthcheck `/actuator/health/readiness` on 8081.

- Image: `${PATIENT_IMAGE:-clingrove-patient:dev}` (build context `CLINGROVE_PATIENT_DIR`,
  default `../clingrove-patient`). `patient` is not in the default `APPS_SERVICES`. With
  `make up-apps APPS_SERVICES="... patient clingrove-ocr"` the jar is built first
  (`./gradlew -q bootJar` in `CLINGROVE_PATIENT_DIR`), then the image; with `PATIENT_IMAGE`
  set it is pulled instead (CLG-237).
- Environment: `DB_URL=jdbc:postgresql://postgres:5432/clingrove_patient`, `RABBITMQ_HOST`,
  `RABBITMQ_PORT`, `KC_*` as tenant-admin, `CLINGROVE_INTAKE_BASE_URL=http://intake.localhost:8080`,
  `CLINGROVE_APP_BASE_URL=http://app.localhost:8080`.
- Secrets (`make init`): `db_patient_app|owner|platform`, `mq_patient` (E2), and the
  `:key32` keys `patient_field_key`, `patient_blind_key`, `patient_intake_key`,
  `patient_intake_session_key`, `patient_captcha_key`.
- Host: `intake.localhost:8080` goes to the gateway like `app.localhost`; the gateway reaches
  patient at `PATIENT_URI` (default `http://patient:8080`).
- RabbitMQ: user `patient_svc` with narrowed permissions, see [RabbitMQ](#rabbitmq).
- OCR: `CLINGROVE_PATIENT_OCR_BASE_URL=http://clingrove-ocr:8080` (property
  `clingrove.patient.ocr.base-url`), and `patient` waits for a healthy `clingrove-ocr`.

### clingrove-ocr in the apps profile (CLG-197)

`clingrove-ocr` (LLD-PAT-90 §6, §8) reads the text on ID card images for patient intake
(Spring Boot plus a PaddleOCR worker in the same container). `patient` is its only caller.

- **No published ports.** Only `patient` calls it, at `http://clingrove-ocr:8080` on the
  `internal` network. The gateway has no route to it, so the host and the browser cannot
  reach it. Actuator (8081) is not published either. It still checks the caller's Keycloak
  token (`KC_ISSUER_URI`, `KC_JWK_SET_URI`) and waits for a healthy `keycloak`.
- **It never stores images.** Uploads stay in memory (multipart threshold above the size
  limit, ImageIO disk cache off), and the service has no database. In compose it has no
  volumes and a read-only root filesystem (`read_only: true`). Its only writable path is a
  tmpfs `/tmp` for the JVM, which lives in memory and goes away with the container.
- No secrets. The PaddleOCR models are baked into the image at build time, so it needs no
  internet access at runtime.
- Healthcheck: `/actuator/health/readiness` on 8081. It turns UP once the models are loaded
  (`start_period` 120s).
- Image: `${OCR_IMAGE:-clingrove-ocr:dev}` (build context `CLINGROVE_OCR_DIR`, default
  `../clingrove-ocr`; the jar first). The image is about 2 GB, so `clingrove-ocr` is not in
  the default `APPS_SERVICES`. Start it on its own:

  ```bash
  (cd ../clingrove-ocr && ./gradlew bootJar)
  docker compose --profile apps build clingrove-ocr
  docker compose --profile apps up -d --no-build --wait clingrove-ocr
  # or a published image: OCR_IMAGE=<image> docker compose --profile apps up -d --wait clingrove-ocr
  ```

### Web apps in the apps profile (CLG-146)

`make up-apps` also builds and starts `web-clinic` and `web-platform`: one nginx image per
app from the sibling repo `clingrove-web` (`CLINGROVE_WEB_DIR`, default `../clingrove-web`;
build arg `APP=clinic|platform`, the Angular build runs inside Docker, no Node needed on the
host). They listen on 8080 on `internal` only; the gateway serves them on `app.localhost` and
`platform.localhost`. Healthcheck: `wget` on `http://127.0.0.1:8080/` inside the container.

- Published images instead: `make up-apps WEB_CLINIC_IMAGE=ghcr.io/clingrove/clingrove-web-clinic:<tag> WEB_PLATFORM_IMAGE=ghcr.io/clingrove/clingrove-web-platform:<tag>`
  (pulled, nothing built).
- Without the web apps: `make up-apps APPS_SERVICES="gateway echo-stub tenant-admin"`.
- Logs: `make logs s=web-clinic`; Alloy labels them `service=web-clinic` / `service=web-platform`.

### Redeploy only some apps (CLG-237)

After merging a fix in an app repo, rebuild and restart only that app; the rest of the
stack keeps running:

```bash
make redeploy s="patient"                  # jar, image, up --wait for patient only
make redeploy s="tenant-admin web-clinic"  # several at once
make redeploy s="patient" PULL=1           # git pull --ff-only in its repo first
```

| Service | Repo (variable) | Jar |
|---------|-----------------|-----|
| `gateway` | `CLINGROVE_GATEWAY_DIR` | `./gradlew -q bootJar` |
| `echo-stub` | `CLINGROVE_GATEWAY_DIR` | `./gradlew -q :dev:echo-stub:bootJar` |
| `tenant-admin` | `CLINGROVE_TENANT_ADMIN_DIR` | `./gradlew -q bootJar` |
| `patient` | `CLINGROVE_PATIENT_DIR` | `./gradlew -q bootJar` |
| `clingrove-ocr` | `CLINGROVE_OCR_DIR` | `./gradlew -q bootJar` |
| `web-clinic`, `web-platform` | `CLINGROVE_WEB_DIR` | none (the Dockerfile builds it) |

- For each service: the jar, then `docker compose --profile apps build`. A service whose
  image variable is set (`TENANT_ADMIN_IMAGE`, `PATIENT_IMAGE`, `OCR_IMAGE`,
  `WEB_CLINIC_IMAGE`, `WEB_PLATFORM_IMAGE`) is pulled instead, with no jar and no repo needed.
  Then `docker compose --profile apps up -d --no-build --wait <services>`.
- Everything is checked before anything runs. Without `s`, with an unknown name, a stack
  service (`postgres`, `keycloak`, ...; use `make up`) or a missing repo, it exits with an
  error and changes nothing.
- `PULL=1` refuses to run if one of the repos it builds from has uncommitted changes.
- It doesn't run `make up`: the stack must already be running (`make up-apps` once).

### Windows without make

From PowerShell or cmd in this folder, with the sibling repos cloned next to it. Secrets must
exist first (`make init` once from Git Bash, or create the files listed in
`secrets.manifest`). The gateway and tenant-admin images copy prebuilt jars, so build them
first:

```powershell
cd ..\clingrove-api-gateway; .\gradlew.bat bootJar :dev:echo-stub:bootJar; cd ..\clingrove-infra
cd ..\clingrove-tenant-admin; .\gradlew.bat bootJar; cd ..\clingrove-infra

# Stack (postgres, rabbitmq, keycloak, mailpit) and the realm
docker compose up -d --wait postgres rabbitmq keycloak mailpit
docker compose run --rm keycloak-config

# Apps: gateway, echo-stub, tenant-admin, web-clinic, web-platform
docker compose --profile apps up -d --build --wait

# Status, logs, stop
docker compose --profile apps ps
docker compose --profile apps logs -f web-clinic
docker compose --profile apps down
```

Published web images instead of a build: `$env:WEB_CLINIC_IMAGE="ghcr.io/clingrove/clingrove-web-clinic:<tag>"`
(and `WEB_PLATFORM_IMAGE`) before `docker compose --profile apps pull web-clinic web-platform`.
`make up` also renders `generated/rabbitmq-definitions.json`; run it once from Git Bash (or
`make rabbit-definitions`) before the first plain `docker compose up`.

### Adding a service to the apps profile

`tenant-admin` in `compose.yml` is the pattern. To add a service:

1. Copy the block and set the image variable (`<SVC>_IMAGE`), or build from the sibling
   repo as tenant-admin does.
2. List its passwords under the top-level `secrets:` and in `secrets.manifest`, then run
   `make init`. Never put passwords in `environment:`.
3. Keep `profiles: [apps]`, network `internal` only and no `ports:`; add a gateway route if
   it must be reachable from outside. Keep the `KC_ISSUER_URI` (public) /
   `KC_JWK_SET_URI` (internal) pair as in the example.
4. Add it to `APPS_SERVICES` in the `Makefile` (and its build step to `up-apps`), and a
   line to the service table of `redeploy` (`REDEPLOY_NAMES` and the `case`).
   `make logs-apps` picks up every `apps` service on its own.

## Credentials

No password is written in this repo. `make init` creates each secret as a file in
`secrets/` (gitignored) with a 32-char random value; existing files are kept. The names are
listed in `secrets.manifest`. Read a value with `cat secrets/<name>` when you need it.

| Component         | User                                          | Secret file                                                                   |
|-------------------|-----------------------------------------------|-------------------------------------------------------------------------------|
| PostgreSQL        | `postgres`                                    | `secrets/postgres_password`                                                   |
| Service DB roles  | `<svc>_owner`, `<svc>_app`, `<svc>_platform`  | `secrets/db_<svc>_owner`, `secrets/db_<svc>_app`, `secrets/db_<svc>_platform` |
| Keycloak DB role  | `keycloak`                                    | `secrets/db_keycloak`                                                         |
| RabbitMQ admin    | `clingrove_admin`                             | `secrets/mq_admin`                                                            |
| RabbitMQ services | `<svc>_svc`                                   | `secrets/mq_<svc>`                                                            |
| Keycloak admin    | `kcadmin` (realm `master`)                    | `secrets/kc_admin`                                                            |
| Keycloak dev users | seed users in `clingrove-keycloak/realm/dev` | `secrets/kc_dev_user_password`                                                |
| Grafana admin     | `admin`                                       | `secrets/grafana_admin`                                                       |
| tenant-admin registry DB login | `tenant_admin_registry` (`db/extra-roles.txt`) | `secrets/db_tenant_admin_registry`                             |
| tenant-admin Keycloak client | client secret, `KC_TENANT_ADMIN_CLIENT_SECRET` in keycloak-config | `secrets/kc_tenant_admin_client_secret`     |
| tenant-admin field key | 32 random bytes, base64 (manifest `:key32`)  | `secrets/tenant_admin_field_key`                                              |
| tenant-admin blind-index key | 32 random bytes, base64 (manifest `:key32`) | `secrets/tenant_admin_blind_key`                                         |
| patient keys (CLG-169) | 32 random bytes each, base64 (manifest `:key32`): field, blind-index, intake, intake session, captcha | `secrets/patient_field_key`, `secrets/patient_blind_key`, `secrets/patient_intake_key`, `secrets/patient_intake_session_key`, `secrets/patient_captcha_key` |
| Loki              | none (`auth_enabled: false`, dev only)        | -                                                                             |

Rules: never commit `secrets/`, and never put secret values in `compose.yml`, `.env` files,
scripts or this README. Compose passes them as Docker secrets or read-only mounts; the
scripts read them without printing them or putting them in argv.

## Databases and roles

The service list lives in `db/services.txt` (one key per line) and is the single source:
each key `<svc>` gets the database `clingrove_<svc>` (HLD-001 §10.1).

| Service key    | Database                 |
|----------------|--------------------------|
| `tenant_admin` | `clingrove_tenant_admin` |
| `patient`      | `clingrove_patient`      |
| `scheduling`   | `clingrove_scheduling`   |
| `clinical`     | `clingrove_clinical`     |
| `billing`      | `clingrove_billing`      |
| `document`     | `clingrove_document`     |
| `notification` | `clingrove_notification` |
| `audit`        | `clingrove_audit`        |
| `reporting`    | `clingrove_reporting`    |
| (Keycloak)     | `keycloak`               |

`keycloak` is not a service key: it is owned by the LOGIN role `keycloak`
(`NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS`), which also owns schema
`public` because Keycloak manages its own schema. Terminology is part of `clinical`.

**Rule:** no service may use another service's database; it reads other data through that
service's API or events.

Every database is created with `ENCODING 'UTF8' TEMPLATE template0`, and
`REVOKE ALL ON DATABASE ... FROM PUBLIC` removes the default `CONNECT`/`TEMP` grants.

### The three roles

Each service key gets three LOGIN roles (LLD-PLT-00 §9, ADR-001), all
`NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT`. `CREATE` on
schema `public` is revoked from `PUBLIC` in every service database.

| Role             | Rights in `clingrove_<svc>`                                                                 |
|------------------|---------------------------------------------------------------------------------------------|
| `<svc>_owner`    | `CONNECT`; owns schema `public`, so it creates and owns all tables. Flyway (service and platform) runs as this role. |
| `<svc>_app`      | `CONNECT`, `USAGE` on `public`; `SELECT/INSERT/UPDATE/DELETE` on tables and `USAGE/SELECT` on sequences created by `<svc>_owner` (default privileges). No `CREATE`, never owns tables. The service's runtime connection. |
| `<svc>_platform` | `CONNECT`, `USAGE` on `public` only. Its grants on `outbox_event`, `processed_event` and `idempotency_key` come from the platform Flyway. |

No role can connect to another service's database. audit-service narrows `audit_app` to
`INSERT` only in its own Flyway.

### Bootstrap

`db/bootstrap.sh` creates the databases, roles and grants. It runs from
`db/initdb/10-bootstrap.sh` on the first start of an **empty** `clingrove_pgdata` volume. It
is idempotent: it creates only what is missing and re-applies passwords, attributes and
grants; it never drops anything or changes data. Passwords are read inside psql with
statement logging off, so they never reach output or logs.

Re-run it on an existing volume with `make db-bootstrap` (needs `make up`) when a service
is added to `db/services.txt` (also add its `db_<svc>_*` and `mq_<svc>` lines to
`secrets.manifest` and run `make init`), when grants in `db/bootstrap.sh` change, or after
rotating a dev password. `db/extra-roles.txt` lists extra `<database> <role>` logins (e.g.
`tenant_admin_registry`) that get only CONNECT and USAGE on schema public; their table grants
come from the owning service's Flyway. It ends with a summary such as
`bootstrap: done (9 services): databases created 0/kept 10, roles created 0/updated 29`.

### PostgreSQL settings

Set as `-c` flags in `compose.yml` (the image's `postgresql.conf` is kept):
`max_connections=200` (9 services x pool 10 + Keycloak + headroom), `timezone=UTC`,
`log_timezone=UTC`, `password_encryption=scram-sha-256`, `log_statement=ddl`,
`log_connections=on`, `log_disconnections=on`,
`log_line_prefix=%m [%p] db=%d user=%u app=%a `.

**Rule:** `log_statement` stays `ddl`. Never set it to `mod` or `all` or enable
`log_min_duration_statement`: data values (PHI) must never reach the logs.

## RabbitMQ

`make up` first runs `make rabbit-definitions`: `scripts/render-rabbitmq-definitions.sh`
reads `db/services.txt` and `secrets/mq_*` and writes `generated/rabbitmq-definitions.json`
(gitignored, mode 600) with users, vhosts and permissions only. Passwords are stored as
`rabbit_password_hashing_sha256` hashes. `config/rabbitmq/rabbitmq.conf` loads the file on
every boot, so after changing a `secrets/mq_*` file run `make up` and
`docker compose restart rabbitmq`. The `guest` user is not created.

| Vhost       | Metadata                       | Used by      |
|-------------|--------------------------------|--------------|
| `clingrove` | `default_queue_type`: `quorum` | all services |

| User              | Tags            | Permissions on `clingrove` (configure / write / read) | Password           |
|-------------------|-----------------|-------------------------------------------------------|--------------------|
| `clingrove_admin` | `administrator` | `.*` / `.*` / `.*`                                    | `secrets/mq_admin` |
| `<svc>_svc`       | none            | `.*` / `.*` / `.*`                                    | `secrets/mq_<svc>` |
| `patient_svc`     | none            | `^patient\..*` / `^(clingrove\.patient\|patient\..*\.retry\..*)$` / `^(clingrove\.tenant-admin\|patient\..*)$` | `secrets/mq_patient` |

One `<svc>_svc` user per key in `db/services.txt` (10 users in total with the admin).
Service users have no permissions on any other vhost. Per-service narrowing is listed in
`config/rabbitmq/permissions.txt` (`<key> <configure> <write> <read>`, one line per
service; a service without a line keeps `.*`). `patient_svc` (CLG-169, LLD-PAT-90 §7.1.7)
configures only its own `patient.*` queues, writes to its exchange `clingrove.patient` and
its own retry queues (`<queue>.retry.<wait>`), and reads `clingrove.tenant-admin` and its
own queues. After editing the file run `make up` and `docker compose restart rabbitmq`. The definitions hold no exchanges, queues, bindings or policies: each
publisher declares its exchange and each consumer its queues (HLD-001 §7.2, LLD-PLT-04
G-15). A queue declared without arguments in `clingrove` is a quorum queue. Management UI:
<http://127.0.0.1:15672>.

On a Linux host the container's `rabbitmq` user (uid 999) cannot read the mode-600 file;
run `chmod a+r generated/rabbitmq-definitions.json` there (dev only).

## Keycloak realm (keycloak-config)

The `clingrove` realm is applied by keycloak-config-cli in every environment (K8); the
Keycloak `--import-realm` option is not used. The realm files live in the sibling repo
`clingrove-keycloak`, mounted read-only at `/config`
(`${CLINGROVE_KEYCLOAK_DIR:-../clingrove-keycloak}/realm`). The login theme from the same repo
(`themes/clingrove`, CLG-160; realm `loginTheme: clingrove`) is mounted read-only into the
`keycloak` service at `/opt/keycloak/themes/clingrove`.

- `realm/base/*.yaml` is always imported; `realm/dev/*.yaml` too when `CLINGROVE_ENV=dev`
  (the default). Files are imported in name order, base first.
- Values like `$(env:KC_DEV_USER_PASSWORD)` are substituted from the environment; the
  wrapper `config/keycloak-config/entrypoint.sh` reads `kcadmin`'s password
  (`secrets/kc_admin`) and `KC_DEV_USER_PASSWORD` (`secrets/kc_dev_user_password`) from
  Docker secrets, like the Keycloak entrypoint.
- Users not listed in the files are never deleted or changed: users are not a managed
  resource in keycloak-config-cli and remote state stays on (spike CLG-87 Q4).
- `make kc-apply` runs the import again (`docker compose run --rm keycloak-config`);
  running it twice changes nothing. `make up`, `make up-obs` and `make kc-apply` fail with
  a clear message if `clingrove-keycloak` is missing.

**Hostname.** Keycloak has its own address, not behind the gateway (A2). It runs with
`KC_HOSTNAME=http://127.0.0.1:8180` and `KC_HOSTNAME_BACKCHANNEL_DYNAMIC=true`: tokens
always carry `iss=http://127.0.0.1:8180/realms/clingrove` (also when requested over the
backchannel), while other containers call `http://keycloak:8080` for tokens, JWKS
(`/realms/clingrove/protocol/openid-connect/certs`) and the admin API. Services must
therefore expect that issuer but fetch keys from `keycloak:8080`.

## Emails in dev

Keycloak sends realm email (password reset, required actions, verify email) through
**Mailpit** (K11, dev only). keycloak-config sets the realm SMTP server from
`KC_SMTP_HOST=mailpit`, `KC_SMTP_PORT=1025` and `KC_SMTP_FROM=no-reply@clingrove.local`.
Nothing leaves the machine: Mailpit accepts every message and shows it at
<http://127.0.0.1:8025> (API under `/api/v1`). SMTP port 1025 is reachable only on the
`internal` network. Messages are kept in memory and are lost when Mailpit restarts.
The real SMTP provider is decided with hosting (D-05).

To try it: `make test-mailpit` sends a password-reset email to `doctor.a@dev.local` and
leaves it in Mailpit.

## Observability

Logs pipeline (HLD-001 §8.4, D-13): Alloy -> Loki -> Grafana, only with `make up-obs`.

- **Alloy** finds the containers of compose project `clingrove` through Docker discovery
  (except itself) and pushes their stdout/stderr to Loki. JSON lines (the services'
  structured logs) are parsed; non-JSON lines (postgres, rabbitmq, keycloak) pass through
  unchanged. Alloy mounts `/var/run/docker.sock` read-only; socket access is
  root-equivalent on the host, so no other service may mount it.
- **Loki** runs as a single binary with filesystem storage on `clingrove_loki` (schema
  `tsdb` / `v13`). **Retention is 7 days** (`retention_period: 168h`, applied by the
  compactor). The image is distroless and has no compose healthcheck; `make loki-ready`
  probes `/ready` from a throwaway curl container on `internal`.
- **Grafana** at <http://127.0.0.1:3000>, login `admin` (see [Credentials](#credentials));
  anonymous access and sign-up are off. The `Loki` datasource (uid `loki`) and the
  dashboard **Clingrove · Logs by service** (folder `Clingrove`) are provisioned from
  `config/grafana/`; UI edits are not saved, change the JSON file instead. Dashboard
  variables: `service`, `level`, `search` (regex line filter), `correlationId`.

**Label rule (D-13).** The only labels are `service` (compose service), `container`,
`env` (`dev`) and `level`. Nothing else becomes a label; Loki's automatic `service_name`
is off.

**correlationId is structured metadata.** `correlationId` and `orgId` are parsed from JSON
lines into structured metadata, never labels. Query them with a filter, for example
`{service="patient"} | correlationId="<id>"`.

**No PHI in logs.** Log lines must never carry patient data (names, identifiers, clinical
values, free text from records). This is why postgres logs DDL only and why labels stay
low-cardinality.

## Tests

`make test` runs all suites against the running stack (`make up`); each check prints
`PASS`/`FAIL` and the script exits 1 on any failure.

- `make test-db` (`tests/db-isolation.sh`, LLD-PLT-00 §9): for every service key, connects
  as the service roles themselves (never `postgres`) and checks that `<svc>_app` reaches its
  own database, no role reaches another service's database or `keycloak`, no role has
  superuser/BYPASSRLS/CREATEDB/CREATEROLE, `<svc>_app` cannot `CREATE TABLE` but can read
  and write tables `<svc>_owner` creates, and `<svc>_platform` cannot read them. Plus
  `keycloak` cannot connect to `clingrove_patient`.
- `make test-keycloak` (`tests/keycloak-smoke.sh`): gets an admin token, creates realm
  `smoke-test`, restarts Keycloak, checks the realm survived (stored in PostgreSQL), then
  deletes it.
- `make test-keycloak-config` (`tests/keycloak-config.sh`): runs `make kc-apply` twice (both
  exit 0), checks realm `clingrove` exists through the admin API, that a container on
  `clingrove_internal` can GET `http://keycloak:8080/realms/clingrove/protocol/openid-connect/certs`,
  and that the issuer is `http://127.0.0.1:8180/realms/clingrove` from both addresses.
- `make test-mailpit` (`tests/mailpit.sh`): clears earlier messages to `doctor.a@dev.local`
  in Mailpit, triggers `execute-actions-email` (`UPDATE_PASSWORD`) for that user through the
  Keycloak admin API and polls the Mailpit API until exactly one message to it arrives.

### E3 end-to-end test

`make test-e3` (`scripts/test-e3.sh`, CLG-108) checks the E3 security edge end to end:
Keycloak tokens -> gateway (`127.0.0.1:8080`) -> echo-stub. It needs the apps running
(`make up-apps`, which needs `clingrove-keycloak` and `clingrove-api-gateway` next to this repo)
plus `bash`, `curl` (7.84+) and `jq`, and takes about 30 s. Tokens come from the password grant
via `clingrove-dev-cli` (doctor.a, doctor.b, receptionist.a, nurse.a) and `clingrove-dev-noaud`
(doctor.a); the password is read from `secrets/kc_dev_user_password` and never printed.

| # | Check | Task |
|---|-------|------|
| 1 | No token -> 401, `application/problem+json` | CLG-101, CLG-106 |
| 2 | doctor.a -> 200, echo shows orgId = org A, roles = [DOCTOR], contextType = USER | CLG-96, CLG-100 |
| 3 | doctor.a token from `clingrove-dev-noaud` (no `clingrove-api` audience) -> 401 | CLG-101 |
| 4 | receptionist.a on `/api/v1/echo/doctor-only` -> 403 | CLG-102 |
| 5 | `/api/v1/unknown` with a valid token -> 403 (deny by default) | CLG-102 |
| 6 | `X-Clingrove-Org-Id: <org B>` from doctor.a is stripped: orgHeaderSeen=false, orgId = org A | CLG-103 |
| 7 | doctor.b -> 200, orgId = org B | CLG-96, CLG-100 |
| 8 | `X-Correlation-Id`: new UUID when absent, kept when a valid UUID, replaced when junk | CLG-105 |
| 9 | Security headers: CSP, `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, `Cache-Control: no-store` on `/api/**` | CLG-103 |
| 10 | 300 parallel doctor.a requests -> at least one 429 with `Retry-After`; nurse.a during the flood -> 200 (limit per user) | CLG-104 |
| 11 | 2 MB JSON body -> 413 (default 1 MB); 2 MB multipart on `POST /api/v1/echo/upload` -> 200 | CLG-107 |
| 12 | `/api/v1/echo/slow?ms=12000` -> 504 (10 s response timeout) | CLG-107 |
| 13 | `http://127.0.0.1:8080/actuator/health` -> 404 (actuator only on 8081) | CLG-107 |
| 14 | `?nationalId=29001011234567` never appears in `docker compose logs gateway`; an `ACCESS_DENIED` line for check 4 exists | CLG-105, CLG-106 |
| 15 | `Accept-Language: en` on a 401 -> English Problem Details title | CLG-106 |

Each check prints `PASS`/`FAIL`; a `FAIL` line names the task whose behaviour is wrong, and
the script exits 1 if any check fails. Check 11 sends the 2 MB JSON on `GET /api/v1/echo/me`:
the only POST rule is the upload route (20 MB), and the role check runs before the size check.

### E3 demo (real login and MFA)

`docs/demos/e3-demo.md` (CLG-109) is the manual E3 demo: a person logs in through the real
`clingrove-web` client (Authorization Code + PKCE S256) in Postman or Insomnia, never
`clingrove-dev-cli` (G4); TOTP is asked only for users with `MFA_REQUIRED` (K5). It holds the
client settings, four steps and the results table of the last run.

CI (`.github/workflows/ci.yml`) runs on every pull request and on pushes to `main`. Mark all
seven jobs as required checks on `main`:

| Job              | What it does                                                                      |
|------------------|-----------------------------------------------------------------------------------|
| `compose`        | `make init` (throwaway secrets), then `docker compose config -q`                  |
| `lint`           | `yamllint` (config `.yamllint`) on `compose.yml`, `.github/`, `config/`           |
| `secrets`        | gitleaks (pinned, checksum-verified) on the full history; config `.gitleaks.toml` |
| `db-isolation`   | postgres on a fresh volume, `make test-db`, always `docker compose down -v`       |
| `keycloak-smoke` | postgres + keycloak on fresh volumes, `make test-keycloak`, always `down -v`      |
| `keycloak-config` | checks out `clingrove-keycloak` next to this repo, postgres + keycloak, `make test-keycloak-config`, always `down -v` |
| `e3-e2e`         | checks out `clingrove-keycloak` and `clingrove-api-gateway` next to this repo, `make up-apps` (builds the gateway jars), `make test-e3`, always `down -v`. Needs repo secrets `CLINGROVE_GATEWAY_TOKEN` (Contents: read on `clingrove-api-gateway`) and `GPR_READ_USER` / `GPR_READ_TOKEN` (read:packages) |

Reproduce the static checks locally with `make ci`. The last end-to-end demo is recorded
in `docs/demos/e2-demo.md`.

## Troubleshooting

**Port already in use.** `make doctor` checks 5432, 5672, 15672, 8180 and 3000. A port
held by this stack is reported as `used by this stack (<service>)`; any other holder is a
conflict. Stop that process or container (often another local PostgreSQL, RabbitMQ or
Keycloak), then `make up` again.

**Keycloak is slow to start.** Keycloak waits for postgres to be healthy, then on a fresh
volume builds its server and creates its schema: the first start can take one to two
minutes (longer on Docker Desktop for Windows/macOS). The healthcheck allows for this
(`start_period` 30 s, then 20 retries every 10 s), so `make up` waiting on `keycloak` is
expected. If it never gets healthy, run `make logs s=keycloak`. A
`password authentication failed for user "keycloak"` error means `secrets/db_keycloak`
changed after the volume was created: run `make db-bootstrap` to re-apply the password.

**New service, grant or password not applied.** initdb scripts run only on an **empty**
`clingrove_pgdata` volume. On an existing volume, run `make init` and then
`make db-bootstrap`.

**Start from zero.** `make reset` stops all profiles and deletes all volumes (asks you to
type `yes`; `secrets/` is kept). Then `make up`: initdb and the bootstrap run again. To
rotate every secret as well, delete the files in `secrets/` before `make init`.

## Not in this repo yet

- MinIO (object storage for documents)
- Service containers (the Spring Boot services run from their own repos)
- API gateway (E3)
