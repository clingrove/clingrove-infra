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
make doctor   # check tools (docker, compose v2, make, openssl, jq, curl) and ports
make init     # create missing secrets listed in secrets.manifest
make up       # start postgres, rabbitmq, keycloak (fails with 'run: make init' if secrets are missing)
make up-obs   # same plus loki, alloy, grafana
make test     # test-db + test-keycloak against the running stack
make logs     # follow logs; one service: make logs s=keycloak
make down     # stop all profiles (data is kept)
make reset    # DESTRUCTIVE: down -v for all profiles after typing 'yes' (secrets/ is kept)
make help     # list every target (default)
```

`make` is the only documented entry point; targets wrap `docker compose`. In CI, skip the
`make reset` prompt with `RESET_CONFIRM=yes make reset`.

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
| `keycloak-smoke` | `make init`, `docker compose up -d postgres keycloak --wait`, `make test-keycloak`, always `docker compose down -v` (see [Tests](#tests)) |

Mark all five (`compose`, `lint`, `secrets`, `db-isolation`, `keycloak-smoke`) as required status
checks in the branch protection rule for `main`.

Reproduce locally with `make ci` (needs `yamllint`; the gitleaks scan is skipped with a
message if `gitleaks` is not installed).

## Services

| Service    | Host port        | Credentials                                          |
|------------|------------------|------------------------------------------------------|
| `postgres` | `127.0.0.1:5432` | user `postgres`, password in `secrets/postgres_password` |
| `rabbitmq` | `127.0.0.1:5672` (AMQP), `127.0.0.1:15672` (management UI) | user `clingrove_admin`, password in `secrets/mq_admin` |
| `keycloak` | `127.0.0.1:8180` (admin console; management port 9000 not published) | user `kcadmin`, password in `secrets/kc_admin` |
| `loki`     | none (internal `http://loki:3100`; `observability` profile only) | none (`auth_enabled: false`, dev only) |
| `grafana`  | `127.0.0.1:3000` (`observability` profile only) | user `admin`, password in `secrets/grafana_admin` |

