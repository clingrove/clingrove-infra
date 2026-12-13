# Services

Every container in `compose.yml`, grouped by what it's for: its image, port, profile,
what it waits for, which files and secrets feed it, and which `make` shortcuts drive it.
Part of the [clingrove-infra docs](../overview.md).

**Adding a business service?** Follow [Adding a business service](new-service.md): the one
checklist across all repos.

**Contents**

- [All services at a glance](#all-services-at-a-glance)
- [How the groups talk to each other](#how-the-groups-talk-to-each-other)
- [Database](#database)
- [Messaging (RabbitMQ)](#messaging-rabbitmq)
- [Login (Keycloak)](#login-keycloak)
- [Gateway](#gateway)
- [Logs](#logs)
- [Business services](#business-services)
- [The rest of compose.yml](#the-rest-of-composeyml)

## All services at a glance

Every published port listens on `127.0.0.1` only.

| Service | Group | Image | Port on your machine | Profile |
|---|---|---|---|---|
| `postgres` | Database | `postgres:18.7` | 5432 | (none) |
| `rabbitmq` | Messaging (RabbitMQ) | `rabbitmq:4.4.1-management` | 5672 (AMQP), 15672 (management page) | (none) |
| `keycloak` | Login (Keycloak) | `quay.io/keycloak/keycloak:26.8.2` | 8180 | (none) |
| `keycloak-config` | Login (Keycloak), runs once | `adorsys/keycloak-config-cli:6.6.0-26.8.1` | none | (none) |
| `mailpit` | Login (Keycloak), dev only | `axllent/mailpit:v1.34.0` | 8025 | (none) |
| `gateway` | Gateway | built from `../clingrove-api-gateway` | 8080 | `apps` |
| `echo-stub` | Gateway, dev only | built from `../clingrove-api-gateway/dev/echo-stub` | none | `apps` |
| `loki` | Logs | `grafana/loki:3.7.11` | none | `observability` |
| `alloy` | Logs | `grafana/alloy:v1.22.0` | 12345 (debug page) | `observability` |
| `grafana` | Logs | `grafana/grafana:13.3.2` | 3000 | `observability` |
| `tenant-admin` | Business services | built from `../clingrove-tenant-admin`, or `TENANT_ADMIN_IMAGE` | none | `apps` |
| `patient` | Business services | built from `../clingrove-patient`, or `PATIENT_IMAGE` | none | `apps` (not in `APPS_SERVICES`) |
| `clingrove-ocr` | Business services (patient's helper) | built from `../clingrove-ocr`, or `OCR_IMAGE` | 8190 | `apps` |

Profile "(none)" means `make up` starts it. See
[Three profiles](../overview.md#three-profiles).

## How the groups talk to each other

A map of the six groups (Database, Messaging, Login, Gateway, Logs, Business services):
who talks to whom while the stack runs. The numbered arrows follow one request from
start to end.

```mermaid
flowchart LR
  you(["You<br/>browser or tool"])

  subgraph FD["Gateway"]
    gateway
    echo["echo-stub"]
  end
  subgraph LG["Login (Keycloak)"]
    keycloak
    kcc["keycloak-config<br/>(runs once)"]
    mailpit
  end
  subgraph BS["Business services"]
    tenant["tenant-admin"]
  end
  subgraph DA["Database"]
    postgres[("postgres")]
  end
  subgraph MS["Messaging (RabbitMQ)"]
    rabbitmq
  end
  subgraph LO["Logs"]
    alloy
    loki
    grafana
  end

  you ==>|"1. log in, get a token"| keycloak
  you ==>|"2. request + token"| gateway
  gateway ==>|"3. check the token"| keycloak
  gateway ==>|"4. forward"| tenant
  tenant ==>|"5. read / write rows"| postgres
  tenant ==>|"6. publish an event"| rabbitmq

  gateway -->|"forward /api/v1/echo"| echo
  tenant -->|"manage users"| keycloak
  keycloak -->|"store its data"| postgres
  keycloak -->|"send emails"| mailpit
  kcc -.->|"load the realm"| keycloak
  alloy -->|"push logs"| loki
  grafana -->|"query logs"| loki
  you -->|"read logs"| grafana

  classDef core fill:#dbe7fb,stroke:#3b6db3,color:#111
  classDef apps fill:#d9f0df,stroke:#2f8a4a,color:#111
  classDef obs fill:#fbe9cc,stroke:#b07a1e,color:#111
  class postgres,rabbitmq,keycloak,kcc,mailpit core
  class gateway,tenant,echo apps
  class alloy,loki,grafana obs
```

How to read it:

- **Thick numbered arrows: one request**, in order:
  1. You log in to Keycloak and get a token.
  2. You send the request with the token to the gateway.
  3. The gateway checks the token with Keycloak's keys.
  4. It forwards the request to tenant-admin.
  5. tenant-admin reads or writes its rows in postgres.
  6. When something changed, it publishes an event to RabbitMQ.
- **Thin arrows: other traffic.** The gateway sends test calls to echo-stub;
  tenant-admin creates and updates users in Keycloak; Keycloak stores its data in
  postgres and sends emails to Mailpit; Alloy pushes logs to Loki and Grafana reads them.
- **Dashed arrow: setup.** `keycloak-config` loads the realm into Keycloak once, then
  exits.
- **Not drawn:** Alloy reads the logs of *every* container, through the Docker socket.
- **Colour:** which `make` command starts it.

  | Colour | Profile | Started by |
  |---|---|---|
  | Blue | (none) | `make up` |
  | Green | `apps` | `make up-apps` |
  | Orange | `observability` | `make up-obs` |

Which service waits for which at start (`depends_on`) is in the **Waits for** column of
each group below.

What feeds each group, from this repo's folders:

| Group | Fed by |
|---|---|
| Database | `db/` (the database setup), `secrets/` |
| Messaging (RabbitMQ) | `config/rabbitmq/`, the users file written by `scripts/`, `secrets/` |
| Login (Keycloak) | `config/keycloak/`, `config/keycloak-config/`, the realm in `../clingrove-keycloak`, `secrets/` |
| Gateway | nothing: built from `../clingrove-api-gateway` |
| Business services | `secrets/`; built from `../clingrove-tenant-admin` |
| Logs | `config/loki/`, `config/alloy/`, `config/grafana/`, `secrets/` |

## Database

One PostgreSQL server, holding one database per service plus Keycloak's.

| Service | Port | Waits for | Data kept in |
|---|---|---|---|
| `postgres` | 5432 | nothing | volume `clingrove_pgdata` |

- **Fed by:** `db/initdb/10-bootstrap.sh`, which runs `db/bootstrap.sh` on an empty
  volume. It reads `db/services.txt` and `db/extra-roles.txt`. Secrets:
  `postgres_password` and `db_tenant_admin_registry`, plus the whole `secrets/` folder
  shared read-only for the database setup.
- **Driven by:** `make up` / `up-obs` / `up-apps`, `psql`, `db-bootstrap`, `test-db`,
  `reset` (deletes the volume).
- **Settings worth knowing:** up to 200 connections; UTC time; passwords stored as
  SCRAM-SHA-256; logs record schema changes and connections, **never data values**.
- **Learn more:** [Database](../database/README.md).

## Messaging (RabbitMQ)

RabbitMQ carries events between services.

| Service | Ports | Waits for | Data kept in |
|---|---|---|---|
| `rabbitmq` | 5672 (AMQP), 15672 (management page) | nothing | volume `clingrove_rabbitmq` |

- **Fed by:** `config/rabbitmq/rabbitmq.conf`, and `generated/rabbitmq-definitions.json`
  written by `scripts/render-rabbitmq-definitions.sh` from `db/services.txt` and the
  `mq_*` secrets.
- **Driven by:** `make rabbit-definitions` (runs before every `up*`), `up`, `reset`.
- **Learn more:** [Messaging](../messaging/README.md).

## Login (Keycloak)

Keycloak logs people in and issues the tokens the gateway and services check.
`keycloak-config` loads the login setup (the realm) into it, then exits. Mailpit catches
the emails Keycloak sends in dev.

| Service | Port | Waits for | Data kept in |
|---|---|---|---|
| `keycloak` | 8180 (inside: 8080) | healthy postgres | the `keycloak` database in postgres |
| `keycloak-config` | none | healthy keycloak | nothing: it runs and exits |
| `mailpit` (dev only) | 8025 (web page; SMTP 1025 stays inside) | nothing | memory only: lost on restart |

- **Fed by:**
  - keycloak: `config/keycloak/entrypoint.sh`; secrets `db_keycloak`, `kc_admin`.
  - keycloak-config: `config/keycloak-config/entrypoint.sh`; the realm files in
    `../clingrove-keycloak/realm`; secrets `kc_admin`, `kc_dev_user_password`,
    `kc_tenant_admin_client_secret`.
  - mailpit: nothing. Keycloak sends its email to `mailpit:1025`.
- **Driven by:** `make up` (starts keycloak and mailpit, then runs `kc-apply`),
  `kc-apply`, `check-keycloak-repo`, `test-keycloak`, `test-keycloak-config`,
  `test-mailpit`.
- **Learn more:** [Identity](../identity/README.md), [Email in dev: Mailpit](../identity/mailpit.md#email-in-dev-mailpit).

## Gateway

The gateway: the single entry point for the web apps and the API. It checks tokens and
routes each request to the right service. `echo-stub` is a dev-only test service behind
it.

| Service | Port | Waits for |
|---|---|---|
| `gateway` | 8080 | healthy keycloak and echo-stub |
| `echo-stub` (dev only) | none: reached through the gateway | nothing |

- **Fed by:** nothing from this repo's folders. Both are built from
  `../clingrove-api-gateway` (echo-stub from its `dev/echo-stub`). No secrets: the
  gateway needs only Keycloak's public keys.
- **Driven by:** `make up-apps`, `down-apps`, `logs-apps`, `check-gateway-repo`,
  `test-apps`, `test-e3`.
- **Learn more:** [Gateway and apps](../gateway/README.md).

## Logs

Collects every container's logs and shows them in Grafana. Off unless you run
`make up-obs`.

| Service | Port | Waits for | Data kept in |
|---|---|---|---|
| `loki` | none (inside: `http://loki:3100`) | nothing | volume `clingrove_loki` |
| `alloy` | 12345 (debug page) | loki | volume `clingrove_alloy` |
| `grafana` | 3000 | loki | volume `clingrove_grafana` |

- **Fed by:** `config/loki/loki.yaml`; `config/alloy/config.alloy` plus the Docker socket,
  read-only, so Alloy can read container logs; `config/grafana/provisioning/` and
  `config/grafana/dashboards/`. Secret: `grafana_admin`.
- **Driven by:** `make up-obs`, `loki-ready`, `logs`.
- **Learn more:** [Observability](../observability/README.md).

## Business services

The Clingrove services themselves. `tenant-admin` starts with `make up-apps`; `patient`
and its helper `clingrove-ocr` are in compose but not in `APPS_SERVICES` yet (`make up-ide
IDE="patient"` starts OCR). The others in `db/services.txt` will follow the same pattern:
[Adding a business service](new-service.md).

| Service | Port | Waits for |
|---|---|---|
| `tenant-admin` | none: reached through the gateway | healthy postgres, rabbitmq and keycloak |
| `patient` | none: reached through the gateway (`app.localhost`, `intake.localhost`) | healthy clingrove-ocr, postgres, rabbitmq and keycloak |
| `clingrove-ocr` | `127.0.0.1:8190`, for patient in IntelliJ | healthy keycloak |

- **Fed by:** built from `../clingrove-tenant-admin`, or the image in
  `TENANT_ADMIN_IMAGE`. Its database and RabbitMQ user come from `db/services.txt` and
  `db/extra-roles.txt`. Secrets: `db_tenant_admin_app`, `db_tenant_admin_owner`,
  `db_tenant_admin_platform`, `db_tenant_admin_registry`, `mq_tenant_admin`,
  `kc_tenant_admin_client_secret`, `tenant_admin_field_key`, `tenant_admin_blind_key`.
- **Driven by:** `make up-apps`, `down-apps`, `logs-apps`, `check-tenant-admin-repo`.
- **Learn more:** [Gateway and apps](../gateway/apps.md#the-apps-behind-it).

## The rest of compose.yml

Everything outside `services:`:

| Block | What it is |
|---|---|
| `name: clingrove` | The project name. It prefixes containers and networks, e.g. `clingrove_internal`. |
| `networks: edge` | The network for the two services a browser talks to: `keycloak` and `gateway` |
| `networks: internal` | The private network every service joins. Containers reach each other by service name, e.g. `postgres:5432`. |
| `volumes` | Data that survives restarts: `clingrove_pgdata`, `clingrove_rabbitmq`, `clingrove_loki`, `clingrove_alloy`, `clingrove_grafana`. Only `make reset` deletes them. |
| `secrets` | 13 Docker secrets, each a file in `secrets/`. Containers read them at `/run/secrets/<name>`. See [Secrets](../secrets/README.md). |
