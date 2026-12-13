# Gateway and apps: Adding an app

The rules a new app follows to join the stack. Part of [Gateway and apps](README.md) in
the [clingrove-infra docs](../overview.md).

## How a new app joins the stack

`compose.yml` calls tenant-admin "the pattern". A new app follows the same rules:

1. **Profile `apps`**, so only `make up-apps` starts it.
2. **Image** built from its sibling repo, or pulled from a registry through an
   environment variable (like `TENANT_ADMIN_IMAGE`).
3. **Passwords only as Docker secrets**: add them to `secrets.manifest` and to the
   top-level `secrets:` of `compose.yml`, then list them under the service. See
   [Adding a secret](../secrets/changes.md#adding-a-secret).
4. **Network `internal` only**, and **no published port**: traffic comes through the
   gateway, so the gateway gets a route for it.
5. **A health check** on its management port 8081, which stays unpublished.
6. **`depends_on`** with `condition: service_healthy` for what it needs (postgres,
   rabbitmq, keycloak).
7. **Add it to the `Makefile`**: to `APPS_SERVICES`, and its build step to `up-apps`.
   `make logs-apps` then picks it up on its own.
8. **Logs need nothing extra**: Alloy labels every container of this project by its
   service name.

Its database and RabbitMQ user come from its line in `db/services.txt`, which most
services already have.

## In IDE mode

To let the new app run in your IDE with `make up-ide`, four more steps. patient is
the example; see [Services in your IDE](../running/ide.md#adding-a-new-service-eg-patient).

| Step | Where | What |
|---|---|---|
| 1 | `compose.yml` | The app joins the stack as above, in the `apps` profile |
| 2 | `config/ide-services.txt` | One line: name, port, management port, gateway setting, e.g. `patient 8092 8093 PATIENT_URI`. Ports go up by 2 from the last line |
| 3 | Gateway repo and `compose.yml` | The gateway route reads its address from a setting with the container as default, `${PATIENT_URI:http://patient:8080}`. `compose.yml` passes it to the gateway: `PATIENT_URI: ${PATIENT_URI:-http://patient:8080}` |
| 4 | `config/ide/patient.env` | Only for extra, non-secret settings. Secrets come from `CLINGROVE_SECRETS_DIR` |

Then `make up-ide IDE="patient"`, `make ide-env s=patient` and `make test-ide` work
for it, with no change to the `Makefile`.

Step by step, with checks and traps: [A new service in IDE mode](../running/ide-new-service.md).
