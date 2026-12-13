# Running the Clingrove stack locally: run a service in IntelliJ, step by step

How to run one business service in IntelliJ with the rest of the stack in Docker, from a
fresh clone to a breakpoint. It works the same for every service in
`config/ide-services.txt`; what differs per service is in [Service notes](#service-notes).
Part of [Running the Clingrove stack locally](README.md) in the [clingrove-infra
docs](../overview.md). How IDE mode works is in [Services in your IDE](ide.md); how a
service gets its line in the table is in [Adding a business
service](../services/new-service.md).

**Contents**

- [What runs where](#what-runs-where)
- [Once per machine](#once-per-machine)
- [Every time](#every-time)
- [Using it](#using-it)
- [Back to Docker](#back-to-docker)
- [Service notes](#service-notes)

The examples use **patient** (port 8092, management 8093). For another service, take its
name and ports from `config/ide-services.txt`. Run every `make` and `docker` command in the
`clingrove-infra` folder, **in Git Bash on Windows** (see [Which terminal on
Windows](ide.md#which-terminal-on-windows)).

## What runs where

| Part | Where | Address on your computer |
|---|---|---|
| postgres, RabbitMQ, Keycloak, mailpit | Docker | `127.0.0.1:5432`, `:5672`, `:8180`, `:8025` |
| gateway, echo-stub, the services in `APPS_SERVICES` but not in `IDE=` | Docker | gateway on `127.0.0.1:8080` |
| The service's helpers (patient: `clingrove-ocr`) | Docker | patient's OCR on `127.0.0.1:8190` |
| **The service** | **IntelliJ** | its port and management port from the table |
| Web apps (clinic, platform) | Terminal or VS Code | `localhost:4200`, `localhost:4201` |

`make up-ide IDE="patient"` sets this up: it removes the service's container, points the
gateway's `PATIENT_URI` at `host.docker.internal:8092`, and starts the helpers named in the
service's line of `config/ide-services.txt`.

## Once per machine

### 1. Get the latest code

```bash
cd /c/clingrove/clingrove-infra && git checkout main && git pull
cd /c/clingrove/clingrove-patient && git checkout main && git pull
```

Check that the service has its line:

```bash
cat /c/clingrove/clingrove-infra/config/ide-services.txt
```

patient's: `patient         8092   8093         PATIENT_URI        clingrove-ocr`. No line:
it isn't onboarded yet, see [Adding a business service](../services/new-service.md).

### 2. Create missing secret files

```bash
cd /c/clingrove/clingrove-infra
make init
ls secrets | grep patient
```

Expect the service's files from `secrets.manifest`; patient has 9: `db_patient_app`,
`db_patient_owner`, `db_patient_platform`, `mq_patient`, `patient_blind_key`,
`patient_captcha_key`, `patient_field_key`, `patient_intake_key`,
`patient_intake_session_key`.

### 3. Print the service's settings

```bash
make ide-env s=patient
```

It prints addresses and the secrets folder's path, never a password:

```text
SERVER_PORT=8092
MANAGEMENT_SERVER_PORT=8093
DB_URL=jdbc:postgresql://127.0.0.1:5432/clingrove_patient
RABBITMQ_HOST=127.0.0.1
RABBITMQ_PORT=5672
KC_ISSUER_URI=http://127.0.0.1:8180/realms/clingrove
KC_JWK_SET_URI=http://127.0.0.1:8180/realms/clingrove/protocol/openid-connect/certs
KC_BASE_URL=http://127.0.0.1:8180
TZ=UTC
CLINGROVE_SECRETS_DIR=C:/clingrove/clingrove-infra/secrets
CLINGROVE_PATIENT_OCR_BASE_URL=http://127.0.0.1:8190
```

The first 10 lines are the same for every service, with its own ports and database.
`CLINGROVE_SECRETS_DIR` tells it where its secret files are (in Docker:
`/run/secrets`). Lines after it come from `config/ide/<service>.env`; patient's gives OCR's
address. Copy all the lines.

### 4. Create the IntelliJ run configuration

1. **File → Open** the service's repo, e.g. `C:\clingrove\clingrove-patient`; wait for the
   Gradle import.
2. **Run → Edit Configurations… → + → Spring Boot**.
3. **Name** `patient (IDE mode)`, **JDK** 21, **Main class** the
   `@SpringBootApplication` class (patient: `com.clingrove.patient.PatientApplication`).
4. **Environment variables:** paste the lines (if the field is hidden: **Modify options
   → Environment variables**).
5. **Active profiles:** empty. **OK**.

Don't start it yet: postgres, RabbitMQ and Keycloak must run first. When `make ide-env`
prints more or other lines later (a new `.env` line), paste them again.

## Every time

### 5. Start Docker's part

Start Docker Desktop and wait for **Engine running**. Then:

```bash
make up-ide IDE="patient"
```

Several services: `IDE="tenant-admin patient"`, with one run configuration each. The
first run builds the images; patient's helper `clingrove-ocr` takes 10 minutes or more
(PaddleOCR and its models), later runs use Docker's cache. It waits until everything is
healthy. Expect at the end:

```text
IDE mode is up. The gateway (http://app.localhost:8080) now expects in your IDEs:
  patient  port 8092, management 8093  (settings: make ide-env s=patient)
  helpers in Docker for them: clingrove-ocr
  web-clinic    clingrove-web: npm run start:clinic    (port 4200)
  web-platform  clingrove-web: npm run start:platform  (port 4201)
Back to everything in Docker: make up-apps
```

Check the containers it started, e.g.:

```bash
docker compose --profile apps ps tenant-admin clingrove-ocr
```

Each `Up (healthy)`.

### 6. Start the service in IntelliJ

Select `patient (IDE mode)` and click **Debug**. Expect Flyway's migrations (on a new
database), `Topology for queue … registered` for each queue it consumes, a RabbitMQ
connection as `<key>_svc`, and `Started …Application`. Then:

```bash
curl -s http://127.0.0.1:8093/actuator/health
```

Expect `"status":"UP"`.

### 7. Start the web apps

Two terminals in `C:\clingrove\clingrove-web` (`npm install` once first):

```bash
npm run start:clinic      # http://localhost:4200
npm run start:platform    # http://localhost:4201
```

Open `http://app.localhost:8080` and `http://platform.localhost:8080`: both show the login
page.

### 8. Check the wiring

```bash
make test-ide
```

Every line `PASS` (or `SKIP` for a service started nowhere), among them
`PASS patient in your IDE: gateway PATIENT_URI=http://host.docker.internal:8092, no container`.

## Using it

### Log in

| Where | User | Password |
|---|---|---|
| `http://platform.localhost:8080` | `super.dev` (Super User) | `cat secrets/kc_dev_user_password` |
| `http://app.localhost:8080` | `orgadmin.a@dev.local`, `doctor.a@dev.local`, `receptionist.a@dev.local`, … | The same file |

All dev users share one password. See [Identity: Dev users](../identity/dev-users.md).
On a new database (after `make reset`) the organisations exist only in Keycloak: create
them on the platform as `super.dev`.

### A breakpoint

Set a breakpoint in a controller and call it through the gateway. IntelliJ stops; the
gateway waits up to 10 minutes. Press **F9** to go on. A call per service is in
[Service notes](#service-notes).

## Back to Docker

Stop the service in IntelliJ, then:

```bash
make up-apps
```

It recreates the containers of `APPS_SERVICES` and points the gateway back at them. A
service that isn't in `APPS_SERVICES` (patient today) doesn't start in Docker; helpers keep
running until `make down`.

If something fails on the way, find the message in [Troubleshooting: In IDE
mode](../troubleshooting/README.md#in-ide-mode) or [A service's first
start](../troubleshooting/README.md#a-services-first-start).

## Service notes

What differs per service. Add a row when you onboard one.

| Service | Ports | Helpers | Start order | A call for a breakpoint | Also |
|---|---|---|---|---|---|
| tenant-admin | 8090 / 8091 | — | Publishes `clingrove.tenant-admin`; start its consumers first | `/api/v1/admin/centers` on `app.localhost:8080`, as `orgadmin.a@dev.local` | — |
| patient | 8092 / 8093 | `clingrove-ocr` on `127.0.0.1:8190` (ID card scan) | Consumes `clingrove.tenant-admin`: start it before creating organisations, or use tenant-admin's **Resend org data** | `curl -s http://intake.localhost:8080/api/v1/public/intake/reference/governorates` (no login), breakpoint in `PublicIntakeController.governorates()` | Also serves `intake.localhost:8080`; `PATIENT_URI` moves it too. Not in `APPS_SERVICES` |
