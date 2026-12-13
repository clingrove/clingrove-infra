# Running the Clingrove stack locally: a new service in IDE mode

The one page to follow so a new business service (scheduling, billing, …) runs in
IntelliJ with `make up-ide`. Part of [Running the Clingrove stack locally](README.md)
in the [clingrove-infra docs](../overview.md). How IDE mode works is in
[Services in your IDE](ide.md); how an app joins the stack at all is in
[Gateway: Adding an app](../gateway/new-app.md).

**Contents**

- [What IDE mode does for a service](#what-ide-mode-does-for-a-service)
- [Part A: one-time setup](#part-a-one-time-setup)
- [Part B: debug it in IntelliJ](#part-b-debug-it-in-intellij)
- [Where patient stands](#where-patient-stands)
- [Service-specific traps](#service-specific-traps)
- [Troubleshooting](#troubleshooting)

The examples use `scheduling`. For your service, replace `scheduling` with its compose
name and `SCHEDULING` with the same name in upper case, with `_` for `-`.

Run every `make` command in the `clingrove-infra` folder, **in Git Bash on Windows**
(see [Which terminal on Windows](ide.md#which-terminal-on-windows)).

## What IDE mode does for a service

- `make up-ide IDE="scheduling"` removes the service's container, so it runs in one place only.
- The gateway sends the service's routes to `http://host.docker.internal:<port>` (your
  IntelliJ) instead of `http://scheduling:8080`.
- The service in IntelliJ gets its settings from `make ide-env s=scheduling`: its ports,
  postgres, RabbitMQ and Keycloak on `127.0.0.1`, and `CLINGROVE_SECRETS_DIR`, the path of
  this repo's `secrets/` folder.

The `Makefile` needs no change. It reads everything from one line in
`config/ide-services.txt`.

### Where CLINGROVE_SECRETS_DIR comes from

No file sets it. It's an environment variable:

- **In Docker** nobody sets it, so the service uses the default in its `application.yml`,
  `/run/secrets`, which is where Docker puts the secret files.
- **In IntelliJ** you set it by pasting the output of `make ide-env` into the run
  configuration ([Part B](#part-b-debug-it-in-intellij), step 3). It points at this
  repo's `secrets/` folder, e.g. `C:/clingrove/clingrove-infra/secrets`.

`${CLINGROVE_SECRETS_DIR:/run/secrets}` is Spring's syntax for "use
`CLINGROVE_SECRETS_DIR` if it is set, otherwise use `/run/secrets`".

## Part A: one-time setup

Six file changes in three repos, done once per service.

### Step 1. Service repo: find the secrets

In `clingrove-scheduling`, `src/main/resources/application.yml`, every secret path starts
with `${CLINGROVE_SECRETS_DIR:/run/secrets}`:

```yaml
spring:
  config:
    import: optional:configtree:${CLINGROVE_SECRETS_DIR:/run/secrets}/
```

Key files follow the same pattern, for example
`${CLINGROVE_SECRETS_DIR:/run/secrets}/scheduling_field_key`. Don't write `/run/secrets`
on its own anywhere (the CLG-150 pattern).

### Step 2. Gateway: make the address changeable

In `clingrove-api-gateway`, `src/main/resources/application.yml`, under
`clingrove.gateway.backends`, add:

```yaml
scheduling: ${SCHEDULING_URI:http://scheduling:8080}
```

The service's routes use this backend. `make up-ide` can now point the gateway at
IntelliJ.

### Step 3. compose.yml: add the service

In `clingrove-infra`, `compose.yml`, add the service in the `apps` profile, as in
[Adding an app](../gateway/new-app.md#how-a-new-app-joins-the-stack). `make up-ide`
removes or starts its container by this name.

### Step 4. compose.yml: pass the address to the gateway

In `compose.yml`, under the `gateway` service's `environment:`, add:

```yaml
SCHEDULING_URI: ${SCHEDULING_URI:-http://scheduling:8080}
```

When `make up-ide` sets it, the gateway calls IntelliJ. When it's empty, the gateway
calls the container.

### Step 5. config/ide-services.txt: add one line

```text
scheduling      8094   8095         SCHEDULING_URI
```

The columns are the name, the port, the management port and the gateway variable.
`make up-ide`, `make ide-env` and `make test-ide` read only this table. Ports start at
8090 and go up by 2:

| Ports | Service | State |
|---|---|---|
| 8090 / 8091 | tenant-admin | In `config/ide-services.txt` |
| 8092 / 8093 | patient | In `config/ide-services.txt` |
| 8094 / 8095 | next new service | Free |

### Step 6. Database and secrets: usually nothing

If the service's key is in `db/services.txt` (`tenant_admin patient scheduling clinical
billing document notification audit reporting`), its database `clingrove_<key>`, its
user `<key>_svc` and its RabbitMQ user already exist.

- The database setup runs only on an empty `clingrove_pgdata` volume. If your volume is
  older than the service's line, run `make db-bootstrap` (safe to run again). See
  [Database: setup](../database/setup.md#how-the-databases-and-logins-are-created).
- RabbitMQ users are written again on every `make up`.
- Missing secret files: `make init` adds them.

### Optional: extra non-secret settings

If the service needs a setting only in IntelliJ, such as the URL of a helper container,
create `config/ide/scheduling.env` with one `KEY=value` per line. `make ide-env` prints
these lines after its own. Never put a secret there: secrets come from
`CLINGROVE_SECRETS_DIR`.

## Part B: debug it in IntelliJ

Each time you want to debug the service. Run the `make` commands in Git Bash, in the
`clingrove-infra` folder.

1. **Start Docker without the service's container:**

   ```bash
   make up-ide IDE="scheduling"
   ```

   It ends with `IDE mode is up.` and lists `scheduling  port 8094, management 8095`.
2. **Print the service's settings:**

   ```bash
   make ide-env s=scheduling
   ```

   It prints addresses and the secrets folder's path, never a password:

   ```text
   SERVER_PORT=8094
   MANAGEMENT_SERVER_PORT=8095
   DB_URL=jdbc:postgresql://127.0.0.1:5432/clingrove_scheduling
   RABBITMQ_HOST=127.0.0.1
   RABBITMQ_PORT=5672
   KC_ISSUER_URI=http://127.0.0.1:8180/realms/clingrove
   KC_JWK_SET_URI=http://127.0.0.1:8180/realms/clingrove/protocol/openid-connect/certs
   KC_BASE_URL=http://127.0.0.1:8180
   TZ=UTC
   CLINGROVE_SECRETS_DIR=C:/clingrove/clingrove-infra/secrets
   ```

3. **IntelliJ, the first time only:** open the service's repo, **Run → Edit
   Configurations… → + → Spring Boot**, name it `scheduling (IDE mode)`, pick JDK 21,
   paste the output of step 2 into **Environment variables**, and leave **Active
   profiles** empty. This is where `CLINGROVE_SECRETS_DIR` gets set. Details:
   [IntelliJ: the run configuration](ide.md#intellij-the-run-configuration).
4. **Debug** `scheduling (IDE mode)`, then check its health on the management port:

   ```bash
   curl -s http://127.0.0.1:8095/actuator/health
   ```

   In PowerShell use `curl.exe`. Expect `"status":"UP"`.
5. **Hit a breakpoint:** set one in a controller, log in at `http://app.localhost:8080` as
   a [dev user](../identity/dev-users.md), and open a page that calls the service.
   IntelliJ stops at the breakpoint; the gateway waits up to 10 minutes.
6. **Check the wiring:**

   ```bash
   make test-ide
   ```

   Expect `PASS scheduling in your IDE: gateway SCHEDULING_URI=http://host.docker.internal:8094, no container`
   and `PASS make ide-env s=scheduling: …`. It doesn't call the service's own routes
   (only tenant-admin's), so step 5 is the route check. See
   [Checking it: make test-ide](ide.md#checking-it-make-test-ide).
7. **Back to Docker:** stop the service in IntelliJ, then run `make up-apps`. See
   [Back to make up-apps](ide.md#back-to-make-up-apps).

The shortcuts are in the [make reference](../make/reference.md#main-shortcuts).

## Where patient stands

| Step | What's there now | Done |
|---|---|---|
| 1 | `clingrove-patient` `application.yml` reads `${CLINGROVE_SECRETS_DIR:/run/secrets}/` and its key files `patient_field_key`, `patient_blind_key`, `patient_intake_key`, `patient_intake_session_key`, `patient_captcha_key` from it | Yes |
| 2 | Gateway: `patient: ${PATIENT_URI:http://patient:8080}` | Yes |
| 3 | `compose.yml`: `patient:` with `profiles: [apps]`, nine secrets, network `internal`, no published port | Yes, but it isn't in the `Makefile`'s `APPS_SERVICES`, so `make up-apps` doesn't start it |
| 4 | `compose.yml`, `gateway`: `PATIENT_URI: ${PATIENT_URI:-http://patient:8080}` | Yes |
| 5 | `config/ide-services.txt`: `patient         8092   8093         PATIENT_URI` | Yes |
| 6 | `db/services.txt` has `patient`; `config/rabbitmq/permissions.txt` has `patient ^patient\..* …` | Yes |
| Optional | `config/ide/patient.env` doesn't exist. See [helper containers](#helper-containers-reachable-only-by-docker-name) | — |

So patient runs in IntelliJ with `make up-ide IDE="patient"` and the settings of
`make ide-env s=patient` (port 8092, management 8093). Only the ID scan upload doesn't
work there yet, see [helper containers](#helper-containers-reachable-only-by-docker-name).

## Service-specific traps

### The service consumes another service's events

The service declares its own queues when it starts (patient: `patient.tenant-admin.*`,
bound to `clingrove.tenant-admin`). Events published before the queues exist are lost.

1. Start the consumer first (in Docker or in IntelliJ), so its queues exist.
2. If the publisher can send its data again, ask it to. patient needs tenant-admin's
   **Resend org data**: `POST /api/v1/platform/organizations/resend-events` (all
   organizations) or `…/organizations/<orgId>/resend-events`, on
   `platform.localhost:8080`, as a Super User.

Check: the platform app in `clingrove-web` has no button for it yet (only
**Resend invite**); call the API.

### Helper containers reachable only by Docker name

A service in IntelliJ resolves only `127.0.0.1` and published ports. A helper that is
reached by its container name doesn't resolve from your computer.

patient calls `clingrove-ocr` at `http://clingrove-ocr:8080` (its default, and
`CLINGROVE_PATIENT_OCR_BASE_URL` in `compose.yml`). `clingrove-ocr` has no published
port, so a `config/ide/patient.env` line can't point at it today.

Check: with patient in IntelliJ, the ID scan upload (the only OCR caller) fails until
`clingrove-ocr` gets a published port on `127.0.0.1` (a compose change, not part of this
page) and `config/ide/patient.env` sets `CLINGROVE_PATIENT_OCR_BASE_URL` to it. The rest
of patient doesn't need OCR.

### A second public host

patient also serves `intake.localhost:8080` (`/api/v1/public/intake/**`). The gateway's
`intake-api` route uses the same `patient` backend, so `PATIENT_URI` moves it to
IntelliJ too: nothing more to set. The service builds its links from
`CLINGROVE_INTAKE_BASE_URL`, whose default `http://intake.localhost:8080` is the same in
IntelliJ.

### A service in the table but not started anywhere

`make test-ide` checks every line of `config/ide-services.txt`. A service that isn't in
`IDE=` must have a running container, else it fails with `<svc> is not in IDE= but its
container isn't running`. The exception is a service that isn't in `APPS_SERVICES`
either: `make up-ide` starts it nowhere, so `make test-ide` prints
`SKIP <svc>: not in IDE= and not in APPS_SERVICES` and goes on.

patient is such a service: it isn't in `APPS_SERVICES`, so with
`make up-ide IDE="tenant-admin"` it is skipped. To run it in Docker, start its container
(`make up-apps APPS_SERVICES="gateway echo-stub tenant-admin web-clinic web-platform patient"`,
once its image exists); `make test-ide` then needs the same `APPS_SERVICES=`.

## Troubleshooting

The IDE-mode rows are in [Troubleshooting: In IDE mode](../troubleshooting/README.md#in-ide-mode).
New for onboarding:

| Symptom | Cause | Fix |
|---|---|---|
| `unknown service in IDE=: <svc>`, or `unknown service: <svc>` from `make ide-env` | No line for it in `config/ide-services.txt` | [Step 5](#step-5-configide-servicestxt-add-one-line) |
| IntelliJ fails at start: `Could not resolve placeholder 'db_<key>_app'` (any `${…}` of a secret) | The service doesn't read secrets from `CLINGROVE_SECRETS_DIR`, or the run configuration lacks `CLINGROVE_SECRETS_DIR` | [Step 1](#step-1-service-repo-find-the-secrets); paste `make ide-env s=<svc>` again ([Part B](#part-b-debug-it-in-intellij), step 3) |
| `502` or `503` from the gateway for the service's routes | Nothing listens on its table port: not started in IntelliJ, or `SERVER_PORT` differs from the table | Start it with the pasted settings; check `SERVER_PORT=<port>` |
| The gateway still calls the container | Step 2 or 4 missing: the gateway doesn't read `<SVC>_URI` | Add both, then `make up-ide IDE="<svc>"` again |