RabbitMQ 4 (`rabbitmq:4.4.1-management`), data in the named volume `clingrove_rabbitmq`
(mounted at `/var/lib/rabbitmq`). Users, vhost and permissions come from a definitions
file, see [RabbitMQ vhost and users](#rabbitmq-vhost-and-users).

PostgreSQL 18 (`postgres:18.7`), data in the named volume `clingrove_pgdata` (mounted at
`/var/lib/postgresql`). One database per service, see [Databases](#databases).

```sh
make up     # docker compose up -d --wait
make psql   # psql as postgres
make ps     # status
make down   # stop (data is kept)
```

## Observability

Logs pipeline (HLD-001 section 8.4, D-13): Grafana Alloy -> Loki -> Grafana. It runs only
with the `observability` profile; `make up` does not start it.

```sh
make up-obs      # docker compose --profile observability up -d --wait
make loki-ready  # wait until Loki's /ready answers "ready"
make down        # stops all profiles, observability included
```

What runs:

- `loki` (`grafana/loki:3.7.11`), single binary (`-target=all`), config
  `config/loki/loki.yaml` mounted read-only. No host port: Alloy and Grafana reach it on the
  `internal` network at `http://loki:3100`.
- Storage: filesystem on the named volume `clingrove_loki` (mounted at `/loki`), schema
  `tsdb` / `v13`, 24h index period.
- Retention: **7 days** (`retention_period: 168h`, applied by the compactor).
- `auth_enabled: false` is dev only; staging/prod run with auth.

Readiness check: the Loki image is distroless (no shell, `wget` or `curl`), so
`docker compose exec loki wget ...` cannot work and the service has no compose healthcheck
(`--wait` only waits for it to be running). `make loki-ready` probes `/ready` from a
throwaway `curlimages/curl` container on the `internal` network and retries for up to
~60s (Loki waits 15s after start before it reports ready):

```sh
docker run --rm --network clingrove_internal curlimages/curl:8.17.0   -sf --retry 30 --retry-delay 2 --retry-all-errors http://loki:3100/ready   # -> ready
```

- `alloy` (`grafana/alloy:v1.22.0`), config `config/alloy/config.alloy` mounted read-only,
  state on the named volume `clingrove_alloy`. Debug UI at <http://127.0.0.1:12345>
  (loopback only).

What Alloy collects: the stdout/stderr of every container in the compose project
`clingrove` (found through Docker discovery), except Alloy's own. Containers of other
projects are never read. Lines are pushed to `http://loki:3100/loki/api/v1/push`.

- JSON lines (the Spring Boot services' structured logs) are parsed: `level` becomes a
  label, `correlationId` and `orgId` become structured metadata.
- Non-JSON lines (postgres, rabbitmq, keycloak) pass through unchanged; they are not
  dropped.

**Label rule (D-13).** Labels are only `service` (compose service), `container`
(container name), `env` (static `dev`) and `level`. Nothing else becomes a label.
`correlationId` and `orgId` are **never** labels: query them as structured metadata,
e.g. `{service="patient"} | correlationId="<id>"`. Loki's automatic `service_name` label
is turned off (`discover_service_name: []`).

- `grafana` (`grafana/grafana:13.3.2`) at <http://127.0.0.1:3000> (loopback only), data on
  the named volume `clingrove_grafana`. Log in as `admin` with the password in
  `secrets/grafana_admin` (created by `make init`). Anonymous access and sign-up are off;
  unauthenticated API calls get `401`.
- Everything is provisioned from files, read-only: datasource `Loki` (uid `loki`,
  `http://loki:3100`, default) from `config/grafana/provisioning/datasources/loki.yaml`, and
  the dashboard **Clingrove · Logs by service** (folder `Clingrove`) from
  `config/grafana/dashboards/logs-by-service.json`. UI edits to it are not saved; change the
  JSON file instead (reloaded every 30s).
- Dashboard variables: `service` (multi, All), `level` (ERROR/WARN/INFO/DEBUG, All),
  `search` (regex line filter) and `correlationId` (structured metadata filter, ignored
  while empty). Panels: log volume by service, and the logs.

**Docker socket warning.** Alloy mounts `/var/run/docker.sock` read-only to discover and
tail containers. Even read-only, access to the socket is root-equivalent on the host
(the Docker API can start privileged containers). Only `alloy` gets the socket; do not
mount it into any other service.

**No PHI in logs.** Log lines must never carry patient data (names, identifiers, clinical
values, free text from records). Labels stay low-cardinality (see the label rule);
`correlationId` and `orgId` go into structured metadata (`allow_structured_metadata: true`),
never into labels.

## RabbitMQ vhost and users

`make rabbit-definitions` (run by `make up`) executes `scripts/render-rabbitmq-definitions.sh`
(bash + openssl). It reads `db/services.txt` and `secrets/mq_*` and writes
`generated/rabbitmq-definitions.json` (gitignored, mode 600, never committed) with users,
vhosts and permissions only. Passwords are stored as `rabbit_password_hashing_sha256`
hashes (`base64(salt4 + sha256(salt4 + password))`) and never printed.

`config/rabbitmq/rabbitmq.conf` sets `load_definitions = /etc/rabbitmq/definitions.json`
(image defaults otherwise kept); both files are mounted read-only. The definitions are
imported on every boot, so after changing a `secrets/mq_*` file run `make up` and
`docker compose restart rabbitmq`; the volume does not need to be removed. Because the
definitions create `clingrove_admin`, the CLG-77 entrypoint wrapper and
`RABBITMQ_DEFAULT_USER` were removed. With definitions loaded at boot, RabbitMQ creates
neither the `guest` user nor the `/` vhost on a new volume (an older volume may still have `/`).

| Vhost       | Metadata                       | Used by              |
|-------------|--------------------------------|----------------------|
| `clingrove` | `default_queue_type`: `quorum` | all services         |
| `/`         | -                              | not used by services |

| User              | Tags            | Permissions on `clingrove` (configure / write / read) | Password           |
|-------------------|-----------------|-------------------------------------------------------|--------------------|
| `clingrove_admin` | `administrator` | `.*` / `.*` / `.*`                                    | `secrets/mq_admin` |
| `<svc>_svc`       | none            | `.*` / `.*` / `.*`                                    | `secrets/mq_<svc>` |

One `<svc>_svc` user per key in `db/services.txt` (`tenant_admin_svc`, `patient_svc`,
`scheduling_svc`, `clinical_svc`, `billing_svc`, `document_svc`, `notification_svc`,
`audit_svc`, `reporting_svc`): 10 users in total. Service users have no permissions on any
other vhost; per-exchange narrowing comes later with the event catalog. The file holds no
exchanges, queues, bindings or policies: each publishing service declares its own exchange
and consumers declare their queues (HLD-001 §7.2, LLD-PLT-04 G-15). A queue declared
without arguments in `clingrove` is a quorum queue. When `db/services.txt` changes, add the
matching `mq_<svc>` lines to `secrets.manifest`.

On a Linux host the container's `rabbitmq` user (uid 999) cannot read the mode-600 file;
run `chmod a+r generated/rabbitmq-definitions.json` there (dev only).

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

To start from zero (empty volume, initdb runs again), use `make reset` (asks you to type `yes`; `secrets/` is kept).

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

### Keycloak persistence (`make test-keycloak`)

`tests/keycloak-smoke.sh` proves Keycloak stores its data in PostgreSQL (database
`keycloak`), not in the container. It runs from the host with `bash`, `curl` and `jq`
against `http://127.0.0.1:8180` and needs postgres and keycloak running (`make up`):

1. waits (max 120 s) until the `keycloak` container is healthy;
2. gets an admin token (realm `master`, client `admin-cli`, user `kcadmin`, password from
   `secrets/kc_admin`);
3. creates realm `smoke-test` and checks it exists;
4. `docker compose restart keycloak`, waits until healthy, gets a new token and checks
   `smoke-test` still exists;
5. deletes `smoke-test` (an exit trap also deletes it if a step fails).

The password is passed to curl on stdin and the token via a mode-600 header file, so
neither is printed or put in argv. CI runs it in the `keycloak-smoke` job on fresh volumes.

## Troubleshooting

### Keycloak is slow to start the first time

`keycloak` waits for `postgres` to be healthy (`depends_on: condition: service_healthy`)
and restarts unless stopped (`restart: unless-stopped`). On a fresh `clingrove_pgdata`
volume Keycloak first builds its server and then creates its schema in the `keycloak`
database, so the first start can take one to two minutes (longer on slow disks or on
Docker Desktop for Windows/macOS). Its health check allows for this (`start_period` 30 s,
then 20 retries every 10 s), so `make up` may wait on `keycloak` for a while: that is
expected. If it never gets healthy, check `docker compose logs keycloak`. A
`password authentication failed for user "keycloak"` error usually means
`secrets/db_keycloak` changed after the volume was created; reset with
`docker compose down -v` (this deletes all local data).
