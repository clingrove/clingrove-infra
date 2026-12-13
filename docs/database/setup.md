# Database (PostgreSQL): How the databases and logins are created

How `db/bootstrap.sh` creates them, and how `make test-db` checks them. Part of
[Database (PostgreSQL)](README.md) in the [clingrove-infra docs](../overview.md).

**Contents**

- [How the databases and logins are created](#how-the-databases-and-logins-are-created)
- [Testing it](#testing-it)

## How the databases and logins are created

The **database setup** is the script `db/bootstrap.sh`. It runs inside the postgres
container.

```mermaid
sequenceDiagram
  autonumber
  actor You
  participant M as make
  participant P as postgres
  participant B as db/bootstrap.sh
  participant S as secrets/ (read-only)

  You->>M: make up (first time, empty volume)
  M->>P: start
  P->>B: run db/initdb/10-bootstrap.sh, which runs bootstrap.sh
  B->>B: read db/services.txt, db/extensions.txt and db/extra-roles.txt
  loop each service
    B->>P: create database clingrove_<service> (if missing)
    B->>S: read db_<service>_owner, _app, _platform
    B->>P: create the 3 logins (if missing), set passwords and rights
  end
  B->>P: create the extensions as superuser (e.g. pg_trgm in clingrove_patient)
  B->>P: create the extra logins, then the keycloak database and login
  B-->>P: done: print a summary
```

**When it runs:**

| When | How |
|---|---|
| Postgres starts with an **empty** volume: the first `make up`, or the first after `make reset` | On its own (arrows 1–3) |
| You run `make db-bootstrap`, with postgres running | By hand |

On later starts it doesn't run, because the data is already in the volume.

**Safe to repeat.** It only creates what's missing, and sets every password and right
again. It never drops anything or changes data. It ends with a summary like:

```text
bootstrap: done (9 services): databases created 0/kept 10, roles created 0/updated 29
```

**Passwords stay hidden.** It reads them inside psql and turns statement logging off
while setting them, so they never show in the output or the logs.

**Run `make db-bootstrap` yourself** when:
- a service was added to `db/services.txt`, a login to `db/extra-roles.txt`, or an
  extension to `db/extensions.txt`,
- the rights in `db/bootstrap.sh` changed,
- you changed a `db_*` password.

## Testing it

```text
make test-db
```

`tests/db-isolation.sh` logs in as each service's logins, using their real passwords,
and checks that:

- each login reaches its own database, and is refused by another service's;
- the `_owner` login can create tables, and the `_app` login can't;
- the `_app` login can write and read rows in the owner's tables;
- the `_platform` login can't read them (its rights come later, from migrations);
- no login is a superuser or can bypass row-level security;
- the extra login `tenant_admin_registry` is set up the same way, and tenant-admin's two
  encryption keys in `secrets/` are 32 bytes each.

It prints PASS or FAIL per check and fails if any check fails. Postgres must be running
(`make up`).
