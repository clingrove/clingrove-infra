# Database on the stack

How the databases of the Swarm stack ([`stack/stack.yml`](stack.md)) are created, how to check that
this finished, and how to repair it (CLG-260). What is created and why:
[Database: setup](../database/setup.md). The dev stack uses `make db-bootstrap` instead.

**Contents**

- [First start](#first-start)
- [Checking](#checking)
- [Repairing](#repairing)
- [Changing a file in db/](#changing-a-file-in-db)
- [Adding a new service](#adding-a-new-service)

## First start

On an **empty** volume (`clingrove_stack_pgdata`) the postgres image creates its data folder and
then runs `/docker-entrypoint-initdb.d/10-bootstrap.sh`, which runs `db/bootstrap.sh`. For every
key in `db/services.txt` it creates the database `clingrove_<key>` and three roles, then the
extensions (`db/extensions.txt`), the extra roles (`db/extra-roles.txt`) and last the Keycloak
database and role. Passwords come from the mounted secrets (`/run/secrets/db_*`).

This happens once. If the bootstrap stops halfway (a missing secret, a killed container, a full
disk), Swarm starts postgres again, the volume is no longer empty, and the image **skips the
bootstrap**. Postgres then reports healthy although databases or roles are missing; you only see
services that keep restarting (`database "..." does not exist`, `password authentication failed`).

## Checking

```bash
make stack-db-check
```

Read-only. Run it:

- after the first deploy on a new server, and after a [restore](secrets.md#restore-on-a-new-server);
- after a change to a file in `db/` is deployed;
- when a service cannot log in to its database.

It needs a Docker context that points to the node where postgres runs, and works on any stack
named `clingrove`: local, staging or production. It prints one line per item:

| Word | Meaning |
|---|---|
| `OK` | As it should be. |
| `MISSING` | The database, role or extension does not exist. |
| `WRONG` | PUBLIC may connect to the database, or an `_app` or `_platform` role is superuser or has BYPASSRLS. |

The last line gives the result: all OK, or the number of failures and the repair command. The
script (`scripts/stack/db-check.sh`) then exits 1; `make` turns that into its own exit code 2.
It also stops when no postgres container runs, or when postgres is not healthy yet (a first
start may still be running the bootstrap).

The expected names come from the files in the container, the ones `bootstrap.sh` reads, plus
`keycloak`. If your checkout has other versions of them, the check says so: deploy first. It does
not check passwords, table grants or data.

## Repairing

```bash
make stack-db-bootstrap
make stack-db-check
```

This runs `bootstrap.sh` again inside the running postgres container. It creates what is missing
and applies role attributes, grants and the owner of each `public` schema again. It has no DROP
and changes no rows, so it is safe to repeat on a stack with data.

> **It sets every role password again**, from the secrets mounted in the postgres container.
> Normally these are the values the services already use, so nothing changes. A password set by
> hand with `ALTER ROLE` is replaced. While you are [changing a `db_*` secret](secrets.md#db_-database-roles),
> run it only at the step given there.

Services that were failing start by themselves afterwards: Swarm keeps restarting them.

If it stops with `missing or empty secret /run/secrets/db_...`, the secret is not mounted in
postgres: add it to `stack/stack.yml` ([below](#adding-a-new-service)) and deploy. The message's
hint `make init` is for the dev stack.

## Changing a file in db/

`bootstrap.sh`, `services.txt`, `extensions.txt`, `extra-roles.txt` and `initdb/10-bootstrap.sh` are
Swarm configs of the postgres service, each with a hash of its content in its name
(`clingrove_db_services_${CONFIG_HASH_DB_SERVICES}`, see [Config hashes](stack.md#config-hashes)).
So after a change:

1. The hash changes, and with it the config name.
2. The next deploy gives postgres the new config and therefore **restarts postgres**. Every service
   loses its database connections for some seconds: pick a quiet moment.
3. The new container has the new files but **does not run the bootstrap**, because the volume is
   not empty. Nothing in the database changes until you run `make stack-db-bootstrap`.

Removing a line removes nothing from the database either.

## Adding a new service

The services planned so far (scheduling, clinical, billing, document, notification, audit,
reporting) are already in `db/services.txt`: their secrets, databases and roles exist from the
first start. Skip to step 4 for them if `make stack-db-check` is OK. For a new key, for example
`pharmacy`:

1. **Files.**
   - `db/services.txt`: the key. `db/extensions.txt`: its extensions, if its migrations need any.
   - `secrets.manifest`: `db_pharmacy_owner`, `db_pharmacy_app`, `db_pharmacy_platform`, `mq_pharmacy`.
   - `stack/stack.yml`: the three `db_pharmacy_*` in the top-level `secrets:` **and** in the
     `secrets:` list of `postgres`. `make stack-check` does not notice when the second is forgotten;
     the bootstrap then stops at the missing secret.
2. **New secrets**, before the deploy: `scripts/stack/create-secrets.sh <env> ...`
   ([Secrets on a server](secrets.md#running-the-script)). On a Swarm that already has its secrets it
   **stops**, because `mq_pharmacy` also needs a new `rabbitmq_definitions`: follow the last row of
   [Stop cases](secrets.md#stop-cases), which takes the stack down and changes every RabbitMQ
   password. On the local Swarm: `make stack-down-local`, `make init`, then start it again.
3. **Deploy** ([Loading the variables](stack.md#loading-the-variables)) and wait until postgres is
   healthy again. It has restarted with the new files and secrets; the database does not exist yet.
4. **Create and check:**

   ```bash
   make stack-db-bootstrap
   make stack-db-check
   ```

If the service itself is in the same deploy, it fails and is restarted until step 4 is done.

An extra role (`db/extra-roles.txt`) works the same with only its `db_<role>` secret, and an
extension needs no secret. Neither touches RabbitMQ, so `create-secrets.sh` does not stop.
