# Database (PostgreSQL)

Everything about the database: one PostgreSQL server, one database per service, the
logins each service gets, how they're created, how to log in, and how to change them.
Part of the [clingrove-infra docs](../overview.md).

## Pages in this folder

| Page | What's in it |
|---|---|
| [Overview](README.md) (this page) | What the database is, its databases and logins, and its settings |
| [How the databases and logins are created](setup.md) | How `db/bootstrap.sh` creates them, and how `make test-db` checks them |
| [Logging in](logging-in.md) | Logging in with psql or a desktop tool |
| [Changing and adding](changes.md) | Changing a login's password, adding a service or a login |

## On this page

- [What the database does here](#what-the-database-does-here)
- [The postgres container](#the-postgres-container)
- [The databases](#the-databases)
- [The logins](#the-logins)
  - [Three logins per service](#three-logins-per-service)
  - [Other logins](#other-logins)
  - [Where the passwords come from](#where-the-passwords-come-from)
- [Settings](#settings)

## What the database does here

One PostgreSQL server holds **one database per service**. Each service gets its own
logins, and those logins can reach **only that service's database**.

**Rule:** no service reads another service's database. It asks that service through its
API, or listens to its events on [RabbitMQ](../messaging/README.md).

```mermaid
flowchart LR
  subgraph svc["tenant-admin service"]
    runtime["everyday work"]
    flyway["table changes (Flyway)"]
  end
  subgraph pg["postgres"]
    ta[("clingrove_tenant_admin")]
    other[("clingrove_patient<br/>and the others")]
  end
  runtime -->|"as tenant_admin_app:<br/>read / write rows"| ta
  flyway -->|"as tenant_admin_owner:<br/>create / change tables"| ta
  runtime -. "no access" .-x other
```

## The postgres container

| | |
|---|---|
| Image | `postgres:18.7` |
| Address from your machine | `127.0.0.1:5432` |
| Address from other containers | `postgres:5432` on the `internal` network |
| Data | Volume `clingrove_pgdata`. Kept by `make down`, deleted by `make reset`. |
| Superuser | `postgres`, password in `secrets/postgres_password` |
| Health check | `pg_isready` over TCP, every 5 seconds |
| Started by | `make up`, `make up-obs`, `make up-apps` |
| Mounted read-only | `db/` (the setup script), and `secrets/` (the login passwords for the setup) |

## The databases

`db/services.txt` is the single list of services. Each line `<service>` gets a database
`clingrove_<service>`:

| Service key | Database |
|---|---|
| `tenant_admin` | `clingrove_tenant_admin` |
| `patient` | `clingrove_patient` |
| `scheduling` | `clingrove_scheduling` |
| `clinical` | `clingrove_clinical` (also holds terminology) |
| `billing` | `clingrove_billing` |
| `document` | `clingrove_document` |
| `notification` | `clingrove_notification` |
| `audit` | `clingrove_audit` |
| `reporting` | `clingrove_reporting` |
| (Keycloak) | `keycloak`: not a service key, see below |

Only tenant-admin runs today. The other databases already exist, empty, ready for their
services.

Every database is created as UTF-8, and nobody but its own logins may connect to it.

## The logins

### Three logins per service

PostgreSQL calls a login a **role**. Each service gets three, each with a different job:

| Login | Job | May |
|---|---|---|
| `<service>_owner` | Creates and changes tables. The service's migrations (Flyway) run as this login. | Own the schema `public` and every table in it |
| `<service>_app` | The service's everyday connection | Read, insert, update and delete rows in the owner's tables. Can't create or change tables. |
| `<service>_platform` | Shared platform features (outbox, processed events, idempotency keys) | Only what the platform migrations grant it on those tables |

For tenant-admin: `tenant_admin_owner`, `tenant_admin_app`, `tenant_admin_platform`.

None of them is a superuser, and none can create databases or other logins, or connect
to another service's database. Splitting the jobs means a bug in everyday code can't drop
a table.

### Other logins

| Login | Database | Why |
|---|---|---|
| `postgres` | all | The superuser. Used only by the setup script and `make psql`. |
| `keycloak` | `keycloak` | Keycloak's own login. It owns its database, because Keycloak creates and updates its own tables. |
| Extra logins, e.g. `tenant_admin_registry` | Listed in `db/extra-roles.txt` | A login with a narrow job. It may only connect; the owning service's migrations grant it exactly the tables or columns it needs. |

### Where the passwords come from

Every login's password is a secret named `db_<login>`, e.g. `db_tenant_admin_app` for
`tenant_admin_app`. The superuser's is `postgres_password`. `make init` creates them;
[Secrets](../secrets/README.md) follows `db_tenant_admin_app` from start to end.

## Settings

Set in `compose.yml` with `-c` flags; the image's own settings file stays in place.

| Setting | Value | Why |
|---|---|---|
| `max_connections` | 200 | 9 services × 10 connections each, plus Keycloak, plus room to spare |
| `timezone`, `log_timezone` | UTC | One time zone everywhere |
| `password_encryption` | `scram-sha-256` | The safe way to store passwords |
| `log_statement` | `ddl` | Logs table changes only, **never data** |
| `log_connections`, `log_disconnections` | on | Shows who connected, and when |
| `log_line_prefix` | `%m [%p] db=%d user=%u app=%a` | Each log line names the time, database, login and app |

**Rule:** `log_statement` stays `ddl`. Never set it to `mod` or `all`, and never log slow
statements with their values: patient data must never reach the logs.
