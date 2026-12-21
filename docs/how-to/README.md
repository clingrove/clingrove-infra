# How-to

Short recipes for the jobs you'll do most. Each one gives the commands in order, and
links to the page that explains why. Part of the [clingrove-infra docs](../overview.md).

**Contents**

- [Find a password](#find-a-password)
- [Change a password](#change-a-password)
- [Add a service](#add-a-service)
- [Add a secret](#add-a-secret)
- [Reload the realm after editing it](#reload-the-realm-after-editing-it)
- [Rebuild an app after changing its code](#rebuild-an-app-after-changing-its-code)
- [Follow one request in the logs](#follow-one-request-in-the-logs)
- [Start from zero](#start-from-zero)

## Find a password

Every password is a file in `secrets/`, named as in `secrets.manifest`:

```text
type secrets\<name>             # cmd
Get-Content secrets\<name>      # PowerShell
cat secrets/<name>              # Git Bash
```

| To log in to | User | File |
|---|---|---|
| postgres (as superuser) | `postgres` | `secrets/postgres_password` |
| Keycloak admin console | `kcadmin` | `secrets/kc_admin` |
| Any dev user, e.g. `doctor.a@dev.local` | the email | `secrets/kc_dev_user_password` |
| RabbitMQ management | `clingrove_admin` | `secrets/mq_admin` |
| Grafana | `admin` | `secrets/grafana_admin` |

Why: [Secrets: Reading a value](../secrets/README.md).

## Change a password

1. Delete its file in `secrets/`.
2. `make init`
3. Apply it, depending on the kind:

| Secret | Then |
|---|---|
| `db_*` | `make db-bootstrap`, then restart the service that uses it |
| `mq_*` | `make up`, `docker compose restart rabbitmq`, then restart the service |
| `kc_dev_user_password`, `kc_tenant_admin_client_secret` | `make kc-apply`; restart tenant-admin for the client secret |
| `postgres_password`, `kc_admin`, `grafana_admin` | Only after `make reset`, which deletes all data |

Why: [Secrets: Changing a value](../secrets/changes.md#changing-a-value).

## Add a service

The full job (service repo, database, extensions, RabbitMQ permissions, compose, gateway,
IDE mode) is one checklist: [Services: Adding a business service](../services/new-service.md).
The database and RabbitMQ part alone, for a new service key, e.g. `pharmacy`:

1. Add `pharmacy` to `db/services.txt`.
2. Add to `secrets.manifest`: `db_pharmacy_owner`, `db_pharmacy_app`,
   `db_pharmacy_platform` and `mq_pharmacy`.
3. `make init`
4. `make db-bootstrap`: creates its database and three logins.
5. `make up`, then `docker compose restart rabbitmq`: creates its RabbitMQ user.
6. To run it in the stack too, follow the checklist above from its step 3.

Why: [Database: Adding a service](../database/changes.md#adding-a-service-or-a-login),
[Messaging: Adding a service](../messaging/changes.md#changing-a-password-or-adding-a-service).

## Add a secret

1. Add its name to `secrets.manifest`. Add `:key32` at the end for a 32-byte key, `:dev` for a dev-only secret (never created on a server).
2. In `compose.yml`, declare it in the top-level `secrets:` block, and list it under
   `secrets:` in each service that needs it.
3. `make init`, then `make up` (or `make up-apps`).

Why: [Secrets: Adding a secret](../secrets/changes.md#adding-a-secret).

## Reload the realm after editing it

After editing a file in `../clingrove-keycloak/realm/`:

1. `make kc-apply`

Keycloak must be running. It's safe to run any number of times.

Why: [Identity: Loading the realm](../identity/realm.md).

## Rebuild an app after changing its code

After changing code in `../clingrove-api-gateway` or another app's repo:

1. `make up-apps`

It rebuilds the jars and images, then restarts what changed. To see its logs:
`make logs-apps`.

Why: [Gateway: The apps behind it](../gateway/apps.md).

## Follow one request in the logs

1. `make up-obs`, before the request. Then `make up-apps` if the request goes through the
   gateway.
2. Send the request, and copy the `X-Correlation-Id` header from the response.
3. In Grafana (<http://127.0.0.1:3000>), open **Clingrove · Logs by service** and paste it
   into the `correlationId` box.

Why: [Observability: Reading logs](../observability/reading-logs.md#queries).

## Start from zero

1. `make reset`, and type `yes`. It deletes all data; `secrets/` is kept.
2. `make up` (or `make up-apps`).

To get new passwords too, delete the files in `secrets/` before step 2.

Why: [Troubleshooting: Starting from zero](../troubleshooting/README.md#starting-from-zero).
