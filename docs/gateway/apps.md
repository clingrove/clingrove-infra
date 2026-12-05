# Gateway and apps: The apps

The apps behind the gateway, and how they're built and started. Part of [Gateway and
apps](README.md) in the [clingrove-infra docs](../overview.md).

**Contents**

- [The apps behind it](#the-apps-behind-it)
- [Building and starting the apps](#building-and-starting-the-apps)

## The apps behind it

| App | What it is | Reached at (internal) | Secrets |
|---|---|---|---|
| `echo-stub` | A dev-only test service: it answers with details of the request it received, so you can see what the gateway forwarded | `http://echo-stub:8080` | none |
| `tenant-admin` | The first business service: organisations (tenants), their centres, doctors and admin logins | `http://tenant-admin:8080` | its 4 database logins, `mq_tenant_admin`, `kc_tenant_admin_client_secret`, 2 encryption keys |

tenant-admin connects to postgres (`DB_URL`), RabbitMQ (`RABBITMQ_HOST`) and Keycloak
(`KC_BASE_URL`), all over the `internal` network. Its secrets are explained in
[Secrets](../secrets/README.md).

Each app also has a management port, 8081, for its health check. It's never published.

## Building and starting the apps

The apps don't live in this repo. `make up-apps` builds them from the sibling repos,
then starts them. Each one waits for the containers it needs.

```mermaid
sequenceDiagram
  autonumber
  participant M as make
  participant GR as Gradle (sibling repos)
  participant D as docker compose
  participant E as echo-stub
  participant T as tenant-admin
  participant G as gateway

  M->>GR: build the jars (gateway, echo-stub, tenant-admin)
  M->>D: build the images (each Dockerfile copies its jar)
  M->>D: up --wait gateway echo-stub tenant-admin
  D->>E: start
  D->>T: start (postgres, rabbitmq, keycloak are healthy)
  T->>T: update its tables as tenant_admin_owner
  D->>G: start (keycloak and echo-stub are healthy)
  D-->>M: all healthy, gateway on 127.0.0.1:8080
```

**Build (arrows 1–2).** Gradle builds a jar in each sibling repo
(`../clingrove-api-gateway`, `../clingrove-tenant-admin`). It needs Java 21 and the
GitHub token from [Once per machine](../running/README.md#1-once-per-machine). Docker then builds an image
per app; each Dockerfile just copies the jar into a Java 21 image.

With `TENANT_ADMIN_IMAGE=<image>` set, tenant-admin is **pulled** instead of built, so its
repo isn't needed.

**Start (arrows 3–8).** Compose starts the three apps and waits until all are healthy:

| App | Waits for | Then |
|---|---|---|
| `echo-stub` | nothing | A dev-only test service behind the gateway. It answers with details of the request it received, such as the caller's organisation. |
| `tenant-admin` | healthy postgres, rabbitmq, keycloak | Updates its tables, logged in as `tenant_admin_owner`, then serves requests as `tenant_admin_app` |
| `gateway` | healthy keycloak, echo-stub | Answers on `127.0.0.1:8080`, the only published app port |

tenant-admin and echo-stub have no published port. They're reached only through the
gateway.

**Start fewer apps:** `make up-apps APPS_SERVICES="gateway echo-stub"` skips
tenant-admin (CI does this).

**After changing app code** in a sibling repo, run `make up-apps` again. It rebuilds the
jars and images and restarts only the apps that changed.
