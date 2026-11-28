# clingrove-infra

Local Docker Compose dev stack for Clingrove, a multi-tenant EMR. One Compose file
(`compose.yml`, project name `clingrove`) with two networks: `edge` and `internal`.

## Prerequisites

- Docker with Compose v2 (`docker compose`)
- make
- openssl (optional; the secrets script falls back to `/dev/urandom`)
- yamllint and gitleaks (only for `make ci`; gitleaks is optional)

## Quick start

```sh
make init     # create missing secrets listed in secrets.manifest
make config   # validate compose.yml
make help     # list targets
```

## Secrets

- Secret names are listed in `secrets.manifest`, one per line (`[a-z0-9_]+`, `#` comments allowed).
- `make init` writes a 32-char random value to `secrets/<name>` for each missing name and keeps existing files.
- `secrets/` is gitignored. Never commit secrets, and never put secret values in `compose.yml`,
  `.env` files or scripts.
- Host ports bind to `127.0.0.1` only. Images use exact pinned tags, never `latest`.

## CI

GitHub Actions (`.github/workflows/ci.yml`) runs on every pull request and on pushes to `main`:

| Check      | What it does                                                                   |
|------------|--------------------------------------------------------------------------------|
| `compose`  | `make init` (generates throwaway secrets), then `docker compose config -q`     |
| `lint`     | `yamllint` (config in `.yamllint`) on `compose.yml`, `.github/` and `config/`  |
| `secrets`  | gitleaks CLI (pinned, checksum-verified) on the full git history; config in `.gitleaks.toml` |
| `db-isolation` | `make init`, `docker compose up -d postgres --wait`, `make test-db`, always `docker compose down -v` (see [Tests](#tests)) |

Mark all four (`compose`, `lint`, `secrets`, `db-isolation`) as required status checks in the branch
protection rule for `main`.

Reproduce locally with `make ci` (needs `yamllint`; the gitleaks scan is skipped with a
message if `gitleaks` is not installed).

## Services

| Service    | Host port        | Credentials                                          |
|------------|------------------|------------------------------------------------------|
| `postgres` | `127.0.0.1:5432` | user `postgres`, password in `secrets/postgres_password` |
| `rabbitmq` | `127.0.0.1:5672` (AMQP), `127.0.0.1:15672` (management UI) | user `clingrove_admin`, password in `secrets/mq_admin` |

RabbitMQ 4 (`rabbitmq:4.4.1-management`), data in the named volume `clingrove_rabbitmq`
(mounted at `/var/lib/rabbitmq`). The guest user does not exist. The admin password is
set only on first boot of an empty volume; after changing `secrets/mq_admin`, remove the
volume (`docker volume rm clingrove_rabbitmq`) to apply it.

PostgreSQL 18 (`postgres:18.7`), data in the named volume `clingrove_pgdata` (mounted at
`/var/lib/postgresql`). One database per service, see [Databases](#databases).

```sh
make up     # docker compose up -d --wait
make psql   # psql as postgres
make ps     # status
make down   # stop (data is kept)
```

## PostgreSQL settings

Set as `-c` flags in the `command` of service `postgres` in `compose.yml` (the image's
default `postgresql.conf` is not replaced).

| Setting               | Value             | Why                                                        |
|-----------------------|-------------------|------------------------------------------------------------|
| `max_connections`     | `200`             | 9 services x pool 10 + Keycloak + headroom                 |
| `timezone`            | `UTC`             | Sessions and `timestamptz` output in UTC                   |
| `log_timezone`        | `UTC`             | Log timestamps in UTC                                      |
| `password_encryption` | `scram-sha-256`   | New role passwords hashed with SCRAM, never MD5            |
| `log_statement`       | `ddl`             | Log schema changes only, never statements carrying data    |
| `log_connections`     | `on`              | Audit who connects                                         |
| `log_disconnections`  | `on`              | Audit session end and duration                             |
| `log_line_prefix`     | `%m [%p] db=%d user=%u app=%a ` | Timestamp, PID, database, user, application  |

**Rule:** `log_statement` must stay `ddl`. Never set it to `mod` or `all`, and do not enable
`log_min_duration_statement` or similar statement logging: data values (PHI) must never
reach the logs.

## Databases

One database per service (HLD-001 §10.1). The service list lives in `db/services.txt`
(one key per line, `#` comments) and is the single source: each key `<key>` gets the
database `clingrove_<key>`.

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

`keycloak` is not a service key: `create_keycloak` in `db/bootstrap.sh` creates it once,
owned by the LOGIN role `keycloak` (`NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION
NOBYPASSRLS`, password from `secrets/db_keycloak`), which also owns schema `public`
because Keycloak manages its own schema.

Terminology is part of `clinical`, so there is no separate terminology database.

**Rule:** no service may use another service's database. Data from another service is
read through that service's API or events, never by connecting to its database.

Every database is created with `ENCODING 'UTF8' TEMPLATE template0`, and
`REVOKE ALL ON DATABASE ... FROM PUBLIC` removes the default `CONNECT`/`TEMP` grants.

### Roles

Each service key `<svc>` gets three LOGIN roles (LLD-PLT-00 §9, ADR-001). All of them are
`NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT`, and
`CREATE` on schema `public` is revoked from `PUBLIC` in every service database.

| Role             | May do in `clingrove_<svc>`                                                                 |
|------------------|---------------------------------------------------------------------------------------------|
| `<svc>_owner`    | `CONNECT`; owns schema `public`, so it creates and owns all tables. Flyway (service and platform) runs as this role. |
| `<svc>_app`      | `CONNECT`, `USAGE` on `public`; `SELECT/INSERT/UPDATE/DELETE` on tables and `USAGE/SELECT` on sequences created by `<svc>_owner` (default privileges). No `CREATE`, never owns tables. The runtime connection of the service. |
| `<svc>_platform` | `CONNECT`, `USAGE` on `public` only. Its grants on `outbox_event`, `processed_event` and `idempotency_key` come from the platform Flyway. |

audit-service narrows `audit_app` to `INSERT` only in its own Flyway.

Passwords come from `secrets/db_<svc>_owner`, `secrets/db_<svc>_app` and
`secrets/db_<svc>_platform` (listed in `secrets.manifest`, created by `make init`). In dev,
`./secrets` is mounted read-only at `/clingrove-secrets`; Swarm uses Docker secrets instead.
The bootstrap reads each password inside psql and turns statement logging off for that
session, so passwords never reach output or logs. Re-running it resets passwords and
attributes and re-applies all grants.

`db/bootstrap.sh` does this. It is idempotent: it creates only what is missing and is
safe to run many times. `./db` is mounted read-only at `/clingrove-db`, and
`db/initdb/10-bootstrap.sh` (in `/docker-entrypoint-initdb.d`) runs it.

> **Note:** initdb scripts only run on an **empty volume** (first start, or after
> `docker compose down -v`). On an existing volume, run the bootstrap by hand.

### Re-running the bootstrap

```sh
make init          # create any new secrets first
make db-bootstrap  # needs a running stack (make up)
```

`make db-bootstrap` runs the same `db/bootstrap.sh` inside the running postgres container
(`docker compose exec -T postgres /clingrove-db/bootstrap.sh`). Run it when:

- **a service is added** to `db/services.txt` (also add its `db_<svc>_*` lines to
  `secrets.manifest`, then `make init`);
- **grants changed** in `db/bootstrap.sh`;
- **a dev password was rotated** (changed a file in `secrets/`).

It never drops or recreates a database or role and never changes data: missing databases
and roles are created, existing ones are kept, and passwords, role attributes and grants
are re-applied. It ends with a summary, for example:

```text
bootstrap: done (9 services): databases created 0/kept 10, roles created 0/updated 28
```

To start from zero (empty volume, initdb runs again), use `make reset` (later task).

Check:

```sql
\l
SELECT datname, datacl FROM pg_database WHERE datname LIKE 'clingrove_%';
SELECT rolname, rolsuper, rolbypassrls, rolcreatedb, rolcreaterole FROM pg_roles
 WHERE rolname LIKE '%\_owner' OR rolname LIKE '%\_app' OR rolname LIKE '%\_platform';
```

## Tests

### DB isolation (`make test-db`)

`tests/db-isolation.sh` checks the roles and grants the bootstrap creates (LLD-PLT-00 §9,
PLT-00-T3). It needs a running postgres (`make up`) and runs every check inside the
container via `docker compose exec`, connecting over TCP **as the service role itself**
with its password from `secrets/` (never printed, never in argv). The `postgres`
superuser is not used.

For every key `<svc>` in `db/services.txt` (the "other" database is the next key in the
list, wrapping around):

| Check | Expected |
|-------|----------|
| `<svc>_app` connects to `clingrove_<svc>` | allowed |
| `<svc>_app`, `<svc>_owner`, `<svc>_platform` connect to the other service's database | refused (`permission denied for database`) |
| `has_database_privilege(..., 'CONNECT')` of the 3 roles on any other `clingrove_*` database or `keycloak` | none |
| `rolbypassrls`, `rolsuper`, `rolcreatedb`, `rolcreaterole` of the 3 roles | all false |
| `CREATE TABLE` as `<svc>_app` | refused |
| `<svc>_owner` creates `iso_probe`; `<svc>_app` `INSERT` + `SELECT` it | allowed |
| `<svc>_platform` `SELECT` from `iso_probe` | refused |

Plus `keycloak` must not connect to `clingrove_patient`. `iso_probe` is dropped again by
an exit trap. Each check prints `PASS`/`FAIL` with role and database; the script exits 1
if any check fails. CI runs it in the `db-isolation` job on a fresh volume.
