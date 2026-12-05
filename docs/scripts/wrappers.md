# Scripts: Container wrappers

The scripts that run inside a container, at its start. Each one does a small job, then
hands over to the real program. Part of [Scripts](README.md) in the
[clingrove-infra docs](../overview.md).

**Contents**

- [Why wrappers](#why-wrappers)
- [db/initdb/10-bootstrap.sh](#dbinitdb10-bootstrapsh)
- [config/keycloak/entrypoint.sh](#configkeycloakentrypointsh)
- [config/keycloak-config/entrypoint.sh](#configkeycloak-configentrypointsh)

## Why wrappers

Some programs can't read a password from a file, only from an environment variable.
Writing the password into `compose.yml` would put it in the repo. So a small script
starts first:

```text
container starts ──▶ wrapper reads /run/secrets/<name> ──▶ sets the variable for one process ──▶ starts the real program
```

The value lives only in that one process, and is never printed.

All three wrappers are mounted **read-only** from this repo.

## db/initdb/10-bootstrap.sh

| | |
|---|---|
| Runs in | `postgres` |
| When | Only on the first start with an **empty** data volume. The postgres image runs every script in `/docker-entrypoint-initdb.d`, where `compose.yml` mounts `db/initdb/`. |
| Does | Runs `/clingrove-db/bootstrap.sh`, which is this repo's `db/bootstrap.sh` |

It's a one-line wrapper, so the same `db/bootstrap.sh` can also run by hand with
`make db-bootstrap`. What the setup does: [Database: setup](../database/setup.md).

## config/keycloak/entrypoint.sh

| | |
|---|---|
| Runs in | `keycloak`, as its entry point |
| When | Every start |
| Reads | `/run/secrets/db_keycloak` and `/run/secrets/kc_admin` |
| Sets | `KC_DB_PASSWORD` (Keycloak's database login) and `KC_BOOTSTRAP_ADMIN_PASSWORD` (the admin `kcadmin`) |
| Then | Starts Keycloak: `kc.sh start-dev` |

Keycloak has no way to read these from files itself. If a secret file is missing, it
stops with `entrypoint: missing secret <name>`.

## config/keycloak-config/entrypoint.sh

| | |
|---|---|
| Runs in | `keycloak-config`, as its entry point |
| When | Every `make kc-apply`, which `make up` runs at the end |
| Reads | `/run/secrets/kc_admin`, `/run/secrets/kc_tenant_admin_client_secret`, and in dev `/run/secrets/kc_dev_user_password` |
| Sets | `KEYCLOAK_PASSWORD`, `KC_TENANT_ADMIN_CLIENT_SECRET`, `KC_DEV_USER_PASSWORD` (dev only) |
| Picks | The realm files to load: always `base/*.yaml`; also `dev/*.yaml` when `CLINGROVE_ENV=dev` (the default) and that folder has files |
| Then | Starts keycloak-config-cli, which loads the files into Keycloak and exits |

It prints which files it chose, e.g.
`entrypoint: CLINGROVE_ENV=dev IMPORT_FILES_LOCATIONS=/config/base/*.yaml,/config/dev/*.yaml`.
The realm files use the variables it set, e.g. `$(env:KC_DEV_USER_PASSWORD)`.

What loading the realm does: [Identity: Loading the realm](../identity/realm.md).
