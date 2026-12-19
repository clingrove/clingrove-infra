# Running the Clingrove stack locally: after it's running

Check that the stack works, and keep it up to date. Part of
[Running the Clingrove stack locally](README.md) in the
[clingrove-infra docs](../overview.md).

**Contents**

- [After it's running](#after-its-running)
  - [Check it works](#check-it-works)
  - [After a `git pull`](#after-a-git-pull)
- [When something goes wrong](#when-something-goes-wrong)

## After it's running

### Check it works

Run the tests against the running stack. Each prints a PASS or FAIL line per check and
fails if any check fails.

| You type | After | Checks |
|---|---|---|
| `make test` | `make up` | All four below, in a row |
| `make test-db` | `make up` | Each service's database login reaches only its own database, with the right rights |
| `make test-keycloak` | `make up` | Keycloak keeps its data in postgres: it creates a realm, restarts Keycloak and finds it again |
| `make test-keycloak-config` | `make up` | `kc-apply` works twice in a row, and the `clingrove` realm, its keys and its issuer address are right |
| `make test-mailpit` | `make up` | Keycloak can send an email, and it arrives in Mailpit |
| `make test-apps` | `make up-apps` | A real login token goes through the gateway to echo-stub |
| `make test-e3` | `make up-apps` | 15 end-to-end checks of logins and requests through the gateway |

You can also look for yourself:

| Open | What you see |
|---|---|
| <http://127.0.0.1:8180> | Keycloak (admin user `kcadmin`, password in `secrets/kc_admin`) |
| <http://127.0.0.1:8025> | Mailpit: every email Keycloak sent |
| <http://127.0.0.1:15672> | RabbitMQ (user `clingrove_admin`, password in `secrets/mq_admin`) |
| <http://127.0.0.1:3000> | Grafana, after `make up-obs` (user `admin`, password in `secrets/grafana_admin`) |
| `make ps` | Every container and whether it's healthy |

### After a `git pull`

`make` only applies changes when you run it. After pulling, check what changed and run
the matching shortcut:

| What changed | Run |
|---|---|
| `secrets.manifest` (a new secret) | `make init`, then `make up` (or `make up-apps`) |
| `db/services.txt`, `db/extra-roles.txt` or `db/extensions.txt` | `make init`, `make db-bootstrap`, `make up`, then `docker compose restart rabbitmq` |
| `compose.yml` | `make up` (or `make up-apps`). Compose recreates only the containers that changed. |
| A file in `config/` | `make down`, then `make up` (or `make up-obs`). A running container doesn't notice a changed config file. |
| Realm files in `clingrove-keycloak` (after a pull there) | `make kc-apply` |
| App code in an app repo (e.g. a merged fix in `clingrove-patient`) | `make redeploy s="patient"`: rebuilds and restarts only the apps you name, the rest keeps running. Add `PULL=1` to `git pull --ff-only` the app repo first. Names: `gateway`, `echo-stub`, `tenant-admin`, `patient`, `clingrove-ocr`, `web-clinic`, `web-platform`. See the [README](../../README.md#redeploy-only-some-apps-clg-237). |
| Not sure | `make init`, `make down`, `make up-apps`, then `make db-bootstrap`. This applies everything and keeps your data. |

Why `db-bootstrap` and the RabbitMQ restart are separate: the database setup runs on its
own only when the data volume is empty, and RabbitMQ reads its users file only when it
starts. `make up` doesn't restart containers that are already running.

## When something goes wrong

See [Troubleshooting](../troubleshooting/README.md): the error messages you're likely to see,
with their cause and fix.
