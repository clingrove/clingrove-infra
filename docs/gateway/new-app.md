# Gateway and apps: Adding an app

The rules a new app follows to join the stack. Part of [Gateway and apps](README.md) in
the [clingrove-infra docs](../overview.md). This is step 5 of the full onboarding
checklist, [Services: Adding a business service](../services/new-service.md).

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

To let the app run in your IDE with `make up-ide`: the gateway setting, its line in
`config/ide-services.txt` (with its helpers) and `config/ide/<svc>.env`. See steps 7 and 8
of [Services: Adding a business service](../services/new-service.md#step-7-gateway).
