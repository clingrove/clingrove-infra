# Database (PostgreSQL): Changing and adding

Changing a login's password, adding a service or a login. Part of [Database
(PostgreSQL)](README.md) in the [clingrove-infra docs](../overview.md).

**Contents**

- [Changing a login's password](#changing-a-logins-password)
- [Adding a service or a login](#adding-a-service-or-a-login)
- [Adding an extension](#adding-an-extension)

## Changing a login's password

1. Delete the file, e.g. `secrets/db_tenant_admin_app`.
2. `make init` creates a new value.
3. `make db-bootstrap` sets the new password on the running postgres. The bootstrap
   applies every password again each time it runs.
4. `make down-apps`, then `make up-apps`, so tenant-admin reads the new value.

Without step 3, postgres keeps the old password, because the bootstrap runs on its own
only when the volume is empty, and tenant-admin's login would fail.

## Adding a service or a login

**A new service:**

1. Add its key to `db/services.txt`, e.g. `pharmacy`.
2. Add its secrets to `secrets.manifest`: `db_pharmacy_owner`, `db_pharmacy_app`,
   `db_pharmacy_platform`, and `mq_pharmacy` for [RabbitMQ](../messaging/README.md).
3. `make init`: creates the password files.
4. `make db-bootstrap`: creates `clingrove_pharmacy` and its three logins.
5. `make up`, then `docker compose restart rabbitmq`: creates its RabbitMQ user.

**An extra login** for one database:

1. Add a line `<database> <login>` to `db/extra-roles.txt`, e.g.
   `clingrove_tenant_admin tenant_admin_registry`.
2. Add `db_<login>` to `secrets.manifest`, then `make init`.
3. `make db-bootstrap`: creates the login with only the right to connect.
4. Grant it the tables it needs in the owning service's migrations.

## Adding an extension

A service's migration that runs `CREATE EXTENSION` fails with `permission denied to
create extension`: its Flyway login, `<service>_owner`, isn't a superuser. The bootstrap
creates extensions instead.

1. Add a line `<database> <extension>` to `db/extensions.txt`, e.g.
   `clingrove_patient pg_trgm`.
2. `make db-bootstrap`: creates it as superuser, in schema `public` of that database.
3. Keep `CREATE EXTENSION IF NOT EXISTS <extension>;` in the service's migration: it
   then only checks, and documents the need.

The extension must ship with the postgres image; the contrib ones (`pg_trgm`,
`btree_gin`, `pgcrypto`, …) do.
