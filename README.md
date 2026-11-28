# clingrove-infra

The local Docker Compose dev stack for Clingrove. This README is the only developer guide
for the repo.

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
- `make up` starts `postgres`, `rabbitmq`, `keycloak`. `make up-obs` also starts the
  `observability` profile: `loki`, `alloy`, `grafana`.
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

## Quick start

```sh
make doctor   # check tools (docker, compose v2, make, openssl, jq, curl) and free ports
make init     # create missing secrets listed in secrets.manifest
make up       # start postgres, rabbitmq, keycloak and wait until healthy
make up-obs   # same plus loki, alloy, grafana
make test     # test-db + test-keycloak against the running stack
```

Other targets:

```sh
make ps            # status of all profiles
make logs          # follow logs; one service: make logs s=keycloak
make psql          # psql as the postgres superuser
make loki-ready    # wait until Loki /ready answers
make db-bootstrap  # re-run the DB bootstrap on the running postgres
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
| `loki`     | `grafana/loki:3.7.11`              | none (internal `http://loki:3100`)                          | `observability` |
| `alloy`    | `grafana/alloy:v1.22.0`            | `127.0.0.1:12345` (debug UI)                                | `observability` |
| `grafana`  | `grafana/grafana:13.3.2`           | `127.0.0.1:3000`                                            | `observability` |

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
| Grafana admin     | `admin`                                       | `secrets/grafana_admin`                                                       |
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
rotating a dev password. It ends with a summary such as
`bootstrap: done (9 services): databases created 0/kept 10, roles created 0/updated 28`.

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

One `<svc>_svc` user per key in `db/services.txt` (10 users in total with the admin).
Service users have no permissions on any other vhost; per-exchange narrowing comes with the
event catalog. The definitions hold no exchanges, queues, bindings or policies: each
publisher declares its exchange and each consumer its queues (HLD-001 §7.2, LLD-PLT-04
G-15). A queue declared without arguments in `clingrove` is a quorum queue. Management UI:
<http://127.0.0.1:15672>.

On a Linux host the container's `rabbitmq` user (uid 999) cannot read the mode-600 file;
run `chmod a+r generated/rabbitmq-definitions.json` there (dev only).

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

`make test` runs both suites against the running stack (`make up`); each check prints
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

CI (`.github/workflows/ci.yml`) runs on every pull request and on pushes to `main`. Mark all
five jobs as required checks on `main`:

| Job              | What it does                                                                      |
|------------------|-----------------------------------------------------------------------------------|
| `compose`        | `make init` (throwaway secrets), then `docker compose config -q`                  |
| `lint`           | `yamllint` (config `.yamllint`) on `compose.yml`, `.github/`, `config/`           |
| `secrets`        | gitleaks (pinned, checksum-verified) on the full history; config `.gitleaks.toml` |
| `db-isolation`   | postgres on a fresh volume, `make test-db`, always `docker compose down -v`       |
| `keycloak-smoke` | postgres + keycloak on fresh volumes, `make test-keycloak`, always `down -v`      |

Reproduce the static checks locally with `make ci`. The last end-to-end demo is recorded
in `docs/e2-demo.md`.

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
- Keycloak `clingrove` realm (E3; `keycloak/realms/` is already mounted for it)
- API gateway (E3)
